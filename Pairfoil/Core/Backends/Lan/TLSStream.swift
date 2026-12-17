//
//  TLSStream.swift
//  Pairfoil
//
//  The TLS layer under a packet connection, so DeviceConnection doesn't care
//  which TLS library is underneath.
//
//  KDE Connect turns TLS on partway through a TCP connection, after a
//  plaintext identity line, and with the roles inverted: the side that
//  dialled is the TLS server, the side that accepted is the TLS client
//  (lanlinkprovider.cpp, tcpSocketConnected and tcpPacketReceived). Both
//  sides present their self-signed certificate. Whether the peer is the
//  paired device is decided afterwards by DeviceConnection, from the
//  certificate the stream hands back and the identity sent inside TLS.
//
//  SecureTransport is the one implementation (SecureTransportTLSStream).
//  Network.framework can't be used: it can't start TLS partway through a
//  connection or swap the roles, and KDE Connect does both. SwiftNIO SSL
//  (BoringSSL) would bring TLS 1.3, but its licence doesn't sit with
//  Pairfoil's GPL-2.0, and KDE Connect for Android stops at TLS 1.2 anyway.
//  See docs/ARCHITECTURE.md.
//

import Foundation

nonisolated enum TLSRole: Sendable {
    case client, server
}

nonisolated enum TLSStreamError: Error, CustomStringConvertible, Sendable {
    case timedOut
    case closed
    case failed(String)

    var description: String {
        switch self {
        case .timedOut: return "timed out"
        case .closed: return "the connection closed"
        case .failed(let reason): return reason
        }
    }
}

/// What the handshake settled on.
nonisolated struct TLSSession: Sendable {
    /// "TLS 1.2" (SecureTransport goes no higher).
    let version: String
    /// The IANA name of the cipher suite, or its number when we don't know it.
    let cipher: String
    /// The peer's leaf certificate, DER. Nil only if a stack failed to say,
    /// in which case the peer can't be verified as paired.
    let peerCertificate: Data?
}

/// One TLS session over an already connected socket.
///
/// Every method is called on the connection's serial queue, and every
/// callback is delivered on it, so a stream needs no locking of its own for
/// what the connection sees. Blocking calls (`handshake`, `write`) block that
/// queue, exactly as the socket calls before TLS do.
nonisolated protocol TLSStream: AnyObject, Sendable {
    /// Runs the handshake in this stream's role, giving up at `deadline`.
    /// The stream owns the socket from the moment it is made, and closes it.
    func handshake(deadline: Date) -> Result<TLSSession, TLSStreamError>

    /// Starts handing over decrypted bytes, in order, on the connection's
    /// queue. `onData` returns false to stop: the connection is being
    /// dropped and nothing more read should be acted on. `onClose` is called
    /// once, when the peer closes or the stream fails.
    func startReading(onData: @escaping (Data) -> Bool, onClose: @escaping (String) -> Void)

    /// Writes all of `data` or fails, by `deadline`. A failure leaves the
    /// stream unusable: part of a packet may have gone out.
    func write(_ data: Data, deadline: Date) -> Result<Void, TLSStreamError>

    /// Closes the session and the socket. Safe to call more than once.
    func close()
}

nonisolated enum TLSCipherName {
    /// Names for the suites KDE Connect peers negotiate, so a log line says
    /// what was chosen without looking a number up.
    static func of(_ suite: UInt16) -> String {
        switch suite {
        case 0x1301: return "TLS_AES_128_GCM_SHA256"
        case 0x1302: return "TLS_AES_256_GCM_SHA384"
        case 0x1303: return "TLS_CHACHA20_POLY1305_SHA256"
        case 0xC02B: return "TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256"
        case 0xC02C: return "TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384"
        case 0xC02F: return "TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256"
        case 0xC030: return "TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384"
        case 0xCCA8: return "TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256"
        case 0xCCA9: return "TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256"
        case 0xC009: return "TLS_ECDHE_ECDSA_WITH_AES_128_CBC_SHA"
        case 0xC00A: return "TLS_ECDHE_ECDSA_WITH_AES_256_CBC_SHA"
        case 0xC013: return "TLS_ECDHE_RSA_WITH_AES_128_CBC_SHA"
        case 0xC014: return "TLS_ECDHE_RSA_WITH_AES_256_CBC_SHA"
        case 0xC023: return "TLS_ECDHE_ECDSA_WITH_AES_128_CBC_SHA256"
        case 0xC024: return "TLS_ECDHE_ECDSA_WITH_AES_256_CBC_SHA384"
        case 0xC027: return "TLS_ECDHE_RSA_WITH_AES_128_CBC_SHA256"
        case 0xC028: return "TLS_ECDHE_RSA_WITH_AES_256_CBC_SHA384"
        case 0x009C: return "TLS_RSA_WITH_AES_128_GCM_SHA256"
        case 0x009D: return "TLS_RSA_WITH_AES_256_GCM_SHA384"
        case 0x002F: return "TLS_RSA_WITH_AES_128_CBC_SHA"
        case 0x0035: return "TLS_RSA_WITH_AES_256_CBC_SHA"
        default: return String(format: "0x%04X", suite)
        }
    }
}
