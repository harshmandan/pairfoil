//
//  BatteryPlugin.swift
//  Pairfoil
//

import Foundation
import Combine

struct DeviceBatteryInfo: Sendable, Equatable {
    let currentCharge: Int // 0 - 100
    let isCharging: Bool
    let thresholdBatteryEvent: Int?

    init(currentCharge: Int, isCharging: Bool, thresholdBatteryEvent: Int? = nil) {
        self.currentCharge = currentCharge
        self.isCharging = isCharging
        self.thresholdBatteryEvent = thresholdBatteryEvent
    }
}

/// The phone's battery for the Mac, and this Mac's battery for the phone.
final class BatteryPlugin: ObservableObject, PairfoilPlugin {
    let supportedPacketTypes = [PacketType.battery]

    @Published private(set) var deviceBatteries: [String: DeviceBatteryInfo] = [:]

    private var lastSent: MacBatteryStatus?
    private let defaults: UserDefaults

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
