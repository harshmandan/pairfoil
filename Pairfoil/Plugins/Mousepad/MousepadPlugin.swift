//
//  MousepadPlugin.swift
//  Pairfoil
//
//  Remote input plugin for touchpad, clicks, scrolling, and keyboard input.
//

import Foundation

final class MousepadPlugin: PairfoilPlugin {

    let supportedPacketTypes = [PacketType.mousepadRequest]

    init() {
        // Shortcuts from the phone need the layout's key codes, which can
        // only be read on the main thread.
        KeyboardLayoutMap.shared.start()
    }

    func onConnected(connection: DeviceConnection) {
        // Announce that we support keyboard input
        let packet = NetworkPacket(
            type: PacketType.mousepadKeyboardstate,
            body: ["state": true]
        )
        connection.send(packet: packet)
        PairfoilLog("[MousepadPlugin] Sent keyboardstate {state: true} to \(connection.peerDeviceInfo?.deviceName ?? "device")")
    }

    /// Also called when Remote Input is switched off for the phone.
    func onDisconnected(connection: DeviceConnection) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId else { return }
        InputSynthesizer.shared.letGo(deviceId)
    }

    /// The same phone carries on, perhaps in the middle of a drag.
    func onConnectionReplaced(old: DeviceConnection, new: DeviceConnection) {
        onConnected(connection: new)
    }

    // No `mousepad.echo` for `sendAck`: like KDE's own mousepad, which never
    // echoes. Only a remote keyboard on the far end answers with an echo, and
    // KDE's reader drops one without the key fields.
    // PairfoilService sends these packets straight to the input queue, so
    // this runs only if something calls the plugin directly.
    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        InputSynthesizer.shared.enqueue(packet, from: connection.peerDeviceInfo?.deviceId)
    }
}
