//
//  PingPlugin.swift
//  Pairfoil
//

import Foundation

final class PingPlugin: PairfoilPlugin {
    let supportedPacketTypes = [PacketType.ping]

    init() {}

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        let message = packet.string(for: "message") ?? "Ping!"
        let deviceName = connection.peerDeviceInfo?.deviceName ?? "Device"

        Banner.post(title: String(localized: "Ping from \(deviceName)"), body: message,
                    deviceId: connection.peerDeviceInfo?.deviceId, sounds: true)
    }

    func sendPing(to connection: DeviceConnection) {
        let packet = NetworkPacket(type: PacketType.ping, body: [:])
        connection.send(packet: packet)
    }
}
