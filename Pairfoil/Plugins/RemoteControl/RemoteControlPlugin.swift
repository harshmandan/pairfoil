//
//  RemoteControlPlugin.swift
//  Pairfoil
//
//  Moves the phone's pointer from this Mac: KDE's remotecontrol
//  (plugins/remotecontrol), whose other end is KDE Connect's mouse receiver
//  on Android, an accessibility service the user turns on on the phone.
//  It only sends; the phone says nothing back, not even whether the
//  service is on.
//

import Foundation

final class RemoteControlPlugin: PairfoilPlugin {

    let supportedPacketTypes: [String] = []

    /// Never called: the plugin takes no packet types.
    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {}

    func send(_ command: PointerCommand, over connection: DeviceConnection) {
        connection.send(packet: command.packet)
    }
}
