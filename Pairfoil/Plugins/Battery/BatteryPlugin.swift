//
//  BatteryPlugin.swift
//  Pairfoil
//

import Foundation
import Combine
import UserNotifications

nonisolated struct DeviceBatteryInfo: Sendable, Equatable {
    let currentCharge: Int // 0 - 100
    let isCharging: Bool
    let thresholdBatteryEvent: Int?

    init(currentCharge: Int, isCharging: Bool, thresholdBatteryEvent: Int? = nil) {
        self.currentCharge = currentCharge
        self.isCharging = isCharging
        self.thresholdBatteryEvent = thresholdBatteryEvent
    }
}

/// Decides when the phone's low battery deserves a banner. The phone marks
/// its reports "low" (thresholdEvent 1) and repeats its last report each
/// time it reconnects, so a banner per packet would nag: one is shown when
/// the battery becomes low, and another only after it has been on the
/// charger or reported not low in between.
nonisolated struct LowBatteryAlerts: Sendable {
    /// KDE Connect's ThresholdBatteryLow.
    static let lowThreshold = 1

    private var warned: Set<String> = []

    /// Whether this report should show the banner, remembering that it did.
    mutating func shouldAlert(deviceId: String, info: DeviceBatteryInfo) -> Bool {
        // Desktop KDE's rule: reported low, and not already on the charger.
        let isLow = info.thresholdBatteryEvent == Self.lowThreshold && !info.isCharging
        guard isLow else {
            warned.remove(deviceId)
            return false
        }
        return warned.insert(deviceId).inserted
    }

    mutating func forget(deviceId: String) { warned.remove(deviceId) }
}

/// The phone's battery for the Mac, and this Mac's battery for the phone.
final class BatteryPlugin: ObservableObject, PairfoilPlugin {
    let supportedPacketTypes = [PacketType.battery]

    @Published private(set) var deviceBatteries: [String: DeviceBatteryInfo] = [:]

    private var lastSent: MacBatteryStatus?
    private let defaults: UserDefaults
    private var lowAlerts = LowBatteryAlerts()

    /// Settings › General › "Warn when your phone's battery is low". On by
    /// default, as in desktop KDE Connect.
    static let lowBatteryAlertsKey = "pairfoil_low_battery_alerts"
    /// Shows the banner; tests replace it to see what would be shown.
    var postLowBattery: @MainActor (_ deviceId: String, _ deviceName: String, _ charge: Int) -> Void = BatteryPlugin.postLowBatteryBanner

    /// Tests pass their own `defaults` so they never touch the saved charges.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        MacBattery.observe { [weak self] in self?.reportMacBattery() }
    }

    func onConnected(connection: DeviceConnection) {
        // Like desktop KDE Connect: the current charge as soon as the phone connects.
        if let packet = Self.packet(MacBattery.status()) { connection.send(packet: packet) }
        // The phone reports its battery when it changes, not when it
        // reconnects, so until it does, show what it last said.
        if let id = connection.peerDeviceInfo?.deviceId, let saved = saved(for: id), deviceBatteries[id] == nil {
            deviceBatteries[id] = saved
        }
    }

    static func key(_ deviceId: String) -> String { "pairfoil_battery_\(deviceId)" }

    private func saved(for deviceId: String) -> DeviceBatteryInfo? {
        guard let values = defaults.dictionary(forKey: Self.key(deviceId)),
              let charge = values["charge"] as? Int, (0...100).contains(charge) else { return nil }
        return DeviceBatteryInfo(currentCharge: charge, isCharging: values["charging"] as? Bool ?? false)
    }

    func onDisconnected(connection: DeviceConnection) {
        if let id = connection.peerDeviceInfo?.deviceId {
            // Deferred a turn, so a reconnect already queued behind this
            // disconnect keeps the battery on screen.
            DispatchQueue.main.async {
                if !PairfoilService.shared.isDeviceConnected(deviceId: id) {
                    self.deviceBatteries.removeValue(forKey: id)
                }
            }
        }
    }

    /// The device was unpaired: its last charge isn't kept.
    func forget(deviceId: String) {
        lowAlerts.forget(deviceId: deviceId)
        deviceBatteries.removeValue(forKey: deviceId)
        defaults.removeObject(forKey: Self.key(deviceId))
    }

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId else {
            return
        }

        let charge = packet.int(for: "currentCharge", default: -1)
        let isCharging = packet.bool(for: "isCharging", default: false)
        let threshold = packet.int(for: "thresholdEvent", default: 0)

        guard charge >= 0 else { return }

        let info = DeviceBatteryInfo(
            currentCharge: charge,
            isCharging: isCharging,
            thresholdBatteryEvent: threshold
        )

        defaults.set(["charge": charge, "charging": isCharging], forKey: Self.key(deviceId))
        if deviceBatteries[deviceId] != info { deviceBatteries[deviceId] = info }

        // Tracked with the setting off too, so turning it on doesn't warn
        // about a battery that went low an hour ago.
        if lowAlerts.shouldAlert(deviceId: deviceId, info: info), lowBatteryAlertsEnabled {
            postLowBattery(deviceId, connection.peerDeviceInfo?.deviceName ?? "Phone", charge)
        }
    }

    private var lowBatteryAlertsEnabled: Bool {
        defaults.object(forKey: Self.lowBatteryAlertsKey) as? Bool ?? true
    }

    private static func postLowBatteryBanner(deviceId: String, deviceName: String, charge: Int) {
        PairfoilLog("[Battery] \(deviceName) battery low: \(charge)%")
        let content = UNMutableNotificationContent()
        content.title = String(localized: "\(deviceName): Battery Low")
        content.body = String(localized: "Battery at \(charge)%")
        content.sound = .default
        // Names its phone, so unpairing it can take the banner down.
        content.userInfo = ["deviceId": deviceId]
        // One per phone: a newer warning replaces the last instead of piling up.
        let request = UNNotificationRequest(identifier: "pairfoil-battery-low-\(deviceId)", content: content, trigger: nil)
        // @Sendable: UserNotifications calls this on its own queue, not the main actor.
        UNUserNotificationCenter.current().add(request) { @Sendable error in
            if let error { PairfoilLog("[Battery] Couldn't show the low-battery warning: \(error)") }
        }
    }

    // MARK: - This Mac

    /// Tells every connected phone about this Mac's battery, when it changed.
    private func reportMacBattery() {
        guard let status = MacBattery.status() else { return }
        guard status != lastSent, let packet = Self.packet(status) else { return }
        lastSent = status
        PairfoilLog("[Battery] This Mac: \(status.charge)%\(status.isCharging ? ", plugged in" : "")")
        for connection in PairfoilService.shared.pluginConnections(for: .battery) { connection.send(packet: packet) }
    }

    /// Nothing on a Mac without a battery, as desktop KDE Connect does.
    private static func packet(_ status: MacBatteryStatus?) -> NetworkPacket? {
        guard let status else { return nil }
        return NetworkPacket(type: PacketType.battery, body: [
            "currentCharge": status.charge,
            "isCharging": status.isCharging,
            "batteryQuantity": status.batteryCount,
            "thresholdEvent": status.isLow ? 1 : 0,
        ])
    }
}
