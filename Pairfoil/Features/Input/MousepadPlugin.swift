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

    // No `mousepad.echo` for `sendAck`: like KDE's own mousepad, which never
    // echoes. Only a remote keyboard on the far end answers with an echo, and
    // KDE's reader drops one without the key fields.
    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        InputSynthesizer.shared.handlePacket(packet)
    }
}
