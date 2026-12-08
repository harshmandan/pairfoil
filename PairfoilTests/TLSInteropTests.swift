//
//  TLSInteropTests.swift
//  PairfoilTests
//
//  The SecureTransport TLS stream against OpenSSL's own s_server and
//  s_client, in both roles at TLS 1.2, with an RSA certificate on the OpenSSL
//  side as older KDE Connect installs have. That is as close to a KDE Connect
//  peer as a test gets without one: KDE desktop is Qt on OpenSSL.
//
//  Skipped when OpenSSL isn't installed (macOS ships LibreSSL as
//  /usr/bin/openssl, whose s_server options differ).
//

import Foundation
import Darwin
import Testing
@testable import Pairfoil

/// An OpenSSL (not LibreSSL) command line tool, if there is one.
private let openssl: String? = {
    for path in ["/opt/homebrew/bin/openssl", "/usr/local/bin/openssl", "/usr/bin/openssl"]
    where FileManager.default.isExecutableFile(atPath: path) {
        let version = Process.output(of: path, ["version"])
        if version.hasPrefix("OpenSSL 3") || version.hasPrefix("OpenSSL 4") { return path }
    }
    return nil
}()

struct InteropCase: Sendable, CustomTestStringConvertible {
    /// The version OpenSSL is held to, as its option and as the stream reports it.
    let option: String
    let version: String
    /// Our side's role; OpenSSL takes the other.
    let role: TLSRole

    var testDescription: String { "TLS \(role), OpenSSL \(option)" }

    /// SecureTransport stops at TLS 1.2, so that is what each role is held to.
    static let all = [TLSRole.client, .server].map { InteropCase(option: "-tls1_2", version: "TLS 1.2", role: $0) }
}

@Suite(.serialized, .enabled(if: openssl != nil, "needs OpenSSL 3 or later"))
struct TLSInteropTests {
    @Test(arguments: InteropCase.all)
    func handshakesAndCarriesDataBothWays(_ testCase: InteropCase) async throws {
        let tool = try #require(openssl)
        let peer = try PeerCertificate(openssl: tool)
        defer { peer.remove() }

        let (fd, process) = try await connect(testCase, openssl: tool, peer: peer)
        defer { process.terminate() }

        let queue = DispatchQueue(label: "TLSInteropTests")
        let stream = SecureTransportTLSStream(fd: fd, role: testCase.role, queue: queue)
        defer { queue.sync { stream.close() } }

        let result = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: stream.handshake(deadline: Date().addingTimeInterval(10))) }
        }
        let session = try result.get()
        #expect(session.version == testCase.version)
        #expect(session.peerCertificate == peer.der)
        #expect(session.cipher.hasPrefix("TLS_"), "negotiated cipher: \(session.cipher)")

        let received = Collected()
        queue.sync {
            stream.startReading(onData: { received.append($0); return true }, onClose: { _ in })
        }
        let sent = queue.sync { stream.write(Data("from pairfoil\n".utf8), deadline: Date().addingTimeInterval(5)) }
        #expect((try? sent.get()) != nil)
        #expect(try await eventually { process.stdout.contains("from pairfoil") })

        process.send("to pairfoil\n")
        #expect(try await eventually { received.text.contains("to pairfoil") })
    }

    /// Starts OpenSSL in the other role and returns our end of the TCP connection.
    private func connect(_ testCase: InteropCase, openssl: String, peer: PeerCertificate) async throws -> (Int32, OpenSSLProcess) {
        let common = ["-cert", peer.pem.path, "-key", peer.key.path, testCase.option, "-quiet"]
        switch testCase.role {
        case .server:
            // We listen, OpenSSL dials and is the TLS client.
            let listener = SocketAddress.listener(port: 0)
            try #require(listener >= 0)
            defer { close(listener) }
            try #require(listen(listener, 1) == 0)
            let port = try localPort(of: listener)
            let process = try OpenSSLProcess(openssl, ["s_client", "-connect", "127.0.0.1:\(port)"] + common)
            let accepted = try #require(await Task.detached { SocketAddress.accept(listener) }.value)
            return (accepted.fd, process)
        case .client:
            // OpenSSL listens and is the TLS server, insisting on our certificate.
            let port = try freePort()
            let process = try OpenSSLProcess(openssl, ["s_server", "-accept", "127.0.0.1:\(port)", "-Verify", "1"] + common)
            let address = try #require(SocketAddress.make(host: "127.0.0.1", port: in_port_t(port)))
            for _ in 0..<100 {
                let fd = socket(Int32(address.storage.ss_family), SOCK_STREAM, 0)
                SocketAddress.set(fd, SOL_SOCKET, SO_NOSIGPIPE, 1)
                if SocketTLS.connect(fd, to: address.storage, length: address.length, deadline: Date().addingTimeInterval(1)) == 0 {
                    return (fd, process)
                }
                close(fd)
                try await Task.sleep(for: .milliseconds(50))
            }
            process.terminate()
            throw POSIXError(.ECONNREFUSED)
        }
    }

    private func localPort(of fd: Int32) throws -> Int {
        var address = sockaddr_in6()
        var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        try #require(result == 0)
        return Int(UInt16(bigEndian: address.sin6_port))
    }

    /// A port nothing is listening on, for OpenSSL to take.
    private func freePort() throws -> Int {
        let fd = SocketAddress.listener(port: 0)
        try #require(fd >= 0)
        defer { close(fd) }
        return try localPort(of: fd)
    }

    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }
}

/// A throwaway RSA key and self-signed certificate for the OpenSSL side.
private struct PeerCertificate {
    let directory: URL
    let key: URL
    let pem: URL
    let der: Data

    init(openssl: String) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TLSInterop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        key = directory.appendingPathComponent("peer.key")
        pem = directory.appendingPathComponent("peer.pem")
        let derURL = directory.appendingPathComponent("peer.der")
        _ = Process.output(of: openssl, ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=interop/O=KDE/OU=KDE Connect",
                                         "-days", "2", "-keyout", key.path, "-out", pem.path])
        _ = Process.output(of: openssl, ["x509", "-in", pem.path, "-outform", "DER", "-out", derURL.path])
        der = try Data(contentsOf: derURL)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

/// s_server or s_client, with its standard output collected and its
/// standard input open for us to type into.
private final class OpenSSLProcess: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let collected = Collected()

    init(_ path: String, _ arguments: [String]) throws {
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let collected = self.collected
        output.fileHandleForReading.readabilityHandler = { handle in
            collected.append(handle.availableData)
        }
        try process.run()
    }

    var stdout: String { collected.text }

    func send(_ text: String) {
        input.fileHandleForWriting.write(Data(text.utf8))
    }

    func terminate() {
        output.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
    }
}

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ more: Data) { lock.withLock { data.append(more) } }
    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
}

private extension Process {
    /// Runs a command to the end and returns what it printed.
    static func output(of path: String, _ arguments: [String]) -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
