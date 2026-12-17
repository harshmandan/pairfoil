//
//  OffScreen.swift
//  Pairfoil
//
//  Views kept built while nobody sees them. The menu is, so it opens at
//  once, and a hidden window's timelines and animations go on running:
//  playing media redrew it twice a second all day.
//

import SwiftUI

extension EnvironmentValues {
    /// The view is in a window that isn't showing: nothing in it ticks,
    /// animates or looks for anything.
    @Entry var isOffScreen = false
}

/// A schedule that stops after its first date while paused.
nonisolated struct PausableSchedule<Base: TimelineSchedule>: TimelineSchedule {
    let base: Base
    let isPaused: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> PrefixSequence<Base.Entries> {
        base.entries(from: startDate, mode: mode).prefix(isPaused ? 1 : .max)
    }
}

nonisolated extension TimelineSchedule {
    func paused(_ isPaused: Bool) -> PausableSchedule<Self> {
        PausableSchedule(base: self, isPaused: isPaused)
    }
}
