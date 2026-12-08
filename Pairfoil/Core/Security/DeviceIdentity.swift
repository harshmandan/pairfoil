//
//  DeviceIdentity.swift
//  Pairfoil
//

import CryptoKit
import Foundation
import Security

/// This Mac's identity. Read on every connection's thread, so it's not tied
/// to the main actor; what can change after launch is behind a lock.
nonisolated final class DeviceIdentity: @unchecked Sendable {
    /// Loaded once, on first use. A failure is kept rather than crashing, so
    /// Pairfoil can start and say what's wrong (see PairfoilApp).
    static let loaded: Result<DeviceIdentity, IdentityError> = {
        do {
            return .success(try DeviceIdentity(storage: .forCurrentProcess))
        } catch let error as IdentityError {
            PairfoilLog("[DeviceIdentity] No identity: \(error)")
            return .failure(error)
        } catch {
            PairfoilLog("[DeviceIdentity] No identity: \(error)")
            return .failure(.cannotCreate("\(error)"))
        }
    }()

    /// This Mac's identity, or nil if it couldn't be loaded. For the UI, which
    /// can show something else; the network code uses `shared`.
    static var current: DeviceIdentity? { try? loaded.get() }

    /// This Mac's identity. Only for code that runs once the services have
    /// started, which PairfoilApp doesn't do without an identity.
    static var shared: DeviceIdentity {
        switch loaded {
        case .success(let identity): return identity
        case .failure(let error): preconditionFailure("Used the identity, but there is none: \(error)")
        }
    }

    let deviceId: String
    var deviceName: String {
        get { portLock.withLock { name } }
        set { portLock.withLock { name = newValue } }
    }
    private var name: String
    let certificateFingerprint: String
    /// This Mac's certificate in DER, for the pairing verification key.
    let certificateData: Data
    let secIdentity: SecIdentity

    /// TCP port we advertise in identity packets. Updated by the listener once it
    /// has bound, since 1716 may be taken and it then walks up to 1764.
    var advertisedTCPPort: Int {
        get { portLock.withLock { tcpPort } }
        set { portLock.withLock { tcpPort = newValue } }
    }
    private let portLock = NSLock()
    private var tcpPort = 1716

    /// PKCS#12 passwords used by builds before 1.3. Only tried so an existing
    /// identity can be re-wrapped with a per-install passphrase.
    private static let legacyPassphrases = ["pairfoil", "kdeconnect"]

    static let deviceIdKey = "pairfoil_device_id"
    static let deviceNameKey = "pairfoil_device_name"

    enum IdentityError: Error, CustomStringConvertible {
        /// The bundle is there but the keychain wouldn't hand over its
        /// passphrase. Starting over would unpair every phone, so we stop.
        case keychainUnavailable(OSStatus)
        case cannotCreate(String)

        var description: String {
            switch self {
            case .keychainUnavailable(let status): return "the keychain didn't give out the identity's passphrase (\(status))"
            case .cannotCreate(let reason): return reason
            }
        }

        /// What the user sees. Without an identity Pairfoil can't connect.
        var userMessage: String {
            switch self {
            case .keychainUnavailable:
                return String(localized: "Pairfoil couldn't read its certificate's passphrase from your login keychain. Unlock the keychain or allow Pairfoil to use it, then open Pairfoil again.")
            case .cannotCreate:
                return String(localized: "Pairfoil couldn't create its certificate. Check that the folder ~/Library/Application Support/Pairfoil can be written to, then open Pairfoil again.")
            }
        }
    }

    /// Where an identity lives. The app uses `standard`; unit tests run inside
    /// a copy of the app and must never read or change the real one.
    struct Storage {
        let directory: URL
        /// nil keeps the passphrase in a file next to the bundle only.
        let passphraseStore: (any IdentityPassphraseStore)?
        let defaults: UserDefaults

        static var standard: Storage {
            Storage(directory: URL.applicationSupportDirectory.appendingPathComponent("Pairfoil", isDirectory: true),
                    passphraseStore: KeychainPassphraseStore(),
                    defaults: .standard)
        }

        /// A throwaway identity in a temporary folder, with no keychain item,
        /// so running the tests leaves nothing behind in the user's keychain.
        static var testing: Storage {
            Storage(directory: FileManager.default.temporaryDirectory
                        .appendingPathComponent("PairfoilTestIdentity-\(UUID().uuidString)", isDirectory: true),
                    passphraseStore: nil,
                    defaults: UserDefaults(suiteName: "com.harshmandan.Pairfoil.test-identity") ?? .standard)
        }

        static var forCurrentProcess: Storage {
            ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ? .testing : .standard
        }
    }

    struct Paths {
        let directory: URL
        let p12: URL
        let cert: URL
        let key: URL
        let passphrase: URL

        init(directory: URL) {
            self.directory = directory
            p12 = directory.appendingPathComponent("identity.p12")
            cert = directory.appendingPathComponent("certificate.pem")
            key = directory.appendingPathComponent("key.pem")
            passphrase = directory.appendingPathComponent("identity.pass")
        }

        var all: [URL] { [p12, cert, key, passphrase] }
    }

    init(storage: Storage) throws {
        let fm = FileManager.default
        let paths = Paths(directory: storage.directory)
        let store = storage.passphraseStore
        let defaults = storage.defaults

        try? fm.createDirectory(at: paths.directory, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: paths.directory.path)

        var id = defaults.string(forKey: Self.deviceIdKey)
        let name = defaults.string(forKey: Self.deviceNameKey)
            ?? Host.current().localizedName ?? "Mac"

        // Remove any legacy on-disk keychain that caused password prompts
        try? fm.removeItem(at: paths.directory.appendingPathComponent("pairfoil.keychain-db"))

        var identity: SecIdentity?
        if id != nil, fm.fileExists(atPath: paths.p12.path) {
            switch Self.openIdentity(paths: paths, store: store) {
            case .success(let opened):
                identity = opened
            case .failure(.keychainUnavailable(let status)):
                // The bundle may be fine; we just can't open it right now.
                PairfoilLog("[DeviceIdentity] Keychain refused the identity passphrase (\(status)); not replacing the identity")
                throw IdentityError.keychainUnavailable(status)
            case .failure:
                // The identity on disk is unreadable (corrupt file, lost
                // passphrase). Set it aside and start over rather than failing
                // on every launch. Peers will see a new device and pair again.
                PairfoilLog("[DeviceIdentity] Stored identity could not be imported; generating a new one")
                Self.quarantine(paths: paths)
            }
        }

        if identity == nil {
            let created = try Self.generateIdentity(paths: paths, store: store)
            identity = created.identity
            id = created.deviceId
            defaults.set(created.deviceId, forKey: Self.deviceIdKey)
            defaults.set(name, forKey: Self.deviceNameKey)
        }

        guard let identity, let id else { throw IdentityError.cannotCreate("no identity") }

        var certRef: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certRef) == errSecSuccess, let certRef else {
            throw IdentityError.cannotCreate("the identity has no certificate")
        }

        Self.excludeFromBackup(paths: paths)

        self.deviceId = id
        self.name = name
        self.secIdentity = identity
        self.certificateFingerprint = SocketTLS.fingerprint(of: certRef).uppercased()
        self.certificateData = SecCertificateCopyData(certRef) as Data
    }

    // MARK: - Opening the stored identity

    private enum OpenFailure: Error {
        case unreadable
        case keychainUnavailable(OSStatus)
    }

    /// Where the passphrase that opened the bundle came from.
    private enum PassphraseSource {
        case keychain, file, legacy
    }

    /// Imports the PKCS#12 bundle and moves its passphrase to where it should
    /// live now: the keychain if it'll take it, otherwise the file.
    ///
    /// Existing installs keep their bundle, and with it their certificate and
    /// device ID, so phones stay paired. Only the passphrase moves, and the
    /// file is deleted only once the keychain's copy has opened the bundle.
    private static func openIdentity(paths: Paths, store: (any IdentityPassphraseStore)?) -> Result<SecIdentity, OpenFailure> {
        guard let p12Data = try? Data(contentsOf: paths.p12) else { return .failure(.unreadable) }

        let keychain = store?.read() ?? .notFound
        var candidates: [(String, PassphraseSource)] = []
        if case .found(let passphrase) = keychain { candidates.append((passphrase, .keychain)) }
        if let file = try? String(contentsOf: paths.passphrase, encoding: .utf8) { candidates.append((file, .file)) }
        candidates += legacyPassphrases.map { ($0, .legacy) }

        for (passphrase, source) in candidates {
            guard let identity = importPKCS12(p12Data, passphrase: passphrase) else { continue }

            switch source {
            case .keychain:
                // An earlier launch moved the passphrase but couldn't delete
                // the file; the keychain copy has just proved itself.
                if FileManager.default.fileExists(atPath: paths.passphrase.path) {
                    removePassphraseFile(paths: paths)
                }
                removePlaintextKey(paths: paths)
            case .file:
                // Builds up to 1.9 kept the passphrase in identity.pass.
                if storePassphrase(passphrase, p12: p12Data, paths: paths, store: store) {
                    removePlaintextKey(paths: paths)
                }
            case .legacy:
                rewrapLegacyBundle(p12Data, identity: identity, paths: paths, store: store)
            }
            return .success(identity)
        }

        if case .unavailable(let status) = keychain { return .failure(.keychainUnavailable(status)) }
        return .failure(.unreadable)
    }

    /// Re-wraps a bundle protected by a password shared by every install with
    /// a random passphrase. Same key and certificate, so peers see no change.
    private static func rewrapLegacyBundle(_ p12Data: Data, identity: SecIdentity, paths: Paths, store: (any IdentityPassphraseStore)?) {
        let fresh = newPassphrase()
        guard let parts = try? SelfSignedIdentity.keyAndCertificate(of: identity),
              let rewrapped = try? SelfSignedIdentity.makePKCS12(key: parts.key, certificate: parts.certificate,
                                                                 passphrase: fresh, friendlyName: "Pairfoil"),
              importPKCS12(rewrapped, passphrase: fresh) != nil else {
            PairfoilLog("[DeviceIdentity] Couldn't re-wrap the identity; keeping the old one")
            return
        }
        // The bundle and its passphrase change together, or not at all: a new
        // bundle without its passphrase couldn't be opened at the next launch.
        guard (try? rewrapped.write(to: paths.p12, options: .atomic)) != nil,
              storePassphrase(fresh, p12: rewrapped, paths: paths, store: store) else {
            PairfoilLog("[DeviceIdentity] Couldn't re-wrap the identity; keeping the old one")
            try? p12Data.write(to: paths.p12, options: .atomic)
            restrictPermissions(paths: paths)
            return
        }
        restrictPermissions(paths: paths)
        removePlaintextKey(paths: paths)
    }

    /// Saves the passphrase of `p12` in the keychain and deletes the file
    /// copy, but only after the keychain's copy opens the bundle. If the
    /// keychain won't take it, the file stays (or is written) so the identity
    /// still opens. Returns whether the passphrase is stored somewhere.
    @discardableResult
    static func storePassphrase(_ passphrase: String, p12: Data, paths: Paths, store: (any IdentityPassphraseStore)?) -> Bool {
        if let store {
            let status = store.save(passphrase)
            if status == errSecSuccess,
               case .found(let stored) = store.read(),
               stored == passphrase,
               importPKCS12(p12, passphrase: stored) != nil {
                removePassphraseFile(paths: paths)
                return true
            }
            PairfoilLog("[DeviceIdentity] Keychain didn't keep the identity passphrase (\(status)); using the file instead")
        }
        if let existing = try? String(contentsOf: paths.passphrase, encoding: .utf8), existing == passphrase {
            return true
        }
        return writePassphrase(passphrase, paths: paths)
    }

    static func importPKCS12(_ data: Data, passphrase: String) -> SecIdentity? {
        // Memory-only: the identity never touches the login keychain. Keys there
        // cost ~10s on their first signature in each process (securityd ACL work)
        // and ~90ms after, which stalled every TLS handshake and could push the
        // first connection past its timeout. In memory a signature takes well
        // under a millisecond, and there is nothing for macOS to prompt about.
        let options: [CFString: Any] = [
            kSecImportExportPassphrase: passphrase,
            kSecImportToMemoryOnly: true
        ]

        var items: CFArray?
        guard SecPKCS12Import(data as CFData, options as CFDictionary, &items) == errSecSuccess,
              let first = (items as? [[String: Any]])?.first,
              let value = first[kSecImportItemIdentity as String],
              CFGetTypeID(value as CFTypeRef) == SecIdentityGetTypeID() else { return nil }
        let identity = value as! SecIdentity

        var privateKey: SecKey?
        guard SecIdentityCopyPrivateKey(identity, &privateKey) == errSecSuccess, privateKey != nil else { return nil }
        return identity
    }

    // MARK: - Creating an identity

    /// Creates a fresh key, certificate and bundle, and returns the new device
    /// ID. All in-process: nothing to launch, so nothing that can be missing.
    private static func generateIdentity(paths: Paths, store: (any IdentityPassphraseStore)?) throws -> (identity: SecIdentity, deviceId: String) {
        let newId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let passphrase = newPassphrase()
        let key = P256.Signing.PrivateKey()

        let p12: Data
        do {
            let certificate = try SelfSignedIdentity.makeCertificate(commonName: newId, key: key)
            p12 = try SelfSignedIdentity.makePKCS12(key: key, certificate: certificate,
                                                    passphrase: passphrase, friendlyName: newId)
        } catch {
            throw IdentityError.cannotCreate("couldn't build the certificate (\(error))")
        }
        // Check it opens before anything depends on it.
        guard let identity = importPKCS12(p12, passphrase: passphrase) else {
            throw IdentityError.cannotCreate("the new identity didn't open")
        }
        do {
            try p12.write(to: paths.p12, options: .atomic)
        } catch {
            throw IdentityError.cannotCreate("couldn't save the identity: \(error.localizedDescription)")
        }
        restrictPermissions(paths: paths)
        guard storePassphrase(passphrase, p12: p12, paths: paths, store: store) else {
            throw IdentityError.cannotCreate("couldn't store the identity's passphrase")
        }
        // Left over from an earlier identity made with openssl.
        removePlaintextKey(paths: paths)
        return (identity, newId)
    }

    // MARK: - Files

    private static func newPassphrase() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            // Still random, from the system's UUID source.
            return UUID().uuidString + UUID().uuidString
        }
        return Data(bytes).base64EncodedString()
    }

    @discardableResult
    private static func writePassphrase(_ passphrase: String, paths: Paths) -> Bool {
        do {
            try Data(passphrase.utf8).write(to: paths.passphrase, options: .atomic)
        } catch {
            return false
        }
        restrictPermissions(paths: paths)
        return true
    }

    private static func removePassphraseFile(paths: Paths) {
        do {
            try FileManager.default.removeItem(at: paths.passphrase)
        } catch CocoaError.fileNoSuchFile {
        } catch {
            // Harmless: the keychain copy wins next launch and we try again.
            PairfoilLog("[DeviceIdentity] Couldn't delete the old passphrase file: \(error.localizedDescription)")
        }
    }

    /// Deletes the unencrypted key and certificate that builds using openssl
    /// left beside the bundle. With them gone, the bundle's passphrase is
    /// what actually protects the key.
    private static func removePlaintextKey(paths: Paths) {
        for url in [paths.key, paths.cert] where FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func restrictPermissions(paths: Paths) {
        for url in paths.all where FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    /// Keeps the identity out of Time Machine. It belongs to this Mac: a copy
    /// restored onto another Mac would answer to the same device ID as this
    /// one, and phones can't tell two Macs with one identity apart. A Mac
    /// restored from a backup makes a new identity and pairs again, which
    /// takes a minute. The folder is shared with other data that should be
    /// backed up, so each file is marked, and again on every launch because
    /// an atomic write replaces the file and drops the mark.
    private static func excludeFromBackup(paths: Paths) {
        for url in [paths.p12, paths.passphrase] where FileManager.default.fileExists(atPath: url.path) {
            var marked = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? marked.setResourceValues(values)
        }
    }

    private static func quarantine(paths: Paths) {
        let stamp = Int(Date().timeIntervalSince1970)
        for url in paths.all where FileManager.default.fileExists(atPath: url.path) {
            let aside = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).broken-\(stamp)")
            try? FileManager.default.moveItem(at: url, to: aside)
        }
    }

    func toDeviceInfo(tcpPort: Int? = nil) -> DeviceInfo {
        DeviceInfo(
            deviceId: deviceId,
            deviceName: deviceName,
            deviceType: .thisMac,
            tcpPort: tcpPort ?? advertisedTCPPort
        )
    }
}
