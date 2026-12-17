//
//  ReleaseFeed.swift
//  Pairfoil
//
//  Finds the newest release. It reads updates/latest.json from the repository
//  through raw.githubusercontent.com, not GitHub's API: the API allows only 60
//  requests an hour per public IP address without an account, which a shared
//  network (a university, an office) uses up for everyone. release.sh writes
//  the manifest when it publishes a release.
//

import Foundation

/// A published release this Mac can install.
nonisolated struct AvailableRelease: Sendable, Equatable {
    let version: AppVersion
    let tag: String
    /// The changelog, without the download and install instructions.
    let notes: String
    let pageURL: URL
    /// The zip for this Mac's architecture.
    let archiveURL: URL
    let archiveSize: Int64
    /// SHA-256 of the zip, lowercase hex, from the manifest.
    let archiveSHA256: String?
}

nonisolated enum ReleaseFeed {
    static let repository = "harshmandan/pairfoil"
    static let releasesPage = URL(string: "https://github.com/\(repository)/releases/latest")!

    /// In debug builds, `PAIRFOIL_UPDATE_FEED` points the updater at a test manifest.
    private static var testFeed: URL? {
        #if DEBUG
        return ProcessInfo.processInfo.environment["PAIRFOIL_UPDATE_FEED"].flatMap(URL.init(string:))
        #else
        return nil
        #endif
    }

    /// The file name part that matches the running build: the Intel build stays
    /// on Intel builds even under Rosetta.
    static var architectureLabel: String {
        #if arch(arm64)
        return "AppleSilicon"
        #else
        return "Intel"
        #endif
    }

    enum FeedError: LocalizedError {
        case badResponse(Int)
        case unreadable

        var errorDescription: String? {
            switch self {
            case .badResponse(403), .badResponse(429): String(localized: "GitHub is limiting requests from this network. Try again later.")
            case .badResponse(let status): String(localized: "GitHub answered with status \(status).")
            case .unreadable: String(localized: "The release information couldn't be read.")
            }
        }
    }

    static let manifestURL = URL(string: "https://raw.githubusercontent.com/\(repository)/main/updates/latest.json")!

    /// The latest release, or nil when it has no zip for this Mac (such a
    /// release can only be installed by hand) or needs a newer macOS.
    static func latest() async throws -> AvailableRelease? {
        let data = try await fetch(testFeed ?? manifestURL)
        guard let manifest = try? JSONDecoder().decode(UpdateManifest.self, from: data) else {
            throw FeedError.unreadable
        }
        return available(from: manifest)
    }

    private static func fetch(_ url: URL) async throws -> Data {
        // Generous timeout: a phone hotspot can be slow.
        var request = URLRequest(url: url, timeoutInterval: 45)
        // GitHub refuses requests without a User-Agent.
        request.setValue("Pairfoil/\(AppVersion.current?.description ?? "0")", forHTTPHeaderField: "User-Agent")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        let (data, response) = try await URLSession(configuration: configuration).data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw FeedError.badResponse(status) }
        return data
    }

    static func available(from manifest: UpdateManifest) -> AvailableRelease? {
        guard UpdateInstaller.newerMacOSNeeded(minimum: manifest.minimumMacOS) == nil,
              let version = AppVersion(manifest.version),
              let archive = manifest.archives[architectureLabel],
              let url = URL(string: "https://github.com/\(repository)/releases/download/\(manifest.tag)/\(archive.name)"),
              let page = URL(string: "https://github.com/\(repository)/releases/tag/\(manifest.tag)") else { return nil }
        return AvailableRelease(
            version: version,
            tag: manifest.tag,
            notes: manifest.notes,
            pageURL: page,
            archiveURL: url,
            archiveSize: archive.size,
            archiveSHA256: archive.sha256.lowercased()
        )
    }
}

/// updates/latest.json in the repository, written by scripts/release.sh.
nonisolated struct UpdateManifest: Decodable, Sendable {
    struct Archive: Decodable, Sendable {
        let name: String
        let size: Int64
        let sha256: String
    }

    let version: String
    let tag: String
    /// The changelog, without download and install instructions.
    let notes: String
    /// Keyed by architecture label: "AppleSilicon", "Intel".
    let archives: [String: Archive]
    /// The oldest macOS it runs on, such as "15.0". Not in manifests up to
    /// 1.0; the installer checks the download itself too.
    let minimumMacOS: String?
}
