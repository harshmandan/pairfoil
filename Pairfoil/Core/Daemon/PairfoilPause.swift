//
//  PairfoilPause.swift
//  Pairfoil
//
//  Pause Notifications in the menu bar (for an hour, until this evening,
//  until tomorrow morning, or until resumed): a quiet spell for a meeting
//  or a film. What interrupts stops: banners and their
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

    /// The hour "this evening" means: when the working day ends.
    static let eveningHour = 18

    /// The end of a pause that lasts until the person resumes it. Saved as
    /// a date like any other, so every gate that reads the end time keeps
    /// working unchanged.
    static let indefinitely = Date.distantFuture

    /// The end of "Until This Evening", or nil once the evening has come,
    /// when the choice would mean nothing.
    static func thisEvening(after now: Date, calendar: Calendar = .autoupdatingCurrent) -> Date? {
        guard let evening = calendar.date(bySettingHour: eveningHour, minute: 0, second: 0, of: now),
              evening > now else { return nil }
        return evening
    }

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

    /// Paused with no end: until the person resumes.
    var isIndefinite: Bool { until == PauseState.indefinitely }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var resumeTask: Task<Void, Never>?

    /// Tests pass their own defaults and clock.
    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        refresh()
    }

    #if DEBUG
    /// Shows paused, or not, for screenshots, without writing the setting:
    /// the screenshots run inside the app's own settings, and a real pause
    /// there paused (and then resumed) the person's own copy of Pairfoil.
    func showForScreenshot(pausedFor duration: TimeInterval?) {
        until = duration.map { now().addingTimeInterval($0) }
    }
    #endif

    func pause(for duration: TimeInterval) {
        pause(until: now().addingTimeInterval(duration))
    }

    func pauseUntilTomorrow() {
        pause(until: PauseState.tomorrowMorning(after: now()))
    }

    /// Does nothing once the evening has come; the menu doesn't offer it then.
    func pauseUntilThisEvening() {
        guard let evening = PauseState.thisEvening(after: now()) else { return }
        pause(until: evening)
    }

    func pauseIndefinitely() {
        pause(until: PauseState.indefinitely)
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
        // A pause with no end has nothing to wake for, and a wait that long
        // would overflow the sleep.
        guard let end, end != PauseState.indefinitely else { return }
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
