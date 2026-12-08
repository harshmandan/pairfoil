//
//  MessageDateTests.swift
//  PairfoilTests
//
//  Messages' day labels count calendar days, not 24-hour periods.
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
struct MessageDateTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func day(_ then: Date, at now: Date) -> MessageDate.Day {
        MessageDate.day(of: then, now: now, calendar: calendar)
    }

    @Test func lastMondayIsNotToday() {
        // Monday 7 December 2026, 09:00; the message is from Monday 30 November, 10:00:
        // 6 days 23 hours ago, but a week ago by the calendar.
        #expect(day(date(30, 10, month: 11), at: date(7, 9)) == .earlier)
    }

    @Test func daysAreCalendarDays() {
        let now = date(7, 9)
        #expect(day(date(7, 0, 1), at: now) == .today)
        // Late last night is yesterday, though under 24 hours ago.
        #expect(day(date(6, 23, 59), at: now) == .yesterday)
        #expect(day(date(5, 10), at: now) == .thisWeek)
        // Tuesday 1 December, 23:00: six calendar days back.
        #expect(day(date(1, 23), at: now) == .thisWeek)
        #expect(day(date(1, 0, 1), at: now) == .thisWeek)
    }

    @Test func futureDatesShowTheDate() {
        let now = date(7, 9)
        #expect(day(date(7, 18), at: now) == .today)
        #expect(day(date(9, 9), at: now) == .earlier)
    }
}
