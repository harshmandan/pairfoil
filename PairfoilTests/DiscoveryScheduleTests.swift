//
//  DiscoveryScheduleTests.swift
//  PairfoilTests
//
//  When Pairfoil announces itself and goes looking for phones.
//

import Foundation
import Testing
@testable import Pairfoil

struct DiscoveryScheduleTests {
    @Test func backoffDoublesFrom45SecondsUpTo15Minutes() {
        let waits = (0..<9).map(DiscoverySchedule.interval(forRound:))
        #expect(waits == [45, 90, 180, 360, 720, 900, 900, 900, 900])
        #expect(DiscoverySchedule.interval(forRound: 1000) == 900)
        #expect(DiscoverySchedule.interval(forRound: -1) == 45)
    }

    @Test func eachAnnouncementWaitsLongerThanTheLast() {
        var schedule = DiscoverySchedule()
        let waits = (0..<7).map { _ in schedule.nextInterval() }
        #expect(waits == [45, 90, 180, 360, 720, 900, 900])
        #expect(schedule.round == 7)
    }

    @Test(arguments: [DiscoverySchedule.Reset.networkChanged, .woke, .userLooked, .deviceLeft])
    func resetStartsAgainAtTheShortestWait(reason: DiscoverySchedule.Reset) {
        var schedule = DiscoverySchedule()
        for _ in 0..<5 { _ = schedule.nextInterval() }
        schedule.reset(reason)
        #expect(schedule.nextInterval() == 45)
        #expect(schedule.nextInterval() == 90)
    }

    @Test func announcesOnlyWhileAPairedDeviceIsAway() {
        // Nothing paired: a new phone announces itself.
        #expect(!DiscoverySchedule.shouldAnnounce(paired: [], connected: [], idle: false))
        // Everything connected: an announcement would only make them reconnect.
        #expect(!DiscoverySchedule.shouldAnnounce(paired: ["a", "b"], connected: ["a", "b"], idle: false))
        #expect(DiscoverySchedule.shouldAnnounce(paired: ["a", "b"], connected: ["a"], idle: false))
        #expect(DiscoverySchedule.shouldAnnounce(paired: ["a"], connected: [], idle: false))
        // Asleep or displays off: never.
        #expect(!DiscoverySchedule.shouldAnnounce(paired: ["a"], connected: [], idle: true))
    }
}
