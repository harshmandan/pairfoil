//
//  RemoteKeyboardPlugin.swift
//  Pairfoil
//
//  Types on the phone from this Mac: KDE's remotekeyboard
//  (plugins/remotekeyboard), whose other end is the KDE Connect keyboard on
//  Android, an input method the user picks on the phone. The phone says
//  when that keyboard is up (`mousepad.keyboardstate`) and echoes each key
//  it typed (`mousepad.echo`).
//

import Combine
import Foundation

final class RemoteKeyboardPlugin: PairfoilPlugin, ObservableObject {

    let supportedPacketTypes = [PacketType.mousepadKeyboardstate, PacketType.mousepadEcho]

    /// Whether the phone's KDE Connect keyboard is showing, by device. Typing
    /// is only offered while it is: with any other keyboard up the phone
    /// drops the keys without a word.
    @Published private(set) var keyboardActive: [String: Bool] = [:]
    /// What the phone echoed back, by device.
    @Published private(set) var echoes: [String: RemoteKeyboardEcho] = [:]

    func isKeyboardActive(on deviceId: String) -> Bool { keyboardActive[deviceId] ?? false }

    // Nothing is reset on connect: the phone may say its keyboard is up
    // before the plugin hears the connection started.

    func onDisconnected(connection: DeviceConnection) {
        guard let id = connection.peerDeviceInfo?.deviceId else { return }
        keyboardActive[id] = nil
        echoes[id] = nil
    }

    /// The phone keeps its keyboard up across a reconnect, so the state stays.
    func onConnectionReplaced(old: DeviceConnection, new: DeviceConnection) {}

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        guard let id = connection.peerDeviceInfo?.deviceId else { return }
        receive(packet, from: id)
    }

    /// The packet's effect, by device ID, so tests need no connection.
    func receive(_ packet: NetworkPacket, from deviceId: String) {
        switch packet.type {
        case PacketType.mousepadKeyboardstate:
            let active = packet.bool(for: "state")
            if isKeyboardActive(on: deviceId) != active { keyboardActive[deviceId] = active }
            // A keyboard that went away took its text box with it.
            if !active { echoes[deviceId] = nil }
        case PacketType.mousepadEcho:
            guard let key = RemoteKey(echo: packet) else {
                PairfoilLog("[RemoteKeyboardPlugin] Dropping an echo without isAck and key")
                return
            }
            var echo = echoes[deviceId] ?? RemoteKeyboardEcho()
            echo.apply(key)
            echoes[deviceId] = echo
        default:
            break
        }
    }

    /// The packets for the keys, or none while the phone's keyboard isn't up.
    func packets(for keys: [RemoteKey], to deviceId: String) -> [NetworkPacket] {
        guard isKeyboardActive(on: deviceId) else { return [] }
        return keys.map { $0.packet(sendAck: true) }
    }

    func send(_ keys: [RemoteKey], to deviceId: String, over connection: DeviceConnection) {
        for packet in packets(for: keys, to: deviceId) {
            connection.send(packet: packet)
        }
    }

    func forget(deviceId: String) {
        keyboardActive[deviceId] = nil
        echoes[deviceId] = nil
    }
}
