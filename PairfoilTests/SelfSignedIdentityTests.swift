//
//  SelfSignedIdentityTests.swift
//  PairfoilTests
//
//  The certificate and PKCS#12 bundle Pairfoil now builds itself must read
//  the same to Security, to OpenSSL and to KDE Connect as the ones openssl
//  used to make.
//

import CryptoKit
import Foundation
import Security
import Testing
@testable import Pairfoil

struct SelfSignedIdentityTests {
    private static let commonName = "0123456789abcdef0123456789abcdef"
    private static let passphrase = "test passphrase, not a secret"

    private struct Made {
        let key: P256.Signing.PrivateKey
        let der: Data
        let certificate: SecCertificate
        let now: Date
    }

    private func make() throws -> Made {
        let key = P256.Signing.PrivateKey()
        let now = Date()
        let der = try SelfSignedIdentity.makeCertificate(commonName: Self.commonName, key: key, now: now)
        let certificate = try #require(SecCertificateCreateWithData(nil, der as CFData))
        return Made(key: key, der: der, certificate: certificate, now: now)
    }

    @Test func certificateParsesWithKDEsSubject() throws {
        let made = try make()
        var commonName: CFString?
        #expect(SecCertificateCopyCommonName(made.certificate, &commonName) == errSecSuccess)
        #expect(commonName as String? == Self.commonName)
        // Re-encoding changes nothing: what we wrote was already DER.
        #expect(SecCertificateCopyData(made.certificate) as Data == made.der)

        let summary = try #require(SecCertificateCopyLongDescription(nil, made.certificate, nil) as String?)
        #expect(!summary.isEmpty)
        let subject = String(decoding: made.der, as: UTF8.self)
        #expect(subject.contains("KDE Connect"))
    }

    @Test func certificateIsBackdatedAYearAndLastsTen() throws {
        let made = try make()
        let year: TimeInterval = 365 * 24 * 60 * 60
        let notBefore = try #require(SecCertificateCopyNotValidBeforeDate(made.certificate) as Date?)
        let notAfter = try #require(SecCertificateCopyNotValidAfterDate(made.certificate) as Date?)
        #expect(abs(notBefore.timeIntervalSince(made.now) + year) < 2)
        #expect(abs(notAfter.timeIntervalSince(made.now) - 10 * year) < 2)
    }

    /// The certificate's own signature checks out: trusting it as its own
    /// anchor only works if it signed itself correctly and is in date.
    @Test func certificateIsValidlySelfSigned() throws {
        let made = try make()
        var trust: SecTrust?
        #expect(SecTrustCreateWithCertificates(made.certificate, SecPolicyCreateBasicX509(), &trust) == errSecSuccess)
        let unwrapped = try #require(trust)
        #expect(SecTrustSetAnchorCertificates(unwrapped, [made.certificate] as CFArray) == errSecSuccess)
        var error: CFError?
        #expect(SecTrustEvaluateWithError(unwrapped, &error))
        #expect(error == nil)
    }

    @Test func bundleOpensAndItsKeySignsForTheCertificate() throws {
        let made = try make()
        let p12 = try SelfSignedIdentity.makePKCS12(key: made.key, certificate: made.der,
                                                    passphrase: Self.passphrase, friendlyName: "test")
        #expect(DeviceIdentity.importPKCS12(p12, passphrase: "wrong") == nil)
        let identity = try #require(DeviceIdentity.importPKCS12(p12, passphrase: Self.passphrase))

        var certificate: SecCertificate?
        #expect(SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess)
        #expect(certificate.map { SecCertificateCopyData($0) as Data } == made.der)

        var privateKey: SecKey?
        #expect(SecIdentityCopyPrivateKey(identity, &privateKey) == errSecSuccess)
        let message = Data("signed by this Mac".utf8)
        let signingKey = try #require(privateKey)
        let signature = try #require(SecKeyCreateSignature(signingKey, .ecdsaSignatureMessageX962SHA256,
                                                           message as CFData, nil) as Data?)
        let publicKey = try #require(SecCertificateCopyKey(made.certificate))
        #expect(SecKeyVerifySignature(publicKey, .ecdsaSignatureMessageX962SHA256, message as CFData, signature as CFData, nil))

        // And the key and certificate come back out for re-wrapping.
        let parts = try SelfSignedIdentity.keyAndCertificate(of: identity)
        #expect(parts.certificate == made.der)
        #expect(parts.key.publicKey.rawRepresentation == made.key.publicKey.rawRepresentation)
    }

    /// The pairing code works with a certificate we made.
    @Test func verificationKeyReadsAFreshCertificate() throws {
        let made = try make()
        let spki = try #require(VerificationKey.subjectPublicKeyInfo(ofCertificate: made.der))
        #expect(spki == made.key.publicKey.derRepresentation)

        let other = try make()
        let code = try #require(VerificationKey.make(certificate: made.der, peerCertificate: other.der, timestamp: 1_700_000_000))
        #expect(code.count == 8)
        #expect(code == VerificationKey.make(certificate: other.der, peerCertificate: made.der, timestamp: 1_700_000_000))
    }

    /// OpenSSL, which a KDE Connect desktop uses to check certificates, reads
    /// both files. Skipped where no openssl is installed.
    @Test func opensslReadsTheCertificateAndBundle() throws {
        guard let openssl = ["/opt/homebrew/bin/openssl", "/usr/local/bin/openssl", "/usr/bin/openssl"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }
        let made = try make()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilOpenSSL-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let certURL = folder.appendingPathComponent("cert.der")
        let p12URL = folder.appendingPathComponent("identity.p12")
        try made.der.write(to: certURL)
        try SelfSignedIdentity.makePKCS12(key: made.key, certificate: made.der, passphrase: Self.passphrase,
                                          friendlyName: "test").write(to: p12URL)

        let x509 = try run(openssl, ["x509", "-inform", "DER", "-in", certURL.path, "-noout", "-subject", "-dates", "-text"])
        #expect(x509.status == 0)
        #expect(x509.output.contains("CN") && x509.output.contains(Self.commonName))
        #expect(x509.output.contains("KDE Connect"))
        #expect(x509.output.contains("ecdsa-with-SHA256"))
        #expect(x509.output.contains("prime256v1") || x509.output.contains("P-256"))

        // -noout still checks the MAC with the passphrase. OpenSSL 3 wants
        // -legacy for 3DES; LibreSSL doesn't know the flag.
        var arguments = ["pkcs12", "-in", p12URL.path, "-noout", "-passin", "env:PAIRFOIL_TEST_PASS"]
        if try run(openssl, ["version"]).output.hasPrefix("OpenSSL") { arguments.append("-legacy") }
        let pkcs12 = try run(openssl, arguments, environment: ["PAIRFOIL_TEST_PASS": Self.passphrase])
        #expect(pkcs12.status == 0, "\(pkcs12.output)")
    }

    /// A bundle from builds before 1.3, under a password every install
    /// shared, is re-wrapped with its own passphrase. Same certificate.
    @Test func rewrapsABundleUnderASharedPassword() throws {
        let sandbox = try IdentitySandbox()
        let made = try make()
        try FileManager.default.createDirectory(at: sandbox.directory, withIntermediateDirectories: true)
        let old = try SelfSignedIdentity.makePKCS12(key: made.key, certificate: made.der, passphrase: "pairfoil", friendlyName: "old")
        try old.write(to: sandbox.file("identity.p12"))
        sandbox.defaults.set(Self.commonName, forKey: DeviceIdentity.deviceIdKey)
        let store = FakePassphraseStore()

        let identity = try DeviceIdentity(storage: sandbox.storage(store))

        #expect(identity.deviceId == Self.commonName)
        #expect(identity.certificateData == made.der)
        let fresh = try #require(try? String(contentsOf: sandbox.file("identity.pass"), encoding: .utf8))
        #expect(store.value == nil)
        #expect(fresh != "pairfoil")
        let rewrapped = try Data(contentsOf: sandbox.file("identity.p12"))
        #expect(DeviceIdentity.importPKCS12(rewrapped, passphrase: "pairfoil") == nil)
        #expect(DeviceIdentity.importPKCS12(rewrapped, passphrase: fresh) != nil)
    }

    private func run(_ tool: String, _ arguments: [String], environment: [String: String] = [:]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
