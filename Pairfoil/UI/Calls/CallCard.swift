//
//  CallCard.swift
//  Pairfoil
//
//  Incoming calls in a floating card at the top right instead of a banner,
//  the way an iPhone's calls show up on a Mac. It stays while the phone
//  rings, shrinks to an "on call" pill with a timer once the call is
//  answered, and goes away when the call ends. A missed call is left to the
//  usual notification, so it stays in Notification Center.
//
//  KDE Connect can't answer or decline a call from the computer, only ask
//  the phone to silence its ringer, so the card offers Silence and Dismiss.
//

import AppKit
import SwiftUI

/// What TelephonyPlugin tells the card, so tests can stand in for it
/// without opening a panel.
@MainActor
protocol CallCardShowing: AnyObject {
    func ringing(deviceId: String, caller: CallCard.Caller)
    func talking(deviceId: String, caller: CallCard.Caller)
    func ended(deviceId: String)
    func missed(deviceId: String)
}

@MainActor
final class CallCard: CallCardShowing {
    static let shared = CallCard()

    /// Settings › General › Calls & Media › "Show calls in a floating card". On by default.
    nonisolated static let settingKey = "pairfoil_call_card"

    nonisolated static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true
    }

    struct Caller {
        /// The contact's name, else the number, else "Unknown number".
        var name: String
        var isContact: Bool
        /// Shown under a contact's name.
        var number: String?
        /// The photo as the phone sent it, decoded at the size it's drawn:
        /// a contact photo can be far larger than the 46-point avatar.
        var photo: Data?
        var deviceName: String
    }

    enum Phase {
        case ringing(silenced: Bool)
        case onCall(since: Date)
    }

    private var deviceId: String?
    private var caller: Caller?
    private var phase: Phase?
    /// Dismissed by hand: stays hidden until this call is over.
    private var isDismissed = false
    private var closeTask: Task<Void, Never>?

    private var panel: CallCardPanel?
    private var hosting: NSHostingView<CallCardView>?
    /// Where the user dragged the card, as its top-right corner. The card
    /// stays there when it changes size, rather than jumping back to the
    /// corner of the screen when the call is answered.
    private var userAnchor: NSPoint?
    private var observers: [NSObjectProtocol] = []
    /// Where the card belongs, wherever a slide or a swipe has it now.
    private var restFrame = NSRect.zero
    private var gesture = CardSwipe()
    /// How far two fingers have the card to the right; nil between swipes.
    private var swipeOffset: CGFloat?

    // MARK: - Events from the phone

    func ringing(deviceId: String, caller: Caller) {
        closeTask?.cancel()
        if self.deviceId != deviceId { isDismissed = false }
        var isNewRing = self.deviceId != deviceId
        if case .ringing = phase {} else { isNewRing = true }
        self.deviceId = deviceId
        self.caller = caller
        phase = .ringing(silenced: false)
        update()
        if isNewRing, !isDismissed { announce(caller) }
    }

    /// Answered, or an outgoing call under way.
    func talking(deviceId: String, caller: Caller) {
        closeTask?.cancel()
        if self.deviceId != deviceId { isDismissed = false }
        self.deviceId = deviceId
        self.caller = caller
        if case .onCall = phase {} else { phase = .onCall(since: .now) }
        update()
    }

    /// The phone stopped ringing or hung up.
    func ended(deviceId: String) {
        guard deviceId == self.deviceId else { return }
        // An answered call stops ringing just before "talking" arrives, and a
        // missed one just before "missedCall"; waiting a moment keeps the card
        // from closing and reopening in between.
        closeTask?.cancel()
        closeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.close() }
        }
    }

    func missed(deviceId: String) {
        guard deviceId == self.deviceId else { return }
        close()
    }

    // MARK: - Buttons

    private func silence() {
        guard let deviceId, case .ringing(silenced: false) = phase else { return }
        TelephonyPlugin.muteRinger(deviceId: deviceId)
        phase = .ringing(silenced: true)
        update()
    }

    private func dismiss() {
        isDismissed = true
        hidePanel()
    }

    // MARK: - Swipe

    /// Two fingers to the right dismiss the card, as the menu's cards. The
    /// window itself follows the fingers. `point` is in its coordinates.
    func swipe(_ sample: CardSwipe.Sample, at point: NSPoint) {
        guard let panel else { return }
        let card = NSRect(origin: .zero, size: panel.frame.size)
            .insetBy(dx: CallCardView.shadowRoom, dy: CallCardView.shadowRoom)
        switch gesture.take(sample, canSwipe: card.contains(point)) {
        case .pass, .hold, .swallow:
            break
        case .move(let offset):
            swipeOffset = offset
            // Through the animator, so it takes over from a slide that's
            // still running instead of fighting it.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                panel.animator().setFrame(restFrame.offsetBy(dx: offset, dy: 0), display: true)
            }
        case .settle:
            swipeOffset = nil
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.reduceMotion ? 0 : 0.25
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(restFrame, display: true)
            }
        case .dismiss(let velocity):
            isDismissed = true
            hidePanel(velocity: velocity)
        }
    }

    // MARK: - Panel

    private func close() {
        closeTask?.cancel()
        closeTask = nil
        deviceId = nil
        caller = nil
        phase = nil
        isDismissed = false
        hidePanel()
    }

    /// The card is a panel that never takes focus, so VoiceOver wouldn't
    /// otherwise notice it: the call is said out loud as it starts ringing.
    /// Once, not again when the phone repeats the ring with more details.
    private func announce(_ caller: Caller) {
        let text = String(localized: "Incoming call from \(caller.name) on \(caller.deviceName)",
                          comment: "VoiceOver announcement when the call card appears")
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    private func update() {
        guard let caller, let phase, !isDismissed else {
            PairfoilLog("[CallCard] Not shown: \(isDismissed ? "dismissed for this call" : "no call")")
            return
        }
        let view = CallCardView(
            caller: caller, phase: phase,
            silence: { [weak self] in self?.silence() },
            dismiss: { [weak self] in self?.dismiss() }
        )
        if let hosting, let panel {
            hosting.rootView = view
            place(panel, size: hosting.fittingSize, animated: true)
        } else {
            showPanel(view)
        }
    }

    private func showPanel(_ view: CallCardView) {
        PairfoilLog("[CallCard] Showing")
        let hosting = FirstClickHostingView(rootView: view)
        let panel = CallCardPanel(
            contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The glass draws its own edge; a window shadow put a black line
        // around it in Dark Mode. The material on macOS 15 still needs one.
        if #available(macOS 26.0, *) {
            panel.hasShadow = false
        } else {
            panel.hasShadow = true
        }
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.contentView = hosting
        panel.onScroll = { [weak self] event in
            self?.swipe(CardSwipe.Sample(event), at: event.locationInWindow)
        }
        gesture = CardSwipe()
        swipeOffset = nil
        self.panel = panel
        self.hosting = hosting
        userAnchor = nil
        observe(panel)

        // Slides in from the screen's right edge, like a notification.
        place(panel, size: hosting.fittingSize, animated: false)
        let target = panel.frame
        if Self.reduceMotion {
            panel.orderFrontRegardless()
            return
        }
        let start = Self.offEdge(target)
        // Only the short move beside another display needs a fade.
        panel.alphaValue = start.minX - target.minX <= Self.nudge ? 0 : 1
        panel.setFrame(start, display: false)
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.55
            // Quick at first, then a soft stop.
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.7, 0.3, 1)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(target, display: true)
        }
    }

    /// `velocity`: how fast a swipe let go of the card, which goes on at
    /// about that speed.
    private func hidePanel(velocity: CGFloat? = nil) {
        guard let panel else { return }
        PairfoilLog("[CallCard] Hiding")
        // Back out the way it came; a card dragged elsewhere just fades.
        var exit = userAnchor == nil ? Self.offEdge(restFrame) : restFrame
        let fades = exit.minX - restFrame.minX <= Self.nudge
        // Never back against the swipe.
        if velocity != nil, fades { exit = panel.frame.offsetBy(dx: Self.nudge, dy: 0) }
        let distance = exit.minX - panel.frame.minX
        self.panel = nil
        hosting = nil
        userAnchor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if Self.reduceMotion {
            panel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            if let velocity {
                context.duration = min(max(distance / max(velocity, 1), 0.12), 0.25)
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            } else {
                context.duration = 0.3
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            }
            if fades { panel.animator().alphaValue = 0 }
            panel.animator().setFrame(exit, display: true)
        } completionHandler: {
            // AppKit runs the completion handler on the main thread, but the
            // SDK declares it as a plain @Sendable closure.
            MainActor.assumeIsolated {
                panel.orderOut(nil)
            }
        }
    }

    /// Where the card slides in from and out to: past the right edge of its
    /// screen. With another display there it would cross onto that one, so
    /// it only moves a little and fades.
    private static func offEdge(_ frame: NSRect) -> NSRect {
        let corner = NSPoint(x: frame.midX, y: frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(corner) }) else { return frame }
        return offEdge(frame, screen: screen.frame, others: NSScreen.screens.filter { $0 != screen }.map(\.frame))
    }

    /// The short move, faded, for when there's no edge to leave by.
    private static let nudge: CGFloat = 40

    static func offEdge(_ frame: NSRect, screen: NSRect, others: [NSRect]) -> NSRect {
        let outside = frame.offsetBy(dx: max(0, screen.maxX - frame.minX), dy: 0)
        guard !others.contains(where: { $0.intersects(outside) }) else { return frame.offsetBy(dx: nudge, dy: 0) }
        return outside
    }

    /// Notices the user dragging the card, and screens being added, removed
    /// or rearranged under it.
    private func observe(_ panel: NSPanel) {
        let center = NotificationCenter.default
        observers = [
            // The card moves itself too, when it changes size; only a move
            // made with the mouse button down is the user's.
            center.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard NSEvent.pressedMouseButtons & 1 != 0, let self, let frame = self.panel?.frame else { return }
                    self.userAnchor = NSPoint(x: frame.maxX, y: frame.maxY)
                    self.restFrame = frame
                }
            },
            center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let panel = self.panel, let hosting = self.hosting else { return }
                    // A spot on a screen that's gone would leave the card
                    // out of sight.
                    if let anchor = self.userAnchor,
                       !NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(anchor) }) {
                        self.userAnchor = nil
                    }
                    self.place(panel, size: hosting.fittingSize, animated: false)
                }
            },
        ]
    }

    /// Top right of the screen the user is looking at, under the menu bar,
    /// where banners appear, or wherever the user dragged the card.
    private func place(_ panel: NSPanel, size: NSSize, animated: Bool) {
        var frame: NSRect
        if let anchor = userAnchor {
            frame = NSRect(x: anchor.x - size.width, y: anchor.y - size.height, width: size.width, height: size.height)
        } else {
            guard let screen = Self.screen(for: panel) else { return }
            let visible = screen.visibleFrame
            // From the screen's edge to the card itself, not to its shadow's room.
            let margin = 15 - CallCardView.shadowRoom
            frame = NSRect(
                x: visible.maxX - size.width - margin,
                y: visible.maxY - size.height - margin,
                width: size.width, height: size.height
            )
        }
        restFrame = frame
        // Answered in the middle of a swipe: it stays under the fingers.
        frame.origin.x += swipeOffset ?? 0
        guard animated, !Self.reduceMotion else {
            panel.setFrame(frame, display: true)
            return
        }
        // Through the animator, which runs alongside everything else.
        // setFrame(_:display:animate:) blocks the main thread until it's done.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    /// The screen the card stays on once shown; before that, the one with
    /// the pointer, which is where the user is looking. NSScreen.main is the
    /// key window's, often another display, or the menu bar's while
    /// Pairfoil has no window open.
    private static func screen(for panel: NSPanel) -> NSScreen? {
        if panel.isVisible, let screen = panel.screen { return screen }
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            || UserDefaults.standard.bool(forKey: MotionPreference.key)
    }

    #if DEBUG
    /// Demo data: a ringing card that answers itself after a few seconds.
    func showDemo() {
        let caller = Caller(name: "Maya Fernandes", isContact: true, number: "+1 415 555 0134", photo: nil, deviceName: "Pixel 9 Pro")
        ringing(deviceId: "mock_phone", caller: caller)
        Task {
            try? await Task.sleep(for: .seconds(6))
            talking(deviceId: "mock_phone", caller: caller)
        }
    }
    #endif
}

/// Borderless, so it needs telling that it may take clicks.
private final class CallCardPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    var onScroll: ((NSEvent) -> Void)?

    // Nothing in the card scrolls, so every scroll is the swipe's.
    override func sendEvent(_ event: NSEvent) {
        guard event.type == .scrollWheel, let onScroll else { return super.sendEvent(event) }
        onScroll(event)
    }

    /// macOS draws Liquid Glass flat, a plain blur with no bent edges, in a
    /// window that isn't key. The menu's cards are in a key window; this one
    /// never takes focus, so it only says it looks key. It isn't public API:
    /// if the name goes, nothing calls this and the glass is flat again.
    @objc(hasKeyAppearance) var hasKeyAppearance: Bool { true }
}

/// Buttons work on the first click, without focusing the panel first.
private final class FirstClickHostingView: NSHostingView<CallCardView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Views

struct CallCardView: View {
    let caller: CallCard.Caller
    let phase: CallCard.Phase
    let silence: () -> Void
    let dismiss: () -> Void
    @State private var isHovering = false
    @Environment(\.forcedHighlight) private var forcedHighlight

    private var showsDismiss: Bool { isHovering || forcedHighlight != nil }

    /// Dark enough for white text over any wallpaper: green text straight
    /// on the glass was barely readable.
    private static let callGreen = Color(red: 0.12, green: 0.58, blue: 0.27)

    /// Fixed, as the green: on glass the system yellow turned lemon in Dark
    /// Mode and brown in light.
    private static let silenceYellow = Color(red: 1, green: 0.8, blue: 0.2)

    /// Clear space round the card inside its window, for the soft shadow
    /// the glass draws: any tighter and it's cut off square at the corners.
    static var shadowRoom: CGFloat {
        if #available(macOS 26.0, *) { 30 } else { 1 }
    }

    var body: some View {
        Group {
            switch phase {
            case .ringing(let silenced):
                ringing(silenced: silenced)
            case .onCall(let since):
                onCall(since: since)
            }
        }
        // The card never takes focus, and its buttons shouldn't look disabled for it.
        .environment(\.appearsActive, true)
        // Its own window, so it sets the motion preference itself.
        .pairfoilMotionPreference()
    }

    /// A number as it's read aloud: an Indian one as "+91 89528 15902".
    /// Others keep the phone's own spacing, which is usually right.
    static func spaced(_ number: String) -> String {
        let digits = number.filter(\.isNumber)
        let hasPlus = number.trimmingCharacters(in: .whitespaces).hasPrefix("+")
        // Only a whole number, nothing else in it such as "Unknown number".
        guard !digits.isEmpty,
              number.allSatisfy({ $0.isNumber || " +-()".contains($0) }) else { return number }
        if (hasPlus && digits.count == 12 && digits.hasPrefix("91"))
            || (digits.count == 14 && digits.hasPrefix("0091")) {
            let local = digits.suffix(10)
            return "+91 \(local.prefix(5)) \(local.suffix(5))"
        }
        return number
    }

    /// Short on purpose: macOS frosts Liquid Glass more the taller it is.
    /// At this height it's as see-through as the menu's cards.
    private func ringing(silenced: Bool) -> some View {
        HStack(spacing: 12) {
            CallerAvatar(caller: caller, size: 46, pulses: !silenced)
            VStack(alignment: .leading, spacing: 1) {
                Text(caller.isContact ? caller.name : Self.spaced(caller.name))
                    .font(.system(size: 15, weight: .semibold))
                    .minimumScaleFactor(0.8)
                if let number = caller.number {
                    Text(Self.spaced(number))
                        .font(.system(size: 12))
                }
                Text("Incoming call on \(caller.deviceName)")
                    .font(.system(size: 12))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            VStack(spacing: 6) {
                Button(action: silence) {
                    Text(silenced ? "Silenced" : "Silence")
                        .foregroundStyle(.black.opacity(0.85))
                        .modifier(CallPill(fill: AnyShapeStyle(Self.silenceYellow), width: 72))
                }
                .disabled(silenced)
                Button(action: dismiss) {
                    Text("Dismiss")
                        .modifier(CallPill(fill: AnyShapeStyle(.quaternary), width: 72))
                }
                .help("Hide this card. The phone keeps ringing.")
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .frame(width: 340, height: 70)
        .glassPanel(radius: 24)
        .padding(Self.shadowRoom)
    }

    private func onCall(since: Date) -> some View {
        HStack(spacing: 10) {
            CallerAvatar(caller: caller, size: 32, pulses: false)
            Text(caller.name)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 4)
            // One place for both, as wide as the wider: the name doesn't
            // move when Dismiss takes over from the time.
            ZStack(alignment: .trailing) {
                Text(since, style: .timer)
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .modifier(CallPill(fill: AnyShapeStyle(Self.callGreen)))
                    .opacity(showsDismiss ? 0 : 1)
                // In words: an × on a call reads as hanging up.
                Button(action: dismiss) {
                    Text("Dismiss")
                        .modifier(CallPill(fill: AnyShapeStyle(.quaternary)))
                }
                .buttonStyle(.plain)
                .help("Hide this card. The call goes on.")
                .opacity(showsDismiss ? 1 : 0)
                .allowsHitTesting(showsDismiss)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .frame(width: 250)
        .glassPanel(radius: 100)
        .onHoverUnderToolbar(inAnyApp: true) { isHovering = $0 }
        .animation(.easeOut(duration: 0.15), value: isHovering)
        // The button is only there under the pointer; VoiceOver has none.
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Dismiss"), dismiss)
        .padding(Self.shadowRoom)
    }
}

/// A capsule at the end of a call card: the time, Silence or Dismiss.
private struct CallPill: ViewModifier {
    let fill: AnyShapeStyle
    /// The same for buttons above each other; nil fits the text.
    var width: CGFloat?

    func body(content: Content) -> some View {
        content
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(minWidth: width)
            .frame(height: 24)
            .background(fill, in: .capsule)
            .contentShape(.capsule)
    }
}

/// The caller as Messages shows a contact, with soft rings while it rings.
private struct CallerAvatar: View {
    let caller: CallCard.Caller
    let size: CGFloat
    let pulses: Bool

    var body: some View {
        // Initials only for a contact: otherwise the name is a number or
        // "Unknown number".
        InitialsAvatar(name: caller.name, size: size, photo: caller.photo, isUnnamed: !caller.isContact)
            .modifier(PulseRing(isActive: pulses))
    }
}

/// Rings that grow out from a circle and fade, again and again, as a
/// ringing phone's do. None with Reduce Motion.
private struct PulseRing: ViewModifier {
    let isActive: Bool
    @State private var isPulsing = false
    @Environment(\.reducesMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.background {
            if isActive && !reduceMotion {
                Circle()
                    .stroke(.green.opacity(0.5), lineWidth: 2)
                    .scaleEffect(isPulsing ? 1.35 : 1)
                    .opacity(isPulsing ? 0 : 1)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: isPulsing)
                    .onAppear { isPulsing = true }
                    .accessibilityHidden(true)
            }
        }
    }
}
