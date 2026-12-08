//
//  RelativeTimeTextTests.swift
//  PairfoilTests
//
//  How often a relative time redraws: often while recent, rarely when old.
//

import Foundation
import SwiftUI
import Testing
@testable import Pairfoil

struct RelativeTimeTextTests {
    private let sent = Date(timeIntervalSince1970: 1_700_000_000)

    private func wait(at age: TimeInterval, mode: TimelineScheduleMode = .normal) -> TimeInterval {
        let schedule = RelativeTimeSchedule(date: sent, cadence: .relative)
        let now = sent.addingTimeInterval(age)
        return schedule.next(after: now, mode: mode).timeIntervalSince(now)
    }

    @Test func recentTimesRedrawOften() {
        #expect(wait(at: 10) == 15)
        #expect(wait(at: 50 * 60) == 15)
        #expect(wait(at: 2 * 3600) == 5 * 60)
        #expect(wait(at: 3 * 24 * 3600) == 3600)
        #expect(wait(at: 10, mode: .lowFrequency) == 60)
    }

    @Test func wordsTimesAsTheSystemFormatDoes() {
        let now = Date()
        for age: TimeInterval in [30, 90, 10_800, 108_000, 864_000, 3_456_000] {
            let date = now.addingTimeInterval(-age)
            #expect(RelativeTimeText.words(for: date, at: now) == date.formatted(.relative(presentation: .named)))
        }
    }

    @Test func dailyLabelsRedrawAtMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        let schedule = RelativeTimeSchedule(date: sent, cadence: .daily, calendar: calendar)
        let evening = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 21, minute: 30))!
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 9))!
        #expect(schedule.next(after: evening) == midnight)
        let entries = Array(schedule.entries(from: evening, mode: .normal).prefix(3))
        #expect(entries == [evening, midnight, calendar.date(byAdding: .day, value: 1, to: midnight)!])
    }
}
