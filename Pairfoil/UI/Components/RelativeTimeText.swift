//
//  RelativeTimeText.swift
//  Pairfoil
//
//  A time that's said relative to now ("5 minutes ago") and keeps itself up to
//  date. A date formatted in a body is worked out once: "now" stayed "now"
//  until something unrelated redrew the row.
//

import SwiftUI

struct RelativeTimeText: View {
    let date: Date
    private let cadence: RelativeTimeSchedule.Cadence
    private let label: (Date, Date) -> String
    @Environment(\.isOffScreen) private var isOffScreen

    /// "now", "5 minutes ago", "yesterday": redrawn often while the time is
    /// recent and less often as it ages.
    init(_ date: Date) {
        self.date = date
        cadence = .relative
        label = { date, now in Self.words(for: date, at: now) }
    }

    /// A relative time inside a longer line, such as "Last seen 5 minutes
    /// ago": `line` gets the relative words and returns the whole line.
    init(_ date: Date, line: @escaping (_ relative: String) -> String) {
        self.date = date
        cadence = .relative
        label = { date, now in line(Self.words(for: date, at: now)) }
    }

    /// Words as `.relative(presentation: .named)` has them, but measured
    /// from the time the timeline draws at rather than the moment of the
    /// call. RelativeDateTimeFormatter words them differently ("last week"
    /// for 10 days ago, "1 minute ago" for 90 seconds), so it isn't used.
    nonisolated static func words(for date: Date, at now: Date) -> String {
        Date.AnchoredRelativeFormatStyle(anchor: date, presentation: .named, unitsStyle: .wide).format(now)
    }

    /// A label that only changes with the day, such as "Yesterday" or a
    /// weekday: redrawn just after each midnight. `label` gets the date and
    /// the time it's drawn at.
    init(_ date: Date, daily label: @escaping (_ date: Date, _ now: Date) -> String) {
        self.date = date
        cadence = .daily
        self.label = label
    }

    var body: some View {
        TimelineView(RelativeTimeSchedule(date: date, cadence: cadence).paused(isOffScreen)) { context in
            Text(label(date, context.date))
        }
    }
}

/// When a `RelativeTimeText` is drawn again.
nonisolated struct RelativeTimeSchedule: TimelineSchedule {
    enum Cadence {
        case relative, daily
    }

    let date: Date
    let cadence: Cadence
    var calendar = Calendar.current

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> UnfoldFirstSequence<Date> {
        sequence(first: startDate) { next(after: $0, mode: mode) }
    }

    /// The next time the label can read differently.
    func next(after now: Date, mode: TimelineScheduleMode = .normal) -> Date {
        switch cadence {
        case .daily:
            let today = calendar.startOfDay(for: now)
            return calendar.date(byAdding: .day, value: 1, to: today) ?? now.addingTimeInterval(24 * 3600)
        case .relative:
            let age = abs(now.timeIntervalSince(date))
            // A named relative time changes by the minute for the first
            // hour, then by the hour, then by the day. Checking at a fraction
            // of that keeps it at most a little late without redrawing often.
            var interval: TimeInterval = switch age {
            case ..<3600: 15
            case ..<(24 * 3600): 5 * 60
            default: 60 * 60
            }
            // A window in the background needn't keep up as closely.
            if mode == .lowFrequency { interval = max(interval, 60) }
            return now.addingTimeInterval(interval)
        }
    }
}
