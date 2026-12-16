//
//  IdentityPassphraseStore.swift
//  Pairfoil
//
//  Where earlier builds kept the passphrase of our PKCS#12 identity: the
//  login keychain. It's now read only once, to move the passphrase into
//  identity.pass beside the bundle, and the item is then deleted.
//

import Foundation
import Security

/// Where the identity's passphrase is kept. A protocol so tests can stand in
/// a keychain that refuses, without touching the user's own.
nonisolated protocol IdentityPassphraseStore: Sendable {
    func read() -> PassphraseReadResult
    /// Adds the passphrase, or replaces the one already stored.
    func save(_ passphrase: String) -> OSStatus
    func delete() -> OSStatus
}

nonisolated enum PassphraseReadResult: Equatable, Sendable {
    case found(String)
    case notFound
    /// The keychain refused: locked, denied at a prompt, or missing. Not the
    /// same as "no item", so callers mustn't treat it as a lost identity.
    case unavailable(OSStatus)
}

/// One generic password in the login keychain.
///
/// Why it was given up: Pairfoil has no Apple team ID, so the login keychain
/// files the item under each build's code hash (its partition list holds
/// "cdhash:…" entries), not under the signing certificate. Every update, and
/// every development build, asked for the login password again.
nonisolated struct KeychainPassphraseStore: IdentityPassphraseStore {
    /// The keychain service name. It's what Keychain Access shows, and what a
    /// prompt names, so it reads as words.
    static let defaultService = "Pairfoil device identity"

    let service: String
    let account: String

    init(service: String = defaultService, account: String = "identity.p12") {
        self.service = service
        self.account = account
    }

    func read() -> PassphraseReadResult {
        var query = baseQuery
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let passphrase = String(data: data, encoding: .utf8) else {
                return .unavailable(errSecDecode)
            }
            return .found(passphrase)
        case errSecItemNotFound:
            return .notFound
        default:
            return .unavailable(status)
        }
    }

    func save(_ passphrase: String) -> OSStatus {
        let data = Data(passphrase.utf8)
        var add = baseQuery
        add[kSecValueData] = data
        add[kSecAttrLabel] = service
        add[kSecAttrDescription] = "Opens Pairfoil's certificate for KDE Connect"
        // The file-based keychain ignores this, but it states the intent and
        // takes effect if the item ever moves to the data protection keychain:
        // the identity belongs to this Mac and shouldn't follow a backup.
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecDuplicateItem else { return status }
        return SecItemUpdate(baseQuery as CFDictionary, [kSecValueData: data] as CFDictionary)
    }

    func delete() -> OSStatus {
        SecItemDelete(baseQuery as CFDictionary)
    }

    private var baseQuery: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
    }
}
