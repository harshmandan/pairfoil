//
//  PingPlugin.swift
//  Pairfoil
//

import Foundation
import UserNotifications

final class PingPlugin: PairfoilPlugin {
    let supportedPacketTypes = [PacketType.ping]

    init() {}

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        let message = packet.string(for: "message") ?? "Ping!"
        let deviceName = connection.peerDeviceInfo?.deviceName ?? "Device"

        let content = UNMutableNotificationContent()
        content.title = String(localized: "Ping from \(deviceName)")
        content.body = message
        content.sound = .default
        // Names its phone, so unpairing it can take the banner down.
        if let deviceId = connection.peerDeviceInfo?.deviceId { content.userInfo = ["deviceId": deviceId] }

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )

        // @Sendable: UserNotifications calls this on its own queue, not the main actor.

        UNUserNotificationCenter.current().add(request) { @Sendable error in
            if let error = error {
                PairfoilLog("[PingPlugin] Error delivering ping notification: \(error)")
            }
        }
    }

    func sendPing(to connection: DeviceConnection) {
        let packet = NetworkPacket(type: PacketType.ping, body: [:])
        connection.send(packet: packet)
    }
}
