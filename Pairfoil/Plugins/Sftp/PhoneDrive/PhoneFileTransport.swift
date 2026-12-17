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
    /// Starts writing a file into `folder` under a temporary name; see PhoneFileWriter.
    func beginUpload(folder: String, name: String) async throws -> any PhoneFileWriter
    func makeDirectory(folder: String, name: String) async throws -> RemoteFile
    /// Deletes a file, or a folder only if it's empty (`PhoneFileError.notEmpty`).
    func delete(_ path: String, isDirectory: Bool) async throws
    /// Renames as rename(2) does: replaces a file, or an empty folder when
    /// moving a folder, and refuses anything else.
    func move(_ path: String, toFolder folder: String, name: String) async throws -> RemoteFile
    /// The size and free space of the storage holding `path`, in bytes; nil
    /// if the phone doesn't say.
    func space(_ path: String) async throws -> PhoneSpace?
    /// `path`, and whatever is in it, changed on the phone: handles and
    /// copies kept for reading it are dropped.
    func invalidate(_ path: String) async
    func close() async
}

extension PhoneFileTransport {
    func invalidate(_ path: String) async {}
}

/// Whether `path` is `folder` or somewhere inside it.
nonisolated func isPath(_ path: String, in folder: String) -> Bool {
    path == folder || path.hasPrefix(folder + "/")
}

nonisolated struct PhoneSpace: Sendable, Equatable {
    var total: UInt64
    var free: UInt64
}

nonisolated enum PhoneFileError: LocalizedError, Equatable {
    case notConnected(String)
    case rootIsVirtual
    case uploadIncomplete(expected: Int64, actual: Int64)
    case notEmpty
    case isDirectory
    case notDirectory

    var errorDescription: String? {
        switch self {
        case .notConnected(let reason): reason
        case .rootIsVirtual: String(localized: "Choose a storage location on the phone first.")
        case .uploadIncomplete(let expected, let actual):
            String(localized: "The phone saved \(actual) of \(expected) bytes, so its copy of the file is incomplete.")
        case .notEmpty: String(localized: "The folder on the phone isn't empty.")
        case .isDirectory: String(localized: "The phone has a folder with that name.")
        case .notDirectory: String(localized: "The phone has a file with that name.")
        }
    }
}

/// A file being written to the phone. The bytes go to a hidden temporary
/// file next to the real one, which is renamed over the real one only once
/// it's complete and checked. A copy that fails or is cut off leaves the
/// phone's earlier version as it was, never a partial file under its name.
protocol PhoneFileWriter: Actor {
    /// Whether `write` sends bytes to the phone as they come. When it
    /// doesn't (ADB can't write at an offset), `finish` sends the whole
    /// file from the descriptor instead.
    nonisolated var writesAsItGoes: Bool { get }
    /// Writes `data` at `offset` of the temporary file. May return before
    /// the phone has acknowledged it; a failure then surfaces from a later
    /// `write` or from `finish`.
    func write(_ data: Data, at offset: Int64) async throws
    /// Makes the temporary file `size` bytes (sending it from
    /// `fileDescriptor` if writes don't go as they come), dates it, checks
    /// its size, and renames it over `name` in `folder`.
    func finish(from fileDescriptor: Int32, size: Int64, folder: String, name: String,
                modified: Date?) async throws -> RemoteFile
    /// The same, but asks `target` for the folder and name only once the
    /// temporary file is complete, which over ADB can take minutes: the file
    /// may have been renamed or deleted on the Mac meanwhile. If `target`
    /// throws, nothing is put in place.
    func finish(from fileDescriptor: Int32, size: Int64, modified: Date?,
                target: @escaping PhoneUpload.Target) async throws -> RemoteFile
    /// Gives up: removes the temporary file.
    func abort() async
}

extension PhoneFileWriter {
    func finish(from fileDescriptor: Int32, size: Int64, modified: Date?,
                target: @escaping PhoneUpload.Target) async throws -> RemoteFile {
        let (folder, name) = try await target()
        return try await finish(from: fileDescriptor, size: size, folder: folder, name: name, modified: modified)
    }
}

nonisolated enum PhoneUpload {
    /// Says where a finished upload goes.
    typealias Target = @Sendable () async throws -> (folder: String, name: String)

    /// The hidden name a file is written under until it's complete. Fixed
    /// for each target, so a retry, or the next copy after a crash, writes
    /// over a leftover instead of adding another.
    static func temporaryName(for name: String) -> String {
        String(format: ".pairfoil-%016llx.part", PhoneNFSServer.stableHash(name))
    }

    static func isTemporaryName(_ name: String) -> Bool {
        name.hasPrefix(".pairfoil-") && name.hasSuffix(".part")
    }

    /// Where the file at `path` waits while a new version takes its place,
    /// on a phone that can't do that in one step. Not a temporary name: if it
    /// is ever left behind, it's the only copy of the old version.
    static func replacedPath(for path: String) -> String {
        joinPath((path as NSString).deletingLastPathComponent,
                 String(format: ".pairfoil-%016llx.old", PhoneNFSServer.stableHash((path as NSString).lastPathComponent)))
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
    typealias Volumes = [(path: String, name: String)]
    private let openSession: @Sendable () async throws -> (SFTPClient, Volumes)
    private var client: SFTPClient?
    private var connecting: Task<SFTPClient, Error>?
    private var volumes: Volumes = []

    init(deviceId: String, plugin: SftpPlugin) {
        self.init { try await Self.logIn(deviceId: deviceId, plugin: plugin) }
    }

    /// `openSession` logs in to the phone's server; tests pass an in-memory one.
    init(openSession: @escaping @Sendable () async throws -> (SFTPClient, Volumes)) {
        self.openSession = openSession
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

    private nonisolated static func logIn(deviceId: String, plugin: SftpPlugin) async throws -> (SFTPClient, Volumes) {
        let credentials = try await plugin.requestCredentials(deviceId: deviceId)
        let pinKey = hostKeyDefaultsKey(deviceId)
        func connect(_ credentials: SftpPlugin.Credentials) async throws -> SFTPClient {
            try await SFTPClient.connect(
                host: credentials.address, port: credentials.port,
                user: credentials.user, password: credentials.password,
                checkHostKey: { checkPinnedHostKey($0, pinKey: pinKey) }
            )
        }
        do {
            return (try await connect(credentials), credentials.volumes)
        } catch SSHError.authenticationFailed {
            // A newer answer replaced this password (the phone makes one
            // each time it starts its server): once more with the newest.
            try await Task.sleep(for: .seconds(1.5))
            guard let newest = plugin.latestCredentials(deviceId: deviceId),
                  newest.password != credentials.password else { throw SSHError.authenticationFailed }
            return (try await connect(newest), newest.volumes)
        }
    }

    private func session() async throws -> SFTPClient {
        if let client, !(await client.isClosed) { return client }
        if let connecting { return try await connecting.value }

        let openSession = openSession
        let task = Task { try await openSession() }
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
        try await list(path, progress: nil)
    }

    /// `progress` hears how many entries have come so far.
    func list(_ path: String, progress: (@Sendable (Int) -> Void)?) async throws -> [RemoteFile] {
        if path == PhoneFiles.rootPath {
            _ = try await session()
            if volumes.count != 1 {
                return volumes.map { RemoteFile(path: $0.path, name: $0.name, isDirectory: true, size: 0, modified: nil) }
            }
        }
        let folder = try await resolve(path)
        return try await perform(repeatable: true) { try await $0.list(folder, progress: progress) }
    }

    /// The phone's absolute paths of the storage volumes it shares (internal
    /// storage, an SD card), opening the session if needed. Recent Photos
    /// looks inside each one, which the virtual root can't tell it when
    /// there's only one volume.
    func storageRoots() async throws -> [String] {
        _ = try await session()
        return volumes.map(\.path)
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

    /// Forgets the open handles for a path that changed, and for what's in
    /// it, so reads see the new contents. A read still using one finishes
    /// first. Nobody waits for the closing: the next read opens its own.
    func invalidate(_ path: String) async {
        for key in openFiles.keys where isPath(key, in: path) {
            guard let file = openFiles.removeValue(forKey: key) else { continue }
            file.retired = true
            Task { await closeIfIdle(file) }
        }
    }

    func beginUpload(folder: String, name: String) async throws -> any PhoneFileWriter {
        let temporary = joinPath(try await resolve(folder), PhoneUpload.temporaryName(for: name))
        // Repeatable: opening empties the file, so a second try starts clean.
        return try await perform(repeatable: true) { client in
            SFTPFileWriter(transport: self, client: client, path: temporary,
                           handle: try await client.openForWriting(temporary))
        }
    }

    /// Moves a finished upload's temporary file over `destination`.
    fileprivate func replace(_ destination: String, with temporary: String, on client: SFTPClient) async throws {
        await invalidate(destination)
        do {
            try await client.move(temporary, to: destination)
        } catch {
            await recover(destination, after: error, on: client)
            throw error
        }
    }

    /// A move that broke with its session may have left the file it was
    /// replacing set aside: puts it back over a new session.
    private func recover(_ destination: String, after error: Error, on client: SFTPClient) async {
        guard SFTPRetryPolicy.isSessionFailure(error), await !client.canReplaceOnRename else { return }
        await drop(client)
        if let fresh = try? await session() { await fresh.restoreReplaced(destination) }
    }

    func makeDirectory(folder: String, name: String) async throws -> RemoteFile {
        let path = joinPath(try await resolve(folder), name)
        try await perform(repeatable: false) { try await $0.makeDirectory(path) }
        return try await info(path)
    }

    func delete(_ path: String, isDirectory: Bool) async throws {
        await invalidate(path)
        if isDirectory {
            try await perform(repeatable: false) { try await $0.removeEmptyDirectory(path) }
        } else {
            try await perform(repeatable: false) { try await $0.removeFile(path) }
        }
    }

    func move(_ path: String, toFolder folder: String, name: String) async throws -> RemoteFile {
        let destination = joinPath(try await resolve(folder), name)
        await invalidate(path)
        await invalidate(destination)
        try await perform(repeatable: false) { client in
            do {
                try await client.move(path, to: destination)
            } catch {
                await recover(destination, after: error, on: client)
                throw error
            }
        }
        return try await info(destination)
    }

    func space(_ path: String) async throws -> PhoneSpace? {
        let folder = try await resolve(path)
        return try await perform(repeatable: true) { client in
            try await client.space(folder).map { PhoneSpace(total: $0.total, free: $0.free) }
        }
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
    /// which reconnecting can't fix. Nor can it fix a phone that didn't give
    /// a login, or refused one: logging in already tried its newest password,
    /// and asking again only makes the wait twice as long.
    static func isSessionFailure(_ error: Error) -> Bool {
        if error is SFTPError || error is PhoneFileError || error is SftpPlugin.RequestError || error is CancellationError { return false }
        return ![.hostKeyMismatch, .authenticationFailed].contains(error as? SSHError)
    }

    /// Whether to reconnect and run the operation once more. An operation that
    /// hadn't started yet can always run again; one that had, only if running
    /// it twice does no harm.
    static func shouldRetry(after error: Error, started: Bool, repeatable: Bool, cancelled: Bool) -> Bool {
        !cancelled && isSessionFailure(error) && (repeatable || !started)
    }
}

/// An upload over SFTP: writes go straight to the temporary file at their
/// offsets, with many in flight, as KDE desktop's sshfs does.
actor SFTPFileWriter: PhoneFileWriter {
    private let transport: SFTPTransport
    private let client: SFTPClient
    private let path: String
    private let handle: Data
    private var inFlight: [Task<Void, Error>] = []
    private var isClosed = false
    /// The same depth the client keeps for whole-file transfers.
    private static let maxInFlight = 64

    nonisolated var writesAsItGoes: Bool { true }

    init(transport: SFTPTransport, client: SFTPClient, path: String, handle: Data) {
        self.transport = transport
        self.client = client
        self.path = path
        self.handle = handle
    }

    func write(_ data: Data, at offset: Int64) async throws {
        let piece = SFTPClient.writeChunkSize
        for start in stride(from: 0, to: data.count, by: piece) {
            while inFlight.count >= Self.maxInFlight { try await inFlight.removeFirst().value }
            let bytes = data.subdata(in: start..<min(start + piece, data.count))
            let client = client, handle = handle
            inFlight.append(Task { try await client.writeChunk(handle, bytes, at: offset + Int64(start)) })
        }
    }

    func finish(from fileDescriptor: Int32, size: Int64, folder: String, name: String,
                modified: Date?) async throws -> RemoteFile {
        try await finish(from: fileDescriptor, size: size, modified: modified) { (folder, name) }
    }

    func finish(from fileDescriptor: Int32, size: Int64, modified: Date?,
                target: @escaping PhoneUpload.Target) async throws -> RemoteFile {
        while !inFlight.isEmpty { try await inFlight.removeFirst().value }
        isClosed = true
        await client.closeFile(handle)
        // Before the rename: a phone that refuses is fine.
        if let modified { try? await client.setModified(path, modified) }
        // Every WRITE was acknowledged, but check the result anyway: KDE's own
        // desktop client mounts with `sshfs -s` because of reports of chunks
        // arriving out of order and corrupting files, and we keep 64 writes in
        // flight. A wrong size at least catches a lost or misplaced chunk.
        let written = try await client.stat(path)
        guard written.size == size else {
            PairfoilLog("[Files] An SFTP upload left \(written.size) of \(size) bytes on the phone")
            try? await client.removeFile(path)
            throw PhoneFileError.uploadIncomplete(expected: size, actual: written.size)
        }
        let (folder, name) = try await target()
        let destination = joinPath(folder, name)
        try await transport.replace(destination, with: path, on: client)
        var file = written
        file.path = destination
        file.name = name
        return file
    }

    func abort() async {
        for task in inFlight { task.cancel() }
        inFlight.removeAll()
        if !isClosed {
            isClosed = true
            await client.closeFile(handle)
        }
        try? await client.removeFile(path)
    }
}
