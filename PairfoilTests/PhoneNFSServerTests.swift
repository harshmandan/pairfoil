//
//  PhoneNFSServerTests.swift
//  PairfoilTests
//
//  The phone drive's NFS server, spoken to over real loopback RPC with a
//  stand-in phone: who may call it, which export path mounts, which names
//  are refused, and how long a staged file's descriptor lives.
//
//  The end-to-end mount test runs mount_nfs, so it's skipped unless
//  PAIRFOIL_MOUNT_TEST is set (TEST_RUNNER_PAIRFOIL_MOUNT_TEST=1 with xcodebuild).
//

import Foundation
import Testing
@testable import Pairfoil

// MARK: - A stand-in phone

/// One storage volume, /sdcard, held in memory.
actor FakePhone: PhoneFileTransport {
    static let volume = "/sdcard"
    var files: [String: Data] = ["/sdcard/hello.txt": Data("hello from the phone\n".utf8)]
    var directories: Set<String> = ["/sdcard"]
    /// Every change the server asked the phone for, in order.
    private(set) var changes: [String] = []
    /// What each upload read from its descriptor.
    private(set) var uploads: [String: Data] = [:]

    /// While set, uploads wait for `releaseUploads()` before reading their descriptor.
    private var holdUploads = false
    private var heldUploads: [CheckedContinuation<Void, Never>] = []
    var heldUploadCount: Int { heldUploads.count }

    func setHoldUploads(_ hold: Bool) { holdUploads = hold }
    func add(_ path: String, _ data: Data, modified: Date? = nil) {
        files[path] = data
        dates[path] = modified
    }
    func add(folder path: String) { directories.insert(path) }
    func removeBehindTheMacsBack(_ path: String) { files[path] = nil }

    private var dates: [String: Date] = [:]
    /// What `info` fails with, while set.
    private var infoFailure: SFTPError?
    func setInfoFailure(_ error: SFTPError?) { infoFailure = error }
    private var failMoves = false
    func setFailMoves(_ value: Bool) { failMoves = value }
    private(set) var listCount = 0
    private(set) var downloadCount = 0
    private(set) var invalidated: [String] = []
    /// While set, listings and downloads are read at once but answered only
    /// after `releaseAnswers()`.
    private var holdAnswers = false
    private var heldAnswers: [CheckedContinuation<Void, Never>] = []
    var heldAnswerCount: Int { heldAnswers.count }
    func setHoldAnswers(_ value: Bool) { holdAnswers = value }
    func releaseAnswers() {
        holdAnswers = false
        heldAnswers.forEach { $0.resume() }
        heldAnswers.removeAll()
    }
    private func answer() async {
        if holdAnswers { await withCheckedContinuation { heldAnswers.append($0) } }
    }
    func invalidate(_ path: String) async { invalidated.append(path) }

    func releaseUploads() {
        holdUploads = false
        heldUploads.forEach { $0.resume() }
        heldUploads.removeAll()
    }

    private func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }

    private func entry(_ path: String) -> RemoteFile? {
        if directories.contains(path) {
            return RemoteFile(path: path, name: (path as NSString).lastPathComponent, isDirectory: true, size: 0, modified: nil)
        }
        guard let data = files[path] else { return nil }
        return RemoteFile(path: path, name: (path as NSString).lastPathComponent, isDirectory: false,
                          size: Int64(data.count), modified: dates[path])
    }

    func list(_ path: String) async throws -> [RemoteFile] {
        let folder = path == PhoneFiles.rootPath ? Self.volume : path
        guard directories.contains(folder) else { throw SFTPError.noSuchFile }
        listCount += 1
        let children = Set(files.keys).union(directories).filter { $0 != folder && parent($0) == folder }.compactMap(entry)
        await answer()
        return children
    }

    func info(_ path: String) async throws -> RemoteFile {
        if let infoFailure { throw infoFailure }
        guard let file = entry(path) else { throw SFTPError.noSuchFile }
        return file
    }

    func download(_ path: String, to fileDescriptor: Int32) async throws {
        guard let data = files[path] else { throw SFTPError.noSuchFile }
        downloadCount += 1
        await answer()
        _ = data.withUnsafeBytes { pwrite(fileDescriptor, $0.baseAddress, $0.count, 0) }
    }

    func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        guard let data = files[path] else { throw SFTPError.noSuchFile }
        let start = Int(min(offset, Int64(data.count)))
        return data.subdata(in: start..<min(start + length, data.count))
    }

    /// Whether uploads write into the temporary file as they go, as SFTP
    /// does, or send the whole file at the end, as ADB does.
    var streamsUploads = false
    /// Every write a streaming upload made, as (temporary path, offset, size).
    private(set) var uploadWrites: [(path: String, offset: Int64, count: Int)] = []
    /// While set, putting an upload in place fails, as a full phone or a
    /// dropped connection would.
    var failFinishing = false
    /// While set, streaming writes wait for `releaseWrites()`.
    private var holdWrites = false
    private var heldWrites: [CheckedContinuation<Void, Never>] = []

    func setStreamsUploads(_ value: Bool) { streamsUploads = value }
    func setFailFinishing(_ value: Bool) { failFinishing = value }
    func setHoldWrites(_ value: Bool) { holdWrites = value }
    func releaseWrites() {
        holdWrites = false
        heldWrites.forEach { $0.resume() }
        heldWrites.removeAll()
    }

    func beginUpload(folder: String, name: String) async throws -> any PhoneFileWriter {
        let temporary = joinPath(folder, PhoneUpload.temporaryName(for: name))
        files[temporary] = Data()
        return FakeWriter(phone: self, path: joinPath(folder, name), temporary: temporary, streams: streamsUploads)
    }

    fileprivate func write(_ data: Data, at offset: Int64, to path: String) async throws {
        uploadWrites.append((path, offset, data.count))
        if holdWrites { await withCheckedContinuation { heldWrites.append($0) } }
        guard var contents = files[path] else { throw SFTPError.noSuchFile }
        let end = Int(offset) + data.count
        if contents.count < end { contents.append(Data(count: end - contents.count)) }
        contents.replaceSubrange(Int(offset)..<end, with: data)
        files[path] = contents
    }

    fileprivate func finish(_ temporary: String, begunAs begun: String, from fileDescriptor: Int32?, size: Int64,
                            target: PhoneUpload.Target) async throws -> RemoteFile {
        if holdUploads { await withCheckedContinuation { heldUploads.append($0) } }
        if let fileDescriptor {
            var data = Data(count: Int(size))
            let read = data.withUnsafeMutableBytes { pread(fileDescriptor, $0.baseAddress, $0.count, 0) }
            files[temporary] = data.prefix(max(0, read))
        } else if let contents = files[temporary], contents.count > Int(size) {
            files[temporary] = contents.prefix(Int(size))
        }
        uploads[begun] = files[temporary]
        if failFinishing { throw SFTPError.failure("the phone is full") }
        guard files[temporary] != nil else { throw SFTPError.noSuchFile }
        let (folder, name) = try await target()
        let path = joinPath(folder, name)
        changes.append("upload \(path)")
        files[path] = files.removeValue(forKey: temporary)
        return entry(path)!
    }

    fileprivate func removeTemporary(_ path: String) { files.removeValue(forKey: path) }

    /// What `space` answers; nil, like an SFTP server without statvfs.
    var reportedSpace: PhoneSpace?
    func setReportedSpace(_ value: PhoneSpace?) { reportedSpace = value }
    func space(_ path: String) async throws -> PhoneSpace? { reportedSpace }

    func makeDirectory(folder: String, name: String) async throws -> RemoteFile {
        let path = joinPath(folder, name)
        changes.append("mkdir \(path)")
        directories.insert(path)
        return entry(path)!
    }

    func delete(_ path: String, isDirectory: Bool) async throws {
        guard entry(path) != nil else { throw SFTPError.noSuchFile }
        if isDirectory, !children(of: path).isEmpty { throw PhoneFileError.notEmpty }
        changes.append("delete \(path)")
        files.removeValue(forKey: path)
        directories.remove(path)
    }

    func move(_ path: String, toFolder folder: String, name: String) async throws -> RemoteFile {
        let destination = joinPath(folder, name)
        if failMoves { throw SFTPError.failure("refused") }
        guard let source = entry(path) else { throw SFTPError.noSuchFile }
        if let target = entry(destination), source.isDirectory || target.isDirectory {
            guard source.isDirectory == target.isDirectory, children(of: destination).isEmpty else { throw PhoneFileError.notEmpty }
        }
        changes.append("move \(path) \(destination)")
        for (old, data) in files where isPath(old, in: path) {
            files[old] = nil
            files[destination + old.dropFirst(path.count)] = data
        }
        for old in directories where isPath(old, in: path) {
            directories.remove(old)
            directories.insert(destination + old.dropFirst(path.count))
        }
        return entry(destination)!
    }

    private func children(of path: String) -> [String] {
        Set(files.keys).union(directories).filter { parent($0) == path }
    }

    func close() async {}
}

actor FakeWriter: PhoneFileWriter {
    let phone: FakePhone
    /// The folder and name it was begun with.
    let path: String
    let temporary: String
    nonisolated let writesAsItGoes: Bool

    init(phone: FakePhone, path: String, temporary: String, streams: Bool) {
        self.phone = phone
        self.path = path
        self.temporary = temporary
        writesAsItGoes = streams
    }

    func write(_ data: Data, at offset: Int64) async throws {
        try await phone.write(data, at: offset, to: temporary)
    }

    func finish(from fileDescriptor: Int32, size: Int64, folder: String, name: String,
                modified: Date?) async throws -> RemoteFile {
        try await finish(from: fileDescriptor, size: size, modified: modified) { (folder, name) }
    }

    func finish(from fileDescriptor: Int32, size: Int64, modified: Date?,
                target: @escaping PhoneUpload.Target) async throws -> RemoteFile {
        try await phone.finish(temporary, begunAs: path, from: writesAsItGoes ? nil : fileDescriptor, size: size, target: target)
    }

    func abort() async {
        await phone.removeTemporary(temporary)
    }
}

actor FakeRouter: PhoneFileRouting {
    let phone: FakePhone
    init(_ phone: FakePhone) { self.phone = phone }

    func run<T: Sendable>(_ operation: @Sendable (any PhoneFileTransport) async throws -> T) async throws -> T {
        try await operation(phone)
    }

    func invalidate(_ path: String) async { await phone.invalidate(path) }
}

// MARK: - A minimal RPC client

/// Speaks ONC RPC over a blocking loopback socket, one call at a time
/// (unchecked Sendable: each test uses a client from one thread at a time).
final class RPCTestClient: @unchecked Sendable {
    enum Reply {
        /// MSG_ACCEPTED with SUCCESS; `body` is the procedure's result.
        case success(XDRReader)
        case acceptError(UInt32)
        /// MSG_DENIED with AUTH_ERROR and this auth_stat.
        case authError(UInt32)
    }

    struct Failure: Error { let reason: String }

    private let socket: Int32
    private var xid: UInt32 = 1

    init(port: UInt16) throws {
        socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var timeout = timeval(tv_sec: 15, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard status == 0 else { throw Failure(reason: "connect: \(errno)") }
    }

    deinit { Darwin.close(socket) }

    static func authSys(uid: UInt32 = getuid(), gid: UInt32 = getgid()) -> (flavor: UInt32, body: Data) {
        var body = XDRWriter()
        body.uint32(0)          // stamp
        body.string("test")     // machine name
        body.uint32(uid)
        body.uint32(gid)
        body.uint32(0)          // no extra groups
        return (1, body.data)
    }

    static let authNone: (flavor: UInt32, body: Data) = (0, Data())

    func call(program: UInt32, procedure: UInt32, args: XDRWriter = XDRWriter(),
              credential: (flavor: UInt32, body: Data) = authSys()) throws -> Reply {
        xid += 1
        var call = XDRWriter()
        call.uint32(xid)
        call.uint32(0)          // CALL
        call.uint32(2)          // RPC version
        call.uint32(program)
        call.uint32(3)          // program version
        call.uint32(procedure)
        call.uint32(credential.flavor)
        call.opaque(credential.body)
        call.uint32(0)          // verifier: AUTH_NONE
        call.opaque(Data())
        call.append(args)

        var record = Data()
        withUnsafeBytes(of: (UInt32(call.data.count) | 0x8000_0000).bigEndian) { record.append(contentsOf: $0) }
        record.append(call.data)
        let sent = record.withUnsafeBytes { Darwin.send(socket, $0.baseAddress, $0.count, 0) }
        guard sent == record.count else { throw Failure(reason: "send") }

        let header = try receive(4)
        let length = Int(header.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } & 0x7fff_ffff)
        var reply = XDRReader(try receive(length))
        guard try reply.uint32() == xid, try reply.uint32() == 1 else { throw Failure(reason: "not a reply") }
        if try reply.uint32() == 1 { // MSG_DENIED
            guard try reply.uint32() == 1 else { throw Failure(reason: "RPC mismatch") }
            return .authError(try reply.uint32())
        }
        _ = try reply.uint32()      // verifier
        _ = try reply.opaque()
        let accept = try reply.uint32()
        return accept == 0 ? .success(reply) : .acceptError(accept)
    }

    private func receive(_ count: Int) throws -> Data {
        var data = Data(count: count)
        var received = 0
        while received < count {
            let got = data.withUnsafeMutableBytes { Darwin.recv(socket, $0.baseAddress! + received, count - received, 0) }
            guard got > 0 else { throw Failure(reason: "recv: \(errno)") }
            received += got
        }
        return data
    }
}

// MARK: - Helpers

enum NFSTest {
    static let program: UInt32 = 100003
    static let mountProgram: UInt32 = 100005

    static let ok: UInt32 = 0, noEntry: UInt32 = 2, io: UInt32 = 5, access: UInt32 = 13, notDirectory: UInt32 = 20
    static let isDirectory: UInt32 = 21, invalid: UInt32 = 22, nameTooLong: UInt32 = 63, notEmpty: UInt32 = 66, stale: UInt32 = 70

    /// sattr3 with nothing set.
    static func noAttributes(_ writer: inout XDRWriter) {
        for _ in 0..<6 { writer.uint32(0) }
    }
}

/// A server with a stand-in phone, mounted (MNT) by an RPC client.
struct MountedServer {
    let phone: FakePhone
    let server: PhoneNFSServer
    let port: UInt16
    let client: RPCTestClient
    let root: Data
    let metadata: URL

    static func start() async throws -> MountedServer {
        let phone = FakePhone()
        let metadata = FileManager.default.temporaryDirectory
            .appendingPathComponent("PairfoilNFSTest-\(UUID().uuidString)", isDirectory: true)
        let server = PhoneNFSServer(name: "Test Phone", deviceId: "test-\(UUID().uuidString)",
                                    router: FakeRouter(phone), metadataDirectory: metadata)
        let port = try await server.start()
        let client = try RPCTestClient(port: port)
        var args = XDRWriter()
        args.string(await server.exportPath)
        guard case .success(var reply) = try client.call(program: NFSTest.mountProgram, procedure: 1, args: args),
              try reply.uint32() == 0 else { throw RPCTestClient.Failure(reason: "MNT refused") }
        return MountedServer(phone: phone, server: server, port: port, client: client,
                             root: try reply.opaque(), metadata: metadata)
    }

    func stop() async {
        await server.stop()
        try? FileManager.default.removeItem(at: metadata)
    }

    /// Calls an NFS procedure and returns its status and the rest of the result.
    func nfs(_ procedure: UInt32, on client: RPCTestClient? = nil,
             _ build: (inout XDRWriter) -> Void) throws -> (status: UInt32, body: XDRReader) {
        var args = XDRWriter()
        build(&args)
        guard case .success(var reply) = try (client ?? self.client).call(program: NFSTest.program, procedure: procedure, args: args)
        else { throw RPCTestClient.Failure(reason: "call failed") }
        return (try reply.uint32(), reply)
    }

    func lookup(_ name: String, in folder: Data? = nil) throws -> UInt32 {
        try nfs(3) { $0.opaque(folder ?? root); $0.string(name) }.status
    }

    /// A file's or folder's handle.
    func handle(_ name: String, in folder: Data? = nil) throws -> Data {
        var (status, body) = try nfs(3) { $0.opaque(folder ?? root); $0.string(name) }
        guard status == NFSTest.ok else { throw RPCTestClient.Failure(reason: "LOOKUP \(name): \(status)") }
        return try body.opaque()
    }

    func read(_ handle: Data, offset: UInt64 = 0, count: UInt32 = 1 << 17, on client: RPCTestClient? = nil) throws -> Data {
        var (status, body) = try nfs(6, on: client) { $0.opaque(handle); $0.uint64(offset); $0.uint32(count) }
        guard status == NFSTest.ok else { throw RPCTestClient.Failure(reason: "READ: \(status)") }
        if try body.bool() { _ = try body.fixed(84) }
        _ = try body.uint32()
        _ = try body.bool()
        return try body.opaque()
    }

    /// SETATTR of the size alone.
    func truncate(_ handle: Data, to size: UInt64) throws -> UInt32 {
        try nfs(2) {
            $0.opaque(handle)
            for _ in 0..<3 { $0.uint32(0) }
            $0.uint32(1); $0.uint64(size)
            $0.uint32(0); $0.uint32(0)
            $0.uint32(0)
        }.status
    }

    /// CREATE (UNCHECKED); returns the status and, on success, the new handle.
    func create(_ name: String, in folder: Data? = nil) throws -> (status: UInt32, handle: Data?) {
        var (status, body) = try nfs(8) {
            $0.opaque(folder ?? root); $0.string(name); $0.uint32(0); NFSTest.noAttributes(&$0)
        }
        guard status == NFSTest.ok, try body.bool() else { return (status, nil) }
        return (status, try body.opaque())
    }

    func mkdir(_ name: String) throws -> UInt32 {
        try nfs(9) { $0.opaque(root); $0.string(name); NFSTest.noAttributes(&$0) }.status
    }

    func remove(_ name: String, directory: Bool = false) throws -> UInt32 {
        try nfs(directory ? 13 : 12) { $0.opaque(root); $0.string(name) }.status
    }

    func rename(_ from: String, to: String) throws -> UInt32 {
        try nfs(14) { $0.opaque(root); $0.string(from); $0.opaque(root); $0.string(to) }.status
    }

    func write(_ handle: Data, _ data: Data, at offset: UInt64 = 0, on client: RPCTestClient? = nil) throws -> UInt32 {
        try nfs(7, on: client) {
            $0.opaque(handle); $0.uint64(offset); $0.uint32(UInt32(data.count)); $0.uint32(0); $0.opaque(data)
        }.status
    }

    func commit(_ handle: Data, on client: RPCTestClient? = nil) throws -> UInt32 {
        try nfs(21, on: client) { $0.opaque(handle); $0.uint64(0); $0.uint32(0) }.status
    }

    struct Page {
        var status: UInt32
        var entries: [(name: String, cookie: UInt64)] = []
        var verifier: UInt64 = 0
        var eof = false
    }

    /// One READDIR page of the root, with room for about `count` bytes of entries.
    func readdir(cookie: UInt64 = 0, verifier: UInt64 = 0, count: UInt32 = 1024) throws -> Page {
        var (status, body) = try nfs(16) {
            $0.opaque(root); $0.uint64(cookie); $0.uint64(verifier); $0.uint32(count)
        }
        var page = Page(status: status)
        guard status == NFSTest.ok else { return page }
        if try body.bool() { _ = try body.fixed(84) } // directory attributes
        page.verifier = try body.uint64()
        while try body.bool() {
            _ = try body.uint64() // fileid
            let name = try body.string()
            page.entries.append((name, try body.uint64()))
        }
        page.eof = try body.bool()
        return page
    }
}

// MARK: - Who may call

@Suite(.serialized) struct NFSAccessTests {
    @Test func authenticateAcceptsOnlyThisUsersAuthSys() {
        let mine = RPCTestClient.authSys()
        #expect(RPCServer.authenticate(flavor: mine.flavor, credential: mine.body, procedure: 1) == nil)

        let other = RPCTestClient.authSys(uid: getuid() + 1)
        #expect(RPCServer.authenticate(flavor: other.flavor, credential: other.body, procedure: 1) == .badCredential)
        // The kernel mounts as root.
        let root = RPCTestClient.authSys(uid: 0)
        #expect(RPCServer.authenticate(flavor: root.flavor, credential: root.body, procedure: 1) == nil)

        #expect(RPCServer.authenticate(flavor: 0, credential: Data(), procedure: 1) == .tooWeak)  // AUTH_NONE
        #expect(RPCServer.authenticate(flavor: 6, credential: Data(), procedure: 1) == .tooWeak)  // RPCSEC_GSS
        #expect(RPCServer.authenticate(flavor: 1, credential: Data([0, 0]), procedure: 1) == .badCredential)

        // NULL does nothing and is how clients check the server is up.
        #expect(RPCServer.authenticate(flavor: 0, credential: Data(), procedure: 0) == nil)
    }

    @Test func refusesCallsWithoutThisUsersCredentials() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        var getattr = XDRWriter()
        getattr.opaque(mounted.root)

        guard case .authError(let none) = try mounted.client.call(program: NFSTest.program, procedure: 1, args: getattr,
                                                                    credential: RPCTestClient.authNone)
        else { Issue.record("AUTH_NONE was accepted"); return }
        #expect(none == 5) // AUTH_TOOWEAK

        guard case .authError(let wrongUser) = try mounted.client.call(
            program: NFSTest.program, procedure: 1, args: getattr, credential: RPCTestClient.authSys(uid: getuid() + 1))
        else { Issue.record("another uid was accepted"); return }
        #expect(wrongUser == 1) // AUTH_BADCRED

        var mnt = XDRWriter()
        mnt.string(await mounted.server.exportPath)
        guard case .authError = try mounted.client.call(program: NFSTest.mountProgram, procedure: 1, args: mnt,
                                                       credential: RPCTestClient.authNone)
        else { Issue.record("MNT with AUTH_NONE was accepted"); return }

        // The connection still works for the right caller.
        guard case .success(var reply) = try mounted.client.call(program: NFSTest.program, procedure: 1, args: getattr)
        else { Issue.record("GETATTR was refused"); return }
        #expect(try reply.uint32() == NFSTest.ok)

        guard case .success = try mounted.client.call(program: NFSTest.program, procedure: 0,
                                                      credential: RPCTestClient.authNone)
        else { Issue.record("NULL was refused"); return }
    }

    @Test func exportPathIsSecretAndFreshEachTime() {
        let first = PhoneNFSServer.makeExportPath(name: "Pixel 9")
        let second = PhoneNFSServer.makeExportPath(name: "Pixel 9")
        #expect(first != second)
        #expect(first.hasSuffix("/Pixel 9"))
        let secret = first.dropFirst().dropLast("/Pixel 9".count)
        #expect(secret.count == 32)
        #expect(secret.allSatisfy { $0.isHexDigit })
    }

    @Test func mountsOnlyTheSecretExportPath() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        let export = await mounted.server.exportPath

        let secret = (export as NSString).deletingLastPathComponent
        for guess in ["/", "/Test Phone", secret, secret + "/", secret + "/Test", export + "x", export + "/", "",
                      export.uppercased(), secret + "/../Test Phone", "/" + export] {
            var args = XDRWriter()
            args.string(guess)
            guard case .success(var reply) = try mounted.client.call(program: NFSTest.mountProgram, procedure: 1, args: args)
            else { Issue.record("MNT \(guess) failed at the RPC level"); continue }
            #expect(try reply.uint32() == 13, "MNT \(guess)") // MNT3ERR_ACCES
            #expect(reply.rest.isEmpty, "no handle for \(guess)")
        }

        var args = XDRWriter()
        args.string(export)
        guard case .success(var reply) = try mounted.client.call(program: NFSTest.mountProgram, procedure: 1, args: args)
        else { Issue.record("MNT of the export failed"); return }
        #expect(try reply.uint32() == 0)
        #expect(try reply.opaque() == mounted.root)
    }
}

// MARK: - Names

@Suite(.serialized) struct NFSNameTests {
    /// Names that aren't one path component, and the status each should get.
    static let badNames: [(name: String, status: UInt32)] = [
        ("", NFSTest.invalid),
        (".", NFSTest.invalid),
        ("..", NFSTest.invalid),
        ("../../x", NFSTest.invalid),
        ("../../../../../../Users/someone/Library/X/._p", NFSTest.invalid),
        ("a/b", NFSTest.invalid),
        ("/", NFSTest.invalid),
        ("._/../../p", NFSTest.invalid),
        ("a\u{0}b", NFSTest.invalid),
        (String(repeating: "a", count: 256), NFSTest.nameTooLong),
        (String(repeating: "é", count: 128), NFSTest.nameTooLong), // 256 bytes
    ]

    @Test func refusesBadNamesInEveryProcedure() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }

        for (name, status) in Self.badNames {
            let label = name.debugDescription
            #expect(try mounted.create(name).status == status, "CREATE \(label)")
            #expect(try mounted.mkdir(name) == status, "MKDIR \(label)")
            #expect(try mounted.remove(name) == status, "REMOVE \(label)")
            #expect(try mounted.remove(name, directory: true) == status, "RMDIR \(label)")
            #expect(try mounted.rename("hello.txt", to: name) == status, "RENAME to \(label)")
            #expect(try mounted.rename(name, to: "x.txt") == status, "RENAME from \(label)")
            if name != "." && name != ".." {
                #expect(try mounted.lookup(name) == status, "LOOKUP \(label)")
            }
        }

        #expect(await mounted.phone.changes.isEmpty)
        #expect(await mounted.phone.files.keys.sorted() == ["/sdcard/hello.txt"])
        // Nothing was written next to or above the metadata folder.
        let parent = mounted.metadata.deletingLastPathComponent()
        #expect(!FileManager.default.fileExists(atPath: parent.appendingPathComponent("x").path))
        #expect(!FileManager.default.fileExists(atPath: mounted.metadata.appendingPathComponent("p").path))
    }

    @Test func acceptsOrdinaryNames() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }

        #expect(try mounted.lookup("hello.txt") == NFSTest.ok)
        #expect(try mounted.lookup(".") == NFSTest.ok)
        #expect(try mounted.lookup("..") == NFSTest.ok)
        #expect(try mounted.lookup("missing.txt") == NFSTest.noEntry)

        let longest = String(repeating: "b", count: 255)
        #expect(try mounted.create(longest).status == NFSTest.ok)
        #expect(try mounted.create("..notes. txt").status == NFSTest.ok)
        #expect(try mounted.mkdir("New Folder") == NFSTest.ok)
        #expect(try mounted.rename("hello.txt", to: "renamed.txt") == NFSTest.ok)
        let changes = await mounted.phone.changes
        #expect(changes == ["mkdir /sdcard/New Folder", "move /sdcard/hello.txt /sdcard/renamed.txt"])
    }

    @Test func keepsFinderMetadataInsideTheMetadataFolder() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }

        let (status, handle) = try mounted.create("._hello.txt")
        #expect(status == NFSTest.ok)
        #expect(try mounted.write(try #require(handle), Data("finder".utf8)) == NFSTest.ok)
        let saved = mounted.metadata.appendingPathComponent("sdcard/._hello.txt")
        #expect(try Data(contentsOf: saved) == Data("finder".utf8))
        #expect(await mounted.phone.changes.isEmpty) // metadata never goes to the phone
    }

    @Test func metadataPathsStayInsideTheFolder() {
        let base = URL(fileURLWithPath: "/tmp/PairfoilMeta/device", isDirectory: true)
        func url(_ path: String) -> String? { PhoneNFSServer.metadataURL(in: base, for: path)?.path }

        #expect(url("/sdcard/._a") == "/tmp/PairfoilMeta/device/sdcard/._a")
        #expect(url("/storage/emulated/0/DCIM/.DS_Store") == "/tmp/PairfoilMeta/device/storage/emulated/0/DCIM/.DS_Store")
        #expect(url("/sdcard/a/../b/._x") == "/tmp/PairfoilMeta/device/sdcard/b/._x")
        #expect(url("/sdcard") == "/tmp/PairfoilMeta/device/sdcard")

        #expect(url("/storage/emulated/0/../../../../../../Users/u/Library/X/._p") == nil)
        #expect(url("/../device2/._p") == nil)       // a sibling sharing the prefix
        #expect(url("/sdcard/../../device-x/._p") == nil)
        #expect(url("/..") == nil)
        #expect(url("") == nil)
        #expect(url("/") == nil)
        #expect(url("/sdcard/._a\u{0}/../../../x") == nil)

        let trailing = URL(fileURLWithPath: "/tmp/PairfoilMeta/device/")
        #expect(PhoneNFSServer.metadataURL(in: trailing, for: "/sdcard/._a")?.path == "/tmp/PairfoilMeta/device/sdcard/._a")
        #expect(PhoneNFSServer.metadataURL(in: trailing, for: "/../x") == nil)
    }
}

// MARK: - Staged files

@Suite(.serialized) struct NFSStagingTests {
    /// Runs a blocking RPC off the Swift concurrency pool, which the server needs.
    private static func inBackground<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> Result<T, Error> {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: Result { try work() }) }
        }
    }

    private static func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("timed out")
    }

    /// Opens a few descriptors and writes other bytes into them, so a closed
    /// descriptor number would be handed out again.
    private static func churnDescriptors(_ mounted: MountedServer) throws -> [FileHandle] {
        var handles: [FileHandle] = []
        for index in 0..<8 {
            let url = mounted.metadata.deletingLastPathComponent()
                .appendingPathComponent("PairfoilNFSChurn-\(UUID().uuidString)-\(index)")
            try Data(repeating: 0x42, count: 70_000).write(to: url)
            handles.append(try FileHandle(forReadingFrom: url))
            try? FileManager.default.removeItem(at: url)
        }
        return handles
    }

    private static let contents = Data((0..<65_536).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })

    /// Deleting a file while it uploads must not close the descriptor the
    /// upload is reading: another file could get its number.
    @Test(.timeLimit(.minutes(1)))
    func removingAFileMidUploadKeepsItsDescriptor() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }

        let (status, created) = try mounted.create("upload.bin")
        #expect(status == NFSTest.ok)
        let handle = try #require(created)
        #expect(try mounted.write(handle, Self.contents) == NFSTest.ok)

        await mounted.phone.setHoldUploads(true)
        let second = try RPCTestClient(port: mounted.port)
        let commit = Task { await Self.inBackground { try mounted.commit(handle, on: second) } }
        try await Self.waitUntil { await mounted.phone.heldUploadCount == 1 }

        #expect(try mounted.remove("upload.bin") == NFSTest.ok)
        // Other files staged meanwhile take new descriptors.
        for index in 0..<4 {
            let (_, other) = try mounted.create("other-\(index).bin")
            _ = try mounted.write(try #require(other), Data(repeating: 0x41, count: 70_000))
        }
        let churn = try Self.churnDescriptors(mounted)

        await mounted.phone.releaseUploads()
        _ = await commit.value // COMMIT doesn't wait for the upload, which goes on by itself
        try await Self.waitUntil { await mounted.phone.uploads["/sdcard/upload.bin"] != nil }
        let uploaded = await mounted.phone.uploads["/sdcard/upload.bin"]
        #expect(uploaded == Self.contents, "the upload read another file's bytes")
        withExtendedLifetime(churn) {}
    }

    /// The same when the drive is ejected (the server stops) mid-upload.
    @Test(.timeLimit(.minutes(1)))
    func stoppingMidUploadKeepsTheDescriptor() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }

        let (_, created) = try mounted.create("upload.bin")
        let handle = try #require(created)
        #expect(try mounted.write(handle, Self.contents) == NFSTest.ok)

        await mounted.phone.setHoldUploads(true)
        let second = try RPCTestClient(port: mounted.port)
        let commit = Task { await Self.inBackground { try mounted.commit(handle, on: second) } }
        try await Self.waitUntil { await mounted.phone.heldUploadCount == 1 }

        await mounted.server.stop()
        let churn = try Self.churnDescriptors(mounted)

        await mounted.phone.releaseUploads()
        try await Self.waitUntil { await mounted.phone.uploads["/sdcard/upload.bin"] != nil }
        #expect(await mounted.phone.uploads["/sdcard/upload.bin"] == Self.contents)
        _ = await commit.value
        withExtendedLifetime(churn) {}
    }
}

// MARK: - Uploads

private nonisolated final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var failures: [String] = []
    private var counts: [Int] = []
    private var unfinishedNames: [String] = []

    func record(_ event: PhoneNFSServer.UploadEvent) {
        lock.withLock {
            switch event {
            case .count(let count): counts.append(count)
            case .failed(let name, _): failures.append(name)
            case .unfinished(let names): unfinishedNames += names
            }
        }
    }

    var unfinished: [String] { lock.withLock { unfinishedNames } }
    var failed: [String] { lock.withLock { failures } }
    var lastCount: Int? { lock.withLock { counts.last } }
}

@Suite(.serialized) struct NFSUploadTests {
    private static func waitUntil(seconds: Double = 10, _ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("timed out")
    }

    private static func pattern(_ count: Int, seed: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed &+ $0 >> 9) })
    }

    /// Writes `data` as Finder does, in pieces, in order.
    private static func writeInPieces(_ mounted: MountedServer, _ handle: Data, _ data: Data, piece: Int = 256 * 1024) throws {
        for start in stride(from: 0, to: data.count, by: piece) {
            let status = try mounted.write(handle, data.subdata(in: start..<min(start + piece, data.count)), at: UInt64(start))
            #expect(status == NFSTest.ok)
        }
    }

    /// Bytes go to a hidden temporary file on the phone while they're
    /// written, and replace the real file only once writing has stopped.
    @Test(.timeLimit(.minutes(1)))
    func streamsToATemporaryFileThenReplacesTheOriginal() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        await mounted.phone.setStreamsUploads(true)
        let original = await mounted.phone.files["/sdcard/hello.txt"]

        let contents = Self.pattern(3_000_000, seed: 1)
        let (status, created) = try mounted.create("hello.txt")
        #expect(status == NFSTest.ok)
        let handle = try #require(created)
        try Self.writeInPieces(mounted, handle, contents)
        #expect(try mounted.commit(handle) == NFSTest.ok)

        // Sent as it was written, before the file is complete...
        let temporary = "/sdcard/" + PhoneUpload.temporaryName(for: "hello.txt")
        try await Self.waitUntil { await mounted.phone.files[temporary]?.count == contents.count }
        #expect(await mounted.phone.uploadWrites.allSatisfy { $0.path == temporary })
        // ...while the phone's file stays as it was.
        #expect(await mounted.phone.files["/sdcard/hello.txt"] == original)
        // The temporary file never shows in the drive.
        #expect(try mounted.lookup(PhoneUpload.temporaryName(for: "hello.txt")) == NFSTest.noEntry)

        try await Self.waitUntil { await mounted.phone.changes.contains("upload /sdcard/hello.txt") }
        #expect(await mounted.phone.files["/sdcard/hello.txt"] == contents)
        #expect(await mounted.phone.files[temporary] == nil)
        // Each byte went once: nothing was rewritten.
        #expect(await mounted.phone.uploadWrites.reduce(0) { $0 + $1.count } == contents.count)
    }

    /// The phone refuses the finished file (full, say): the original is
    /// untouched, the temporary file is gone, Finder hears of it, and so
    /// does the app.
    @Test(.timeLimit(.minutes(1)))
    func aFailedUploadLeavesTheOriginalIntact() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        let events = EventLog()
        await mounted.server.setObserver { events.record($0) }
        await mounted.phone.setStreamsUploads(true)
        await mounted.phone.setFailFinishing(true)
        let original = try #require(await mounted.phone.files["/sdcard/hello.txt"])

        let (_, created) = try mounted.create("hello.txt")
        let handle = try #require(created)
        try Self.writeInPieces(mounted, handle, Self.pattern(1_000_000, seed: 2))

        try await Self.waitUntil { !events.failed.isEmpty }
        #expect(events.failed == ["hello.txt"])
        #expect(events.lastCount == 0)
        #expect(await mounted.phone.files["/sdcard/hello.txt"] == original)
        #expect(await mounted.phone.files.keys.allSatisfy { !PhoneUpload.isTemporaryName(($0 as NSString).lastPathComponent) })
        #expect(try mounted.commit(handle) == 5) // NFS3ERR_IO
        #expect(try mounted.write(handle, Data("more".utf8)) == 5)

        // Copying it again starts afresh.
        await mounted.phone.setFailFinishing(false)
        let again = try #require(try mounted.create("hello.txt").handle)
        #expect(try mounted.write(again, Data("second try".utf8)) == NFSTest.ok)
        try await Self.waitUntil { await mounted.phone.files["/sdcard/hello.txt"] == Data("second try".utf8) }
    }

    /// A phone that has stopped taking data doesn't hold COMMIT past what
    /// the mount waits for: it answers within its few seconds.
    @Test(.timeLimit(.minutes(1)))
    func commitAnswersInTimeWhileThePhoneIsStuck() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        await mounted.phone.setStreamsUploads(true)
        await mounted.phone.setHoldWrites(true)

        let (_, created) = try mounted.create("big.bin")
        let handle = try #require(created)
        try Self.writeInPieces(mounted, handle, Self.pattern(4_000_000, seed: 3))
        let started = Date()
        #expect(try mounted.commit(handle) == NFSTest.ok)
        #expect(Date().timeIntervalSince(started) < 8)

        await mounted.phone.releaseWrites()
        try await Self.waitUntil { await mounted.phone.files["/sdcard/big.bin"]?.count == 4_000_000 }
    }

    /// Renamed while still going to the phone: it lands under the new name,
    /// and nothing is left under the old one.
    @Test(.timeLimit(.minutes(1)))
    func aFileRenamedMidUploadLandsUnderItsNewName() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        await mounted.phone.setStreamsUploads(true)

        let contents = Self.pattern(500_000, seed: 4)
        let (_, created) = try mounted.create("draft.tmp")
        try Self.writeInPieces(mounted, try #require(created), contents)
        #expect(try mounted.rename("draft.tmp", to: "final.bin") == NFSTest.ok)

        try await Self.waitUntil { await mounted.phone.files["/sdcard/final.bin"] == contents }
        #expect(await mounted.phone.files["/sdcard/draft.tmp"] == nil)
        #expect(try mounted.lookup("final.bin") == NFSTest.ok)
        #expect(try mounted.lookup("draft.tmp") == NFSTest.noEntry)
    }

    /// Deleted while uploading: nothing of it reaches the phone.
    @Test(.timeLimit(.minutes(1)))
    func aFileDeletedMidUploadLeavesNothing() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        await mounted.phone.setStreamsUploads(true)
        await mounted.phone.setHoldWrites(true)

        let (_, created) = try mounted.create("gone.bin")
        try Self.writeInPieces(mounted, try #require(created), Self.pattern(300_000, seed: 5))
        try await Self.waitUntil { !(await mounted.phone.uploadWrites.isEmpty) }
        #expect(try mounted.remove("gone.bin") == NFSTest.ok)
        await mounted.phone.releaseWrites()

        try await Self.waitUntil { await mounted.phone.files.keys.sorted() == ["/sdcard/hello.txt"] }
        try await Task.sleep(for: .seconds(3)) // past the idle wait: still nothing lands
        #expect(await mounted.phone.files.keys.sorted() == ["/sdcard/hello.txt"])
    }

    @Test func byteRangesMergeAndSplit() {
        var ranges = ByteRanges()
        ranges.insert(10..<20)
        ranges.insert(30..<40)
        ranges.insert(20..<30)
        #expect(ranges.ranges == [10..<40])
        ranges.insert(0..<5)
        ranges.insert(3..<12)
        #expect(ranges.ranges == [0..<40])
        ranges.remove(15..<25)
        #expect(ranges.ranges == [0..<15, 25..<40])
        #expect(ranges.byteCount == 30)
        #expect(ranges.first(limit: 4) == 0..<4)
        #expect(ranges.first(limit: 100) == 0..<15)
        ranges.remove(0..<Int64.max)
        #expect(ranges.isEmpty)
        ranges.insert(5..<5)
        #expect(ranges.isEmpty)
    }
}

// MARK: - Listings
@Suite(.serialized) struct NFSSpaceTests {
    /// FSSTAT's total and free bytes.
    private static func fsstat(_ mounted: MountedServer) throws -> (total: UInt64, free: UInt64) {
        var (status, body) = try mounted.nfs(18) { $0.opaque(mounted.root) }
        #expect(status == NFSTest.ok)
        if try body.bool() { _ = try body.fixed(84) }
        let total = try body.uint64()
        let free = try body.uint64()
        return (total, free)
    }

    @Test func reportsThePhonesRealFreeSpace() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        await mounted.phone.setReportedSpace(PhoneSpace(total: 128_000_000_000, free: 3_500_000_000))
        let space = try Self.fsstat(mounted)
        #expect(space.total == 128_000_000_000)
        #expect(space.free == 3_500_000_000)
    }

    @Test func reportsAGenerousGuessWhenThePhoneDoesntSay() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        let space = try Self.fsstat(mounted)
        #expect(space.total == PhoneNFSServer.unknownSpace.total)
        #expect(space.free == PhoneNFSServer.unknownSpace.free)
    }

    @Test func parsesADBsFreeSpace() {
        #expect(ADBTransport.parseSpace(Data("4096 30000000 1000000\n".utf8)) == PhoneSpace(total: 122_880_000_000, free: 4_096_000_000))
        #expect(ADBTransport.parseSpace(Data("stat: bad\n".utf8)) == nil)
    }
}

@Suite(.serialized) struct NFSListingTests {
    private static func mountedWithPhotos(_ count: Int) async throws -> MountedServer {
        let mounted = try await MountedServer.start()
        for index in 0..<count {
            await mounted.phone.add(String(format: "/sdcard/IMG_%04d.jpg", index), Data([UInt8(index % 256)]))
        }
        return mounted
    }

    /// Reads every page, starting from `first` if given.
    private static func readAll(_ mounted: MountedServer, from first: MountedServer.Page? = nil,
                                between: (Int) async throws -> Void = { _ in }) async throws -> [String] {
        var page = try first ?? mounted.readdir()
        var names = page.entries.map(\.name)
        var pages = 1
        while !page.eof {
            try await between(pages)
            let last = try #require(page.entries.last)
            page = try mounted.readdir(cookie: last.cookie, verifier: page.verifier)
            #expect(page.status == NFSTest.ok)
            names += page.entries.map(\.name)
            pages += 1
        }
        #expect(pages > 2, "the listing should take several pages")
        return names
    }

    @Test func listsEveryEntryOnceInFinderOrder() async throws {
        let mounted = try await Self.mountedWithPhotos(120)
        defer { Task { await mounted.stop() } }

        let names = try await Self.readAll(mounted)
        let photos = (0..<120).map { String(format: "IMG_%04d.jpg", $0) }
        #expect(names == [".", ".."] + (photos + ["hello.txt"]).sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        for name in ["IMG_0000.jpg", "IMG_0119.jpg", "hello.txt"] { #expect(try mounted.lookup(name) == NFSTest.ok) }
        #expect(try mounted.lookup("IMG_0120.jpg") == NFSTest.noEntry)
    }

    /// A folder that changes while a client pages through it (here a file
    /// created before the first entry) must not make it skip or repeat
    /// entries: later pages come from the listing the first page did.
    @Test func cookiesStayValidWhenTheFolderChangesMidListing() async throws {
        let mounted = try await Self.mountedWithPhotos(120)
        defer { Task { await mounted.stop() } }
        let before = try await Self.readAll(mounted)

        let names = try await Self.readAll(mounted) { page in
            if page == 1 {
                let created = try mounted.create("AAA first.txt").status
                #expect(created == NFSTest.ok)
            }
        }
        #expect(names == before)
        #expect(Set(names).count == names.count)

        // A fresh listing has the new file.
        let after = try await Self.readAll(mounted)
        #expect(after.contains("AAA first.txt"))
        #expect(after.count == before.count + 1)
    }

    @Test func refusesACookieFromAListingNoLongerKept() async throws {
        let mounted = try await Self.mountedWithPhotos(40)
        defer { Task { await mounted.stop() } }
        let first = try mounted.readdir()
        let last = try #require(first.entries.last)
        let page = try mounted.readdir(cookie: last.cookie, verifier: first.verifier &+ 1_000)
        #expect(page.status == 10003) // NFS3ERR_BAD_COOKIE: the client starts over
    }
}

// MARK: - End to end

@Suite(.serialized) struct NFSMountTests {
    static let enabled = ProcessInfo.processInfo.environment["PAIRFOIL_MOUNT_TEST"] != nil

    private static func run(_ tool: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        guard (try? process.run()) != nil else { return (-1, "couldn't run \(tool)") }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
    }

    /// Mounts with mount_nfs as the app does, then lists, reads, writes and unmounts.
    /// Unlike the app, this test reads the drive itself, so macOS asks
    /// whether "Pairfoil" (the test host) may access files on a network
    /// volume, again for each new build, and the listing waits for the answer.
    @Test(.enabled(if: enabled), .timeLimit(.minutes(2)))
    func mountsListsReadsWritesAndUnmounts() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        let mountPoint = FileManager.default.temporaryDirectory
            .appendingPathComponent("PairfoilMountTest-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Test Phone", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: mountPoint.deletingLastPathComponent()) }
        let options = PhoneMount.mountOptions(port: mounted.port)

        // The name alone, as an export path, no longer mounts.
        let guessed = Self.run("/sbin/mount_nfs", ["-o", options, "127.0.0.1:/Test Phone", mountPoint.path])
        #expect(guessed.status != 0, "mount without the secret path succeeded")
        if guessed.status == 0 { PhoneMount.forceUnmount(mountPoint) }

        let export = await mounted.server.exportPath
        let result = Self.run("/sbin/mount_nfs", ["-o", options, "127.0.0.1:\(export)", mountPoint.path])
        try #require(result.status == 0, "mount_nfs: \(result.output)")
        defer { PhoneMount.forceUnmount(mountPoint) }

        let names = try FileManager.default.contentsOfDirectory(atPath: mountPoint.path)
        #expect(names.contains("hello.txt"))
        let hello = try Data(contentsOf: mountPoint.appendingPathComponent("hello.txt"))
        #expect(hello == Data("hello from the phone\n".utf8))

        // Finder names the drive after the mount point, not the secret export path.
        let volumeName = try mountPoint.resourceValues(forKeys: [.volumeNameKey]).volumeName
        #expect(volumeName == "Test Phone")

        let copied = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 * 7) })
        try copied.write(to: mountPoint.appendingPathComponent("copied.bin"))
        var uploaded: Data?
        for _ in 0..<100 {
            uploaded = await mounted.phone.files["/sdcard/copied.bin"]
            if uploaded == copied { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(uploaded == copied)

        #expect(PhoneMount.forceUnmount(mountPoint))
    }
}
