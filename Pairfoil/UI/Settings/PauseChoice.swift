//
//  PauseChoice.swift
//  Pairfoil
//
//  How long Pause Notifications lasts: the same choices in Settings › General
//  and the menu bar, so both say and do the same thing.
//

import Foundation

nonisolated enum PauseChoice: String, CaseIterable, Identifiable, Sendable {
    case oneHour
    case thisEvening
    case tomorrowMorning
    case untilResumed

    var id: Self { self }

    /// The hour "this evening" means, as PairfoilPause has it.
    static var eveningHour: Int { PauseState.eveningHour }

    var title: String {
        switch self {
        case .oneHour: String(localized: "For 1 Hour")
        case .thisEvening: String(localized: "Until This Evening")
        case .tomorrowMorning: String(localized: "Until Tomorrow Morning")
        case .untilResumed: String(localized: "Until I Resume")
        }
    }

    /// When a pause started now ends. Nil for "this evening" once the
    /// evening has come: it would end at once.
    func end(after now: Date, calendar: Calendar = .autoupdatingCurrent) -> Date? {
        switch self {
        case .oneHour:
            return now.addingTimeInterval(3600)
        case .thisEvening:
            return PauseState.thisEvening(after: now, calendar: calendar)
        case .tomorrowMorning:
            return PauseState.tomorrowMorning(after: now, calendar: calendar)
        case .untilResumed:
            return PauseState.indefinitely
        }
    }

    /// The choices that make sense now, in menu order.
    static func available(at now: Date, calendar: Calendar = .autoupdatingCurrent) -> [PauseChoice] {
        allCases.filter { $0.end(after: now, calendar: calendar) != nil }
    }

    /// Whether a pause lasts until the person resumes it, so its end isn't
    /// worth showing as a time.
    static func isUntilResumed(_ end: Date, now: Date = .now) -> Bool {
        end.timeIntervalSince(now) > 365 * 24 * 3600
    }
}
