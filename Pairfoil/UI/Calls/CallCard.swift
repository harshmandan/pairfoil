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
        /// a contact photo can be far larger than the 76-point avatar.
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
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.contentView = hosting
        self.panel = panel
        self.hosting = hosting
        userAnchor = nil
        observe(panel)

        // Slides in from the right edge, like a notification.
        place(panel, size: hosting.fittingSize, animated: false)
        let target = panel.frame
        if Self.reduceMotion {
            panel.orderFrontRegardless()
            return
        }
        panel.alphaValue = 0
        panel.setFrame(target.offsetBy(dx: 40, dy: 0), display: false)
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(target, display: true)
        }
    }

    private func hidePanel() {
        guard let panel else { return }
        PairfoilLog("[CallCard] Hiding")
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
            context.duration = 0.2
            panel.animator().alphaValue = 0
        } completionHandler: {
            // AppKit runs the completion handler on the main thread, but the
            // SDK declares it as a plain @Sendable closure.
            MainActor.assumeIsolated {
                panel.orderOut(nil)
            }
        }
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
        let frame: NSRect
        if let anchor = userAnchor {
            frame = NSRect(x: anchor.x - size.width, y: anchor.y - size.height, width: size.width, height: size.height)
        } else {
            guard let screen = Self.screen(for: panel) else { return }
            let visible = screen.visibleFrame
            let margin: CGFloat = 14
            frame = NSRect(
                x: visible.maxX - size.width - margin,
                y: visible.maxY - size.height - margin,
                width: size.width, height: size.height
            )
        }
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

    private func ringing(silenced: Bool) -> some View {
        VStack(spacing: 14) {
            CallerAvatar(caller: caller, size: 76, pulses: !silenced)
                .padding(.top, 4)
            VStack(spacing: 3) {
                Text(caller.isContact ? caller.name : Self.spaced(caller.name))
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let number = caller.number {
                    Text(Self.spaced(number))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Label("Incoming call on \(caller.deviceName)", systemImage: "phone.arrow.down.left.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.top, 2)
            }
            HStack(spacing: 36) {
                GlassCircleButton(
                    title: silenced ? "Silenced" : "Silence",
                    systemImage: silenced ? "bell.slash.fill" : "bell.slash",
                    size: 50, color: .yellow, glyphColor: .black.opacity(0.8), action: silence
                )
                .disabled(silenced)
                GlassCircleButton(title: "Dismiss", systemImage: "xmark", size: 50, color: .red, action: dismiss)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(width: 280)
        .glassPanel(radius: 32)
        .padding(1)
    }

    private func onCall(since: Date) -> some View {
        HStack(spacing: 10) {
            CallerAvatar(caller: caller, size: 32, pulses: false)
            VStack(alignment: .leading, spacing: 0) {
                Text(caller.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text(since, style: .timer)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.green)
            }
            Spacer(minLength: 4)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .frame(width: 230)
        .glassPanel(radius: 100)
        .padding(1)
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
