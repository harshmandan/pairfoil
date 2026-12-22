//
//  GlassCardSwipeTests.swift
//  PairfoilTests
//
//  Two fingers to the right on a glass card: which gestures are swipes,
//  when letting go dismisses, and that the card under the pointer goes.
//

import AppKit
import SwiftUI
import Testing
@testable import Pairfoil

@MainActor
struct GlassCardSwipeTests {
    private typealias Sample = CardSwipe.Sample

    /// Ten movements of `dx` each, `every` seconds apart, then the lift.
    private static func gesture(dx: CGFloat, dy: CGFloat = 0, every: TimeInterval = 0.02,
                                rest: TimeInterval = 0, end: NSEvent.Phase = .ended) -> [CardSwipe.Sample] {
        (0..<10).map { Sample(dx: dx, dy: dy, phase: $0 == 0 ? .began : .changed, time: Double($0) * every) }
            + [Sample(phase: end, time: 9 * every + rest)]
    }

    private static func steps(_ samples: [CardSwipe.Sample], canSwipe: Bool = true) -> [CardSwipe.Step] {
        var swipe = CardSwipe()
        return samples.map { swipe.take($0, canSwipe: canSwipe) }
    }

    private static func dismisses(_ samples: [CardSwipe.Sample]) -> Bool {
        if case .dismiss = steps(samples).last { true } else { false }
    }

    @Test func followsTheFingersToTheRight() {
        let steps = Self.steps(Self.gesture(dx: 6))
        #expect(steps.first == .move(6))
        #expect(steps[9] == .move(60))
    }

    @Test func staysPutToTheLeft() {
        let steps = Self.steps(Self.gesture(dx: -5))
        #expect(steps[9] == .move(0))
        #expect(steps.last == .settle)
    }

    @Test func leavesScrollingAlone() {
        #expect(Self.steps(Self.gesture(dx: 2, dy: -5)).allSatisfy { $0 == .pass })
        #expect(Self.steps(Self.gesture(dx: 20), canSwipe: false).allSatisfy { $0 == .pass })
        // A mouse's wheel, tilted.
        #expect(Self.steps([Sample(dx: 20)]) == [.pass])
    }

    @Test func holdsUntilTheFingersMove() {
        let steps = Self.steps([Sample(phase: .mayBegin), Sample(phase: .began), Sample(dy: 4, phase: .changed)])
        #expect(steps == [.hold, .hold, .pass])
        // Resting two fingers and lifting them.
        #expect(Self.steps([Sample(phase: .mayBegin), Sample(phase: .cancelled)]) == [.hold, .pass])
    }

    @Test func dismissesPastTheThresholdOrOnAFlick() {
        // Far and slow, let go after a pause.
        #expect(Self.dismisses(Self.gesture(dx: 12, every: 0.05, rest: 0.5)))
        // Short and slow.
        #expect(!Self.dismisses(Self.gesture(dx: 5, every: 0.05, rest: 0.5)))
        // Short and quick.
        #expect(Self.dismisses(Self.gesture(dx: 9, every: 0.01)))
        // The system took the gesture away.
        #expect(!Self.dismisses(Self.gesture(dx: 20, end: .cancelled)))
    }

    @Test func comingBackKeepsTheCard() {
        #expect(!CardSwipe.dismisses(offset: 200, velocity: -300))
        #expect(CardSwipe.dismisses(offset: 200, velocity: 0))
    }

    @Test func swallowsTheMomentumOfASwipeOnly() {
        let momentum = Sample(dx: 8, momentum: .changed, time: 1)
        #expect(Self.steps(Self.gesture(dx: 20) + [momentum]).last == .swallow)
        #expect(Self.steps(Self.gesture(dx: 0, dy: -20) + [momentum]).last == .pass)
    }

    @Test func labelIsFullSizeWhenLettingGoDismisses() {
        #expect(CardSwipe.progress(at: 0) == 0)
        #expect(CardSwipe.progress(at: CardSwipe.threshold / 2) == 0.5)
        #expect(CardSwipe.progress(at: 300) == 1)
    }

    /// A trackpad event as the system sends it, its deltas as the content
    /// moves without natural scrolling: negative is fingers to the right.
    private static func event(dx: CGFloat, dy: CGFloat, phase: CGScrollPhase, at point: CGPoint) throws -> NSEvent {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                         wheel1: 0, wheel2: 0, wheel3: 0))
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        let screen = try #require(NSScreen.screens.first)
        event.location = CGPoint(x: point.x, y: screen.frame.maxY - point.y)
        return try #require(NSEvent(cgEvent: event))
    }

    @Test func takesSwipesFromTheScrollViewButNotScrolls() throws {
        let panel = GlassMenuPanel()
        let card = CardSwipeView(frame: CGRect(x: 44, y: 50, width: 344, height: 60))
        panel.setContentSize(NSSize(width: 432, height: 400))
        panel.contentView?.addSubview(card)
        card.canSwipe = true
        var steps: [CardSwipe.Step] = []
        card.follow = { steps.append($0) }
        let point = CGPoint(x: 200, y: 80)

        var passed = 0
        panel.swipes.route(try Self.event(dx: -30, dy: 0, phase: .began, at: point)) { _ in passed += 1 }
        panel.swipes.route(try Self.event(dx: -100, dy: 0, phase: .changed, at: point)) { _ in passed += 1 }
        #expect(steps == [.move(30), .move(130)])
        #expect(passed == 0)

        // Held while the fingers rest, then given on in full.
        panel.swipes.route(try Self.event(dx: 0, dy: 0, phase: .began, at: point)) { _ in passed += 1 }
        #expect(passed == 0)
        panel.swipes.route(try Self.event(dx: 0, dy: 30, phase: .changed, at: point)) { _ in passed += 1 }
        #expect(passed == 2)
    }

    /// The whole menu in its panel, never shown on screen.
    @Test func swipesTheCardUnderThePointer() async throws {
        let model = PairfoilAppModel.mockEmpty()
        model.connectedDevices = [.mockConnectedPhone()]
        model.devicesChanged()
        let menu = MenuModel.shown(model)
        let panel = GlassMenuPanel()
        let host = NSHostingView(rootView: GlassMenuRoot(menu: menu, state: GlassMenuState(), scrolls: false)
            .defaultAppStorage(try #require(UserDefaults(suiteName: "PairfoilCatalogue"))))
        host.sizingOptions = []
        panel.contentView = host
        panel.setContentSize(NSSize(width: GlassMenuRoot.width, height: 1000))
        host.layoutSubtreeIfNeeded()

        func cards(in view: NSView) -> [CardSwipeView] {
            (view as? CardSwipeView).map { [$0] } ?? view.subviews.flatMap(cards)
        }
        let scope = menu.scope(for: try #require(model.primaryDevice))
        func shown() -> [String] {
            menu.messages.content(of: scope, showsItems: true, hidesPreviews: false).items.map(\.id)
        }
        let before = shown()
        let all = cards(in: host).map { $0.convert($0.bounds, to: nil) }.sorted { $0.maxY > $1.maxY }
        let first = try #require(all.first)
        #expect(first.width == GlassMetrics.width)

        // Beside the cards, on the halo: nothing to swipe.
        #expect(panel.swipes.take(Sample(dx: 20, phase: .began), at: CGPoint(x: 5, y: first.midY)) == .pass)
        // On the first text.
        let followers = Set(cards(in: host).map(ObjectIdentifier.init))
        for sample in Self.gesture(dx: 20) {
            panel.swipes.take(sample, at: CGPoint(x: first.midX, y: first.midY))
            // The menu redraws between two movements, as it does for real:
            // the views following the fingers have to outlive that.
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()
            if sample.phase != .ended { #expect(Set(cards(in: host).map(ObjectIdentifier.init)) == followers) }
        }
        for _ in 0..<40 where shown().count == before.count { try await Task.sleep(for: .milliseconds(50)) }
        #expect(shown() == Array(before.dropFirst()))
    }
}
