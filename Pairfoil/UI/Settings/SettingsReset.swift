//
//  SettingsReset.swift
//  Pairfoil
//
//  Restore Defaults, one Settings tab at a time. It puts back settings only:
//  pairings, this Mac's name and identity, each phone's own commands, and
//  what's kept from phones (filters, muted apps, chats) are never touched.
//

import Combine
import Foundation

/// The Settings tabs, in the order the window shows them.
enum SettingsTab: String, CaseIterable, Hashable {
    case general, devices, notifications, files, network, permissions, about
}

enum SettingsReset {
    /// The stored settings each tab puts back by removing them, so each
    /// reads its default again. Settings held in memory as well are put
    /// back by `restore`, which also removes these.
    static func keys(for tab: SettingsTab) -> [String] {
        switch tab {
        case .general:
            [MotionPreference.key,
             MenuBarIcon.batterySettingKey, GlassStatusStyle.settingKey, MenuStyle.settingKey, MenuBarMessages.settingKey, MenuBarMessages.hidePreviewsKey,
             RecentPhotos.settingKey,
             BatteryPlugin.lowBatteryAlertsKey, BatteryPlugin.chargeAlertKey, BatteryPlugin.chargeAlertLevelKey,
             PhoneNowPlaying.settingKey, CallCard.settingKey, CallRinger.settingKey,
             CallMediaPauser.settingKey, CallMediaPauser.whenRingingKey, CallMediaPauser.mutesKey, CallMediaPauser.resumesKey,
             MacRinger.soundKey,
             AwayLock.settingKey, AwayMedia.settingKey, AwayMedia.resumeWithinKey]
        case .notifications:
            [NotificationPreferences.soundKey, OneTimeCode.autoCopyKey, NativeNotificationFilter.deferToWhatsAppKey]
        case .network:
            [TailscaleDiscovery.enabledKey, UDPDiscoveryService.manualPeersKey]
        case .devices, .files, .permissions, .about:
            []
        }
    }

    /// A phone's own stored settings, beside those in its pairing: its
    /// built-ins and Shortcuts choice, its received-files folder, its drive
    /// method and ADB address, and its photo folders. Its own commands stay.
    static func deviceKeys(for deviceId: String) -> [String] {
        [BuiltInCommandSettings.key(for: deviceId), RunCommandPlugin.shortcutsKey(for: deviceId),
         DownloadFolder.bookmarkKey(for: deviceId), DownloadFolder.pathKey(for: deviceId),
         "pairfoil_files_method_\(deviceId)", "pairfoil_files_adb_\(deviceId)",
         PhotoFolderChoice.key(for: deviceId)]
    }

    /// Whether a tab has anything to put back.
    static func hasDefaults(_ tab: SettingsTab) -> Bool {
        tab != .permissions && tab != .devices
    }

    /// Puts a tab's settings back as they come.
    static func restore(_ tab: SettingsTab, defaults: UserDefaults = .standard) {
        let photosWereOn = RecentPhotos.isEnabled(in: defaults)
        if tab == .network, defaults == .standard {
            // Through discovery, which also stops announcing to them.
            for address in UDPDiscoveryService.savedAddresses(in: defaults) {
                PairfoilService.shared.removeManualPeer(address: address)
            }
        }
        for key in keys(for: tab) { defaults.removeObject(forKey: key) }
        guard defaults == .standard else { return }
        switch tab {
        case .general:
            // Nothing from the camera roll stays once photos are off.
            if photosWereOn { RecentPhotos.shared.turnOff() }
        case .notifications:
            NotificationPreferences.shared.sound = .standard
        case .files:
            DownloadFolder.shared.useDownloads()
            PhoneFilesController.shared.isEnabled = false
        case .network:
            SettingsViewModel.shared.isTailscaleDiscoveryEnabled = true
            PairfoilService.shared.refreshTailscale()
        case .about:
            UpdateController.shared.checksAutomatically = true
        case .devices, .permissions:
            break
        }
        PairfoilLog("[Settings] Restored the defaults of \(tab.rawValue)")
    }

    /// Puts one phone's plugin switches and options back as they come.
    static func restore(deviceId: String, trustStore: TrustStore = .shared, defaults: UserDefaults = .standard) {
        trustStore.update(deviceId: deviceId) { $0.restoreDefaults() }
        if defaults == .standard {
            // Through their owners, which keep copies and reconnect.
            RecentPhotos.shared.setFolders(PhotoFolderChoice(), for: deviceId)
            // Only if changed: each change reconnects the phone's drive.
            let files = PhoneFilesController.shared
            if files.method(for: deviceId) != .sftp { files.setMethod(.sftp, for: deviceId) }
            if !files.adbAddress(for: deviceId).isEmpty { files.setADBAddress("", for: deviceId) }
        }
        for key in deviceKeys(for: deviceId) { defaults.removeObject(forKey: key) }
        if defaults == .standard {
            let commands = PairfoilService.shared.runCommandPlugin
            commands.objectWillChange.send()
            commands.sendConfig(toDevice: deviceId)
            DownloadFolder.shared.useSharedFolder(for: deviceId)
        }
        PairfoilLog("[Settings] Restored the defaults of a phone")
    }
}
