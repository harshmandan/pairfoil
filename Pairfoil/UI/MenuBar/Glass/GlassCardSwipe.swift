//
//  GlassCardSwipe.swift
//  Pairfoil
//
//  Two fingers to the right dismiss a card, as in Notification Center. The
//  card follows the fingers and fades out at the edge of the menu, while
//  "Dismiss" grows in the space it leaves: full size means letting go now
//  dismisses it.
//

import AppKit
import SwiftUI

/// One trackpad gesture, from the first touch to the end of its momentum:
/// a swipe on a card, or a scroll that's none of its business. Apart from
/// AppKit's events so tests can reach it.
nonisolated struct CardSwipe {
    struct Sample {
        /// How far the fingers moved; left and up are negative.
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        var phase: NSEvent.Phase = []
        var momentum: NSEvent.Phase = []
        var time: TimeInterval = 0
    }

    enum Step: Equatable {
        /// The scroll view's, along with anything held before it.
        case pass
        /// Which way it goes isn't known yet.
        case hold
        /// Part of a swipe that's already over.
        case swallow
        case move(CGFloat)
        case settle
        case dismiss(velocity: CGFloat)
    }

    /// How far a card goes before letting go dismisses it.
    static let threshold: CGFloat = 110

    private enum State { case scrolling, undecided, swiping, over }
    private var state = State.scrolling
    private var offset: CGFloat = 0
    private var recent: [Sample] = []

    /// `canSwipe`: the pointer is on a card that can be dismissed. Only
    /// asked as the gesture starts.
    mutating func take(_ sample: Sample, canSwipe: Bool) -> Step {
        // The momentum belongs to whatever the fingers were doing.
        if !sample.momentum.isEmpty { return state == .over ? .swallow : .pass }
        // A mouse's wheel has no phases.
        if sample.phase.isEmpty { return .pass }
        if !sample.phase.isDisjoint(with: [.mayBegin, .began]) {
            state = canSwipe ? .undecided : .scrolling
            offset = 0
            recent = []
        }
        let isEnd = !sample.phase.isDisjoint(with: [.ended, .cancelled])
        switch state {
        case .scrolling:
            return .pass
        case .over:
            return .swallow
        case .undecided:
            if isEnd {
                state = .scrolling
                return .pass
            }
            if sample.dx == 0, sample.dy == 0 { return .hold }
            // The first movement decides, for the whole gesture: a scroll
            // view needs a gesture from its start, so it can't be handed
            // over later.
            guard abs(sample.dx) > abs(sample.dy) else {
                state = .scrolling
                return .pass
            }
            state = .swiping
        case .swiping:
            break
        }
        // Right only: to the left the card stays put.
        offset = max(0, offset + sample.dx)
        recent.append(sample)
        recent.removeAll { sample.time - $0.time > Self.velocityWindow }
        guard isEnd else { return .move(offset) }
        state = .over
        let velocity = recent.reduce(0) { $0 + $1.dx } / Self.velocityWindow
        let dismisses = !sample.phase.contains(.cancelled) && Self.dismisses(offset: offset, velocity: velocity)
        return dismisses ? .dismiss(velocity: velocity) : .settle
    }

    private static let velocityWindow: TimeInterval = 0.1

    /// Far enough, or a quick flick; not when the fingers were on their
    /// way back.
    static func dismisses(offset: CGFloat, velocity: CGFloat) -> Bool {
        if velocity < -150 { return false }
        return offset >= threshold || (offset > 16 && velocity > 400)
    }

    /// 0 at rest, 1 once letting go dismisses.
    static func progress(at offset: CGFloat) -> CGFloat {
        min(max(offset / threshold, 0), 1)
    }
}

extension CardSwipe.Sample {
    /// As the fingers moved, whichever way the person has scrolling set.
    init(_ event: NSEvent) {
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        self.init(dx: event.scrollingDeltaX * sign, dy: event.scrollingDeltaY * sign,
                  phase: event.phase, momentum: event.momentumPhase, time: event.timestamp)
    }
}

/// Takes the swipes out of a menu panel's scroll events and gives them to
/// the card under the pointer. In the panel rather than in each card's
/// view: the scroll view round the cards gets the events, not the cards.
@MainActor
final class CardSwipeRouter {
    private let cards = NSHashTable<CardSwipeView>.weakObjects()
    private var gesture = CardSwipe()
    private var card: CardSwipeView?
    /// Given to the scroll view if the gesture turns out to be a scroll,
    /// so it sees it from the start.
    private var held: [NSEvent] = []

    func add(_ card: CardSwipeView) { cards.add(card) }

    /// Handles the event, or passes it on with those held before it.
    func route(_ event: NSEvent, pass: (NSEvent) -> Void) {
        switch take(CardSwipe.Sample(event), at: event.locationInWindow) {
        case .pass:
            let earlier = held
            held = []
            earlier.forEach(pass)
            pass(event)
        case .hold:
            held.append(event)
        default:
            held = []
        }
    }

    /// `point` is in the window's coordinates.
    @discardableResult
    func take(_ sample: CardSwipe.Sample, at point: CGPoint) -> CardSwipe.Step {
        if !sample.phase.isDisjoint(with: [.mayBegin, .began]) {
            card = cards.allObjects.first { $0.canSwipe && $0.convert($0.bounds, to: nil).contains(point) }
        }
        let step = gesture.take(sample, canSwipe: card != nil)
        card?.follow(step)
        switch step {
        case .pass, .settle, .dismiss: card = nil
        case .hold, .swallow, .move: break
        }
        return step
    }
}

/// Marks where a card is, and hands it its swipes. Draws nothing and takes
/// no clicks.
final class CardSwipeView: NSView {
    var canSwipe = false
    var follow: (CardSwipe.Step) -> Void = { _ in }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        (window as? GlassMenuPanel)?.swipes.add(self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct CardSwipeArea: NSViewRepresentable {
    let canSwipe: Bool
    let follow: (CardSwipe.Step) -> Void

    func makeNSView(context: Context) -> CardSwipeView { CardSwipeView() }

    func updateNSView(_ view: CardSwipeView, context: Context) {
        view.canSwipe = canSwipe
        view.follow = follow
    }
}

/// A card drawn part-way through a swipe, for captures.
struct ForcedSwipe: Equatable {
    let id: String
    let offset: CGFloat
}

extension EnvironmentValues {
    @Entry var forcedSwipe: ForcedSwipe? = nil
}

/// The card's side of it: moving, fading at the edge, and the label.
struct SwipeToDismiss: ViewModifier {
    let id: String
    /// Nil when there's nothing to dismiss: the card doesn't move.
    let dismiss: (() -> Void)?
    /// The card hides its × and hover actions meanwhile.
    @Binding var isSwiping: Bool

    @State private var offset: CGFloat = 0
    /// Let go, and on its way out.
    @State private var isLeaving = false
    @Environment(\.forcedSwipe) private var forcedSwipe
    @Environment(\.reducesMotion) private var reducesMotion
    @Environment(\.isOffScreen) private var isOffScreen

    private var forced: CGFloat? { forcedSwipe.flatMap { $0.id == id ? $0.offset : nil } }
    private var shownOffset: CGFloat { forced ?? offset }
    private var isActive: Bool { isSwiping || forced != nil }
    /// The label's blur as it starts to show, gone at full size.
    private static let labelBlur: CGFloat = 12
    /// Past the panel's own edge.
    private static let gone = GlassMetrics.width + GlassMenuRoot.haloMargin

    func body(content: Content) -> some View {
        // In a stack of its own: the fade coming on rebuilds what it's put
        // on, and with it went the view following the fingers, which left
        // the first swipe stuck after one step.
        ZStack {
            content
                .offset(x: shownOffset)
                .opacity(isLeaving && reducesMotion ? 0 : 1)
                .modifier(EdgeFade(isOn: isActive, progress: CardSwipe.progress(at: shownOffset)))
        }
        .background(alignment: .leading) {
            if isActive { label }
        }
        .background { CardSwipeArea(canSwipe: dismiss != nil && !isLeaving, follow: follow) }
        // Closed in the middle of one: it opens with the card in place.
        .onChange(of: isOffScreen) { if isOffScreen, !isLeaving { reset() } }
    }

    /// Behind the card, a little in from its left edge and halfway down: it
    /// grows in place as the card slides off it.
    private var label: some View {
        let progress = CardSwipe.progress(at: shownOffset)
        return Text("Dismiss")
            .font(.system(size: 12, weight: .medium))
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: 24)
            .modifier(GlassClearShape())
            .scaleEffect(reducesMotion ? 1 : progress, anchor: .center)
            // After the scale, so it's strongest on the smallest label: it
            // comes into focus as it grows.
            .blur(radius: reducesMotion ? 0 : Self.labelBlur * (1 - progress))
            .opacity(isLeaving ? 0 : reducesMotion ? progress : 1)
            .padding(.leading, 14)
            // Only what the card has uncovered: its glass bent the part
            // still behind it into a grey smudge along its edge.
            .mask(alignment: .leading) {
                // Room for the blur on the other sides.
                Rectangle()
                    .frame(width: max(shownOffset, 0) + Self.labelBlur * 2)
                    .padding(.vertical, -Self.labelBlur * 2)
                    .offset(x: -Self.labelBlur * 2)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func follow(_ step: CardSwipe.Step) {
        switch step {
        case .pass, .hold, .swallow:
            break
        case .move(let to):
            if !isSwiping { isSwiping = true }
            offset = to
        case .settle:
            settle()
        case .dismiss(let velocity):
            leave(velocity: velocity)
        }
    }

    private func settle() {
        withAnimation(.spring(duration: 0.3, bounce: 0.1)) {
            offset = 0
        } completion: {
            // Not if the fingers have already picked it up again.
            if offset == 0 { isSwiping = false }
        }
    }

    /// Goes on at about the speed the fingers left it, then the others
    /// close the gap.
    private func leave(velocity: CGFloat) {
        guard let dismiss else { return settle() }
        let duration = min(max((Self.gone - offset) / max(velocity, 1), 0.12), 0.25)
        withAnimation(.easeOut(duration: duration)) {
            isLeaving = true
            if !reducesMotion { offset = Self.gone }
        } completion: {
            withAnimation(reducesMotion ? nil : MenuAnimation.rows) { dismiss() }
            // Still here if it couldn't be dismissed: back in its place.
            Task {
                try? await Task.sleep(for: .seconds(1))
                withAnimation(reducesMotion ? nil : MenuAnimation.rows) { reset() }
            }
        }
    }

    private func reset() {
        offset = 0
        isLeaving = false
        isSwiping = false
    }
}

/// The card fading out before the panel's sides, instead of being cut off
/// there. Only during a swipe: a mask draws the card offscreen first.
private struct EdgeFade: ViewModifier {
    let isOn: Bool
    let progress: CGFloat

    func body(content: Content) -> some View {
        if isOn {
            content.mask {
                let margin = GlassMenuRoot.haloMargin
                let width = GlassMetrics.width + margin * 2
                // Reaches further in as the card goes, so a card just
                // picked up doesn't fade at once.
                let solid = (margin * 0.8 + margin * progress) / width
                LinearGradient(stops: [.init(color: .clear, location: 0),
                                       .init(color: .black, location: margin * 0.8 / width),
                                       .init(color: .black, location: 1 - solid),
                                       .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
                    // Out to the panel's sides, and round the card's shadow.
                    .padding(.horizontal, -margin)
                    .padding(.vertical, -margin)
            }
        } else {
            content
        }
    }
}
