//
//  MousepadPlugin.swift
//  Pairfoil
//
//  Remote input plugin for touchpad, clicks, scrolling, and keyboard input.
//

import Foundation

final class MousepadPlugin: PairfoilPlugin, @unchecked Sendable {

    let supportedPacketTypes = [PacketType.mousepadRequest]

    func onConnected(connection: DeviceConnection) {
        // Announce that we support keyboard input
        let packet = NetworkPacket(
            type: PacketType.mousepadKeyboardstate,
            body: ["state": AnyCodable(true)]
        )
        connection.send(packet: packet)
        PairfoilLog("[MousepadPlugin] Sent keyboardstate {state: true} to \(connection.peerDeviceInfo?.deviceName ?? "device")")
    }

    func onDisconnected(connection: DeviceConnection) {}

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        guard packet.type == PacketType.mousepadRequest else { return }

        // Synthesize input event
        InputSynthesizer.shared.handlePacket(packet)

        // Send ack if requested
        if packet.bool(for: "sendAck") == true {
            let echo = NetworkPacket(
                type: PacketType.mousepadEcho,
                body: ["isAck": AnyCodable(true)]
            )
            connection.send(packet: echo)
        }
    }
}
