//
//  RemotePointerTests.swift
//  PairfoilTests
//
//  Moving the phone's pointer: the packets match KDE's remotecontrol, and
//  the Mac's fractional moves and scrolls add up to whole steps without
//  losing any.
//

import AppKit
import Foundation
import Testing
@testable import Pairfoil

struct RemotePointerTests {

    // MARK: - Packets

    @Test func moveCarriesDxAndDyAsMoveCursorDoes() {
        let packet = PointerCommand.move(dx: 5, dy: -3).packet
        #expect(packet.type == "kdeconnect.mousepad.request")
        #expect(packet.int(for: "dx") == 5)
        #expect(packet.int(for: "dy") == -3)
        #expect(Set(packet.body.keys) == ["dx", "dy"])
    }

    @Test func clicksAreOneFlag() {
        for click in PointerCommand.Click.allCases {
            let packet = PointerCommand.click(click).packet
            #expect(packet.body.count == 1)
            #expect(packet.bool(for: click.rawValue))
        }
        #expect(PointerCommand.click(.single).packet.bool(for: "singleclick"))
        #expect(PointerCommand.click(.right).packet.bool(for: "rightclick"))
        #expect(PointerCommand.click(.middle).packet.bool(for: "middleclick"))
        #expect(PointerCommand.hold.packet.bool(for: "singlehold"))
        #expect(PointerCommand.release.packet.bool(for: "singlerelease"))
    }

    @Test func scrollIsFlaggedWithItsDeltas() {
        let packet = PointerCommand.scroll(dx: 0, dy: 120).packet
        #expect(packet.bool(for: "scroll"))
        #expect(packet.int(for: "dx") == 0)
        #expect(packet.int(for: "dy") == 120)
    }

    // MARK: - Moving

    @Test func slowMovesAddUpInsteadOfVanishing() {
        var pointer = PointerAccumulator(gain: 1)
        #expect(pointer.move(dx: 0.4, dy: 0) == nil)
        #expect(pointer.move(dx: 0.4, dy: 0) == nil)
        // 1.2 in all: one pixel now, 0.2 kept.
        #expect(pointer.move(dx: 0.4, dy: 0) == .move(dx: 1, dy: 0))
        #expect(pointer.move(dx: 0.8, dy: 0) == .move(dx: 1, dy: 0))
    }

    @Test func gainScalesAndSignsAreKept() {
        var pointer = PointerAccumulator(gain: 2)
        #expect(pointer.move(dx: 3, dy: -2.5) == .move(dx: 6, dy: -5))
        #expect(pointer.move(dx: -0.3, dy: 0.3) == nil)
        #expect(pointer.move(dx: -0.3, dy: 0.3) == .move(dx: -1, dy: 1))
    }

    @Test func aNewDragStartsFromNothing() {
        var pointer = PointerAccumulator(gain: 1)
        _ = pointer.move(dx: 0.9, dy: 0.9)
        pointer.reset()
        #expect(pointer.move(dx: 0.5, dy: 0.5) == nil)
    }

    // MARK: - Scrolling

    @Test func wheelNotchesGoAsQtsAngleDelta() {
        var pointer = PointerAccumulator()
        #expect(pointer.scroll(dx: 0, dy: 1, precise: false) == .scroll(dx: 0, dy: 120))
        #expect(pointer.scroll(dx: 0, dy: -2, precise: false) == .scroll(dx: 0, dy: -240))
    }

    @Test func trackpadScrollsAreGatheredIntoNotches() {
        var pointer = PointerAccumulator()
        let perNotch = PointerAccumulator.pointsPerNotch
        #expect(pointer.scroll(dx: 0, dy: perNotch / 2, precise: true) == nil)
        #expect(pointer.scroll(dx: 0, dy: perNotch / 2, precise: true) == .scroll(dx: 0, dy: 120))
        #expect(pointer.scroll(dx: perNotch * 2.5, dy: 0, precise: true) == .scroll(dx: 240, dy: 0))
        // The half notch left over counts towards the next.
        #expect(pointer.scroll(dx: perNotch / 2, dy: 0, precise: true) == .scroll(dx: 120, dy: 0))
    }

    // MARK: - Switches

    @MainActor @Test func pointerAndKeyboardShareTheRequestType() {
        var device = PairedDevice(deviceId: "a1b2c3d4e5f60718293a4b5c6d7e8f90", deviceName: "Pixel",
                                  deviceType: .phone, certificateFingerprint: "AA")
        device[plugin: .remotekeyboard] = false
        #expect(PluginCatalog.capabilities(for: device).outgoing.contains(PacketType.mousepadRequest))
        device[plugin: .remotecontrol] = false
        #expect(!PluginCatalog.capabilities(for: device).outgoing.contains(PacketType.mousepadRequest))
        #expect(!PluginCatalog.allowsSending(PacketType.mousepadRequest, to: device))
    }

    // MARK: - Clicking in the panel

    /// ⌃-click was a right click and then, on release, a tap as well.
    @MainActor
    @Test func aControlClickIsOnlyARightClick() throws {
        let view = TrackpadView()
        var sent: [PointerCommand] = []
        view.send = { sent.append($0) }
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: .control, timestamp: 0, windowNumber: 0,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown))
        view.mouseUp(with: try event(.leftMouseUp))
        #expect(sent == [.click(.right)])
    }
}
