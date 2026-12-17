//
//  SFTPClient.swift
//  Pairfoil
//
//  SFTP version 3 (draft-ietf-secsh-filexfer-02), the version KDE Connect's
//  Android server speaks, over an SSHConnection. Reads and writes are
//  pipelined: many requests are in flight at once, which matters most on
//  high-latency links such as a Tailscale relay.
//

import Foundation

nonisolated enum SFTPError: LocalizedError, Equatable {
    case noSuchFile
    case permissionDenied
    case failure(String)
    case badMessage

    var errorDescription: String? {
        switch self {
        case .noSuchFile: String(localized: "The file doesn't exist on the phone.")
        case .permissionDenied: String(localized: "The phone doesn't allow access to this file.")
        case .failure(let message): message.isEmpty ? String(localized: "The phone couldn't complete the file operation.") : message
        case .badMessage: String(localized: "The phone sent a malformed file response.")
        }
    }
}

private nonisolated enum Packet {
    static let initialize: UInt8 = 1
    static let version: UInt8 = 2
    static let open: UInt8 = 3
    static let close: UInt8 = 4
    static let read: UInt8 = 5
    static let write: UInt8 = 6
    static let setStat: UInt8 = 9
    static let openDirectory: UInt8 = 11
    static let readDirectory: UInt8 = 12
    static let remove: UInt8 = 13
    static let makeDirectory: UInt8 = 14
    static let removeDirectory: UInt8 = 15
    static let stat: UInt8 = 17
    static let rename: UInt8 = 18
    static let extended: UInt8 = 200
    static let extendedReply: UInt8 = 201
    static let status: UInt8 = 101
    static let handle: UInt8 = 102
    static let data: UInt8 = 103
    static let name: UInt8 = 104
    static let attributes: UInt8 = 105
}

private nonisolated enum OpenFlag {
    static let read: UInt32 = 0x01
    static let write: UInt32 = 0x02
    static let create: UInt32 = 0x08
    static let truncate: UInt32 = 0x10
}

nonisolated struct SFTPAttributes {
    var size: Int64?
    var permissions: UInt32?
    var modified: Date?

    var isDirectory: Bool { (permissions ?? 0) & 0o170000 == 0o040000 }

    init(reader: inout SSHReader) throws {
        let flags = try reader.uint32()
        if flags & 0x1 != 0 { size = Int64(bitPattern: try reader.uint64()) }
        if flags & 0x2 != 0 { _ = try reader.uint32(); _ = try reader.uint32() }
        if flags & 0x4 != 0 { permissions = try reader.uint32() }
        if flags & 0x8 != 0 {
            _ = try reader.uint32()
            modified = Date(timeIntervalSince1970: TimeInterval(try reader.uint32()))
        }
        if flags & 0x8000_0000 != 0 {
            for _ in 0..<(try reader.uint32()) {
                _ = try reader.string()
                _ = try reader.string()
            }
        }
    }

    static func write(modified: Date?, to writer: inout SSHWriter) {
        guard let modified else { return writer.uint32(0) }
        let seconds = UInt32(clamping: Int(modified.timeIntervalSince1970))
        writer.uint32(0x8)
        writer.uint32(seconds)
        writer.uint32(seconds)
    }
}

/// Where SFTP requests go: the SSH session channel, or a fake server in tests.
protocol SFTPChannel: Actor {
    func write(_ data: Data) async throws
    func close() async
}

extension SSHConnection: SFTPChannel {}

actor SFTPClient {
    /// Bytes per READ or WRITE request, and how many are kept in flight.
    private static let chunkSize = 32 * 1024
    private static let pipelineDepth = 64

    private let connection: any SFTPChannel
    private var nextRequestID: UInt32 = 0
    private var pending: [UInt32: Reply] = [:]
    private var closedError: Error?
    private var readerTask: Task<Void, Never>?
    /// Extensions the server named in its VERSION reply, with their versions.
    private(set) var extensions: [String: String] = [:]

    private init(connection: any SFTPChannel) {
        self.connection = connection
    }

    static func connect(
        host: String, port: UInt16, user: String, password: String,
        checkHostKey: @escaping @Sendable (SSHHostKey) -> Bool
    ) async throws -> SFTPClient {
        let connection = SSHConnection(host: host, port: port, checkHostKey: checkHostKey)
        let stream: AsyncThrowingStream<Data, Error>
        do {
            stream = try await connection.openSFTP(user: user, password: password)
        } catch {
            await connection.close()
            throw error
        }
        // The SSH session is open by now; if SFTP doesn't start on it (no
        // VERSION reply, a malformed one), nothing else holds the connection,
        // so close it here or its socket and reader stay open.
        do {
            return try await start(over: connection, receiving: stream)
        } catch {
            await connection.close()
            throw error
        }
    }

    /// Starts SFTP over an open channel. Tests pass an in-memory server here.
    static func start(over channel: any SFTPChannel, receiving stream: AsyncThrowingStream<Data, Error>) async throws -> SFTPClient {
        let client = SFTPClient(connection: channel)
        try await client.start(stream)
        return client
    }

    private func start(_ stream: AsyncThrowingStream<Data, Error>) async throws {
        var initialize = SSHWriter()
        initialize.byte(Packet.initialize)
        initialize.uint32(3)
        try await connection.write(Self.frame(initialize.data))

        // The VERSION reply has no request ID, so read it before the dispatcher starts.
        var buffer = ByteQueue()
        var iterator = stream.makeAsyncIterator()
        var version: Data?
        while version == nil {
            guard let chunk = try await iterator.next() else { throw SSHError.disconnected("no SFTP version") }
            buffer.append(chunk)
            version = Self.takeFrame(from: &buffer)
        }
        guard let version, version.first == Packet.version else { throw SFTPError.badMessage }
        extensions = Self.extensions(inVersion: version)

        let leftover = buffer
        readerTask = Task { [iterator] in
            var iterator = iterator
            var buffer = leftover
            do {
                while true {
                    while let frame = Self.takeFrame(from: &buffer) { self.deliver(frame) }
                    // Read on this actor: the iterator isn't Sendable, so it must not leave it.
                    guard let chunk = try await iterator.next(isolation: self) else { break }
                    buffer.append(chunk)
                }
                self.failAll(SSHError.disconnected("the file session ended"))
            } catch {
                self.failAll(error)
            }
        }
    }

    func close() async {
        readerTask?.cancel()
        failAll(SSHError.disconnected("closed"))
        await connection.close()
    }

    var isClosed: Bool { closedError != nil }

    // MARK: - Framing and dispatch

    /// A request's reply, as far as it has got. The reply can arrive while the
    /// request is still being written (the actor runs `deliver` whenever the
    /// write suspends), so it is kept until the requester comes to wait for it.
    private enum Reply {
        case expected
        case arrived(Data)
        case awaited(CheckedContinuation<Data, Error>)
    }

    static func frame(_ payload: Data) -> Data {
        UInt32(payload.count).bigEndianData + payload
    }

    /// The next whole length-prefixed packet at the front of `buffer`, if it has all arrived.
    static func takeFrame(from buffer: inout ByteQueue) -> Data? {
        guard let length = buffer.peekUInt32(), buffer.count - 4 >= Int(length) else { return nil }
        _ = buffer.take(4)
        return buffer.take(Int(length))
    }

    /// The name/data pairs after the version number in a VERSION packet.
    static func extensions(inVersion packet: Data) -> [String: String] {
        var reader = SSHReader(packet)
        guard (try? reader.byte()) != nil, (try? reader.uint32()) != nil else { return [:] }
        var found: [String: String] = [:]
        while let name = try? reader.utf8(), let data = try? reader.utf8() { found[name] = data }
        return found
    }

    private func deliver(_ frame: Data) {
        guard frame.count >= 5 else { return }
        let id = frame.dropFirst().prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        switch pending[id] {
        case .expected:
            pending[id] = .arrived(frame)
        case .awaited(let continuation):
            pending[id] = nil
            continuation.resume(returning: frame)
        case .arrived, nil:
            break // a duplicate or an ID we never sent
        }
    }

    private func failAll(_ error: Error) {
        if closedError == nil { closedError = error }
        let waiting = pending
        pending.removeAll()
        for case .awaited(let continuation) in waiting.values { continuation.resume(throwing: error) }
    }

    /// Sends one request and waits for its reply. `build` writes the fields after the ID.
    /// The write is awaited here rather than in a Task of its own: the
    /// connection already serializes writes, and concurrent callers (the
    /// pipelined reads and writes) each wait in their own task anyway.
    private func request(_ type: UInt8, _ build: (inout SSHWriter) -> Void) async throws -> Data {
        if let closedError { throw closedError }
        let id = nextRequestID
        nextRequestID &+= 1
        var writer = SSHWriter()
        writer.byte(type)
        writer.uint32(id)
        build(&writer)
        pending[id] = .expected
        do {
            try await connection.write(Self.frame(writer.data))
        } catch {
            pending[id] = nil
            throw error
        }
        switch pending[id] {
        case .arrived(let frame):
            pending[id] = nil
            return frame
        case .expected:
            return try await withCheckedThrowingContinuation { pending[id] = .awaited($0) }
        case .awaited, nil:
            // failAll cleared it while the write was under way.
            throw closedError ?? SSHError.disconnected("the file session ended")
        }
    }

    /// Throws unless the reply is STATUS OK. EOF counts as OK when `eofIsOK`.
    static func checkStatus(_ reply: Data, eofIsOK: Bool = false) throws {
        var reader = SSHReader(reply)
        guard try reader.byte() == Packet.status else { throw SFTPError.badMessage }
        _ = try reader.uint32()
        let code = try reader.uint32()
        let message = (try? reader.utf8()) ?? ""
        switch code {
        case 0: return
        case 1 where eofIsOK: return
        case 2: throw SFTPError.noSuchFile
        case 3: throw SFTPError.permissionDenied
        default: throw SFTPError.failure(message)
        }
    }

    private func handle(from reply: Data) throws -> Data {
        var reader = SSHReader(reply)
        let type = try reader.byte()
        if type == Packet.status { try Self.checkStatus(reply); throw SFTPError.badMessage }
        guard type == Packet.handle else { throw SFTPError.badMessage }
        _ = try reader.uint32()
        return try reader.string()
    }

    private func closeHandle(_ handle: Data) async {
        _ = try? await request(Packet.close) { $0.string(handle) }
    }

    // MARK: - Operations

    /// `progress` hears how many entries have come so far, after each
    /// reply: a camera folder of 10,000 photos takes the phone seconds to
    /// list, and someone waiting should see it moving.
    func list(_ path: String, progress: (@Sendable (Int) -> Void)? = nil) async throws -> [RemoteFile] {
        let handle = try handle(from: try await request(Packet.openDirectory) { $0.string(path) })
        var files: [RemoteFile] = []
        do {
            while true {
                // A long listing nobody waits for any more stops here, not
                // after the phone has stat'ed every file.
                try Task.checkCancellation()
                let reply = try await request(Packet.readDirectory) { $0.string(handle) }
                var reader = SSHReader(reply)
                let type = try reader.byte()
                if type == Packet.status {
                    try Self.checkStatus(reply, eofIsOK: true)
                    break
                }
                guard type == Packet.name else { throw SFTPError.badMessage }
                _ = try reader.uint32()
                for _ in 0..<(try reader.uint32()) {
                    let name = try reader.utf8()
                    _ = try reader.string() // long name
                    let attributes = try SFTPAttributes(reader: &reader)
                    guard name != ".", name != ".." else { continue }
                    files.append(RemoteFile(
                        path: joinPath(path, name), name: name, isDirectory: attributes.isDirectory,
                        size: attributes.size ?? 0, modified: attributes.modified
                    ))
                }
                progress?(files.count)
            }
        } catch {
            await closeHandle(handle)
            throw error
        }
        await closeHandle(handle)
        return files
    }

    func stat(_ path: String) async throws -> RemoteFile {
        let reply = try await request(Packet.stat) { $0.string(path) }
        var reader = SSHReader(reply)
        let type = try reader.byte()
        if type == Packet.status { try Self.checkStatus(reply); throw SFTPError.badMessage }
        guard type == Packet.attributes else { throw SFTPError.badMessage }
        _ = try reader.uint32()
        let attributes = try SFTPAttributes(reader: &reader)
        let name = (path as NSString).lastPathComponent
        return RemoteFile(path: path, name: name, isDirectory: attributes.isDirectory,
                          size: attributes.size ?? 0, modified: attributes.modified)
    }

    /// Writes the remote file into `fileDescriptor` from offset 0, keeping
    /// many reads in flight.
    func download(_ path: String, to fileDescriptor: Int32) async throws {
        let handle = try handle(from: try await request(Packet.open) {
            $0.string(path)
            $0.uint32(OpenFlag.read)
            $0.uint32(0)
        })

        do {
            try await withThrowingTaskGroup(of: (Int64, Int, Int).self) { group in
                var nextOffset: Int64 = 0
                var reachedEnd = false
                var inFlight = 0

                func schedule(_ offset: Int64, _ length: Int) {
                    inFlight += 1
                    group.addTask { try await self.readChunk(handle, offset: offset, length: length, into: fileDescriptor) }
                }
                for _ in 0..<Self.pipelineDepth {
                    schedule(nextOffset, Self.chunkSize)
                    nextOffset += Int64(Self.chunkSize)
                }
                while inFlight > 0, let (offset, requested, got) = try await group.next() {
                    inFlight -= 1
                    // Cancelled (a Cancel on a multi-photo fetch): no more
                    // requests; the group waits for those already sent.
                    try Task.checkCancellation()
                    if got < 0 {
                        reachedEnd = true // EOF at `offset`
                        continue
                    }
                    if got < requested {
                        // A short read: fetch the rest of this request.
                        schedule(offset + Int64(got), requested - got)
                    } else if !reachedEnd {
                        schedule(nextOffset, Self.chunkSize)
                        nextOffset += Int64(Self.chunkSize)
                    }
                }
            }
            await closeHandle(handle)
        } catch {
            await closeHandle(handle)
            throw error
        }
    }

    /// Reads one chunk and writes it at its offset. Returns (offset, requested,
    /// bytes read), with -1 bytes at end of file.
    private func readChunk(_ handle: Data, offset: Int64, length: Int, into fileDescriptor: Int32) async throws -> (Int64, Int, Int) {
        guard let data = try await readOnce(handle, offset: offset, length: length) else { return (offset, length, -1) }
        let written = data.withUnsafeBytes { pwrite(fileDescriptor, $0.baseAddress, data.count, off_t(offset)) }
        guard written == data.count else { throw SFTPError.failure("Couldn't write the downloaded file.") }
        return (offset, length, data.count)
    }

    /// Opens a file for writing at any offset, creating it or emptying it
    /// first; close it with `closeFile`.
    func openForWriting(_ path: String) async throws -> Data {
        try handle(from: try await request(Packet.open) {
            $0.string(path)
            $0.uint32(OpenFlag.write | OpenFlag.create | OpenFlag.truncate)
            $0.uint32(0)
        })
    }

    /// One WRITE request of at most `chunkSize` bytes; callers keep several in flight.
    func writeChunk(_ handle: Data, _ data: Data, at offset: Int64) async throws {
        let reply = try await request(Packet.write) {
            $0.string(handle)
            $0.uint64(UInt64(offset))
            $0.string(data)
        }
        try Self.checkStatus(reply)
    }

    nonisolated static var writeChunkSize: Int { chunkSize }

    /// Sets a file's modification date.
    func setModified(_ path: String, _ modified: Date) async throws {
        try Self.checkStatus(try await request(Packet.setStat) {
            $0.string(path)
            SFTPAttributes.write(modified: modified, to: &$0)
        })
    }

    /// Whether the server replaces an existing target on rename
    /// (`posix-rename@openssh.com`). Plain SFTP v3 RENAME refuses to.
    var canReplaceOnRename: Bool { extensions["posix-rename@openssh.com"] != nil }

    /// Renames `from` to `to`, replacing `to` if it exists, in one step.
    func posixRename(_ from: String, to: String) async throws {
        try Self.checkStatus(try await request(Packet.extended) {
            $0.string(Data("posix-rename@openssh.com".utf8))
            $0.string(from)
            $0.string(to)
        })
    }

    /// The size and free space of the file system holding `path`, in bytes,
    /// if the server offers `statvfs@openssh.com`; nil if it doesn't.
    func space(_ path: String) async throws -> (total: UInt64, free: UInt64)? {
        guard extensions["statvfs@openssh.com"] != nil else { return nil }
        let reply = try await request(Packet.extended) {
            $0.string(Data("statvfs@openssh.com".utf8))
            $0.string(path)
        }
        var reader = SSHReader(reply)
        let type = try reader.byte()
        if type == Packet.status { try Self.checkStatus(reply); return nil }
        guard type == Packet.extendedReply else { throw SFTPError.badMessage }
        _ = try reader.uint32()
        _ = try reader.uint64()                // f_bsize
        let fragment = try reader.uint64()     // f_frsize: the unit of the counts
        let blocks = try reader.uint64()
        _ = try reader.uint64()                // f_bfree, including root's reserve
        let available = try reader.uint64()    // f_bavail: what an app may use
        let unit = max(fragment, 1)
        return (blocks.multipliedReportingOverflow(by: unit).partialValue,
                available.multipliedReportingOverflow(by: unit).partialValue)
    }

    /// Opens a file for random-access reads; close it with `closeFile`.
    func openForReading(_ path: String) async throws -> Data {
        try handle(from: try await request(Packet.open) {
            $0.string(path)
            $0.uint32(OpenFlag.read)
            $0.uint32(0)
        })
    }

    func closeFile(_ handle: Data) async {
        await closeHandle(handle)
    }

    /// Up to `length` bytes at `offset`, fewer only at the end of the file.
    /// The 32 KB requests that make it up are sent all at once, so a 512 KB
    /// read costs one round trip rather than sixteen.
    func read(_ handle: Data, offset: Int64, length: Int) async throws -> Data {
        let pieces = stride(from: 0, to: length, by: Self.chunkSize).map { start in
            (offset: offset + Int64(start), length: min(Self.chunkSize, length - start))
        }
        let results = try await withThrowingTaskGroup(of: (Int, Data?).self) { group in
            for (index, piece) in pieces.enumerated() {
                group.addTask { (index, try await self.readOnce(handle, offset: piece.offset, length: piece.length)) }
            }
            var results = [Data?](repeating: nil, count: pieces.count)
            for try await (index, data) in group { results[index] = data }
            return results
        }

        var result = Data()
        for (index, piece) in pieces.enumerated() {
            guard let data = results[index] else { break } // end of file
            result.append(data)
            if data.count < piece.length {
                // A short read: fetch the rest of this piece, then stop if the file ended.
                var position = piece.offset + Int64(data.count)
                let pieceEnd = piece.offset + Int64(piece.length)
                while position < pieceEnd, let more = try await readOnce(handle, offset: position, length: Int(pieceEnd - position)), !more.isEmpty {
                    result.append(more)
                    position += Int64(more.count)
                }
                if position < pieceEnd { break }
            }
        }
        return result
    }

    /// One READ request; nil at the end of the file.
    private func readOnce(_ handle: Data, offset: Int64, length: Int) async throws -> Data? {
        let reply = try await request(Packet.read) {
            $0.string(handle)
            $0.uint64(UInt64(offset))
            $0.uint32(UInt32(length))
        }
        var reader = SSHReader(reply)
        let type = try reader.byte()
        if type == Packet.status {
            try Self.checkStatus(reply, eofIsOK: true)
            return nil
        }
        guard type == Packet.data else { throw SFTPError.badMessage }
        _ = try reader.uint32()
        let data = try reader.string()
        return data.isEmpty ? nil : data
    }

    func makeDirectory(_ path: String) async throws {
        try Self.checkStatus(try await request(Packet.makeDirectory) {
            $0.string(path)
            $0.uint32(0)
        })
    }

    func removeFile(_ path: String) async throws {
        try Self.checkStatus(try await request(Packet.remove) { $0.string(path) })
    }

    func removeDirectory(_ path: String) async throws {
        try Self.checkStatus(try await request(Packet.removeDirectory) { $0.string(path) })
    }

    /// Deletes a folder only if it's empty. Asked of the phone rather than
    /// left to its RMDIR: some Android storage providers delete a folder with
    /// everything in it. What cut-off uploads left there doesn't count, since
    /// the drive never shows it.
    func removeEmptyDirectory(_ path: String) async throws {
        let contents = try await list(path)
        guard contents.allSatisfy({ !$0.isDirectory && PhoneUpload.isTemporaryName($0.name) }) else {
            throw PhoneFileError.notEmpty
        }
        for leftover in contents { try await removeFile(leftover.path) }
        try await removeDirectory(path)
    }

    /// Renames as rename(2) does: `to` is replaced if it's a file, or an
    /// empty folder when `from` is a folder; anything else is refused. The
    /// phone always has the old or the new version, if only under the name
    /// `restoreReplaced` looks for.
    func move(_ from: String, to: String) async throws {
        let target: RemoteFile
        do {
            target = try await stat(to)
        } catch SFTPError.noSuchFile {
            try await rename(from, to: to)
            // Left by a replacement that was cut off and is now complete.
            if !canReplaceOnRename { try? await removeFile(PhoneUpload.replacedPath(for: to)) }
            return
        }
        if try await isSameFile(from, to) { return try await rename(from, to: to) }

        if try await stat(from).isDirectory {
            guard target.isDirectory else { throw PhoneFileError.notDirectory }
            try await removeEmptyDirectory(to)
            do {
                try await rename(from, to: to)
            } catch {
                try? await makeDirectory(to)
                throw error
            }
            return
        }
        guard !target.isDirectory else { throw PhoneFileError.isDirectory }
        if canReplaceOnRename { return try await posixRename(from, to: to) }

        // Plain SFTP rename won't replace a file, so the old one steps aside
        // and is deleted only once the new one is in place.
        let replaced = PhoneUpload.replacedPath(for: to)
        do { try await removeFile(replaced) } catch SFTPError.noSuchFile {}
        try await rename(to, to: replaced)
        do {
            try await rename(from, to: to)
        } catch {
            await restoreReplaced(to)
            throw error
        }
        try? await removeFile(replaced)
    }

    /// Puts back the file `move` set aside, if nothing took its place.
    func restoreReplaced(_ path: String) async {
        do {
            _ = try await stat(path)
        } catch SFTPError.noSuchFile {
            try? await rename(PhoneUpload.replacedPath(for: path), to: path)
        } catch {}
    }

    /// Whether `to`, which exists, is `from` itself. Android's shared storage
    /// ignores case, so renaming "a.jpg" to "A.jpg" finds a file at the
    /// target; deleting or moving that aside would hit the source.
    private func isSameFile(_ from: String, _ to: String) async throws -> Bool {
        guard from.caseInsensitiveCompare(to) == .orderedSame else { return false }
        let folder = (to as NSString).deletingLastPathComponent, name = (to as NSString).lastPathComponent
        return !(try await list(folder).contains { $0.name == name })
    }

    func rename(_ from: String, to: String) async throws {
        try Self.checkStatus(try await request(Packet.rename) {
            $0.string(from)
            $0.string(to)
        })
    }
}
