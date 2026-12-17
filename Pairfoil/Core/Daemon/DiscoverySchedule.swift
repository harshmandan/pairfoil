//
//  DiscoverySchedule.swift
//  Pairfoil
//
//  When Pairfoil goes looking for phones, kept apart from the timers and
//  sockets so it can be tested. KDE Connect on Android opens a TLS
//  connection to whoever announces, so every announcement costs every phone
//  on the network a radio wakeup; and the mDNS browse and the `tailscale`
//  poll cost this Mac CPU wakeups and a process spawn a minute. So each runs
//  only while it can find something.
//

import Foundation

nonisolated struct DiscoverySchedule: Equatable {
    /// The first routine announcement after a paired device goes away.
    static let firstInterval: TimeInterval = 45
    /// Long enough that a phone left at the office costs little overnight,
    /// short enough that one that comes back without announcing itself
    /// (KDE Connect on Android announces when it joins a network) is found.
    static let maxInterval: TimeInterval = 15 * 60
    /// How long opening the popover, a window or "Look for Devices" keeps
    /// the mDNS browse and the Tailscale poll running for a new device.
    static let lookingWindow: TimeInterval = 2 * 60

    /// The wait before routine announcement number `round`, from 0: 45 s,
    /// then doubling up to 15 min.
    static func interval(forRound round: Int) -> TimeInterval {
        // Past 2^5 the cap has long been reached; also keeps the shift small.
        min(firstInterval * Double(1 << min(max(round, 0), 5)), maxInterval)
    }

    /// Routine announcements so far since the last reset.
    private(set) var round = 0

    /// The wait before the next routine announcement, and counts it.
    mutating func nextInterval() -> TimeInterval {
        defer { round += 1 }
        return Self.interval(forRound: round)
    }

    /// Something happened that makes a phone likely to be reachable again,
    /// so the next announcement goes out soon.
    enum Reset {
        case networkChanged, woke, userLooked, deviceLeft
    }

    mutating func reset(_ reason: Reset) {
        round = 0
    }

    /// Paired devices that aren't connected.
    static func away(paired: Set<String>, connected: Set<String>) -> Set<String> {
        paired.subtracting(connected)
    }

    /// Routine announcements only invite paired phones back: a new phone
    /// announces itself, and the user looking announces on its own. Nothing
    /// while the Mac sleeps or its displays are off.
    static func shouldAnnounce(paired: Set<String>, connected: Set<String>, idle: Bool) -> Bool {
        !idle && !away(paired: paired, connected: connected).isEmpty
    }

    /// The mDNS browse and the Tailscale poll: while a paired device is away,
    /// or the user is looking for a new one. Once every paired device is
    /// connected neither has anything to add. The mDNS registration, which
    /// lets phones find this Mac, isn't covered by this and stays on.
    static func shouldSearch(paired: Set<String>, connected: Set<String>, userLooking: Bool, idle: Bool) -> Bool {
        !idle && (userLooking || !away(paired: paired, connected: connected).isEmpty)
    }
}

/// Counts discovery traffic and logs it once an hour, so how much Pairfoil
/// wakes the network overnight can be measured. Logs lazily, with the next
/// event after the hour is up, so counting never wakes anything by itself.
nonisolated final class DiscoveryActivityLog: @unchecked Sendable {
    static let shared = DiscoveryActivityLog()

    enum Event: String, CaseIterable {
        /// A round of announcements to known addresses and broadcast addresses.
        case announceRound = "announce rounds"
        /// One announcement to one address, as reaching out sends them.
        case directAnnouncement = "direct announcements"
        case browseStart = "mDNS browse starts"
        case browseStop = "mDNS browse stops"
        case mdnsResolve = "mDNS resolves"
        case tailscalePoll = "tailscale polls"
        case wake = "wakes"
    }

    private let lock = NSLock()
    private var counts: [Event: Int] = [:]
    private var since: Date
    private let period: TimeInterval
    private let log: (String) -> Void

    init(period: TimeInterval = 3600, now: Date = .now, log: @escaping (String) -> Void = { PairfoilLog($0) }) {
        self.period = period
        self.since = now
        self.log = log
    }

    func record(_ event: Event, now: Date = .now) {
        let summary: String? = lock.withLock {
            counts[event, default: 0] += 1
            guard now.timeIntervalSince(since) >= period else { return nil }
            let minutes = Int(now.timeIntervalSince(since) / 60)
            let parts = Event.allCases.map { "\(counts[$0] ?? 0) \($0.rawValue)" }
            counts = [:]
            since = now
            return "[Discovery] In the last \(minutes) min: " + parts.joined(separator: ", ")
        }
        if let summary { log(summary) }
    }
}
