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

    @Test func browsesAndPollsWhileAPairedDeviceIsAwayOrTheUserIsLooking() {
        func search(_ paired: Set<String>, _ connected: Set<String>, looking: Bool = false, idle: Bool = false) -> Bool {
            DiscoverySchedule.shouldSearch(paired: paired, connected: connected, userLooking: looking, idle: idle)
        }
        // Every paired device connected: nothing to find.
        #expect(!search(["a", "b"], ["a", "b"]))
        // One away, or all of them.
        #expect(search(["a", "b"], ["b"]))
        #expect(search(["a"], []))
        // Nothing paired: only while the user is looking for a new device.
        #expect(!search([], []))
        #expect(search([], [], looking: true))
        #expect(search(["a"], ["a"], looking: true))
        // A connection to an unpaired device doesn't count as a paired one.
        #expect(search(["a"], ["x"]))
        // Asleep or displays off: never.
        #expect(!search(["a"], [], idle: true))
        #expect(!search([], [], looking: true, idle: true))
    }

    @Test func redialsWhereThePhoneWasVerifiedBeforeWhereItWasHeard() {
        typealias Endpoint = (host: String, port: Int)
        func hosts(_ verified: (host: String, port: Int?)?, _ heard: Endpoint?) -> [String] {
            PairfoilService.redialEndpoints(verified: verified, heard: heard).map { "\($0.host):\($0.port)" }
        }
        #expect(hosts(("10.0.0.5", nil), ("10.0.0.9", 1720)) == ["10.0.0.5:1716", "10.0.0.9:1720"])
        #expect(hosts(("10.0.0.5", 1717), ("10.0.0.9", 1720)) == ["10.0.0.5:1717", "10.0.0.9:1720"])
        // The same address: the port it says it listens on.
        #expect(hosts(("10.0.0.5", nil), ("10.0.0.5", 1720)) == ["10.0.0.5:1720"])
        #expect(hosts(nil, ("10.0.0.9", 1720)) == ["10.0.0.9:1720"])
        #expect(hosts(("10.0.0.5", nil), nil) == ["10.0.0.5:1716"])
        #expect(hosts(nil, nil).isEmpty)
    }

    @Test func bindingIsRetriedLessAndLessOften() {
        let retry = BindRetry(queue: DispatchQueue(label: "BindRetryTests"))
        #expect(retry.delay == 10)
        retry.schedule {}
        #expect(retry.delay == 20)
        // One is waiting already.
        retry.schedule {}
        #expect(retry.delay == 20)
        for _ in 0..<8 { retry.reset(); retry.schedule {} }
        #expect(retry.delay == 20)
        retry.reset()
        #expect(retry.delay == BindRetry.firstDelay)
    }

    @Test func activityIsLoggedOnceAnHourWithTheNextEvent() {
        let start = Date(timeIntervalSince1970: 0)
        var lines: [String] = []
        let log = DiscoveryActivityLog(now: start) { lines.append($0) }
        log.record(.announceRound, now: start.addingTimeInterval(10))
        log.record(.tailscalePoll, now: start.addingTimeInterval(20))
        log.record(.announceRound, now: start.addingTimeInterval(3599))
        #expect(lines.isEmpty)
        // The event that crosses the hour is counted in it.
        log.record(.wake, now: start.addingTimeInterval(3700))
        #expect(lines.count == 1)
        #expect(lines.first?.contains("2 announce rounds") == true)
        #expect(lines.first?.contains("1 tailscale polls") == true)
        #expect(lines.first?.contains("1 wakes") == true)
        #expect(lines.first?.contains("0 mDNS browse starts") == true)
        // And the count starts again.
        log.record(.wake, now: start.addingTimeInterval(3800))
        #expect(lines.count == 1)
    }
}
