//
//  UpdateInstaller.swift
//  Pairfoil
//
//  Downloads a release, proves it is ours, and swaps it in for the running app.
//  Nothing is replaced unless every check passes, so a failure leaves the
//  installed copy untouched.
//

import CryptoKit
import Foundation

nonisolated enum UpdateFailure: LocalizedError, Equatable {
    case download(String)
    case checksumMismatch
    case extractFailed
    case noAppInArchive
    case wrongApp
    case versionMismatch(expected: String, found: String)
    case needsNewerMacOS(String)
    case untrustedSignature
    case notWritable
    case replaceFailed(String)

    var errorDescription: String? {
        switch self {
        case .download(let reason): String(localized: "The download failed: \(reason)")
        case .checksumMismatch: String(localized: "The download was damaged. Try again.")
        case .extractFailed, .noAppInArchive: String(localized: "The download didn't contain a usable copy of Pairfoil.")
        case .wrongApp: String(localized: "The download isn't Pairfoil.")
        case .versionMismatch(let expected, let found): String(localized: "Expected Pairfoil \(expected) but the download is \(found).")
        case .needsNewerMacOS(let version): String(localized: "This version of Pairfoil needs macOS \(version) or later.")
        case .untrustedSignature: String(localized: "The download isn't signed by Pairfoil's developer, so it wasn't installed.")
        case .notWritable: String(localized: "Pairfoil can't replace itself in its current folder. Download the update and install it by hand.")
        case .replaceFailed(let reason): String(localized: "Pairfoil couldn't be replaced: \(reason)")
        }
    }
}

nonisolated struct UpdateInstaller: Sendable {
    enum Phase: Sendable, Equatable {
        case downloading(received: Int64, expected: Int64)
        case verifying
        case installing

        var message: String {
            switch self {
            case .downloading(let received, let expected):
                String(localized: "Downloading… \(received.formatted(.byteCount(style: .file))) of \(expected.formatted(.byteCount(style: .file)))")
            case .verifying: String(localized: "Verifying…")
            case .installing: String(localized: "Installing…")
            }
        }

        var fraction: Double? {
            guard case .downloading(let received, let expected) = self, expected > 0 else { return nil }
            return min(1, Double(received) / Double(expected))
        }
    }

    let bundleURL: URL
    let stagingDirectory: URL

    static var standard: UpdateInstaller {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return UpdateInstaller(
            bundleURL: Bundle.main.bundleURL,
            stagingDirectory: caches.appendingPathComponent("PairfoilUpdate", isDirectory: true)
        )
    }

    /// Whether the folder holding Pairfoil can be written, so the app can be
    /// replaced without asking for an administrator password.
    var canReplaceInPlace: Bool {
        FileManager.default.isWritableFile(atPath: bundleURL.deletingLastPathComponent().path)
    }

    func install(_ release: AvailableRelease, onProgress: @escaping @Sendable (Phase) -> Void) async throws {
        guard canReplaceInPlace else { throw UpdateFailure.notWritable }

        let fileManager = FileManager.default
        try? fileManager.removeItem(at: stagingDirectory)
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: stagingDirectory) }

        let archive = stagingDirectory.appendingPathComponent("\(release.tag).zip")
        onProgress(.downloading(received: 0, expected: release.archiveSize))
        let digest = try await download(release, to: archive, onProgress: onProgress)

        try await replace(with: archive, digest: digest, release: release, onProgress: onProgress)
    }

    /// Checks the downloaded zip and puts the app in it in place of the
    /// running one. Can be cancelled until the moment it's replaced.
    func replace(with archive: URL, digest: String, release: AvailableRelease,
                 onProgress: @escaping @Sendable (Phase) -> Void) async throws {
        onProgress(.verifying)
        if let expected = release.archiveSHA256, expected != digest {
            throw UpdateFailure.checksumMismatch
        }
        // Neither step notices a cancel by itself.
        let staged = try await expand(archive)
        try Task.checkCancellation()
        try verify(staged, is: release)
        try Task.checkCancellation()

        onProgress(.installing)
        do {
            _ = try FileManager.default.replaceItemAt(bundleURL, withItemAt: staged, options: .usingNewMetadataOnly)
        } catch {
            throw UpdateFailure.replaceFailed(error.localizedDescription)
        }
        PairfoilLog("[Updater] Installed Pairfoil \(release.version)")
    }

    /// Streams the zip to disk and returns its SHA-256.
    private func download(
        _ release: AvailableRelease,
        to destination: URL,
        onProgress: @escaping @Sendable (Phase) -> Void
    ) async throws -> String {
        var request = URLRequest(url: release.archiveURL, timeoutInterval: 30)
        request.setValue("Pairfoil/\(AppVersion.current?.description ?? "0")", forHTTPHeaderField: "User-Agent")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await URLSession(configuration: configuration).bytes(for: request)
        } catch {
            // URLSession reports a cancel as an error of its own.
            try Task.checkCancellation()
            throw UpdateFailure.download(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw UpdateFailure.download("server answered \(status)") }

        let expected = response.expectedContentLength > 0 ? response.expectedContentLength : release.archiveSize
        guard FileManager.default.createFile(atPath: destination.path, contents: nil),
              let output = try? FileHandle(forWritingTo: destination) else {
            throw UpdateFailure.download("couldn't write to disk")
        }
        defer { try? output.close() }

        var hasher = SHA256()
        var buffer = Data()
        buffer.reserveCapacity(1 << 16)
        var received: Int64 = 0

        func flush() throws {
            hasher.update(data: buffer)
            try output.write(contentsOf: buffer)
            received += Int64(buffer.count)
            buffer.removeAll(keepingCapacity: true)
            onProgress(.downloading(received: received, expected: expected))
        }

        do {
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count >= 1 << 16 { try flush() }
            }
            try flush()
        } catch {
            try Task.checkCancellation()
            throw UpdateFailure.download(error.localizedDescription)
        }

        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Unzips with `ditto`, which keeps the bundle's signature intact.
    private func expand(_ archive: URL) async throws -> URL {
        let directory = stagingDirectory.appendingPathComponent("expanded", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, directory.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: UpdateFailure.extractFailed)
            }
        }
        guard status == 0 else { throw UpdateFailure.extractFailed }

        let contents = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )
        guard let app = contents?.first(where: { $0.pathExtension == "app" }) else {
            throw UpdateFailure.noAppInArchive
        }
        return app
    }

    private func verify(_ staged: URL, is release: AvailableRelease) throws {
        // A file Pairfoil downloads itself isn't quarantined; clear it in case.
        // The signature check below is what decides.
        Quarantine.clear(from: staged)

        // Read from disk, not through Bundle, whose cache could answer for the running copy.
        let plistURL = staged.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else {
            throw UpdateFailure.wrongApp
        }
        if let needed = Self.newerMacOSNeeded(minimum: info["LSMinimumSystemVersion"] as? String) {
            throw UpdateFailure.needsNewerMacOS(needed)
        }
        let found = info["CFBundleShortVersionString"] as? String ?? "unknown"
        guard AppVersion(found) == release.version else {
            throw UpdateFailure.versionMismatch(expected: release.version.description, found: found)
        }
        guard BundleSignature.isTrusted(staged) else { throw UpdateFailure.untrustedSignature }
    }

    /// The macOS a release needs when this Mac's is older, else nil. Put in
    /// place anyway, it couldn't be opened, and the old one would be gone.
    static func newerMacOSNeeded(minimum: String?,
                                 running: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String? {
        guard let minimum, let needed = AppVersion(minimum) else { return nil }
        let current = [running.majorVersion, running.minorVersion, running.patchVersion]
        return current.lexicographicallyPrecedes(needed.components) ? minimum : nil
    }
}

nonisolated enum Quarantine {
    private static let attribute = "com.apple.quarantine"

    /// Marks a file received from a phone as downloaded, as a browser does,
    /// so Gatekeeper checks it before it's opened.
    static func mark(_ url: URL, from deviceName: String) {
        var url = url
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineAgentNameKey as String: "Pairfoil",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
            kLSQuarantineOriginURLKey as String: "kdeconnect://\(deviceName)",
        ]
        do {
            try url.setResourceValues(values)
        } catch {
            PairfoilLog("[Quarantine] Couldn't mark \(url.lastPathComponent) as downloaded: \(error.localizedDescription)")
        }
    }

    static func isSet(on url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return getxattr(path, attribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0
        }
    }

    /// Unzipping a quarantined archive marks every file, not just the bundle.
    static func clear(from root: URL) {
        remove(from: root)
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in walker { remove(from: url) }
    }

    private static func remove(from url: URL) {
        _ = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(0) }
            return removexattr(path, attribute, XATTR_NOFOLLOW)
        }
    }
}

nonisolated enum Relauncher {
    /// Reopens Pairfoil once this process has exited. `open` on a bundle that is
    /// still running would only bring the old instance forward.
    static func relaunchAfterExit(_ bundleURL: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Values go in as $1 and $2, so the path needs no quoting.
        process.arguments = [
            "-c", #"while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open "$2""#,
            "sh", String(getpid()), bundleURL.path
        ]
        try? process.run()
    }
}
