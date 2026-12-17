//
//  VerificationKey.swift
//  Pairfoil
//
//  The 8-character code KDE Connect shows on both devices while they pair.
//  The user compares the two; if they match, nobody sits between the devices.
//
//  KDE Connect desktop (core/backends/pairinghandler.cpp, verificationKey) and
//  Android (PairingHandler.getVerificationKey) compute it the same way:
//
//    SHA-256( larger public key || smaller public key || timestamp )
//
//  - Each public key is the certificate's SubjectPublicKeyInfo in DER (Qt's
//    QSslKey::toDer, Java's PublicKey.getEncoded).
//  - "Larger" is an unsigned byte-by-byte comparison where a prefix sorts
//    first (QByteArray's operator<, Java's Arrays.compareUnsigned). It is not
//    alphabetical order of anything.
//  - The timestamp is the one in the `kdeconnect.pair` request, as decimal
//    ASCII digits (QByteArray::setNum, Long.toString). Both devices use the
//    requester's timestamp: the requester its own, the other the one it got.
//  - The result is the first 8 hex digits of the hash, in upper case.
//

import Foundation
import CryptoKit

nonisolated enum VerificationKey {
    /// The code for two certificates (DER) and the pairing request's timestamp,
    /// or nil if either certificate can't be read. The order of the two
    /// certificates doesn't matter, so both devices get the same code.
    static func make(certificate: Data, peerCertificate: Data, timestamp: Int64) -> String? {
        guard let ours = subjectPublicKeyInfo(ofCertificate: certificate),
              let theirs = subjectPublicKeyInfo(ofCertificate: peerCertificate) else { return nil }
        return make(publicKey: ours, peerPublicKey: theirs, timestamp: timestamp)
    }

    /// The code for two SubjectPublicKeyInfo blobs (DER).
    static func make(publicKey: Data, peerPublicKey: Data, timestamp: Int64) -> String {
        var first = publicKey
        var second = peerPublicKey
        // KDE swaps when a < b, so the larger key goes first.
        if first.lexicographicallyPrecedes(second) { swap(&first, &second) }

        var hash = SHA256()
        hash.update(data: first)
        hash.update(data: second)
        hash.update(data: Data(String(timestamp).utf8))
        let hex = hash.finalize().prefix(4).map { String(format: "%02x", $0) }.joined()
        return hex.uppercased()
    }

    /// The SubjectPublicKeyInfo element of an X.509 certificate, header
    /// included, exactly as it appears in the certificate's DER.
    ///
    /// Read straight from the DER rather than rebuilt from a SecKey: Security
    /// exports an EC key as a bare point and an RSA key as PKCS#1, neither of
    /// which is what KDE hashes.
    static func subjectPublicKeyInfo(ofCertificate der: Data) -> Data? {
        let bytes = [UInt8](der)
        // Certificate ::= SEQUENCE { tbsCertificate, signatureAlgorithm, signature }
        guard let certificate = element(in: bytes, at: 0), certificate.tag == 0x30,
              let tbs = element(in: bytes, at: certificate.contentStart), tbs.tag == 0x30 else { return nil }
        // TBSCertificate ::= SEQUENCE { [0] version OPTIONAL, serialNumber,
        //   signature, issuer, validity, subject, subjectPublicKeyInfo, ... }
        var offset = tbs.contentStart
        if let version = element(in: bytes, at: offset), version.tag == 0xA0 { offset = version.end }
        for expected: UInt8 in [0x02, 0x30, 0x30, 0x30, 0x30] {
            guard let field = element(in: bytes, at: offset), field.tag == expected, field.end <= tbs.end else { return nil }
            offset = field.end
        }
        guard let spki = element(in: bytes, at: offset), spki.tag == 0x30, spki.end <= tbs.end else { return nil }
        return Data(bytes[offset..<spki.end])
    }

    /// One DER element: its tag, where its content starts and where it ends.
    private static func element(in bytes: [UInt8], at offset: Int) -> (tag: UInt8, contentStart: Int, end: Int)? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        let tag = bytes[offset]
        let first = Int(bytes[offset + 1])
        var length = 0
        var contentStart = offset + 2
        if first < 0x80 {
            length = first
        } else {
            let count = first & 0x7F
            // Indefinite lengths aren't DER; four bytes is far beyond any certificate.
            guard count >= 1, count <= 4, contentStart + count <= bytes.count else { return nil }
            for byte in bytes[contentStart..<(contentStart + count)] { length = length << 8 | Int(byte) }
            contentStart += count
        }
        let end = contentStart + length
        guard end <= bytes.count else { return nil }
        return (tag, contentStart, end)
    }
}
