//
//  VerificationKeyTests.swift
//  PairfoilTests
//
//  The pairing code must be the one KDE Connect shows on the phone, so these
//  check it against values made outside Pairfoil.
//

import Foundation
import Security
import Testing
@testable import Pairfoil

struct VerificationKeyTests {
    // Two P-256 certificates (the kind KDE Connect desktop and current
    // Android make), taken from KDE Connect for Android's own test,
    // src/test/java/org/kde/kdeconnect/PairingHandlerTest.kt.
    private static let ecA = Data(base64Encoded:
        "MIIBkzCCATmgAwIBAgIBATAKBggqhkjOPQQDBDBTMS0wKwYDVQQDDCRlZTA2MWE3NV9lNDAzXzRlY2NfOTI2" +
        "MV81ZmZlMjcyMmY2OTgxFDASBgNVBAsMC0tERSBDb25uZWN0MQwwCgYDVQQKDANLREUwHhcNMjMwOTE1MjIw" +
        "MDAwWhcNMzQwOTE1MjIwMDAwWjBTMS0wKwYDVQQDDCRlZTA2MWE3NV9lNDAzXzRlY2NfOTI2MV81ZmZlMjcy" +
        "MmY2OTgxFDASBgNVBAsMC0tERSBDb25uZWN0MQwwCgYDVQQKDANLREUwWTATBgcqhkjOPQIBBggqhkjOPQMB" +
        "BwNCAASqOIKTm5j6x8DKgYSkItLmjCgIXP0gkOW6bmVvloDGsYnvqYLMFGe7YW8g8lT/qPBTEfDOM4UpQ8X6" +
        "jidE+XrnMAoGCCqGSM49BAMEA0gAMEUCIEpk6VNpbt3tfbWDf0TmoJftRq3wAs3Dke7d5vMZlivyAiEA/ZXt" +
        "SRqPjs/2RN9SynKhSUA9/z0PNq6LYoAaC6TdomM=")!
    private static let ecB = Data(base64Encoded:
        "MIIBkzCCATmgAwIBAgIBATAKBggqhkjOPQQDBDBTMS0wKwYDVQQDDCQxNTdiYmMyOF82ZjJiXzRiMTZfYmQw" +
        "Ml8xMzM0NWMwMjU0M2MxFDASBgNVBAsMC0tERSBDb25uZWN0MQwwCgYDVQQKDANLREUwHhcNMjQwMTE3MjMw" +
        "MDAwWhcNMzUwMTE3MjMwMDAwWjBTMS0wKwYDVQQDDCQxNTdiYmMyOF82ZjJiXzRiMTZfYmQwMl8xMzM0NWMw" +
        "MjU0M2MxFDASBgNVBAsMC0tERSBDb25uZWN0MQwwCgYDVQQKDANLREUwWTATBgcqhkjOPQIBBggqhkjOPQMB" +
        "BwNCAAQ5W53rrDJps9v/sszQf0eLtvoGiRbfsY+snO6IJJfi1pFeHDQj2nAE+aTyUYelrcx1eIuqxFHnJTFt" +
        "/HqXwuAvMAoGCCqGSM49BAMEA0gAMEUCIBIk3zKPz/M0c82nvCGFDXGGmfdojHsx3G5DbYNNKqFVAiEAzhBG" +
        "e960/4NDiaVcOplBaeg5xNJKs3Kq+22J6JOii4Y=")!
    // An RSA-2048 certificate, as older KDE Connect for Android made, from:
    //   openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    //     -subj "/CN=_test_rsa_/O=KDE/OU=KDE Connect" -keyout rsa.key -out rsa.pem
    //   openssl x509 -in rsa.pem -outform DER | base64
    private static let rsa = Data(base64Encoded:
        "MIIDMjCCAhqgAwIBAgIUHLmErV/y37GQ0TydOJQyLbSl7z8wDQYJKoZIhvcNAQELBQAwOTETMBEGA1UEAwwKX3Rl" +
        "c3RfcnNhXzEMMAoGA1UECgwDS0RFMRQwEgYDVQQLDAtLREUgQ29ubmVjdDAeFw0yNjEyMDgwNzU3MjVaFw0zNjEy" +
        "MDUwNzU3MjVaMDkxEzARBgNVBAMMCl90ZXN0X3JzYV8xDDAKBgNVBAoMA0tERTEUMBIGA1UECwwLS0RFIENvbm5l" +
        "Y3QwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQCVBe/+2Q/Nge8szTva6RUcqMXpke714QaINUJ+e4sn" +
        "GsjMZMlDhX2cRbZO5RSGAp/Hr90krfRV67bY02kDaVTJxA1YAPlvG2sWI/mde52ERraTyr+FSHhcXBnIWKZnWR5C" +
        "I1DC5LhBB1bfAH2/H+4Bta/4DM08f+yb18sUL1iQOlAIecrEOAM2AXWl7SnyQ/dVmy5a9F83tSz8my67xPsLR1CV" +
        "K/bP9wqhhqIRMLbz6/IdAL4XzD6ImfgDd94HT0odbNHTkuBVvgtb0F5bXSENlCZGAHcN8sBybxqdBF8rlMeeAM9A" +
        "yABZ3sqFIeYlcBcNDyAwaURctL76Slkk8fdbAgMBAAGjMjAwMB0GA1UdDgQWBBRVokcM6xNIqXCMR4SN6jXQQLVz" +
        "XjAPBgNVHRMBAf8EBTADAQH/MA0GCSqGSIb3DQEBCwUAA4IBAQBP3HqnSCHcku8XHAwOLf4GrUvJrWFYW3Pkv7ni" +
        "eNuU0AWrERZ5T4XM77fvvwB74KSqZ8NdBcahBwySkGk6XAbyn1yQtvsOvhjW2muJ8Dmt8jISvqtEd/jxFfTeUsFL" +
        "3ocAb55rwF3ryC9HcGxrKt7bLiKJ9uFmcRhANoIesChJJ2qJBuok0ZyE+jh8iGDNU1Z5PR/g74AAXftpFv/Fs8T5" +
        "9cilcwBfQlExSW1XDQkyqa/8mTlSCjvEMoY+17Cdr6gJJeg/bX4M5SzZGwPqRlEQFMFmmwTFxhFYt9ilV0A61jq0" +
        "uN7UItzGBEBoQgZrBB2aPjFJN4f9lmGBjOL8sh2E")!

    /// The expected codes were made with openssl alone, not with Pairfoil:
    ///
    ///   openssl x509 -inform DER -in a.der -pubkey -noout \
    ///     | openssl pkey -pubin -outform DER -out a.spki      (same for b)
    ///   { cat a.spki; cat b.spki; printf %s 1737228658; } \
    ///     | openssl dgst -sha256 -r | cut -c1-8 | tr a-f A-F
    ///
    /// with a.spki first because it is the larger key (its first differing
    /// byte, 0xaa, beats b's 0x39). The first two also match the values in
    /// KDE Connect for Android's test (54DC916E, 8C07153A).
    @Test func matchesKDEConnectForAndroid() {
        #expect(VerificationKey.make(certificate: Self.ecA, peerCertificate: Self.ecB, timestamp: 1737228658) == "54DC916E")
        #expect(VerificationKey.make(certificate: Self.ecA, peerCertificate: Self.ecB, timestamp: 2737228658) == "8C07153A")
    }

    /// Same openssl recipe; the RSA key sorts first (30 82 01 22 ... beats
    /// 30 59 ...), so it shows the order is by bytes, not by who is who.
    @Test func handlesAnRSAPhone() {
        #expect(VerificationKey.make(certificate: Self.ecA, peerCertificate: Self.rsa, timestamp: 1765200000) == "01A982A3")
    }

    /// The Mac and the phone each put their own certificate first and must
    /// still get the same code.
    @Test func isTheSameFromEitherSide() {
        for timestamp: Int64 in [1, 1737228658, 1765200000, 2737228658] {
            #expect(VerificationKey.make(certificate: Self.ecA, peerCertificate: Self.ecB, timestamp: timestamp)
                    == VerificationKey.make(certificate: Self.ecB, peerCertificate: Self.ecA, timestamp: timestamp))
            #expect(VerificationKey.make(certificate: Self.rsa, peerCertificate: Self.ecB, timestamp: timestamp)
                    == VerificationKey.make(certificate: Self.ecB, peerCertificate: Self.rsa, timestamp: timestamp))
        }
    }

    /// A different request (a new timestamp) gives a different code.
    @Test func dependsOnTheTimestamp() {
        #expect(VerificationKey.make(certificate: Self.ecA, peerCertificate: Self.ecB, timestamp: 1737228658)
                != VerificationKey.make(certificate: Self.ecA, peerCertificate: Self.ecB, timestamp: 1737228659))
    }

    /// The public key read from the certificate is the SubjectPublicKeyInfo
    /// openssl prints with `x509 -pubkey | pkey -pubin -outform DER`.
    @Test func readsTheSubjectPublicKeyInfo() throws {
        let spki = try #require(VerificationKey.subjectPublicKeyInfo(ofCertificate: Self.ecA))
        #expect(spki.map { String(format: "%02x", $0) }.joined() ==
            "3059301306072a8648ce3d020106082a8648ce3d03010703420004aa3882939b98fac7c0ca8184a422d2e68c" +
            "28085cfd2090e5ba6e656f9680c6b189efa982cc1467bb616f20f254ffa8f05311f0ce33852943c5fa8e2744f97ae7")
        // And it is what Security itself sees as the key.
        let certificate = try #require(SecCertificateCreateWithData(nil, Self.ecA as CFData))
        let key = try #require(SecCertificateCopyKey(certificate))
        let point = try #require(SecKeyCopyExternalRepresentation(key, nil) as Data?)
        #expect(spki.suffix(point.count) == point)
    }

    @Test func rejectsWhatIsNotACertificate() {
        #expect(VerificationKey.subjectPublicKeyInfo(ofCertificate: Data()) == nil)
        #expect(VerificationKey.subjectPublicKeyInfo(ofCertificate: Data([0x30, 0x82, 0xFF, 0xFF])) == nil)
        #expect(VerificationKey.subjectPublicKeyInfo(ofCertificate: Self.ecA.prefix(100)) == nil)
        #expect(VerificationKey.make(certificate: Self.ecA, peerCertificate: Data("nope".utf8), timestamp: 1) == nil)
    }

    /// This Mac's own certificate parses, so a real pairing gets a code.
    @Test func readsThisMacsCertificate() {
        #expect(VerificationKey.subjectPublicKeyInfo(ofCertificate: DeviceIdentity.shared.certificateData) != nil)
    }
}
