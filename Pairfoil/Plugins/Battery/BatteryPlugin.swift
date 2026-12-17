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

/// Decides when a charging phone has reached the level the user asked to
/// hear about. Only a crossing counts: a report below the level followed by
/// one at or above it while plugged in. So plugging in at 90%, or the phone
/// repeating its last report when it reconnects, says nothing, and once it
/// has alerted it stays quiet until the charge is below the level again.
/// Unplugging and replugging below the level re-arms it the same way.
nonisolated struct ChargeAlerts: Sendable {
    /// The last report from each phone since it connected.
    private var previous: [String: DeviceBatteryInfo] = [:]

    /// Whether this report crossed `level`, remembering it either way.
    mutating func shouldAlert(deviceId: String, info: DeviceBatteryInfo, level: Int) -> Bool {
        let last = previous.updateValue(info, forKey: deviceId)
        guard info.isCharging, info.currentCharge >= level, let last else { return false }
        return last.currentCharge < level
    }

    /// The phone left. What it reports when it's back starts afresh, so a
    /// phone that comes back above the level isn't announced as if it had
    /// just got there.
    mutating func disconnected(deviceId: String) { previous.removeValue(forKey: deviceId) }

    mutating func forget(deviceId: String) { previous.removeValue(forKey: deviceId) }
}

/// The phone's battery for the Mac, and this Mac's battery for the phone.
final class BatteryPlugin: ObservableObject, PairfoilPlugin {
    let supportedPacketTypes = [PacketType.battery]

    @Published private(set) var deviceBatteries: [String: DeviceBatteryInfo] = [:]

    private var lastSent: MacBatteryStatus?
    private let defaults: UserDefaults
    private var lowAlerts = LowBatteryAlerts()
    private var chargeAlerts = ChargeAlerts()

    /// Settings › General › "Warn when your phone's battery is low". On by
    /// default, as in desktop KDE Connect.
    static let lowBatteryAlertsKey = "pairfoil_low_battery_alerts"
    /// Settings › General › "Alert me when my phone reaches … while charging".
    /// Off by default; once on, every paired phone is watched.
    static let chargeAlertKey = "pairfoil_charge_alert"
    /// The level for that alert, 50–100 in steps of 5. 80 by default: the
    /// level many people stop charging at to spare the battery.
    static let chargeAlertLevelKey = "pairfoil_charge_alert_level"
    nonisolated static let defaultChargeAlertLevel = 80
    nonisolated static let chargeAlertLevels = 50...100
    nonisolated static let chargeAlertStep = 5

    /// Shows the banner; tests replace it to see what would be shown.
    var postLowBattery: @MainActor (_ deviceId: String, _ deviceName: String, _ charge: Int) -> Void = BatteryPlugin.postLowBatteryBanner
    /// Shows the charged banner; tests replace it too.
    var postCharged: @MainActor (_ deviceId: String, _ deviceName: String, _ level: Int) -> Void = BatteryPlugin.postChargedBanner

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
                    self.chargeAlerts.disconnected(deviceId: id)
                }
            }
        }
    }

    /// The device was unpaired: its last charge isn't kept.
    func forget(deviceId: String) {
        lowAlerts.forget(deviceId: deviceId)
        chargeAlerts.forget(deviceId: deviceId)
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
        receive(info, deviceId: deviceId, deviceName: connection.peerDeviceInfo?.deviceName ?? "Phone")
    }

    /// A battery report, once parsed. Separate so tests can feed reports
    /// without a connection.
    func receive(_ info: DeviceBatteryInfo, deviceId: String, deviceName: String) {
        let charge = info.currentCharge
        // Only a change is saved: each write wakes everything watching the
        // defaults, and phones repeat the same report.
        let saved: [String: Any] = ["charge": charge, "charging": info.isCharging]
        let previous = defaults.dictionary(forKey: Self.key(deviceId))
        if previous?["charge"] as? Int != charge || previous?["charging"] as? Bool != info.isCharging {
            defaults.set(saved, forKey: Self.key(deviceId))
        }
        if deviceBatteries[deviceId] != info { deviceBatteries[deviceId] = info }

        // Tracked with the setting off or Pairfoil paused too, so turning it
        // on or resuming doesn't warn about a battery that went low an hour ago.
        let isPaused = PauseState.isPaused(in: defaults)
        if lowAlerts.shouldAlert(deviceId: deviceId, info: info), lowBatteryAlertsEnabled, !isPaused {
            postLowBattery(deviceId, deviceName, charge)
        }
        // Also tracked with the setting off, for the same reason.
        let level = chargeAlertLevel
        if chargeAlerts.shouldAlert(deviceId: deviceId, info: info, level: level), chargeAlertEnabled, !isPaused {
            postCharged(deviceId, deviceName, level)
        }
    }

    private var lowBatteryAlertsEnabled: Bool {
        defaults.object(forKey: Self.lowBatteryAlertsKey) as? Bool ?? true
    }

    private var chargeAlertEnabled: Bool { defaults.bool(forKey: Self.chargeAlertKey) }

    /// The saved level, kept to the steps Settings offers in case the
    /// defaults were edited by hand.
    private var chargeAlertLevel: Int {
        Self.clampedChargeLevel(defaults.object(forKey: Self.chargeAlertLevelKey) as? Int ?? Self.defaultChargeAlertLevel)
    }

    nonisolated static func clampedChargeLevel(_ level: Int) -> Int {
        let stepped = (level + chargeAlertStep / 2) / chargeAlertStep * chargeAlertStep
        return min(max(stepped, chargeAlertLevels.lowerBound), chargeAlertLevels.upperBound)
    }

    /// "Pixel 9 Pro is charged to 80%", or "fully charged" at 100%.
    nonisolated static func chargedText(deviceName: String, level: Int) -> String {
        level >= 100
            ? String(localized: "\(deviceName) is fully charged")
            : String(localized: "\(deviceName) is charged to \(level)%")
    }

    private static func postChargedBanner(deviceId: String, deviceName: String, level: Int) {
        PairfoilLog("[Battery] \(deviceName) charged to \(level)%")
        let content = UNMutableNotificationContent()
        content.title = chargedText(deviceName: deviceName, level: level)
        content.body = level >= 100
            ? String(localized: "You can unplug it.")
            : String(localized: "It's still charging.")
        content.sound = .default
        // Names its phone, so unpairing it can take the banner down.
        content.userInfo = ["deviceId": deviceId]
        // One per phone: a later charge replaces the last instead of piling up.
        let request = UNNotificationRequest(identifier: "pairfoil-battery-charged-\(deviceId)", content: content, trigger: nil)
        // @Sendable: UserNotifications calls this on its own queue, not the main actor.
        UNUserNotificationCenter.current().add(request) { @Sendable error in
            if let error { PairfoilLog("[Battery] Couldn't show the charged alert: \(error)") }
        }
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
