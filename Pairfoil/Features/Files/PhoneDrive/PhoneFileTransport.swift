//
//  PhoneFileTransport.swift
//  Pairfoil
//
//  How Pairfoil reaches a phone's storage for Finder: SFTP through KDE Connect
//  (the default, works on any network including Tailscale), or ADB through
//  wireless debugging (opt-in, for people who already use it).
//
//  Paths are the phone's absolute paths. `PhoneFiles.rootPath` stands for the
//  top level Finder shows: the one storage volume, or a folder per volume.
//

import Foundation

protocol PhoneFileTransport: Actor {
    func list(_ path: String) async throws -> [RemoteFile]
    func info(_ path: String) async throws -> RemoteFile
    /// Writes the file into `fileDescriptor`, from offset 0.
    func download(_ path: String, to fileDescriptor: Int32) async throws
    /// Up to `length` bytes at `offset`; fewer only at the end of the file.
    func read(_ path: String, offset: Int64, length: Int) async throws -> Data
    func upload(from fileDescriptor: Int32, size: Int64, folder: String, name: String, modified: Date?) async throws -> RemoteFile
    func makeDirectory(folder: String, name: String) async throws -> RemoteFile
    func delete(_ path: String, isDirectory: Bool) async throws
    func move(_ path: String, toFolder folder: String, name: String) async throws -> RemoteFile
    func close() async
}

nonisolated enum PhoneFileError: LocalizedError {
    case notConnected(String)
    case rootIsVirtual
    case uploadIncomplete(expected: Int64, actual: Int64)

    var errorDescription: String? {
        switch self {
        case .notConnected(let reason): reason
        case .rootIsVirtual: "Choose a storage location on the phone first."
        case .uploadIncomplete(let expected, let actual):
            "The phone saved \(actual) of \(expected) bytes, so its copy of the file is incomplete."
        }
    }
}

nonisolated func joinPath(_ folder: String, _ name: String) -> String {
    folder.hasSuffix("/") ? folder + name : folder + "/" + name
}

// MARK: - SFTP

/// KDE Connect's SFTP server. Login details come from the phone over the
/// paired, encrypted KDE Connect connection, and are fetched again whenever
/// the session drops. The server's host key is pinned on first use.
actor SFTPTransport: PhoneFileTransport {
    private let deviceId: String
    private let plugin: SftpPlugin
    private var client: SFTPClient?
    private var connecting: Task<SFTPClient, Error>?
    private var volumes: [(path: String, name: String)] = []

    init(deviceId: String, plugin: SftpPlugin) {
        self.deviceId = deviceId
        self.plugin = plugin
    }

    static func hostKeyDefaultsKey(_ deviceId: String) -> String { "pairfoil_files_hostkey_\(deviceId)" }

    /// Trust on first use: the first key the phone's server presents is
    /// pinned under `pinKey`, and later sessions must present the same one.
    nonisolated static func checkPinnedHostKey(_ key: SSHHostKey, pinKey: String,
                                               defaults: UserDefaults = .standard) -> Bool {
        if let pinned = defaults.string(forKey: pinKey) {
            if pinned != key.fingerprint {
                PairfoilLog("[Files] SFTP host key changed: expected \(pinned), got \(key.fingerprint)")
            }
            return pinned == key.fingerprint
        }
        defaults.set(key.fingerprint, forKey: pinKey)
        return true
    }

    private func session() async throws -> SFTPClient {
        if let client, !(await client.isClosed) { return client }
        if let connecting { return try await connecting.value }

        let plugin = plugin, deviceId = deviceId
        let task = Task { () throws -> (SFTPClient, [(path: String, name: String)]) in
            let credentials = try await plugin.requestCredentials(deviceId: deviceId)
            let pinKey = Self.hostKeyDefaultsKey(deviceId)
            let client = try await SFTPClient.connect(
                host: credentials.address, port: credentials.port,
                user: credentials.user, password: credentials.password,
                checkHostKey: { Self.checkPinnedHostKey($0, pinKey: pinKey) }
            )
            return (client, credentials.volumes)
        }
        let waiting = Task { try await task.value.0 }
        connecting = waiting
        defer { connecting = nil }
        let (session, sessionVolumes) = try await task.value
        volumes = sessionVolumes
        client = session
        PairfoilLog("[Files] SFTP session open (\(volumes.count) storage volume(s))")
        return session
    }

    /// Runs an operation, reconnecting and running it once more if the session
    /// broke. `repeatable` says whether that's safe once the operation has
    /// started: a rename, upload, delete or new folder may already have
    /// happened on the phone when the connection dropped.
    private func perform<T: Sendable>(repeatable: Bool, _ operation: (SFTPClient) async throws -> T) async throws -> T {
        let current: SFTPClient
        do {
            current = try await session()
        } catch {
            guard SFTPRetryPolicy.shouldRetry(after: error, started: false, repeatable: repeatable,
                                              cancelled: Task.isCancelled) else { throw error }
            return try await operation(try await session())
        }
        do {
            return try await operation(current)
        } catch {
            if SFTPRetryPolicy.isSessionFailure(error) { await drop(current) }
            guard SFTPRetryPolicy.shouldRetry(after: error, started: true, repeatable: repeatable,
                                              cancelled: Task.isCancelled) else { throw error }
            return try await operation(try await session())
        }
    }

    /// Forgets a session that broke, unless a concurrent operation already
    /// replaced it with a new one, which must stay open.
    private func drop(_ failed: SFTPClient) async {
        guard client === failed else { return }
        client = nil
        openFiles.removeAll() // their handles belonged to the broken session
        await failed.close()
    }

    private func resolve(_ folder: String) async throws -> String {
        guard folder == PhoneFiles.rootPath else { return folder }
        if volumes.isEmpty { _ = try await session() }
        guard volumes.count == 1 else { throw PhoneFileError.rootIsVirtual }
        return volumes[0].path
    }

    func list(_ path: String) async throws -> [RemoteFile] {
        if path == PhoneFiles.rootPath {
            _ = try await session()
            if volumes.count != 1 {
                return volumes.map { RemoteFile(path: $0.path, name: $0.name, isDirectory: true, size: 0, modified: nil) }
            }
        }
        let folder = try await resolve(path)
        return try await perform(repeatable: true) { try await $0.list(folder) }
    }

    func info(_ path: String) async throws -> RemoteFile {
        if path == PhoneFiles.rootPath {
            return RemoteFile(path: path, name: "", isDirectory: true, size: 0, modified: nil)
        }
        var file = try await perform(repeatable: true) { try await $0.stat(path) }
        if let volume = volumes.first(where: { $0.path == path }) { file.name = volume.name }
        return file
    }

    func download(_ path: String, to fileDescriptor: Int32) async throws {
        // Repeatable: it rewrites the file from offset 0.
        try await perform(repeatable: true) { try await $0.download(path, to: fileDescriptor) }
    }

    /// A file kept open for reads, so a video can be read piece by piece.
    /// Concurrent reads of one path share it, including while it is still
    /// opening, so only one handle is ever opened per path.
    private nonisolated final class OpenFile {
        let client: SFTPClient
        let handle: Task<Data, Error>
        /// Reads using the handle right now. It is closed only when this is 0.
        var readers = 0
        var lastUsed = Date()
        /// No longer in `openFiles`: close it once the last reader is done.
        var retired = false

        init(client: SFTPClient, path: String) {
            self.client = client
            handle = Task { try await client.openForReading(path) }
        }
    }

    private static let maxOpenFiles = 12
    private var openFiles: [String: OpenFile] = [:]

    func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        try await perform(repeatable: true) { client in
            let file = await openFile(path, on: client)
            do {
                let data = try await client.read(try await file.handle.value, offset: offset, length: length)
                await finishReading(file)
                return data
            } catch {
                // A handle that failed to open or read isn't reused.
                if openFiles[path] === file { openFiles[path] = nil }
                file.retired = true
                await finishReading(file)
                throw error
            }
        }
    }

    /// The open file for `path` on this session, opening it if needed, with
    /// the caller counted as one of its readers.
    private func openFile(_ path: String, on client: SFTPClient) async -> OpenFile {
        let file: OpenFile
        if let open = openFiles[path], open.client === client {
            file = open
        } else {
            file = OpenFile(client: client, path: path)
            openFiles[path] = file
        }
        file.readers += 1
        file.lastUsed = Date()
        // Too many open: close the least recently used ones nobody is reading.
        while openFiles.count > Self.maxOpenFiles,
              let idle = openFiles.filter({ $0.value.readers == 0 }).min(by: { $0.value.lastUsed < $1.value.lastUsed }) {
            openFiles[idle.key] = nil
            idle.value.retired = true
            await closeIfIdle(idle.value)
        }
        return file
    }

    private func finishReading(_ file: OpenFile) async {
        file.readers -= 1
        file.lastUsed = Date()
        await closeIfIdle(file)
    }

    private func closeIfIdle(_ file: OpenFile) async {
        guard file.retired, file.readers == 0, let handle = try? await file.handle.value else { return }
        await file.client.closeFile(handle)
    }

    /// Forgets the open handle for a path that changed, so reads see the new
    /// contents. A read still using it finishes first.
    func invalidate(_ path: String) async {
        guard let file = openFiles.removeValue(forKey: path) else { return }
        file.retired = true
        await closeIfIdle(file)
    }

    func upload(from fileDescriptor: Int32, size: Int64, folder: String, name: String, modified: Date?) async throws -> RemoteFile {
        let path = joinPath(try await resolve(folder), name)
        await invalidate(path)
        try await perform(repeatable: false) { try await $0.upload(from: fileDescriptor, size: size, to: path, modified: modified) }
        // Every WRITE was acknowledged, but check the result anyway: KDE's own
        // desktop client mounts with `sshfs -s` because of reports of chunks
        // arriving out of order and corrupting files, and we keep 64 writes in
        // flight. A wrong size at least catches a lost or misplaced chunk.
        let file = try await info(path)
        guard file.size == size else {
            PairfoilLog("[Files] SFTP upload of \(path) left \(file.size) of \(size) bytes on the phone")
            throw PhoneFileError.uploadIncomplete(expected: size, actual: file.size)
        }
        return file
    }

    func makeDirectory(folder: String, name: String) async throws -> RemoteFile {
        let path = joinPath(try await resolve(folder), name)
        try await perform(repeatable: false) { try await $0.makeDirectory(path) }
        return try await info(path)
    }

    func delete(_ path: String, isDirectory: Bool) async throws {
        await invalidate(path)
        if isDirectory {
            try await perform(repeatable: false) { try await $0.removeRecursively(path) }
        } else {
            try await perform(repeatable: false) { try await $0.removeFile(path) }
        }
    }

    func move(_ path: String, toFolder folder: String, name: String) async throws -> RemoteFile {
        let destination = joinPath(try await resolve(folder), name)
        await invalidate(path)
        await invalidate(destination)
        try await perform(repeatable: false) { try await $0.rename(path, to: destination) }
        return try await info(destination)
    }

    func close() async {
        let closing = client
        client = nil
        openFiles.removeAll()
        await closing?.close()
    }
}

/// When SFTPTransport reconnects and runs an operation again.
nonisolated enum SFTPRetryPolicy {
    /// Whether `error` means the session broke, as opposed to the phone
    /// refusing the operation, the caller giving up, or a changed host key,
    /// which reconnecting can't fix.
    static func isSessionFailure(_ error: Error) -> Bool {
        if error is SFTPError || error is CancellationError { return false }
        return (error as? SSHError) != .hostKeyMismatch
    }

    /// Whether to reconnect and run the operation once more. An operation that
    /// hadn't started yet can always run again; one that had, only if running
    /// it twice does no harm.
    static func shouldRetry(after error: Error, started: Bool, repeatable: Bool, cancelled: Bool) -> Bool {
        !cancelled && isSessionFailure(error) && (repeatable || !started)
    }
}
