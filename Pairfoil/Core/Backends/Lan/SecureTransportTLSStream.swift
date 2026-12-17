//
//  SecureTransportTLSStream.swift
//  Pairfoil
//
//  The packet connection's TLS on SecureTransport: TLS 1.2 at most. Apple
//  deprecated SecureTransport in macOS 10.15, so this file is where its
//  warnings live; nothing else in the app touches the SSL* API.
//

import Foundation
import Security
import Darwin

// SecureTransport's I/O callbacks: the socket is non-blocking, and
// SecureTransport retries whatever it is told would block.
nonisolated private func kdeSSLRead(connection: SSLConnectionRef, data: UnsafeMutableRawPointer, dataLength: UnsafeMutablePointer<Int>) -> OSStatus {
    kdeSSLTransfer(connection, dataLength, reading: true) { fd, offset, count in
        Darwin.read(fd, data.advanced(by: offset), count)
    }
}

nonisolated private func kdeSSLWrite(connection: SSLConnectionRef, data: UnsafeRawPointer, dataLength: UnsafeMutablePointer<Int>) -> OSStatus {
    kdeSSLTransfer(connection, dataLength, reading: false) { fd, offset, count in
        Darwin.write(fd, data.advanced(by: offset), count)
    }
}

/// Moves up to `dataLength` bytes with `io(fd, offset, count)` and reports how
/// many moved. Reading and writing differ only in the poll event and in how a
/// closed socket is reported.
nonisolated private func kdeSSLTransfer(_ connection: SSLConnectionRef, _ dataLength: UnsafeMutablePointer<Int>,
                                        reading: Bool, _ io: (Int32, Int, Int) -> Int) -> OSStatus {
    let fd = Int32(bitPattern: UInt32(UInt(bitPattern: connection)))
    let requested = dataLength.pointee
    var done = 0

    func finish(_ status: OSStatus) -> OSStatus {
        dataLength.pointee = done
        return status
    }
    // A read that already has bytes hands them over before reporting the
    // close; a write has nowhere to put the rest.
    func closed() -> OSStatus {
        finish(reading && done > 0 ? OSStatus(errSSLWouldBlock) : OSStatus(errSSLClosedGraceful))
    }

    while done < requested {
        let n = io(fd, done, requested - done)
        if n > 0 {
            done += n
            continue
        }
        if n == 0 { return closed() }
        let err = errno
        if err == EINTR { continue }
        if err == EAGAIN || err == EWOULDBLOCK {
            // Partway through a TLS record, wait briefly for the rest.
            if done > 0 {
                let event = Int16(reading ? POLLIN : POLLOUT)
                var pollFd = pollfd(fd: fd, events: event, revents: 0)
                if Darwin.poll(&pollFd, 1, 10) > 0 && (pollFd.revents & event) != 0 { continue }
            }
            return finish(OSStatus(errSSLWouldBlock))
        }
        if err == ECONNRESET || err == EPIPE || err == ESHUTDOWN || (reading && err == ENOTCONN) { return closed() }
        return finish(OSStatus(errSSLClosedAbort))
    }
    return finish(noErr)
}

/// Everything here runs on the connection's queue (see TLSStream), which is
/// what makes the unchecked Sendable safe.
nonisolated final class SecureTransportTLSStream: TLSStream, @unchecked Sendable {
    /// Longest single poll() while re-driving a handshake.
    ///
    /// SecureTransport does not say whether a would-block handshake step is
    /// waiting to read or to write. Reads are by far the common case, so we wait
    /// for readability but cap each wait so a pending write is retried promptly.
    private static let handshakeStepWait: TimeInterval = 0.05

    private let fd: Int32
    private let role: TLSRole
    private let queue: DispatchQueue
    private let identity: SecIdentity?
    private var context: SSLContext?
    private var readSource: DispatchSourceRead?
    private var isClosed = false
    /// Reused for every read.
    private var readChunk = [UInt8](repeating: 0, count: 64 * 1024)

    /// `identity` is this Mac's unless a test plays someone else.
    init(fd: Int32, role: TLSRole, queue: DispatchQueue, identity: SecIdentity? = nil) {
        self.fd = fd
        self.identity = identity
        self.role = role
        self.queue = queue
    }

    deinit { close() }

    func handshake(deadline: Date) -> Result<TLSSession, TLSStreamError> {
        SocketAddress.setNonBlocking(fd)
        guard let ctx = SSLCreateContext(kCFAllocatorDefault, role == .server ? .serverSide : .clientSide, .streamType) else {
            return .failure(.failed("could not create an SSLContext"))
        }
        context = ctx
        SSLSetIOFuncs(ctx, kdeSSLRead, kdeSSLWrite)
        SSLSetConnection(ctx, SSLConnectionRef(bitPattern: UInt(UInt32(bitPattern: fd))))
        // KDE Connect for Android and desktop both speak TLS 1.2 or newer.
        SSLSetProtocolVersionMin(ctx, .tlsProtocol12)
        SSLSetCertificate(ctx, [identity ?? DeviceIdentity.shared.secIdentity] as CFArray)
        // Peers use self-signed certificates, checked against the pinned
        // fingerprint once the identity inside TLS says who they are; until
        // then any certificate is let through, and one is required.
        if role == .server {
            SSLSetClientSideAuthenticate(ctx, .alwaysAuthenticate)
            SSLSetSessionOption(ctx, .breakOnClientAuth, true)
        } else {
            SSLSetSessionOption(ctx, .breakOnServerAuth, true)
            SSLSetSessionOption(ctx, .breakOnCertRequested, true)
        }

        var status: OSStatus = errSSLWouldBlock
        while status == errSSLWouldBlock || status == errSSLPeerAuthCompleted || status == errSSLClientCertRequested {
            guard Date() < deadline else { return .failure(.timedOut) }
            status = SSLHandshake(ctx)
            if status == errSSLWouldBlock {
                let stepDeadline = min(deadline, Date().addingTimeInterval(Self.handshakeStepWait))
                SocketTLS.wait(fd: fd, for: POLLIN, until: stepDeadline)
            }
        }
        guard status == noErr else { return .failure(.failed("SecureTransport status \(status)")) }

        var version = SSLProtocol.sslProtocolUnknown
        SSLGetNegotiatedProtocolVersion(ctx, &version)
        var cipher: SSLCipherSuite = 0
        SSLGetNegotiatedCipher(ctx, &cipher)
        return .success(TLSSession(version: Self.name(of: version), cipher: TLSCipherName.of(UInt16(cipher)),
                                   peerCertificate: peerCertificate(ctx)))
    }

    func startReading(onData: @escaping (Data) -> Bool, onClose: @escaping (String) -> Void) {
        guard let ctx = context, !isClosed else { return }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.readAvailable(ctx, onData: onData, onClose: onClose)
        }
        // Closing in the cancel handler, not before, so the source never
        // watches a descriptor number that has been reused.
        let fd = self.fd
        source.setCancelHandler {
            SSLClose(ctx)
            Darwin.close(fd)
        }
        source.resume()
        readSource = source
    }

    private func readAvailable(_ ctx: SSLContext, onData: (Data) -> Bool, onClose: (String) -> Void) {
        guard !isClosed else { return }
        while true {
            var bytesRead = 0
            let status = SSLRead(ctx, &readChunk, readChunk.count, &bytesRead)
            if bytesRead > 0 {
                guard onData(Data(readChunk[0..<bytesRead])) else { return }
            }
            if status == errSSLWouldBlock { return }
            if status == errSSLClosedGraceful || status == errSSLClosedAbort {
                onClose("SecureTransport closed (status \(status))")
                return
            }
            if status != noErr {
                onClose("SSLRead failed with status \(status)")
                return
            }
            if bytesRead == 0 { return }
        }
    }

    func write(_ data: Data, deadline: Date) -> Result<Void, TLSStreamError> {
        guard let ctx = context, !isClosed else { return .failure(.closed) }
        let status = Self.writeAll(ctx, fd: fd, data, deadline: deadline)
        if status == noErr { return .success(()) }
        return .failure(status == errSSLWouldBlock ? .timedOut : .failed("SSLWrite status \(status)"))
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        if let readSource {
            readSource.cancel()
            self.readSource = nil
        } else {
            if let context { SSLClose(context) }
            Darwin.close(fd)
        }
        context = nil
    }

    /// Writes the whole buffer to the socket or fails; never returns having
    /// written part of it.
    ///
    /// A short write on a framed stream corrupts every packet after it, so a
    /// non-`noErr` result means the connection must be torn down.
    ///
    /// When the socket buffer fills, SecureTransport accepts the rest of the
    /// data into its own buffer and returns `errSSLWouldBlock` with the full
    /// byte count. Those bytes have not reached the socket yet, so keep calling
    /// `SSLWrite` with no new data until it reports `noErr`. Closing before that
    /// silently drops them (a file arrived cut off at the 128 KB socket buffer).
    private static func writeAll(_ ctx: SSLContext, fd: Int32, _ data: Data, deadline: Date) -> OSStatus {
        var status: OSStatus = noErr
        data.withUnsafeBytes { raw in
            guard var ptr = raw.baseAddress else { return }
            var remaining = data.count
            while remaining > 0 {
                var written = 0
                status = SSLWrite(ctx, ptr, remaining, &written)
                if written > 0 {
                    remaining -= written
                    ptr = ptr.advanced(by: written)
                }
                if status == errSSLWouldBlock {
                    guard SocketTLS.wait(fd: fd, for: POLLOUT, until: deadline) else { return }
                    continue
                }
                if status != noErr { return }
            }
        }
        guard status == noErr || status == errSSLWouldBlock else { return status }

        // Flush whatever SecureTransport is still holding.
        while status == errSSLWouldBlock {
            guard SocketTLS.wait(fd: fd, for: POLLOUT, until: deadline) else { return errSSLWouldBlock }
            var written = 0
            status = SSLWrite(ctx, nil, 0, &written)
        }
        return status
    }

    /// The peer's leaf certificate, once the handshake has finished.
    private func peerCertificate(_ ctx: SSLContext) -> Data? {
        var trust: SecTrust?
        guard SSLCopyPeerTrust(ctx, &trust) == noErr, let trust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else { return nil }
        return SecCertificateCopyData(leaf) as Data
    }

    private static func name(of version: SSLProtocol) -> String {
        switch version {
        case .tlsProtocol12: return "TLS 1.2"
        case .tlsProtocol13: return "TLS 1.3"
        case .tlsProtocol11: return "TLS 1.1"
        case .tlsProtocol1: return "TLS 1.0"
        default: return "unknown (\(version.rawValue))"
        }
    }
}
