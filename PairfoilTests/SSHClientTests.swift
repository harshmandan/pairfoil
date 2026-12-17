//
//  SSHClientTests.swift
//  PairfoilTests
//
//  The SSH/SFTP client without a phone: packet framing and GCM, the wire
//  readers, the receive buffer, host-key pinning, the retry policy, and the
//  SFTP client end to end against an in-memory SFTP server.
//

import CryptoKit
import Foundation
import Testing
@testable import Pairfoil

// MARK: - Receive buffer

struct ByteQueueTests {
    @Test func takesBytesInOrderAndWaitsForMore() {
        var queue = ByteQueue()
        queue.append(Data([1, 2, 3]))
        #expect(queue.take(4) == nil)
        #expect(queue.count == 3)
        queue.append(Data([4, 5]))
        #expect(queue.peekUInt32() == 0x0102_0304)
        #expect(queue.take(2) == Data([1, 2]))
        #expect(queue.take(3) == Data([3, 4, 5]))
        #expect(queue.count == 0)
        #expect(queue.take(0) == Data())
        #expect(queue.peekUInt32() == nil)
    }

    @Test func keepsStorageBoundedWhileStreaming() {
        // 64 MB through the queue in 1 MB receives taken 32 KB at a time, as
        // a large SFTP read does: the consumed front must not pile up.
        var queue = ByteQueue()
        var largest = 0
        for _ in 0..<64 {
            queue.append(Data(repeating: 0, count: 1 << 20))
            while queue.take(32 * 1024 + 7) != nil {
                largest = max(largest, queue.storageCount)
            }
        }
        #expect(largest <= 2 << 20)
    }

    @Test func compactionKeepsTheUnreadBytes() {
        var queue = ByteQueue()
        queue.append(Data(0..<100))
        _ = queue.take(60) // past half: compacts
        queue.append(Data(100..<120))
        #expect(queue.take(60) == Data(60..<120))
    }

    @Test func takesSFTPFramesSplitAtEveryByte() {
        let payloads = [Data([101, 0, 0, 0, 7, 0, 0, 0, 0]), Data(), Data(repeating: 0xAB, count: 300)]
        let stream = payloads.reduce(Data()) { $0 + SFTPClient.frame($1) }
        for split in 0...stream.count {
            var queue = ByteQueue()
            var frames: [Data] = []
            for part in [stream.prefix(split), stream.dropFirst(split)] {
                queue.append(Data(part))
                while let frame = SFTPClient.takeFrame(from: &queue) { frames.append(frame) }
            }
            #expect(frames == payloads, "split at \(split)")
            #expect(queue.count == 0)
        }
    }

    @Test func takesSFTPFramesFedOneByteAtATime() {
        let payloads = (0..<20).map { Data(repeating: UInt8($0), count: $0 * 37) }
        let stream = payloads.reduce(Data()) { $0 + SFTPClient.frame($1) }
        var queue = ByteQueue()
        var frames: [Data] = []
        for byte in stream {
            queue.append(Data([byte]))
            while let frame = SFTPClient.takeFrame(from: &queue) { frames.append(frame) }
        }
        #expect(frames == payloads)
    }
}

// MARK: - SSH packets

struct SSHPacketTests {
    private func gcm() -> GCMState {
        GCMState(key: SymmetricKey(data: Data(repeating: 7, count: 16)), nonce: Array(0..<12))
    }

    private func decode(_ packet: Data, with state: inout GCMState?) throws -> Data {
        let lengthBytes = packet.prefix(4)
        let bodyLength = try SSHPacket.bodyLength(Data(lengthBytes), encrypted: state != nil)
        #expect(packet.count == 4 + bodyLength)
        return try SSHPacket.decode(lengthBytes: Data(lengthBytes), body: Data(packet.dropFirst(4)), with: &state)
    }

    @Test(arguments: [0, 1, 3, 4, 7, 8, 15, 16, 100, 32768])
    func plainPacketsRoundTripWithValidPadding(size: Int) throws {
        let payload = Data((0..<size).map { UInt8(truncatingIfNeeded: $0) })
        var none: GCMState?
        let packet = try SSHPacket.encode(payload, with: &none)
        #expect(packet.count % 8 == 0)
        let padding = Int(packet[4])
        #expect(padding >= 4)
        #expect(packet.count == 4 + 1 + size + padding)
        #expect(try decode(packet, with: &none) == payload)
    }

    @Test(arguments: [0, 1, 11, 12, 15, 16, 31, 1000, 32768])
    func gcmPacketsRoundTripWithValidPadding(size: Int) throws {
        let payload = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 3) })
        var sender: GCMState? = gcm()
        var receiver: GCMState? = gcm()
        let packet = try SSHPacket.encode(payload, with: &sender)
        // Length in the clear, then whole AES blocks, then the 16-byte tag.
        let length = Int(packet.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        #expect(length % 16 == 0)
        #expect(packet.count == 4 + length + 16)
        #expect(try decode(packet, with: &receiver) == payload)
        #expect(sender?.nonce == receiver?.nonce)
        #expect(sender?.nonce != gcm().nonce)
    }

    @Test func gcmPacketsMustArriveInOrder() throws {
        var sender: GCMState? = gcm()
        let first = try SSHPacket.encode(Data("one".utf8), with: &sender)
        let second = try SSHPacket.encode(Data("two".utf8), with: &sender)
        var receiver: GCMState? = gcm()
        #expect(throws: SSHError.protocolError("packet failed authentication")) {
            _ = try decode(second, with: &receiver)
        }
        #expect(try decode(first, with: &receiver) == Data("one".utf8))
        #expect(try decode(second, with: &receiver) == Data("two".utf8))
    }

    @Test func gcmRejectsTamperedPackets() throws {
        var sender: GCMState? = gcm()
        let packet = try SSHPacket.encode(Data("hello".utf8), with: &sender)
        for index in [4, packet.count - 1] { // ciphertext, tag
            var tampered = packet
            tampered[index] ^= 1
            var receiver: GCMState? = gcm()
            #expect(throws: SSHError.self) { _ = try decode(tampered, with: &receiver) }
            #expect(receiver?.nonce == gcm().nonce, "a failed packet mustn't advance the nonce")
        }
    }

    @Test func rejectsBadLengths() throws {
        for (length, encrypted) in [(4, false), (256 * 1024 + 1, false), (17, true), (0, true), (512 * 1024, true)] {
            #expect(throws: SSHError.self) {
                _ = try SSHPacket.bodyLength(UInt32(length).bigEndianData, encrypted: encrypted)
            }
        }
        #expect(try SSHPacket.bodyLength(UInt32(32).bigEndianData, encrypted: true) == 48)
        #expect(try SSHPacket.bodyLength(UInt32(12).bigEndianData, encrypted: false) == 12)
    }

    @Test func rejectsBadPadding() {
        var none: GCMState?
        // Padding length 3 (below the minimum of 4), and longer than the packet.
        for body in [Data([3, 9, 0, 0, 0]), Data([200, 9, 0, 0, 0])] {
            #expect(throws: SSHError.protocolError("bad padding")) {
                _ = try SSHPacket.decode(lengthBytes: UInt32(body.count).bigEndianData, body: body, with: &none)
            }
        }
    }

    @Test func nonceCounterCarriesAcrossBytes() {
        var state = GCMState(key: SymmetricKey(size: .bits128), nonce: [9, 9, 9, 9, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF])
        state.advance()
        #expect(state.nonce == [9, 9, 9, 9, 0, 0, 0, 0, 0, 1, 0, 0])
        // The 4-byte fixed field never changes, even when the counter wraps.
        state.nonce = [9, 9, 9, 9, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
        state.advance()
        #expect(state.nonce == [9, 9, 9, 9, 0, 0, 0, 0, 0, 0, 0, 0])
    }
}

// MARK: - Wire encoding

struct WireEncodingTests {
    @Test func sshValuesRoundTrip() throws {
        var writer = SSHWriter()
        writer.byte(42)
        writer.bool(true)
        writer.uint32(0xDEAD_BEEF)
        writer.uint64(0x0102_0304_0506_0708)
        writer.string("héllo")
        writer.nameList(["a", "b-c"])
        writer.nameList([])
        writer.mpint(unsigned: Data([0, 0, 0x80, 1])) // leading zeros dropped, sign byte added
        writer.mpint(unsigned: Data([0x7F]))

        var reader = SSHReader(writer.data)
        #expect(try reader.byte() == 42)
        #expect(try reader.bool())
        #expect(try reader.uint32() == 0xDEAD_BEEF)
        #expect(try reader.uint64() == 0x0102_0304_0506_0708)
        #expect(try reader.utf8() == "héllo")
        #expect(try reader.nameList() == ["a", "b-c"])
        #expect(try reader.nameList() == [])
        var mpint = reader
        #expect(try mpint.string() == Data([0, 0x80, 1]))
        #expect(try reader.mpint() == Data([0x80, 1]))
        #expect(try reader.mpint() == Data([0x7F]))
        #expect(reader.rest.isEmpty)
        #expect(throws: WireError.self) { _ = try reader.byte() }
    }

    @Test func readersWorkOnSlices() throws {
        let data = Data([0xFF, 0, 0, 0, 5])
        var reader = SSHReader(data.dropFirst())
        #expect(try reader.uint32() == 5)
    }

    @Test func truncatedStringsThrow() {
        var reader = SSHReader(Data([0, 0, 0, 9, 1, 2]))
        #expect(throws: WireError.self) { _ = try reader.string() }
    }

    @Test func xdrPadsToFourBytes() throws {
        var writer = XDRWriter()
        writer.string("abcde")
        writer.bool(true)
        writer.uint64(7)
        #expect(writer.data.count == 4 + 8 + 4 + 8)

        var reader = XDRReader(writer.data)
        #expect(try reader.string() == "abcde")
        #expect(try reader.bool())
        #expect(try reader.uint64() == 7)
        #expect(throws: WireError.self) { _ = try reader.uint32() }
    }
}

// MARK: - SFTP pieces

struct SFTPPieceTests {
    @Test func readsAllAttributeFields() throws {
        var writer = SSHWriter()
        writer.uint32(0x1 | 0x2 | 0x4 | 0x8 | 0x8000_0000)
        writer.uint64(123_456)
        writer.uint32(1000); writer.uint32(1000) // uid, gid
        writer.uint32(0o040755)
        writer.uint32(1); writer.uint32(1_700_000_000) // atime, mtime
        writer.uint32(1)
        writer.string("vendor@example"); writer.string("value")
        writer.byte(0xEE) // whatever follows

        var reader = SSHReader(writer.data)
        let attributes = try SFTPAttributes(reader: &reader)
        #expect(attributes.size == 123_456)
        #expect(attributes.permissions == 0o040755)
        #expect(attributes.isDirectory)
        #expect(attributes.modified == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(try reader.byte() == 0xEE)
    }

    @Test func missingAttributesStayEmpty() throws {
        var reader = SSHReader(Data([0, 0, 0, 0]))
        let attributes = try SFTPAttributes(reader: &reader)
        #expect(attributes.size == nil)
        #expect(attributes.modified == nil)
        #expect(!attributes.isDirectory)

        var file = SSHWriter()
        file.uint32(0x4)
        file.uint32(0o100644)
        var fileReader = SSHReader(file.data)
        #expect(try !SFTPAttributes(reader: &fileReader).isDirectory)
    }

    @Test func writesTheModificationDate() throws {
        var writer = SSHWriter()
        SFTPAttributes.write(modified: Date(timeIntervalSince1970: 1_600_000_000), to: &writer)
        var reader = SSHReader(writer.data)
        #expect(try SFTPAttributes(reader: &reader).modified == Date(timeIntervalSince1970: 1_600_000_000))

        var none = SSHWriter()
        SFTPAttributes.write(modified: nil, to: &none)
        #expect(none.data == Data([0, 0, 0, 0]))
    }

    private func status(_ code: UInt32, _ message: String = "") -> Data {
        var writer = SSHWriter()
        writer.byte(101)
        writer.uint32(1)
        writer.uint32(code)
        writer.string(message)
        writer.string("en")
        return writer.data
    }

    @Test func mapsStatusCodes() throws {
        try SFTPClient.checkStatus(status(0))
        try SFTPClient.checkStatus(status(1), eofIsOK: true)
        #expect(throws: SFTPError.failure("end")) { try SFTPClient.checkStatus(status(1, "end")) }
        #expect(throws: SFTPError.noSuchFile) { try SFTPClient.checkStatus(status(2)) }
        #expect(throws: SFTPError.permissionDenied) { try SFTPClient.checkStatus(status(3)) }
        #expect(throws: SFTPError.failure("disk full")) { try SFTPClient.checkStatus(status(4, "disk full")) }
        #expect(throws: SFTPError.badMessage) { try SFTPClient.checkStatus(Data([103, 0, 0, 0, 1])) }
    }

    @Test func joinsPaths() {
        #expect(joinPath("/storage/emulated/0", "DCIM") == "/storage/emulated/0/DCIM")
        #expect(joinPath("/storage/emulated/0/", "DCIM") == "/storage/emulated/0/DCIM")
        #expect(joinPath("/", "sdcard") == "/sdcard")
        #expect(joinPath("/a", "b/c.txt") == "/a/b/c.txt")
    }
}

// MARK: - Host-key pinning

struct HostKeyPinningTests {
    private static let blob = Data([0, 0, 0, 11]) + Data("ssh-ed25519".utf8) + Data([0, 0, 0, 32]) + Data(0..<32)

    private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let suite = "pairfoil-tests-hostkey-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test func storageKeyAndFingerprintFormatAreUnchanged() {
        #expect(SFTPTransport.hostKeyDefaultsKey("abc123") == "pairfoil_files_hostkey_abc123")
        // As `ssh-keygen -lf` prints it: SHA-256, base64 without padding.
        #expect(SSHHostKey(algorithm: "ssh-ed25519", blob: Self.blob).fingerprint
                == "SHA256:ZkAslGjFiUHdGf/WUL8rQvkib4PTvQatUV0OUQSncCA")
    }

    @Test func firstUsePinsThenOnlyTheSameKeyPasses() {
        withDefaults { defaults in
            let key = SSHHostKey(algorithm: "ssh-ed25519", blob: Self.blob)
            let other = SSHHostKey(algorithm: "ecdsa-sha2-nistp256", blob: Data("another key".utf8))
            let pin = SFTPTransport.hostKeyDefaultsKey("phone")

            #expect(SFTPTransport.checkPinnedHostKey(key, pinKey: pin, defaults: defaults))
            #expect(defaults.string(forKey: pin) == key.fingerprint)
            #expect(SFTPTransport.checkPinnedHostKey(key, pinKey: pin, defaults: defaults))
            #expect(!SFTPTransport.checkPinnedHostKey(other, pinKey: pin, defaults: defaults))
            #expect(defaults.string(forKey: pin) == key.fingerprint, "a mismatch mustn't replace the pin")
        }
    }

    @Test func readsAPinStoredByEarlierVersions() {
        withDefaults { defaults in
            let pin = "pairfoil_files_hostkey_phone"
            defaults.set("SHA256:ZkAslGjFiUHdGf/WUL8rQvkib4PTvQatUV0OUQSncCA", forKey: pin)
            #expect(SFTPTransport.checkPinnedHostKey(SSHHostKey(algorithm: "ssh-ed25519", blob: Self.blob),
                                                     pinKey: pin, defaults: defaults))
            #expect(!SFTPTransport.checkPinnedHostKey(SSHHostKey(algorithm: "ssh-ed25519", blob: Data([1])),
                                                      pinKey: pin, defaults: defaults))
        }
    }
}

// MARK: - Retry policy

struct SFTPRetryPolicyTests {
    private let dropped = SSHSocketError.closed

    @Test func repeatableOperationsRetryAfterTheSessionBreaks() {
        #expect(SFTPRetryPolicy.shouldRetry(after: dropped, started: true, repeatable: true, cancelled: false))
        #expect(SFTPRetryPolicy.shouldRetry(after: SSHError.disconnected("x"), started: true, repeatable: true, cancelled: false))
    }

    @Test func otherOperationsRetryOnlyIfTheyHadNotStarted() {
        #expect(!SFTPRetryPolicy.shouldRetry(after: dropped, started: true, repeatable: false, cancelled: false))
        #expect(SFTPRetryPolicy.shouldRetry(after: dropped, started: false, repeatable: false, cancelled: false))
    }

    @Test func cancelledOperationsNeverRetry() {
        #expect(!SFTPRetryPolicy.shouldRetry(after: dropped, started: true, repeatable: true, cancelled: true))
        #expect(!SFTPRetryPolicy.shouldRetry(after: CancellationError(), started: true, repeatable: true, cancelled: false))
        #expect(!SFTPRetryPolicy.shouldRetry(after: CancellationError(), started: false, repeatable: true, cancelled: false))
    }

    @Test func answersFromThePhoneAndHostKeyChangesNeverRetry() {
        // A refused login too: logging in has already tried the newest password.
        for error in [SFTPError.noSuchFile, SFTPError.failure("x"), PhoneFileError.notEmpty, SSHError.hostKeyMismatch,
                      SSHError.authenticationFailed, SftpPlugin.RequestError.refused("no"), SftpPlugin.RequestError.timedOut] as [Error] {
            #expect(!SFTPRetryPolicy.isSessionFailure(error))
            #expect(!SFTPRetryPolicy.shouldRetry(after: error, started: false, repeatable: true, cancelled: false))
        }
        #expect(SFTPRetryPolicy.isSessionFailure(SSHError.disconnected("x")))
    }
}

// MARK: - SFTP client against an in-memory server

/// A small SFTP v3 server over memory. Replies are cut into `chunk`-byte
/// pieces so the client's framing sees packets split across receives.
private actor FakeSFTPServer: SFTPChannel {
    nonisolated let stream: AsyncThrowingStream<Data, Error>
    private nonisolated let output: AsyncThrowingStream<Data, Error>.Continuation

    var files: [String: Data] = [:]
    var directories: Set<String> = ["/"]
    var modified: [String: UInt32] = [:]
    private(set) var requestTypes: [UInt8] = []
    private var handles: [Data: (path: String, listed: Bool)] = [:]
    private var nextHandle: UInt32 = 0
    private var inbox = ByteQueue()

    /// Bytes per reply piece.
    let chunk: Int
    /// Most bytes one READ returns, to force short reads.
    let maxRead: Int
    /// Wait before a write returns, so replies arrive before the client waits for them.
    let slowWrites: Bool
    /// Swallow requests without answering.
    var silent = false
    /// Answer the next RENAME to this path with a failure, or drop the
    /// connection instead.
    private var refusedRename: (to: String, hangUp: Bool)?

    var openHandles: Int { handles.count }

    /// Extensions named in the VERSION reply.
    let extensions: [String]

    init(chunk: Int = 1000, maxRead: Int = .max, slowWrites: Bool = false, extensions: [String] = []) {
        (stream, output) = AsyncThrowingStream.makeStream()
        self.extensions = extensions
        self.chunk = chunk
        self.maxRead = maxRead
        self.slowWrites = slowWrites
    }

    func setSilent(_ value: Bool) { silent = value }
    func refuseRename(to path: String, hangUp: Bool = false) { refusedRename = (path, hangUp) }
    func remove(_ path: String) { files[path] = nil }
    func add(file path: String, _ data: Data) { files[path] = data }
    func add(directory path: String) { directories.insert(path) }
    func hangUp() { output.finish(throwing: SSHError.disconnected("hung up")) }

    func write(_ data: Data) async throws {
        inbox.append(data)
        while let frame = SFTPClient.takeFrame(from: &inbox) {
            let reply = try handle(frame)
            if silent { continue }
            let framed = SFTPClient.frame(reply)
            for start in stride(from: 0, to: framed.count, by: chunk) {
                output.yield(Data(framed[start..<min(start + chunk, framed.count)]))
            }
        }
        if slowWrites { try await Task.sleep(for: .milliseconds(20)) }
    }

    func close() { output.finish() }

    // MARK: Requests

    private func handle(_ frame: Data) throws -> Data {
        var reader = SSHReader(frame)
        let type = try reader.byte()
        requestTypes.append(type)
        if type == 1 { // INIT
            var version = SSHWriter()
            version.byte(2)
            version.uint32(3)
            for name in extensions {
                version.string(name)
                version.string("1")
            }
            return version.data
        }
        let id = try reader.uint32()
        switch type {
        case 3: // OPEN
            let path = try reader.utf8()
            let flags = try reader.uint32()
            _ = try reader.uint32() // attributes: none
            if flags & 0x02 != 0 {
                if flags & 0x10 != 0 || files[path] == nil { files[path] = Data() }
            } else if files[path] == nil {
                return status(id, 2)
            }
            return newHandle(id, path)
        case 4: // CLOSE
            let handle = try reader.string()
            return status(id, handles.removeValue(forKey: handle) == nil ? 4 : 0)
        case 5: // READ
            let handle = try reader.string()
            guard let open = handles[handle], let contents = files[open.path] else { return status(id, 4) }
            let offset = Int(try reader.uint64()), length = Int(try reader.uint32())
            guard offset < contents.count else { return status(id, 1) }
            let end = min(contents.count, offset + min(length, maxRead))
            var data = SSHWriter()
            data.byte(103)
            data.uint32(id)
            data.string(Data(contents[offset..<end]))
            return data.data
        case 6: // WRITE
            let handle = try reader.string()
            guard let open = handles[handle], var contents = files[open.path] else { return status(id, 4) }
            let offset = Int(try reader.uint64())
            let bytes = try reader.string()
            if contents.count < offset + bytes.count { contents.append(Data(count: offset + bytes.count - contents.count)) }
            contents.replaceSubrange(offset..<offset + bytes.count, with: bytes)
            files[open.path] = contents
            return status(id, 0)
        case 9: // SETSTAT
            let path = try reader.utf8()
            let attributes = try SFTPAttributes(reader: &reader)
            if let date = attributes.modified { modified[path] = UInt32(date.timeIntervalSince1970) }
            return status(id, 0)
        case 11: // OPENDIR
            let path = try reader.utf8()
            return directories.contains(path) ? newHandle(id, path) : status(id, 2)
        case 12: // READDIR
            let handle = try reader.string()
            guard let open = handles[handle], !open.listed else { return status(id, 1) }
            handles[handle]?.listed = true
            return names(id, in: open.path)
        case 13: // REMOVE
            let path = try reader.utf8()
            return status(id, files.removeValue(forKey: path) == nil ? 2 : 0)
        case 14: // MKDIR
            let path = try reader.utf8()
            return status(id, directories.insert(path).inserted ? 0 : 4)
        case 15: // RMDIR
            let path = try reader.utf8()
            guard directories.contains(path) else { return status(id, 2) }
            guard !children(of: path).isEmpty else { directories.remove(path); return status(id, 0) }
            return status(id, 4, "not empty")
        case 17: // STAT
            let path = try reader.utf8()
            guard directories.contains(path) || files[path] != nil else { return status(id, 2) }
            var reply = SSHWriter()
            reply.byte(105)
            reply.uint32(id)
            attributes(of: path, into: &reply)
            return reply.data
        case 18: // RENAME
            let from = try reader.utf8(), to = try reader.utf8()
            if let refused = refusedRename, refused.to == to {
                refusedRename = nil
                if refused.hangUp { throw SSHError.disconnected("hung up") }
                return status(id, 4, "refused")
            }
            guard files[to] == nil, !directories.contains(to) else { return status(id, 4) }
            if directories.remove(from) != nil {
                directories.insert(to)
                for (path, contents) in files where path.hasPrefix(from + "/") {
                    files[path] = nil
                    files[to + path.dropFirst(from.count)] = contents
                }
                return status(id, 0)
            }
            guard let contents = files.removeValue(forKey: from) else { return status(id, 2) }
            files[to] = contents
            return status(id, 0)
        case 200: // EXTENDED
            let name = try reader.utf8()
            guard extensions.contains(name) else { return status(id, 8) }
            if name == "statvfs@openssh.com" {
                _ = try reader.utf8()
                var reply = SSHWriter()
                reply.byte(201)
                reply.uint32(id)
                // bsize, frsize, blocks, bfree, bavail, files, ffree, favail, fsid, flag, namemax
                for value: UInt64 in [4096, 1024, 1_000_000, 300_000, 250_000, 0, 0, 0, 0, 0, 255] { reply.uint64(value) }
                return reply.data
            }
            let from = try reader.utf8(), to = try reader.utf8()
            guard let contents = files.removeValue(forKey: from) else { return status(id, 2) }
            files[to] = contents
            return status(id, 0)
        default:
            return status(id, 8) // OP_UNSUPPORTED
        }
    }

    private func newHandle(_ id: UInt32, _ path: String) -> Data {
        let handle = Data("h\(nextHandle)".utf8)
        nextHandle += 1
        handles[handle] = (path, false)
        var reply = SSHWriter()
        reply.byte(102)
        reply.uint32(id)
        reply.string(handle)
        return reply.data
    }

    private func status(_ id: UInt32, _ code: UInt32, _ message: String = "") -> Data {
        var reply = SSHWriter()
        reply.byte(101)
        reply.uint32(id)
        reply.uint32(code)
        reply.string(message)
        reply.string("")
        return reply.data
    }

    private func children(of directory: String) -> [String] {
        (Array(files.keys) + Array(directories)).filter {
            $0 != directory && ($0 as NSString).deletingLastPathComponent == directory
        }.sorted()
    }

    private func names(_ id: UInt32, in directory: String) -> Data {
        let entries = [".", ".."] + children(of: directory).map { ($0 as NSString).lastPathComponent }
        var reply = SSHWriter()
        reply.byte(104)
        reply.uint32(id)
        reply.uint32(UInt32(entries.count))
        for name in entries {
            reply.string(name)
            reply.string("-rw-r--r-- 1 u g 0 Jan 1 00:00 \(name)")
            attributes(of: joinPath(directory, name), into: &reply, extended: true)
        }
        return reply.data
    }

    private func attributes(of path: String, into writer: inout SSHWriter, extended: Bool = false) {
        let isDirectory = files[path] == nil
        writer.uint32(0x1 | 0x2 | 0x4 | 0x8 | (extended ? 0x8000_0000 : 0))
        writer.uint64(UInt64(files[path]?.count ?? 0))
        writer.uint32(10_123)
        writer.uint32(10_123)
        writer.uint32(isDirectory ? 0o040771 : 0o100660)
        writer.uint32(modified[path] ?? 1_700_000_000)
        writer.uint32(modified[path] ?? 1_700_000_000)
        if extended {
            writer.uint32(1)
            writer.string("x@pairfoil")
            writer.string("y")
        }
    }
}

extension SFTPClient {
    /// A whole file, as PhoneFileWriter sends one: many writes in flight.
    func upload(_ contents: Data, to path: String, modified: Date? = nil) async throws {
        let handle = try await openForWriting(path)
        let piece = SFTPClient.writeChunkSize
        try await withThrowingTaskGroup(of: Void.self) { group in
            for start in stride(from: 0, to: contents.count, by: piece) {
                let bytes = contents.subdata(in: start..<min(start + piece, contents.count))
                if start >= 64 * piece { try await group.next() }
                group.addTask { try await self.writeChunk(handle, bytes, at: Int64(start)) }
            }
            try await group.waitForAll()
        }
        await closeFile(handle)
        if let modified { try await setModified(path, modified) }
    }
}

struct SFTPClientTests {
    private func connect(_ server: FakeSFTPServer) async throws -> SFTPClient {
        try await SFTPClient.start(over: server, receiving: server.stream)
    }

    private func pattern(_ count: Int, seed: Int = 1) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed &+ $0 >> 8) })
    }

    @Test func listsAndStatsFiles() async throws {
        let server = FakeSFTPServer(chunk: 7)
        await server.add(directory: "/sdcard")
        await server.add(directory: "/sdcard/DCIM")
        await server.add(file: "/sdcard/notes.txt", Data("hello".utf8))
        let client = try await connect(server)

        let entries = try await client.list("/sdcard")
        #expect(entries.map(\.name).sorted() == ["DCIM", "notes.txt"])
        let notes = try #require(entries.first { $0.name == "notes.txt" })
        #expect(notes.path == "/sdcard/notes.txt")
        #expect(notes.size == 5)
        #expect(!notes.isDirectory)
        #expect(notes.modified == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(entries.first { $0.name == "DCIM" }?.isDirectory == true)

        let stat = try await client.stat("/sdcard/notes.txt")
        #expect(stat.name == "notes.txt" && stat.size == 5 && !stat.isDirectory)
        #expect(try await client.stat("/sdcard/DCIM").isDirectory)
        await #expect(throws: SFTPError.noSuchFile) { _ = try await client.stat("/sdcard/missing") }
        await #expect(throws: SFTPError.noSuchFile) { _ = try await client.list("/missing") }
        #expect(await server.openHandles == 0)
        await client.close()
    }

    @Test func repliesThatArriveBeforeTheWriteReturnsAreKept() async throws {
        let server = FakeSFTPServer(chunk: 3, slowWrites: true)
        await server.add(file: "/a", Data("x".utf8))
        let client = try await connect(server)
        #expect(try await client.stat("/a").size == 1)
        await #expect(throws: SFTPError.noSuchFile) { _ = try await client.stat("/b") }
        await client.close()
    }

    @Test func readsRangesWithShortReadsAndEndOfFile() async throws {
        let contents = pattern(300_000)
        let server = FakeSFTPServer(chunk: 4096, maxRead: 10_000)
        await server.add(file: "/video.mp4", contents)
        let client = try await connect(server)

        let handle = try await client.openForReading("/video.mp4")
        #expect(try await client.read(handle, offset: 5, length: 100_000) == contents[5..<100_005])
        #expect(try await client.read(handle, offset: 290_000, length: 100_000) == contents[290_000...])
        #expect(try await client.read(handle, offset: 300_000, length: 4096).isEmpty)
        await client.closeFile(handle)
        #expect(await server.openHandles == 0)
        await #expect(throws: SFTPError.noSuchFile) { _ = try await client.openForReading("/nope") }
        await client.close()
    }

    @Test(arguments: [0, 1, 32 * 1024, 2_500_017])
    func downloadsWholeFiles(size: Int) async throws {
        let contents = pattern(size, seed: size)
        let server = FakeSFTPServer(chunk: 65_536, maxRead: 20_000)
        await server.add(file: "/f", contents)
        let client = try await connect(server)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pairfoil-sftp-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        let sink = try FileHandle(forWritingTo: url)
        try await client.download("/f", to: sink.fileDescriptor)
        try sink.close()
        #expect(try Data(contentsOf: url) == contents)
        #expect(await server.openHandles == 0)
        await client.close()
    }

    @Test(arguments: [0, 1, 32 * 1024 + 1, 3_000_001])
    func uploadsWholeFilesAndKeepsTheDate(size: Int) async throws {
        let contents = pattern(size, seed: 7)
        let server = FakeSFTPServer(chunk: 512)
        await server.add(file: "/up.bin", Data("old contents that are longer".utf8))
        let client = try await connect(server)
        try await client.upload(contents, to: "/up.bin", modified: Date(timeIntervalSince1970: 1_650_000_000))

        #expect(await server.files["/up.bin"] == contents)
        #expect(await server.modified["/up.bin"] == 1_650_000_000)
        #expect(await server.openHandles == 0)
        await client.close()
    }

    @Test func readsFreeSpaceWhenTheServerOffersIt() async throws {
        let plain = try await connect(FakeSFTPServer())
        #expect(try await plain.space("/") == nil)
        await plain.close()

        let client = try await connect(FakeSFTPServer(extensions: ["statvfs@openssh.com"]))
        let space = try #require(try await client.space("/sdcard"))
        // Counted in fragments (frsize), and only what apps may use is free.
        #expect(space.total == 1_024_000_000)
        #expect(space.free == 256_000_000)
        await client.close()
    }

    @Test func readsTheServersExtensions() async throws {
        let plain = try await connect(FakeSFTPServer())
        #expect(await plain.extensions.isEmpty)
        #expect(await !plain.canReplaceOnRename)
        await plain.close()

        let server = FakeSFTPServer(extensions: ["posix-rename@openssh.com", "statvfs@openssh.com"])
        let client = try await connect(server)
        #expect(await client.extensions["posix-rename@openssh.com"] == "1")
        #expect(await client.canReplaceOnRename)
        await client.close()
    }

    /// The pieces of an upload to a temporary name: writes at any offset,
    /// then a rename that replaces the old file in one step.
    @Test func writesAtOffsetsAndRenamesOverAFile() async throws {
        let server = FakeSFTPServer(chunk: 333, extensions: ["posix-rename@openssh.com"])
        await server.add(file: "/movie.mp4", Data("the old movie".utf8))
        let client = try await connect(server)

        let contents = pattern(100_000, seed: 3)
        let handle = try await client.openForWriting("/.movie.part")
        // Out of order, as pipelined writes may land.
        let piece = SFTPClient.writeChunkSize
        for start in stride(from: 0, to: contents.count, by: piece).reversed() {
            try await client.writeChunk(handle, contents.subdata(in: start..<min(start + piece, contents.count)), at: Int64(start))
        }
        await client.closeFile(handle)
        #expect(await server.files["/movie.mp4"] == Data("the old movie".utf8))

        try await client.setModified("/.movie.part", Date(timeIntervalSince1970: 1_600_000_000))
        try await client.posixRename("/.movie.part", to: "/movie.mp4")
        #expect(await server.files["/movie.mp4"] == contents)
        #expect(await server.files["/.movie.part"] == nil)
        #expect(await server.openHandles == 0)
        await client.close()
    }

    @Test func makesRenamesAndRemoves() async throws {
        let server = FakeSFTPServer()
        await server.add(directory: "/d")
        await server.add(directory: "/d/sub")
        await server.add(file: "/d/sub/a", Data([1]))
        await server.add(file: "/d/b", Data([2]))
        let client = try await connect(server)

        try await client.makeDirectory("/new")
        #expect(await server.directories.contains("/new"))
        await #expect(throws: SFTPError.failure("")) { try await client.makeDirectory("/new") }

        try await client.rename("/d/b", to: "/new/b")
        #expect(await server.files["/new/b"] == Data([2]))
        await #expect(throws: SFTPError.noSuchFile) { try await client.removeFile("/d/b") }

        // Only an empty folder is ever deleted; what a cut-off upload left doesn't count.
        await #expect(throws: SFTPError.failure("not empty")) { try await client.removeDirectory("/d") }
        await #expect(throws: PhoneFileError.notEmpty) { try await client.removeEmptyDirectory("/d") }
        await #expect(throws: PhoneFileError.notEmpty) { try await client.removeEmptyDirectory("/d/sub") }
        #expect(await server.files["/d/sub/a"] == Data([1]))
        try await client.removeFile("/d/sub/a")
        await server.add(file: "/d/sub/" + PhoneUpload.temporaryName(for: "x"), Data([3]))
        try await client.removeEmptyDirectory("/d/sub")
        #expect(await server.directories == ["/", "/new", "/d"])
        #expect(await server.files.keys.sorted() == ["/new/b"])
        #expect(await server.openHandles == 0)
        await client.close()
    }

    /// Renames follow rename(2), with and without the extension that
    /// replaces a file in one step.
    @Test(arguments: [[], ["posix-rename@openssh.com"]])
    func movesReplaceOnlyWhatRenameMay(extensions: [String]) async throws {
        let server = FakeSFTPServer(extensions: extensions)
        for folder in ["/a", "/full", "/empty"] { await server.add(directory: folder) }
        await server.add(file: "/a/in", Data([1]))
        await server.add(file: "/full/keep", Data([2]))
        await server.add(file: "/new", Data("new".utf8))
        await server.add(file: "/old", Data("old".utf8))
        let client = try await connect(server)

        await #expect(throws: PhoneFileError.notEmpty) { try await client.move("/a", to: "/full") }
        await #expect(throws: PhoneFileError.notDirectory) { try await client.move("/a", to: "/old") }
        await #expect(throws: PhoneFileError.isDirectory) { try await client.move("/new", to: "/empty") }
        #expect(await server.files["/full/keep"] == Data([2]))
        #expect(await server.files["/old"] == Data("old".utf8))

        try await client.move("/a", to: "/empty")
        #expect(await server.files["/empty/in"] == Data([1]))
        try await client.move("/new", to: "/old")
        #expect(await server.files.keys.sorted() == ["/empty/in", "/full/keep", "/old"])
        #expect(await server.files["/old"] == Data("new".utf8))
        await client.close()
    }

    /// Without posix-rename the old file steps aside, and comes back if the
    /// new one can't take its place.
    @Test func aRefusedReplacementKeepsBothFiles() async throws {
        let server = FakeSFTPServer()
        await server.add(file: "/new", Data("new".utf8))
        await server.add(file: "/old", Data("old".utf8))
        let client = try await connect(server)
        await server.refuseRename(to: "/old")
        await #expect(throws: SFTPError.failure("refused")) { try await client.move("/new", to: "/old") }
        #expect(await server.files == ["/new": Data("new".utf8), "/old": Data("old".utf8)])
        await client.close()
    }

    /// The connection drops at the worst moment, with the old file set aside:
    /// the next session puts it back.
    @Test(.timeLimit(.minutes(1)))
    func aReplacementCutOffByTheConnectionIsUndone() async throws {
        let first = FakeSFTPServer(), second = FakeSFTPServer()
        await first.add(file: "/d/new", Data("new".utf8))
        await first.add(file: "/d/old", Data("old".utf8))
        await first.refuseRename(to: "/d/old", hangUp: true)
        let sessions = SessionCounter()
        let transport = SFTPTransport {
            if await sessions.next() == 1 { return (try await SFTPClient.start(over: first, receiving: first.stream), [("/d", "Phone")]) }
            for (path, data) in await first.files { await second.add(file: path, data) }
            return (try await SFTPClient.start(over: second, receiving: second.stream), [("/d", "Phone")])
        }
        await #expect(throws: SSHError.self) { _ = try await transport.move("/d/new", toFolder: "/d", name: "old") }
        #expect(await second.files == ["/d/new": Data("new".utf8), "/d/old": Data("old".utf8)])
        await transport.close()
    }

    /// A phone that refuses the login is asked once, not twice.
    @Test func aRefusedLoginIsntAskedForAgain() async throws {
        let sessions = SessionCounter()
        let transport = SFTPTransport {
            _ = await sessions.next()
            throw SSHError.authenticationFailed
        }
        await #expect(throws: SSHError.authenticationFailed) { _ = try await transport.info("/d/x") }
        #expect(await sessions.count == 1)
    }

    /// A file replaced on the phone is read from a new handle, also when the
    /// folder it's in was what changed.
    @Test func readsAgainThroughANewHandleAfterAChange() async throws {
        let server = FakeSFTPServer()
        await server.add(directory: "/d")
        await server.add(file: "/d/f", Data("one".utf8))
        let transport = SFTPTransport { (try await SFTPClient.start(over: server, receiving: server.stream), [("/d", "Phone")]) }
        _ = try await transport.read("/d/f", offset: 0, length: 10)
        _ = try await transport.read("/d/f", offset: 0, length: 10)
        #expect(await server.requestTypes.filter { $0 == 3 }.count == 1)
        await transport.invalidate("/d")
        _ = try await transport.read("/d/f", offset: 0, length: 10)
        #expect(await server.requestTypes.filter { $0 == 3 }.count == 2)
        await transport.close()
    }

    @Test func pendingRequestsFailWhenTheSessionEnds() async throws {
        let server = FakeSFTPServer()
        let client = try await connect(server)
        await server.setSilent(true)
        let waiting = Task { try await client.stat("/x") }
        try await Task.sleep(for: .milliseconds(50))
        await server.hangUp()
        await #expect(throws: SSHError.disconnected("hung up")) { _ = try await waiting.value }
        #expect(await client.isClosed)
        await #expect(throws: SSHError.disconnected("hung up")) { _ = try await client.stat("/x") }
    }

    @Test func keepsManyRequestsInFlight() async throws {
        let server = FakeSFTPServer(chunk: 100_000)
        await server.add(file: "/big", pattern(4 << 20))
        let client = try await connect(server)
        let handle = try await client.openForReading("/big")
        // Several concurrent reads, each pipelined into 32 KB requests.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<8 {
                group.addTask {
                    let offset = Int64(index) * 500_000
                    let data = try await client.read(handle, offset: offset, length: 500_000)
                    #expect(data.count == 500_000)
                }
            }
            try await group.waitForAll()
        }
        await client.closeFile(handle)
        let reads = await server.requestTypes.filter { $0 == 5 }.count
        #expect(reads == 8 * 16)
        await client.close()
    }
}

private actor SessionCounter {
    private(set) var count = 0
    func next() -> Int { count += 1; return count }
}
