//
//  PairfoilService+Forgetting.swift
//  Pairfoil
//
//  Unpairing forgets everything stored for the device. It runs from the
//  trust store's removals (see init), whichever way the pairing ended: on
//  this Mac, on the phone, or the phone asking to pair again.
//

import Combine
import Foundation
import UserNotifications

extension PairfoilService {
    /// Deletes everything kept about a device that is no longer paired: in
    /// memory, in the defaults and on disk, and its banners in Notification
    /// Center. Safe to repeat, leaves other devices alone, and a device that
    /// pairs again starts from nothing.
    func forgetDevice(_ deviceId: String) {
        PairfoilLog("[PairfoilService] Forgetting what's stored for \(deviceId)")
        for plugin in plugins {
            plugin.forget(deviceId: deviceId)
        }
        PhoneFilesController.shared.forget(deviceId, storage: storage)
        // Its camera roll's thumbnails and fetched photos. Removed here as
        // well as by Recent Photos, which knows only the app's own storage.
        RecentPhotos.shared.forget(deviceId)
        PhotoCache(root: storage.recentPhotosRoot, deviceId: deviceId).clear()
        // Decoded pictures from the phone (contact photos, album art,
        // thumbnails) held in memory: the caches can't be searched by phone,
        // so all of it goes and other phones' are decoded again.
        ImageCache.removeAll()
        ThumbnailImages.removeAll()
        udpDiscovery.forgetHosts(of: deviceId)
        lastVerifiedEndpoints[deviceId] = nil
        // Still on the list of nearby phones: needed to pair with it again,
        // and dropped with it (pruneDiscoveredDevices).
        if !discoveredDevices.contains(where: { $0.deviceId == deviceId }) { discoveredDeviceEndpoints[deviceId] = nil }
        AwayLock.shared.forget(deviceId)
        outgoingPairingKeys[deviceId] = nil
        warnedMismatches.remove(deviceId)
        Self.removeStoredDefaults(of: deviceId, in: storage.defaults)
        removeBanners(of: deviceId)
        deviceForgotten.send(deviceId)
    }

    /// The defaults kept for a device that no plugin owns. Keys named after
    /// the device (the phone drive's method, ADB address and pinned SFTP host
    /// key, the last battery charge, and any added later) are found by name,
    /// so a new one can't be missed. Values that list several devices lose
    /// only this one's entries.
    nonisolated static func removeStoredDefaults(of deviceId: String, in defaults: UserDefaults) {
        guard !deviceId.isEmpty else { return }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("pairfoil_") && key.hasSuffix("_\(deviceId)") {
            defaults.removeObject(forKey: key)
        }

        // SIM names, as "deviceId/subId": name.
        if let json = defaults.string(forKey: SIMNames.key),
           var names = try? JSONDecoder().decode([String: String].self, from: Data(json.utf8)) {
            let before = names.count
            names = names.filter { !$0.key.hasPrefix("\(deviceId)/") }
            if names.count != before, let data = try? JSONEncoder().encode(names) {
                defaults.set(String(decoding: data, as: UTF8.self), forKey: SIMNames.key)
            }
        }

        // Devices folded in the sidebar, comma separated.
        if let folded = defaults.string(forKey: foldedDevicesKey) {
            let kept = folded.split(separator: ",").map(String.init).filter { $0 != deviceId }
            if kept.joined(separator: ",") != folded {
                defaults.set(kept.joined(separator: ","), forKey: foldedDevicesKey)
            }
        }
    }

    /// The sidebar's folded devices (MainWindowView).
    nonisolated static let foldedDevicesKey = "pairfoil_folded_devices"

    /// Takes down the device's banners, shown or waiting: its mirrored
    /// notifications, calls and texts, pings, shared files and links, and
    /// its pairing request. They can hold what the phone showed.
    func removeBanners(of deviceId: String) {
        // @Sendable: UserNotifications calls this on its own queue, not the main actor.
        UNUserNotificationCenter.current().getDeliveredNotifications { @Sendable delivered in
            let identifiers = delivered
                .filter { Self.isBanner($0.request.identifier, userInfo: $0.request.content.userInfo, from: deviceId) }
                .map(\.request.identifier)
            if !identifiers.isEmpty {
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
            }
        }
        // @Sendable: UserNotifications calls this on its own queue, not the main actor.
        UNUserNotificationCenter.current().getPendingNotificationRequests { @Sendable pending in
            let identifiers = pending
                .filter { Self.isBanner($0.identifier, userInfo: $0.content.userInfo, from: deviceId) }
                .map(\.identifier)
            if !identifiers.isEmpty {
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
            }
        }
    }

    /// Whether a banner came from the device: it names the device in its
    /// `userInfo`, or its identifier is one made for the device.
    nonisolated static func isBanner(_ identifier: String, userInfo: [AnyHashable: Any], from deviceId: String) -> Bool {
        guard !deviceId.isEmpty else { return false }
        if userInfo["deviceId"] as? String == deviceId { return true }
        if identifier == "kde_pair_\(deviceId)" || identifier == "kde_mismatch_\(deviceId)" { return true }
        return identifier.hasPrefix(NotificationPlugin.identifier(deviceId: deviceId, id: ""))
            || identifier.hasPrefix("pairfoil-telephony-\(deviceId)-")
    }
}
