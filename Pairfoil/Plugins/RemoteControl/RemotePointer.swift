//
//  RemotePointer.swift
//  Pairfoil
//
//  What moving and clicking in the Phone Pointer panel sends: KDE's
//  remotecontrol packets (plugins/remotecontrol, app/qml/mousepad.qml),
//  which KDE Connect's mouse receiver on Android turns into the phone's
//  pointer. Kept apart from the plugin and the view so it can be tested.
//

import Foundation

nonisolated enum PointerCommand: Equatable, Sendable {
    case move(dx: Int, dy: Int)
    case click(Click)
    /// Press and hold, to drag on the phone until `release`.
    case hold
    case release
    case scroll(dx: Int, dy: Int)

    /// The click fields mousereceiver reads, each sent as `true`.
    enum Click: String, CaseIterable, Sendable {
        case single = "singleclick"
        case double = "doubleclick"
        case middle = "middleclick"
        case right = "rightclick"
        case back = "backclick"
        case forward = "forwardclick"
    }

    /// The `kdeconnect.mousepad.request` KDE's remotecontrol sends:
    /// moveCursor's dx and dy, or sendCommand's one flag.
    var packet: NetworkPacket {
        let body: [String: Any] = switch self {
        case .move(let dx, let dy): ["dx": dx, "dy": dy]
        case .click(let click): [click.rawValue: true]
        case .hold: ["singlehold": true]
        case .release: ["singlerelease": true]
        case .scroll(let dx, let dy): ["scroll": true, "dx": dx, "dy": dy]
        }
        return NetworkPacket(type: PacketType.mousepadRequest, body: body)
    }
}

/// Turns the Mac's fractional pointer and scroll movement into the whole
/// steps the packets carry, keeping what's left over for the next event so
/// slow movement isn't lost to rounding.
nonisolated struct PointerAccumulator: Sendable {
    /// Phone pixels per Mac point. A phone screen packs about three times
    /// the pixels into the same width, so one-to-one feels sluggish.
    var gain = 2.0

    /// What one notch of a mouse wheel sends: Qt's angle delta, which KDE's
    /// mousepad page sends as it is.
    static let notch = 120.0
    /// Trackpad points per notch. A trackpad reports a stream of small
    /// precise deltas; each scroll packet is a swipe on the phone, so they
    /// are gathered into notches rather than sent one by one.
    static let pointsPerNotch = 12.0

    private var moveRest = (x: 0.0, y: 0.0)
    private var scrollRest = (x: 0.0, y: 0.0)

    init(gain: Double = 2.0) { self.gain = gain }

    /// A move by the Mac's delta, y down, or nil while it adds up to less
    /// than a pixel.
    mutating func move(dx: Double, dy: Double) -> PointerCommand? {
        moveRest.x += dx * gain
        moveRest.y += dy * gain
        let x = Int(moveRest.x.rounded(.towardZero))
        let y = Int(moveRest.y.rounded(.towardZero))
        guard x != 0 || y != 0 else { return nil }
        moveRest.x -= Double(x)
        moveRest.y -= Double(y)
        return .move(dx: x, dy: y)
    }

    /// A scroll by the Mac's wheel delta, positive up and left as AppKit
    /// and Qt both give it. `precise` is a trackpad's or Magic Mouse's
    /// deltas in points; otherwise they're wheel lines. Nil until a whole
    /// notch has built up.
    mutating func scroll(dx: Double, dy: Double, precise: Bool) -> PointerCommand? {
        let scale = precise ? Self.notch / Self.pointsPerNotch : Self.notch
        scrollRest.x += dx * scale
        scrollRest.y += dy * scale
        let x = Int((scrollRest.x / Self.notch).rounded(.towardZero)) * Int(Self.notch)
        let y = Int((scrollRest.y / Self.notch).rounded(.towardZero)) * Int(Self.notch)
        guard x != 0 || y != 0 else { return nil }
        scrollRest.x -= Double(x)
        scrollRest.y -= Double(y)
        return .scroll(dx: x, dy: y)
    }

    /// Forgets what was left over, as when a new drag starts.
    mutating func reset() {
        moveRest = (0, 0)
        scrollRest = (0, 0)
    }
}
