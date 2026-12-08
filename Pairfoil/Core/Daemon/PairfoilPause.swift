//
//  PairfoilPause.swift
//  Pairfoil
//
//  "Pause for 1 Hour" and "Pause Until Tomorrow" in the menu bar: a quiet
//  spell for a meeting or a film. What interrupts stops: banners and their
//  sounds (the phone's notifications, calls, texts, battery alerts), the
//  call card, pausing music for a call, and automatic clipboard sync. What
//  only records keeps going, so nothing is lost: the phone stays connected,
//  notifications and texts still fill their lists, files still arrive, and
//  anything the person does on purpose (Send Clipboard on the phone, a
//  reply) still works.
//
//  The end time is saved, not a running timer, so the pause survives a
//  relaunch and ends on time even if the Mac slept through the timer.
//

import Foundation
import Observation

/// Whether Pairfoil is paused, for the code paths that hold back while it
/// is. Reads the saved end time, so any thread can ask.
nonisolated enum PauseState {
    static let untilKey = "pairfoil_paused_until"

    /// When the pause ends, or nil when not paused (or it already ended).
    static func until(in defaults: UserDefaults = .standard, now: Date = .now) -> Date? {
        guard let seconds = defaults.object(forKey: untilKey) as? Double else { return nil }
        let end = Date(timeIntervalSinceReferenceDate: seconds)
        return end > now ? end : nil
    }

    static func isPaused(in defaults: UserDefaults = .standard, now: Date = .now) -> Bool {
        until(in: defaults, now: now) != nil
    }

    /// The hour "tomorrow" means: when the working day starts.
    static let morningHour = 8

    /// The end of "Pause Until Tomorrow": 8 in the morning of the next day.
    /// In the small hours that's the coming morning, not the one after: at
    /// 1 a.m. "tomorrow" means after sleeping, not in 31 hours.
    static func tomorrowMorning(after now: Date, calendar: Calendar = .autoupdatingCurrent) -> Date {
        let todayMorning = calendar.date(bySettingHour: morningHour, minute: 0, second: 0, of: now) ?? now
        if calendar.component(.hour, from: now) < 5, todayMorning > now { return todayMorning }
        return calendar.date(byAdding: .day, value: 1, to: todayMorning) ?? now.addingTimeInterval(24 * 3600)
    }
}

/// The pause as the menu bar shows and changes it. It ends by itself: a
/// task wakes at the end time to clear it and redraw.
@Observable
final class PairfoilPause {
    static let shared = PairfoilPause()

    /// When the pause ends, or nil when Pairfoil isn't paused.
    private(set) var until: Date?

    var isPaused: Bool { until != nil }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var resumeTask: Task<Void, Never>?

    /// Tests pass their own defaults and clock.
    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        refresh()
    }

    func pause(for duration: TimeInterval) {
        pause(until: now().addingTimeInterval(duration))
    }

    func pauseUntilTomorrow() {
        pause(until: PauseState.tomorrowMorning(after: now()))
    }

    func pause(until end: Date) {
        defaults.set(end.timeIntervalSinceReferenceDate, forKey: PauseState.untilKey)
        PairfoilLog("[Pause] Paused until \(end)")
        refresh()
    }

    func resume() {
        guard defaults.object(forKey: PauseState.untilKey) != nil else { return }
        defaults.removeObject(forKey: PauseState.untilKey)
        PairfoilLog("[Pause] Resumed")
        refresh()
    }

    /// Reads the saved end time again, clears one that has passed, and sets
    /// the wake-up for one still to come.
    func refresh() {
        resumeTask?.cancel()
        resumeTask = nil
        let end = PauseState.until(in: defaults, now: now())
        if end == nil, defaults.object(forKey: PauseState.untilKey) != nil {
            // Ended while Pairfoil wasn't running or the Mac slept.
            defaults.removeObject(forKey: PauseState.untilKey)
            PairfoilLog("[Pause] Pause ended")
        }
        if until != end { until = end }
        guard let end else { return }
        resumeTask = Task { [weak self] in
            // Wall-clock time can jump (sleep, a clock change), so a slightly
            // early wake just reschedules for what's left.
            let wait = max(end.timeIntervalSince(self?.now() ?? .now), 0.5)
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }
}
