//
//  OffScreenTests.swift
//  PairfoilTests
//
//  What's kept built but not on screen doesn't tick.
//

import AppKit
import SwiftUI
import Testing
@testable import Pairfoil

@MainActor
struct OffScreenTests {
    @Test func aPausedScheduleDrawsOnce() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let schedule = PeriodicTimelineSchedule(from: start, by: 1)
        #expect(Array(schedule.paused(true).entries(from: start, mode: .normal)) == [start])
        #expect(Array(schedule.paused(false).entries(from: start, mode: .normal).prefix(3)).count == 3)
    }

    /// A timeline in a window that's never shown, as the closed menu's.
    private struct Ticker: View {
        let count: Counter
        @Environment(\.isOffScreen) private var isOffScreen

        var body: some View {
            TimelineView(PeriodicTimelineSchedule(from: .now, by: 0.05).paused(isOffScreen)) { _ in
                let _ = count.add()
                Color.clear
            }
        }
    }

    private final class Counter {
        var value = 0
        func add() { value += 1 }
    }

    private func ticks(isOffScreen: Bool) async throws -> Int {
        let count = Counter()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 50, height: 50), styleMask: .nonactivatingPanel,
                            backing: .buffered, defer: true)
        let host = NSHostingView(rootView: Ticker(count: count).environment(\.isOffScreen, isOffScreen))
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(600))
        panel.contentView = nil
        return count.value
    }

    @Test func aHiddenWindowTicksUnlessItSaysItsOffScreen() async throws {
        // If macOS ever stops a hidden window's timelines itself, this isn't
        // needed any more.
        #expect(try await ticks(isOffScreen: false) > 2)
        #expect(try await ticks(isOffScreen: true) <= 2)
    }
}
