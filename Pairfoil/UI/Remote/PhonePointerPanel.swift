//
//  PhonePointerPanel.swift
//  Pairfoil
//
//  The Phone Pointer popover: a trackpad that moves the phone's pointer,
//  as KDE's mousepad page does for its remotecontrol plugin
//  (app/qml/mousepad.qml). Only while you drag in it: it doesn't take over
//  the Mac's own mouse, which would need an event tap and more permissions
//  (KDE's shareinputdevices).
//

import AppKit
import SwiftUI

struct PhonePointerPanel: View {
    let device: DeviceViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pointer on \(device.name)")
                .font(.headline)

            TrackpadArea { device.sendPointer($0) }
                .frame(height: 200)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: Metrics.Radius.tile))
                .overlay {
                    Text("Drag to move · Click to tap · Hold to drag · Scroll to swipe")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                        .allowsHitTesting(false)
                }
                .accessibilityElement()
                .accessibilityLabel(Text("Trackpad for \(device.name)"))
                .accessibilityAddTraits(.allowsDirectInteraction)

            HStack(spacing: 8) {
                Button("Click") { device.sendPointer(.click(.single)) }
                Button("Middle Click") { device.sendPointer(.click(.middle)) }
                Button("Right Click") { device.sendPointer(.click(.right)) }
            }
            .controlSize(.large)
            .frame(maxWidth: .infinity)

            Text("Needs KDE Connect's mouse receiver on \(device.name): turn it on in the phone's Accessibility settings.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 360, alignment: .leading)
    }
}

/// Reads drags, clicks and scrolls in the panel and hands them on as
/// pointer commands. An AppKit view because SwiftUI has no scroll-wheel
/// events and no raw drag deltas.
private struct TrackpadArea: NSViewRepresentable {
    let send: (PointerCommand) -> Void

    func makeNSView(context: Context) -> TrackpadView {
        let view = TrackpadView()
        view.send = send
        return view
    }

    func updateNSView(_ view: TrackpadView, context: Context) {
        view.send = send
    }
}

final class TrackpadView: NSView {
    var send: (PointerCommand) -> Void = { _ in }

    private var accumulator = PointerAccumulator()
    /// How far this press has moved, in points: past a few, it's a drag,
    /// not a click.
    private var travelled = 0.0
    private var holdTimer: Timer?
    private var isHolding = false
    /// This press was a ⌃-click: it's been sent, and its drag and release
    /// aren't a tap.
    private var isRightPress = false
    private var isCursorFrozen = false

    /// KDE's press-and-hold, and the slop before a press counts as a move.
    private static let holdDelay: TimeInterval = 0.5
    private static let clickSlop = 3.0

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        // ⌃-click is a right click on a Mac.
        isRightPress = event.modifierFlags.contains(.control)
        if isRightPress {
            send(.click(.right))
            return
        }
        accumulator.reset()
        travelled = 0
        isHolding = false
        freezeCursor(true)
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: Self.holdDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.startHold() }
        }
    }

    private func startHold() {
        guard travelled <= Self.clickSlop else { return }
        isHolding = true
        send(.hold)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isRightPress else { return }
        travelled += abs(event.deltaX) + abs(event.deltaY)
        if travelled > Self.clickSlop, !isHolding { holdTimer?.invalidate() }
        // AppKit's deltas are y down, as the phone's are.
        if let move = accumulator.move(dx: event.deltaX, dy: event.deltaY) { send(move) }
    }

    override func mouseUp(with event: NSEvent) {
        guard !isRightPress else { return }
        holdTimer?.invalidate()
        freezeCursor(false)
        if isHolding {
            send(.release)
        } else if travelled <= Self.clickSlop {
            send(.click(.single))
        }
        isHolding = false
    }

    override func rightMouseDown(with event: NSEvent) {
        send(.click(.right))
    }

    override func otherMouseDown(with event: NSEvent) {
        switch event.buttonNumber {
        case 2: send(.click(.middle))
        case 3: send(.click(.back))
        case 4: send(.click(.forward))
        default: break
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if let scroll = accumulator.scroll(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
                                           precise: event.hasPreciseScrollingDeltas) {
            send(scroll)
        }
    }

    /// The Mac's pointer stays put while a drag drives the phone's, so it
    /// doesn't wander out of the panel and the panel feels like a trackpad.
    /// Deltas still arrive while it's frozen.
    private func freezeCursor(_ freeze: Bool) {
        guard freeze != isCursorFrozen else { return }
        isCursorFrozen = freeze
        CGAssociateMouseAndMouseCursorPosition(freeze ? 0 : 1)
        if freeze { NSCursor.hide() } else { NSCursor.unhide() }
    }

    /// A popover closed mid-drag sends no mouse-up; give the pointer back
    /// and let go of the phone's.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil else { return }
        holdTimer?.invalidate()
        if isHolding { send(.release) }
        isHolding = false
        freezeCursor(false)
    }
}

#if DEBUG
#Preview {
    PhonePointerPanel(device: .mockConnectedPhone())
}
#endif
