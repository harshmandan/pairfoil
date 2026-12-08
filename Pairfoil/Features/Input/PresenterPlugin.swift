//
//  PresenterPlugin.swift
//  Pairfoil
//
//  Presentation remote laser pointer plugin.
//

import Foundation
import AppKit

final class PresenterPlugin: PairfoilPlugin {

    let supportedPacketTypes = [PacketType.presenter]

    private var xPos: CGFloat = 0.5
    private var yPos: CGFloat = 0.5

    init() {}

    /// Its state belongs to the device, not the connection, and is kept.
    func onConnectionReplaced(old: DeviceConnection, new: DeviceConnection) {}
    func onDisconnected(connection: DeviceConnection) {
        PresenterOverlayWindowController.shared.hide()
    }

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        if packet.bool(for: "stop") == true {
            xPos = 0.5
            yPos = 0.5
            PresenterOverlayWindowController.shared.hide()
            return
        }

        let dx = CGFloat(packet.double(for: "dx"))
        let dy = CGFloat(packet.double(for: "dy"))

        let screenSize = NSScreen.main?.frame.size ?? CGSize(width: 1920, height: 1080)
        let ratio = screenSize.width / max(screenSize.height, 1)
        xPos = min(max(xPos + dx, 0.0), 1.0)
        yPos = min(max(yPos + (dy * ratio), 0.0), 1.0)
        PresenterOverlayWindowController.shared.update(xPos: xPos, yPos: yPos)
    }
}
