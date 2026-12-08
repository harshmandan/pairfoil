//
//  LockDevicePlugin.swift
//  Pairfoil
//

import Foundation

/// Locks the peer remotely with `kdeconnect.lock.request` (`setLocked: true`).
///
/// The peer answers with `kdeconnect.lock`, which is ignored: nothing shows
/// its lock state.
final class LockDevicePlugin: PairfoilPlugin, @unchecked Sendable {

    let supportedPacketTypes = [PacketType.lock]

    func onConnected(connection: DeviceConnection) {}

    func onConnectionReplaced(old: DeviceConnection, new: DeviceConnection) {}

    func onDisconnected(connection: DeviceConnection) {}

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {}

    /// Asks the peer to lock itself.
    func lock(connection: DeviceConnection) {
        let packet = NetworkPacket(type: PacketType.lockRequest, body: ["setLocked": true])
        connection.send(packet: packet)
        PairfoilLog("[LockDevicePlugin] Sent lock request")
    }
}
