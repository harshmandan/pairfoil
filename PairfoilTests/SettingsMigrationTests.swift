//
//  SettingsMigrationTests.swift
//  PairfoilTests
//
//  Settings that moved from the whole Mac to each phone keep meaning what
//  they meant.
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
@Suite struct SettingsMigrationTests {
    private let defaults = UserDefaults(suiteName: "SettingsMigrationTests-\(UUID().uuidString)")!
    private let phone = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private let tablet = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

    private func store() -> TrustStore {
        let store = TrustStore(defaults: UserDefaults(suiteName: "SettingsMigrationTests-store-\(UUID().uuidString)")!)
        for id in [phone, tablet] {
            store.add(device: PairedDevice(deviceId: id, deviceName: id, deviceType: .phone, certificateFingerprint: ""))
        }
        return store
    }

    @Test func lockSwitchOffTurnsLockThisMacOffForEveryPhone() {
        let store = store()
        defaults.set(false, forKey: SettingsMigration.phoneCanLockKey)
        SettingsMigration.run(defaults: defaults, trustStore: store)
        #expect(store.pairedDevices.values.allSatisfy { !$0.isPluginEnabled(.lockdevice) })
        #expect(defaults.object(forKey: SettingsMigration.phoneCanLockKey) == nil)
    }

    @Test func lockSwitchOnLeavesEachPhonesSwitchAlone() {
        let store = store()
        store.updateSetting(deviceId: tablet, \.[plugin: .lockdevice], to: false)
        defaults.set(true, forKey: SettingsMigration.phoneCanLockKey)
        SettingsMigration.run(defaults: defaults, trustStore: store)
        #expect(store.pairedDevice(for: phone)?.isPluginEnabled(.lockdevice) == true)
        #expect(store.pairedDevice(for: tablet)?.isPluginEnabled(.lockdevice) == false)
        #expect(defaults.object(forKey: SettingsMigration.phoneCanLockKey) == nil)
    }

    @Test func theSharedCommandListIsCopiedToEveryPhone() throws {
        let store = store()
        let shared = [RemoteCommand(id: "x", name: "Backup", command: "true")]
        defaults.set(try JSONEncoder().encode(shared), forKey: SettingsMigration.sharedCommandsKey)
        defaults.set(true, forKey: SettingsMigration.sharedShortcutsKey)
        defaults.set(["pairfoil:lock": false, "pairfoil:sleep": true], forKey: SettingsMigration.sharedBuiltInsKey)
        SettingsMigration.run(defaults: defaults, trustStore: store)

        let plugin = RunCommandPlugin(defaults: defaults, trustStore: store)
        for id in [phone, tablet] {
            #expect(plugin.commands(for: id) == shared)
            #expect(plugin.sharesShortcuts(id))
            #expect(!plugin.builtInSettings(for: id).isEnabled(.lock))
            #expect(plugin.builtInSettings(for: id).isEnabled(.sleep))
        }
        for key in [SettingsMigration.sharedCommandsKey, SettingsMigration.sharedShortcutsKey, SettingsMigration.sharedBuiltInsKey] {
            #expect(defaults.object(forKey: key) == nil)
        }
        // Done once: a later edit isn't overwritten by running it again.
        plugin.removeCommand(id: "x", deviceId: phone)
        SettingsMigration.run(defaults: defaults, trustStore: store)
        #expect(RunCommandPlugin(defaults: defaults, trustStore: store).commands(for: phone).isEmpty)
    }

    @Test func aNewPhoneStartsWithTheDefaultBuiltInsAndNoCommands() {
        let plugin = RunCommandPlugin(defaults: defaults, trustStore: store())
        #expect(plugin.commands(for: phone).isEmpty)
        #expect(!plugin.sharesShortcuts(phone))
        #expect(plugin.builtInSettings(for: phone).enabled == BuiltInCommand.allCases.filter(\.isOnByDefault))
    }
}
