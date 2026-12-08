//
//  DeviceIdentityTests.swift
//  PairfoilTests
//
//  How this Mac's identity is stored, and that an existing one survives the
//  move of its passphrase into the keychain with the same device ID and
//  certificate, so phones stay paired. Every test uses a temporary folder,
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
}

struct DeviceIdentityTests {
    @Test func newIdentityKeepsItsPassphraseOutOfTheFolder() throws {
        let sandbox = try IdentitySandbox()
        let store = FakePassphraseStore()
        let identity = try DeviceIdentity(storage: sandbox.storage(store))

        #expect(store.value != nil)
        #expect(sandbox.exists("identity.p12"))
        #expect(!sandbox.exists("identity.pass"))
        #expect(!sandbox.exists("key.pem"))
        #expect(!sandbox.exists("certificate.pem"))
        #expect(sandbox.isExcludedFromBackup("identity.p12"))
        #expect(sandbox.defaults.string(forKey: DeviceIdentity.deviceIdKey) == identity.deviceId)

        let reopened = try DeviceIdentity(storage: sandbox.storage(store))
        #expect(reopened.deviceId == identity.deviceId)
        #expect(reopened.certificateFingerprint == identity.certificateFingerprint)
    }

    /// The update path: an install from before the keychain keeps its device
    /// ID and certificate, and loses its passphrase file and plaintext key.
    @Test func oldInstallMovesItsPassphraseIntoTheKeychain() throws {
        let sandbox = try IdentitySandbox()
        let old = try sandbox.makeOldInstall()
        let filePassphrase = try String(contentsOf: sandbox.file("identity.pass"), encoding: .utf8)
        let store = FakePassphraseStore()

        let migrated = try DeviceIdentity(storage: sandbox.storage(store))

        #expect(migrated.deviceId == old.deviceId)
        #expect(migrated.certificateFingerprint == old.certificateFingerprint)
        #expect(migrated.certificateData == old.certificateData)
        #expect(store.value == filePassphrase)
        #expect(!sandbox.exists("identity.pass"))
        #expect(!sandbox.exists("key.pem"))
        #expect(!sandbox.exists("certificate.pem"))
        #expect(sandbox.isExcludedFromBackup("identity.p12"))

        let again = try DeviceIdentity(storage: sandbox.storage(store))
        #expect(again.certificateFingerprint == old.certificateFingerprint)
    }

    /// Without a keychain, the file keeps working: nobody gets locked out.
    @Test func keepsThePassphraseFileWhenTheKeychainRefuses() throws {
        let sandbox = try IdentitySandbox()
        let old = try sandbox.makeOldInstall()
        let store = FakePassphraseStore(refusing: true)

        let identity = try DeviceIdentity(storage: sandbox.storage(store))

        #expect(identity.certificateFingerprint == old.certificateFingerprint)
        #expect(sandbox.exists("identity.pass"))
        #expect(sandbox.isExcludedFromBackup("identity.pass"))
        // The bundle opens with the stored passphrase, so the key can go.
        #expect(!sandbox.exists("key.pem"))

        // Once the keychain works again, the move finishes.
        store.setRefusing(false)
        let later = try DeviceIdentity(storage: sandbox.storage(store))
        #expect(later.certificateFingerprint == old.certificateFingerprint)
        #expect(!sandbox.exists("identity.pass"))
    }

    /// A locked keychain is not a lost identity: replacing it would unpair
    /// every phone, so loading fails and leaves the files alone.
    @Test func doesNotReplaceTheIdentityWhileTheKeychainIsLocked() throws {
        let sandbox = try IdentitySandbox()
        let store = FakePassphraseStore()
        let identity = try DeviceIdentity(storage: sandbox.storage(store))

        store.setRefusing(true)
        #expect(throws: DeviceIdentity.IdentityError.self) {
            try DeviceIdentity(storage: sandbox.storage(store))
        }
        #expect(sandbox.exists("identity.p12"))

        store.setRefusing(false)
        let reopened = try DeviceIdentity(storage: sandbox.storage(store))
        #expect(reopened.deviceId == identity.deviceId)
        #expect(reopened.certificateFingerprint == identity.certificateFingerprint)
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

    /// The real login keychain, under a service name of this test's own. A
    /// machine without a usable keychain (some CI runners) takes the file
    /// path instead, which must work just as well.
    @Test func roundTripsThroughTheLoginKeychain() throws {
        let sandbox = try IdentitySandbox()
        let store = KeychainPassphraseStore(service: "Pairfoil test identity \(UUID().uuidString)")
        defer { _ = store.delete() }

        let old = try sandbox.makeOldInstall()
        let migrated = try DeviceIdentity(storage: sandbox.storage(store))
        #expect(migrated.certificateFingerprint == old.certificateFingerprint)

        if case .found = store.read() {
            #expect(!sandbox.exists("identity.pass"))
        } else {
            #expect(sandbox.exists("identity.pass"))
        }

        let reopened = try DeviceIdentity(storage: sandbox.storage(store))
        #expect(reopened.deviceId == old.deviceId)
        #expect(reopened.certificateFingerprint == old.certificateFingerprint)
    }
}
