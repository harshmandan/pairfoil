//
//  DeviceIdentityTests.swift
//  PairfoilTests
//
//  How this Mac's identity is stored, and that an existing one survives the
//  move of its passphrase out of the keychain into identity.pass with the
//  same device ID and certificate, so phones stay paired. Every test uses a temporary folder,
//  defaults of its own and either a stand-in keychain or a keychain item with
//  a service name of its own, never the real identity.
//

import Foundation
import Security
import Testing
@testable import Pairfoil

/// A keychain that keeps the passphrase in memory, or refuses like a locked
/// keychain or a denied prompt.
nonisolated final class FakePassphraseStore: IdentityPassphraseStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    private var refusing: Bool

    init(refusing: Bool = false) { self.refusing = refusing }

    var value: String? { lock.withLock { stored } }
    func setRefusing(_ refuses: Bool) { lock.withLock { refusing = refuses } }

    func read() -> PassphraseReadResult {
        lock.withLock {
            if refusing { return .unavailable(errSecInteractionNotAllowed) }
            return stored.map(PassphraseReadResult.found) ?? .notFound
        }
    }

    func save(_ passphrase: String) -> OSStatus {
        lock.withLock {
            if refusing { return errSecInteractionNotAllowed }
            stored = passphrase
            return errSecSuccess
        }
    }

    func delete() -> OSStatus {
        lock.withLock {
            stored = nil
            return errSecSuccess
        }
    }
}

/// A folder and defaults for one test's identity.
nonisolated final class IdentitySandbox {
    let directory: URL
    let suite: String
    let defaults: UserDefaults

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PairfoilIdentityTests-\(UUID().uuidString)", isDirectory: true)
        suite = "PairfoilTests.Identity.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
    }

    func storage(_ store: (any IdentityPassphraseStore)?) -> DeviceIdentity.Storage {
        DeviceIdentity.Storage(directory: directory, passphraseStore: store, defaults: defaults)
    }

    func file(_ name: String) -> URL { directory.appendingPathComponent(name) }
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name).path) }

    func isExcludedFromBackup(_ name: String) -> Bool {
        (try? file(name).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) == true
    }

    /// Lays the folder out as builds up to 1.9 left it: the bundle, its
    /// passphrase in identity.pass, and the plaintext key and certificate.
    func makeOldInstall() throws -> DeviceIdentity {
        let identity = try DeviceIdentity(storage: storage(nil))
        try Data("-----BEGIN EC PRIVATE KEY-----\n".utf8).write(to: file("key.pem"))
        try Data("-----BEGIN CERTIFICATE-----\n".utf8).write(to: file("certificate.pem"))
        return identity
    }

    /// Lays the folder out as builds that used the keychain left it: the
    /// bundle, with its passphrase only in `store`.
    func makeKeychainInstall(_ store: any IdentityPassphraseStore) throws -> DeviceIdentity {
        let identity = try DeviceIdentity(storage: storage(nil))
        let passphrase = try String(contentsOf: file("identity.pass"), encoding: .utf8)
        #expect(store.save(passphrase) == errSecSuccess)
        try FileManager.default.removeItem(at: file("identity.pass"))
        return identity
    }

    var passphraseFile: String? { try? String(contentsOf: file("identity.pass"), encoding: .utf8) }

    var passphraseFilePermissions: Int? {
        (try? FileManager.default.attributesOfItem(atPath: file("identity.pass").path)[.posixPermissions]) as? Int
    }
}

struct DeviceIdentityTests {
    /// A new identity keeps its passphrase in a file only this user can read,
    /// and never touches the keychain, so nothing ever prompts for it.
    @Test func newIdentityKeepsItsPassphraseInAPrivateFile() throws {
        let sandbox = try IdentitySandbox()
        let store = FakePassphraseStore()
        let identity = try DeviceIdentity(storage: sandbox.storage(store))

        #expect(store.value == nil)
        #expect(sandbox.exists("identity.p12"))
        #expect(sandbox.passphraseFile != nil)
        #expect(sandbox.passphraseFilePermissions == 0o600)
        #expect(!sandbox.exists("key.pem"))
        #expect(!sandbox.exists("certificate.pem"))
        #expect(sandbox.isExcludedFromBackup("identity.p12"))
        #expect(sandbox.isExcludedFromBackup("identity.pass"))
        #expect(sandbox.defaults.string(forKey: DeviceIdentity.deviceIdKey) == identity.deviceId)

        let reopened = try DeviceIdentity(storage: sandbox.storage(store))
        #expect(reopened.deviceId == identity.deviceId)
        #expect(reopened.certificateFingerprint == identity.certificateFingerprint)
    }

    /// The update path from builds that used the keychain: the passphrase
    /// moves into the file and the keychain item goes, with the same device
    /// ID and certificate, so phones stay paired.
    @Test func keychainInstallMovesItsPassphraseIntoAFile() throws {
        let sandbox = try IdentitySandbox()
        let store = FakePassphraseStore()
        let old = try sandbox.makeKeychainInstall(store)
        let passphrase = try #require(store.value)

        let migrated = try DeviceIdentity(storage: sandbox.storage(store))

        #expect(migrated.deviceId == old.deviceId)
        #expect(migrated.certificateFingerprint == old.certificateFingerprint)
        #expect(migrated.certificateData == old.certificateData)
        #expect(sandbox.passphraseFile == passphrase)
        #expect(sandbox.passphraseFilePermissions == 0o600)
        #expect(store.value == nil)

        let again = try DeviceIdentity(storage: sandbox.storage(store))
        #expect(again.certificateFingerprint == old.certificateFingerprint)
    }

    /// With the passphrase in the file, the keychain isn't asked at all:
    /// a locked keychain or a denied prompt changes nothing.
    @Test func neverAsksTheKeychainOnceThePassphraseIsInTheFile() throws {
        let sandbox = try IdentitySandbox()
        let old = try sandbox.makeOldInstall()
        let store = FakePassphraseStore(refusing: true)

        let identity = try DeviceIdentity(storage: sandbox.storage(store))

        #expect(identity.certificateFingerprint == old.certificateFingerprint)
        #expect(sandbox.passphraseFile != nil)
        // The bundle opens with the stored passphrase, so the key can go.
        #expect(!sandbox.exists("key.pem"))
        #expect(!sandbox.exists("certificate.pem"))
    }

    /// A locked keychain that still holds the only passphrase is not a lost
    /// identity: replacing it would unpair every phone, so loading fails and
    /// leaves the files alone until the keychain opens.
    @Test func doesNotReplaceTheIdentityWhileTheKeychainIsLocked() throws {
        let sandbox = try IdentitySandbox()
        let store = FakePassphraseStore()
        let identity = try sandbox.makeKeychainInstall(store)

        store.setRefusing(true)
        #expect(throws: DeviceIdentity.IdentityError.self) {
            try DeviceIdentity(storage: sandbox.storage(store))
        }
        #expect(sandbox.exists("identity.p12"))

        store.setRefusing(false)
        let reopened = try DeviceIdentity(storage: sandbox.storage(store))
        #expect(reopened.deviceId == identity.deviceId)
        #expect(reopened.certificateFingerprint == identity.certificateFingerprint)
        #expect(sandbox.passphraseFile != nil)
    }

    /// A bundle nothing opens is set aside and replaced.
    @Test func replacesAnUnreadableIdentity() throws {
        let sandbox = try IdentitySandbox()
        let store = FakePassphraseStore()
        let identity = try DeviceIdentity(storage: sandbox.storage(store))
        try Data("not a bundle".utf8).write(to: sandbox.file("identity.p12"))

        let replaced = try DeviceIdentity(storage: sandbox.storage(store))

        #expect(replaced.deviceId != identity.deviceId)
        let names = try FileManager.default.contentsOfDirectory(atPath: sandbox.directory.path)
        #expect(names.contains { $0.hasPrefix("identity.p12.broken-") })
    }

    /// The real login keychain, under a service name of this test's own: an
    /// item made by this process moves into the file and is deleted. A
    /// machine without a usable keychain (some CI runners) can't make the
    /// item, and the test has nothing to move.
    @Test func movesThePassphraseOutOfTheLoginKeychain() throws {
        let sandbox = try IdentitySandbox()
        let store = KeychainPassphraseStore(service: "Pairfoil test identity \(UUID().uuidString)")
        defer { _ = store.delete() }

        let old = try DeviceIdentity(storage: sandbox.storage(nil))
        let passphrase = try #require(sandbox.passphraseFile)
        guard store.save(passphrase) == errSecSuccess else { return }
        try FileManager.default.removeItem(at: sandbox.file("identity.pass"))

        let migrated = try DeviceIdentity(storage: sandbox.storage(store))
        #expect(migrated.deviceId == old.deviceId)
        #expect(migrated.certificateFingerprint == old.certificateFingerprint)
        #expect(sandbox.passphraseFile == passphrase)
        #expect(store.read() == .notFound)
    }
}
