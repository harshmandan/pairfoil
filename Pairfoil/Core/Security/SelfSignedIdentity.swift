//
//  SelfSignedIdentity.swift
//  Pairfoil
//
//  Makes this Mac's key, certificate and PKCS#12 bundle in-process. Earlier
//  builds ran /usr/bin/openssl three times on first launch and could not
//  start at all if that failed.
//
//  The certificate follows KDE Connect desktop (core/sslhelper.cpp,
//  generateSelfSignedCertificate): subject and issuer CN=<device ID>, O=KDE,
//  OU=KDE Connect; a random serial of at most 20 bytes; valid from a year ago,
//  so a peer whose clock runs slow still accepts it (KDE desktop checks dates
//  with OpenSSL), until ten years from now; no extensions. KDE signs with
//  SHA-512; we keep ECDSA with SHA-256 on P-256, which our earlier openssl
//  certificates used and every peer accepts.
//
//  The bundle is a PKCS#12 file because SecPKCS12Import is the only public
//  way to get a SecIdentity without putting the key in a keychain, and a key
//  in the login keychain makes every TLS handshake slow (see
//  DeviceIdentity.importPKCS12). It uses the classic PKCS#12 algorithms,
//  3DES for the key and an HMAC-SHA1 MAC, as /usr/bin/openssl (LibreSSL) did:
//  every macOS release Pairfoil supports imports those. The passphrase is 32
//  random bytes, so the old key derivation costs nothing in strength.
//

import CommonCrypto
import CryptoKit
import Foundation
import Security

nonisolated enum SelfSignedIdentity {
    enum Failure: Error {
        case random
        case encryption
        case unsupportedKey
    }

    /// The self-signed certificate (DER) for a P-256 key.
    static func makeCertificate(commonName: String, key: P256.Signing.PrivateKey, now: Date = Date()) throws -> Data {
        let yearInSeconds: TimeInterval = 365 * 24 * 60 * 60
        // Whole seconds: the certificate can't hold more.
        let start = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))

        var serial = try randomBytes(20)
        serial[0] &= 0x7F
        if serial[0] == 0 { serial[0] = 1 }

        let name = DERWriter.sequence(
            rdn(oid: "2.5.4.3", commonName),      // CN
            rdn(oid: "2.5.4.10", "KDE"),          // O
            rdn(oid: "2.5.4.11", "KDE Connect")   // OU
        )
        let ecdsaWithSHA256 = DERWriter.sequence(DERWriter.objectIdentifier("1.2.840.10045.4.3.2"))

        let tbs = DERWriter.sequence(
            DERWriter.explicit(0, DERWriter.integer(2)),      // v3
            DERWriter.integer(unsigned: serial),
            ecdsaWithSHA256,
            name,
            DERWriter.sequence(DERWriter.time(start - yearInSeconds), DERWriter.time(start + 10 * yearInSeconds)),
            name,
            Array(key.publicKey.derRepresentation)
        )
        let signature = try key.signature(for: tbs).derRepresentation
        return Data(DERWriter.sequence(tbs, ecdsaWithSHA256, DERWriter.bitString(Array(signature))))
    }

    /// The key and certificate of an identity we already have, for re-wrapping
    /// it in a new bundle. Only P-256 keys, the only kind Pairfoil made.
    static func keyAndCertificate(of identity: SecIdentity) throws -> (key: P256.Signing.PrivateKey, certificate: Data) {
        var key: SecKey?
        var certificate: SecCertificate?
        guard SecIdentityCopyPrivateKey(identity, &key) == errSecSuccess, let key,
              SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate,
              let raw = SecKeyCopyExternalRepresentation(key, nil) as Data?,
              let p256 = try? P256.Signing.PrivateKey(x963Representation: raw) else {
            throw Failure.unsupportedKey
        }
        return (p256, SecCertificateCopyData(certificate) as Data)
    }

    // MARK: - PKCS#12 (RFC 7292)

    private static let iterations = 2048

    /// A PKCS#12 bundle holding the certificate in the clear and the key
    /// encrypted with the passphrase, with a MAC over both.
    static func makePKCS12(key: P256.Signing.PrivateKey, certificate: Data, passphrase: String, friendlyName: String) throws -> Data {
        // BMPString with a two-byte terminator, as RFC 7292 B.1 has it.
        let password: [UInt8] = passphrase.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] } + [0, 0]
        let localKeyId = Array(Insecure.SHA1.hash(data: certificate))
        // friendlyName and localKeyID on both bags. The shared localKeyID is
        // how a reader matches the key to its certificate.
        let bagAttributes = DERWriter.set(of: [
            DERWriter.sequence(DERWriter.objectIdentifier("1.2.840.113549.1.9.20"), DERWriter.set(DERWriter.bmpString(friendlyName))),
            DERWriter.sequence(DERWriter.objectIdentifier("1.2.840.113549.1.9.21"), DERWriter.set(DERWriter.octetString(localKeyId)))
        ])

        // certBag { x509Certificate [0] OCTET STRING }
        let certBag = DERWriter.sequence(
            DERWriter.objectIdentifier("1.2.840.113549.1.12.10.1.3"),
            DERWriter.explicit(0, DERWriter.sequence(
                DERWriter.objectIdentifier("1.2.840.113549.1.9.22.1"),
                DERWriter.explicit(0, DERWriter.octetString(Array(certificate)))
            )),
            bagAttributes
        )

        // pkcs8ShroudedKeyBag: the PKCS#8 key under pbeWithSHAAnd3-KeyTripleDES-CBC.
        let keySalt = try randomBytes(8)
        let desKey = pkcs12KDF(id: 1, password: password, salt: keySalt, iterations: iterations, count: 24)
        let desIV = pkcs12KDF(id: 2, password: password, salt: keySalt, iterations: iterations, count: 8)
        let encryptedKey = try tripleDESEncrypt(Array(key.derRepresentation), key: desKey, iv: desIV)
        let keyBag = DERWriter.sequence(
            DERWriter.objectIdentifier("1.2.840.113549.1.12.10.1.2"),
            DERWriter.explicit(0, DERWriter.sequence(
                DERWriter.sequence(
                    DERWriter.objectIdentifier("1.2.840.113549.1.12.1.3"),
                    DERWriter.sequence(DERWriter.octetString(keySalt), DERWriter.integer(iterations))
                ),
                DERWriter.octetString(encryptedKey)
            )),
            bagAttributes
        )

        let authenticatedSafe = DERWriter.sequence(dataContentInfo(DERWriter.sequence(certBag)), dataContentInfo(DERWriter.sequence(keyBag)))

        let macSalt = try randomBytes(8)
        let macKey = pkcs12KDF(id: 3, password: password, salt: macSalt, iterations: iterations, count: 20)
        let mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: authenticatedSafe, using: SymmetricKey(data: macKey)))
        let macData = DERWriter.sequence(
            DERWriter.sequence(DERWriter.sequence(DERWriter.objectIdentifier("1.3.14.3.2.26"), DERWriter.null), DERWriter.octetString(mac)),
            DERWriter.octetString(macSalt),
            DERWriter.integer(iterations)
        )

        return Data(DERWriter.sequence(DERWriter.integer(3), dataContentInfo(authenticatedSafe), macData))
    }

    /// ContentInfo { data, [0] OCTET STRING }
    private static func dataContentInfo(_ content: [UInt8]) -> [UInt8] {
        DERWriter.sequence(DERWriter.objectIdentifier("1.2.840.113549.1.7.1"), DERWriter.explicit(0, DERWriter.octetString(content)))
    }

    private static func rdn(oid: String, _ value: String) -> [UInt8] {
        DERWriter.set(DERWriter.sequence(DERWriter.objectIdentifier(oid), DERWriter.utf8String(value)))
    }

    /// RFC 7292 appendix B.2, with SHA-1: the key derivation every PKCS#12
    /// reader supports for the classic algorithms. `id` 1 makes key bytes,
    /// 2 an IV, 3 a MAC key.
    static func pkcs12KDF(id: UInt8, password: [UInt8], salt: [UInt8], iterations: Int, count: Int) -> [UInt8] {
        let v = 64  // SHA-1 block size
        func stretch(_ bytes: [UInt8]) -> [UInt8] {
            guard !bytes.isEmpty else { return [] }
            let length = v * ((bytes.count + v - 1) / v)
            return (0..<length).map { bytes[$0 % bytes.count] }
        }
        let diversifier = [UInt8](repeating: id, count: v)
        var input = stretch(salt) + stretch(password)
        var output: [UInt8] = []
        while output.count < count {
            var a = Array(Insecure.SHA1.hash(data: diversifier + input))
            for _ in 1..<iterations { a = Array(Insecure.SHA1.hash(data: a)) }
            output += a
            let b = stretch(a)
            // Each v-byte block of the input becomes (block + b + 1) mod 2^(8v).
            for blockStart in stride(from: 0, to: input.count, by: v) {
                var carry = 1
                for offset in stride(from: v - 1, through: 0, by: -1) {
                    let sum = Int(input[blockStart + offset]) + Int(b[offset]) + carry
                    input[blockStart + offset] = UInt8(sum & 0xFF)
                    carry = sum >> 8
                }
            }
        }
        return Array(output.prefix(count))
    }

    private static func tripleDESEncrypt(_ plain: [UInt8], key: [UInt8], iv: [UInt8]) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: plain.count + kCCBlockSize3DES)
        var written = 0
        let status = CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithm3DES), CCOptions(kCCOptionPKCS7Padding),
                             key, key.count, iv, plain, plain.count, &out, out.count, &written)
        guard status == kCCSuccess else { throw Failure.encryption }
        return Array(out.prefix(written))
    }

    private static func randomBytes(_ count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { throw Failure.random }
        return bytes
    }
}
