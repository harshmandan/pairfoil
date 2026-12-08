//
//  SettingsMigration.swift
//  Pairfoil
//
//  Settings that moved from one value for the whole Mac to one per phone.
//  Each step runs at launch, does nothing once its old key is gone, and
//  leaves every phone doing what it did before.
//

import Foundation

nonisolated enum SettingsMigration {
    /// The old Settings › General › "Let your phone lock this Mac", for
    /// every phone at once. The Lock This Mac plugin switch, per phone, is
    /// the only switch now.
    static let phoneCanLockKey = "pairfoil_phone_can_lock"
    /// The old shared Run Command list, Shortcuts choice and built-ins.
    static let sharedCommandsKey = "pairfoil_remote_commands"
    static let sharedShortcutsKey = "pairfoil_share_shortcuts"
    static let sharedBuiltInsKey = "pairfoil_builtin_commands"

    static func run(defaults: UserDefaults, trustStore: TrustStore) {
        migrateLockSwitch(defaults: defaults, trustStore: trustStore)
        migrateCommands(defaults: defaults, deviceIds: Array(trustStore.pairedDevices.keys))
    }

    /// "Let your phone lock this Mac" off becomes Lock This Mac off for
    /// every paired phone, which refuses the same requests. On (or never
    /// set) leaves each phone's own switch as it was.
    static func migrateLockSwitch(defaults: UserDefaults, trustStore: TrustStore) {
        guard let allowed = defaults.object(forKey: phoneCanLockKey) as? Bool else { return }
        if !allowed {
            for deviceId in trustStore.pairedDevices.keys {
                trustStore.updateSetting(deviceId: deviceId, \.[plugin: .lockdevice], to: false)
            }
            PairfoilLog("[SettingsMigration] Phones may no longer lock this Mac: Lock This Mac turned off for each")
        }
        defaults.removeObject(forKey: phoneCanLockKey)
    }

    /// Gives every paired phone its own copy of the shared command list,
    /// Shortcuts choice and built-ins, then drops the shared ones. A phone
    /// that already has its own keeps it.
    static func migrateCommands(defaults: UserDefaults, deviceIds: [String]) {
        let commands = defaults.data(forKey: sharedCommandsKey)
        let shortcuts = defaults.object(forKey: sharedShortcutsKey) as? Bool
        let builtIns = defaults.dictionary(forKey: sharedBuiltInsKey)
        guard commands != nil || shortcuts != nil || builtIns != nil else { return }
        for deviceId in deviceIds {
            if let commands, defaults.object(forKey: RunCommandPlugin.commandsKey(for: deviceId)) == nil {
                defaults.set(commands, forKey: RunCommandPlugin.commandsKey(for: deviceId))
            }
            if let shortcuts, defaults.object(forKey: RunCommandPlugin.shortcutsKey(for: deviceId)) == nil {
                defaults.set(shortcuts, forKey: RunCommandPlugin.shortcutsKey(for: deviceId))
            }
            if let builtIns, defaults.object(forKey: BuiltInCommandSettings.key(for: deviceId)) == nil {
                defaults.set(builtIns, forKey: BuiltInCommandSettings.key(for: deviceId))
            }
        }
        for key in [sharedCommandsKey, sharedShortcutsKey, sharedBuiltInsKey] {
            defaults.removeObject(forKey: key)
        }
        PairfoilLog("[SettingsMigration] Gave \(deviceIds.count) phone(s) their own Run Command list")
    }
}
