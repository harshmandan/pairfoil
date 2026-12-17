//
//  RPCServer.swift
//  Pairfoil
//
//  ONC RPC over TCP (RFC 5531) on the loopback interface: XDR encoding,
//  record marking, and dispatch to a handler. Requests on a connection are
//  handled concurrently and answered by transaction ID, as NFS clients expect.
//

import Foundation
import Network

// MARK: - XDR (RFC 4506)

nonisolated struct XDRWriter {
    private(set) var data = Data()

    init() {}

    mutating func uint32(_ value: UInt32) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
    mutating func uint64(_ value: UInt64) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
    mutating func bool(_ value: Bool) { uint32(value ? 1 : 0) }

    /// Variable-length opaque data or string, padded to 4 bytes.
    mutating func opaque(_ value: Data) {
        uint32(UInt32(value.count))
        fixed(value)
    }

    mutating func string(_ value: String) { opaque(Data(value.utf8)) }

    /// Fixed-length opaque data, padded to 4 bytes.
    mutating func fixed(_ value: Data) {
        data.append(value)
        let padding = (4 - value.count % 4) % 4
        if padding > 0 { data.append(contentsOf: [UInt8](repeating: 0, count: padding)) }
    }

    mutating func append(_ other: XDRWriter) { data.append(other.data) }
}

/// Reads XDR on top of the big-endian basics it shares with SSH (SSHWire.swift).
nonisolated struct XDRReader: BigEndianReader {
    let data: Data
    var offset: Int

    mutating func bool() throws -> Bool { try uint32() != 0 }

    mutating func opaque(maxLength: Int = 64 * 1024 * 1024) throws -> Data {
        let count = Int(try uint32())
        guard count <= maxLength else { throw WireError.truncated }
        return try fixed(count)
    }

    mutating func fixed(_ count: Int) throws -> Data {
        let value = try bytes(count)
        _ = try bytes((4 - count % 4) % 4)
        return value
    }

    mutating func string() throws -> String { String(decoding: try opaque(maxLength: 4096), as: UTF8.self) }
}

// MARK: - RPC

nonisolated struct RPCCall: Sendable {
    let xid: UInt32
    let program: UInt32
    let version: UInt32
    let procedure: UInt32
    let arguments: Data
}

/// What a handler returns for a call.
nonisolated enum RPCResult: Sendable {
    case success(Data)
    case programUnavailable
    case procedureUnavailable
    case garbageArguments
}

/// Serves RPC programs on 127.0.0.1 at a system-chosen port.
nonisolated final class RPCServer: @unchecked Sendable {
    typealias Handler = @Sendable (RPCCall) async -> RPCResult

    private let handler: Handler
    private let queue = DispatchQueue(label: "com.harshmandan.pairfoil.nfs.rpc")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    /// Starts listening and returns the port.
    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }

        return try await withCheckedThrowingContinuation { continuation in
            let once = OnceFlag()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.take(), let port = listener.port?.rawValue { continuation.resume(returning: port) }
                case .failed(let error):
                    if once.take() { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
            connections.values.forEach { $0.cancel() }
            connections.removeAll()
        }
    }

    private func accept(_ connection: NWConnection) {
        // Only this Mac may connect: the listener is bound to loopback, but check anyway.
        if case .hostPort(let host, _) = connection.endpoint, "\(host)" != "127.0.0.1" {
            connection.cancel()
            return
        }
        connections[ObjectIdentifier(connection)] = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            if case .cancelled = state { connections.removeValue(forKey: ObjectIdentifier(connection)) }
            if case .failed = state { connection.cancel() }
        }
        connection.start(queue: queue)
        readRecord(on: connection, accumulated: Data())
    }

    /// Reads one RPC record (possibly several fragments) and handles it.
    private func readRecord(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] header, _, _, error in
            guard let self, let header, header.count == 4, error == nil else { return connection.cancel() }
            let word = header.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            let isLast = word & 0x8000_0000 != 0
            let length = Int(word & 0x7fff_ffff)
            guard length <= 8 * 1024 * 1024 else { return connection.cancel() }

            connection.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, _, error in
                guard let body, body.count == length, error == nil else { return connection.cancel() }
                let record = accumulated + body
                if isLast {
                    self.dispatch(record, on: connection)
                    self.readRecord(on: connection, accumulated: Data())
                } else {
                    self.readRecord(on: connection, accumulated: record)
                }
            }
        }
    }

    private func dispatch(_ record: Data, on connection: NWConnection) {
        var reader = XDRReader(record)
        guard let xid = try? reader.uint32(),
              (try? reader.uint32()) == 0, // CALL
              (try? reader.uint32()) == 2, // RPC version 2
              let program = try? reader.uint32(),
              let version = try? reader.uint32(),
              let procedure = try? reader.uint32(),
              let flavor = try? reader.uint32(), let credential = try? reader.opaque(maxLength: 400),
              (try? reader.uint32()) != nil, (try? reader.opaque(maxLength: 400)) != nil  // verifier
        else { return }

        // Loopback alone lets every local process in, including other users'
        // and sandboxed apps; only calls made on behalf of this user get through.
        if let rejection = Self.authenticate(flavor: flavor, credential: credential, procedure: procedure) {
            var reply = XDRWriter()
            reply.uint32(xid)
            reply.uint32(1) // REPLY
            reply.uint32(1) // MSG_DENIED
            reply.uint32(1) // AUTH_ERROR
            reply.uint32(rejection.rawValue)
            send(reply.data, on: connection)
            return
        }

        let call = RPCCall(xid: xid, program: program, version: version, procedure: procedure,
                           arguments: reader.rest)
        let handler = handler
        Task {
            let result = await handler(call)
            var reply = XDRWriter()
            reply.uint32(xid)
            reply.uint32(1) // REPLY
            reply.uint32(0) // MSG_ACCEPTED
            reply.uint32(0) // verifier: AUTH_NONE
            reply.uint32(0)
            switch result {
            case .success(let body):
                reply.uint32(0)
                var framed = reply.data
                framed.append(body)
                self.send(framed, on: connection)
                return
            case .programUnavailable: reply.uint32(1)
            case .procedureUnavailable: reply.uint32(3)
            case .garbageArguments: reply.uint32(4)
            }
            self.send(reply.data, on: connection)
        }
    }

    /// Why a call's credentials were refused (auth_stat, RFC 5531).
    enum AuthRejection: UInt32 {
        case badCredential = 1
        case tooWeak = 5
    }

    /// Checks a call's credentials: AUTH_SYS (AUTH_UNIX) from this user, or
    /// from root. The kernel makes MNT and its own housekeeping calls as root
    /// (uid 0, from a reserved port) even though mount_nfs runs as the user,
    /// and root can read this user's files anyway, so letting it in gives
    /// nothing away. The client states the uid itself, so this keeps out other
    /// users and stray clients rather than a determined local attacker; the
    /// secret export path (see PhoneNFSServer) is the other half.
    ///
    /// NULL is answered for anyone: it does nothing, and NFS clients ping it
    /// with AUTH_NONE to see whether the server is up.
    ///
    /// No reserved-port check: with mount_nfs run as the user, only the
    /// kernel's MNT calls come from a port below 1024; mount_nfs's own MNT and
    /// all the NFS traffic come from ordinary ports. And since macOS 10.14 any
    /// process may bind a low port, so it would break mounting and prove nothing.
    static func authenticate(flavor: UInt32, credential: Data, procedure: UInt32,
                             uid allowed: uid_t = getuid()) -> AuthRejection? {
        if procedure == 0 { return nil }
        guard flavor == 1 else { return .tooWeak } // 1 = AUTH_SYS
        var body = XDRReader(credential)
        guard (try? body.uint32()) != nil,              // stamp
              (try? body.opaque(maxLength: 255)) != nil, // machine name
              let uid = try? body.uint32()
        else { return .badCredential }
        return uid == allowed || uid == 0 ? nil : .badCredential
    }

    private func send(_ reply: Data, on connection: NWConnection) {
        var framed = Data()
        withUnsafeBytes(of: (UInt32(reply.count) | 0x8000_0000).bigEndian) { framed.append(contentsOf: $0) }
        framed.append(reply)
        connection.send(content: framed, completion: .contentProcessed { _ in })
    }
}

nonisolated final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false

    func take() -> Bool {
        lock.withLock {
            defer { taken = true }
            return !taken
        }
    }
}
