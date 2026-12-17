//
//  AwayMediaTests.swift
//  PairfoilTests
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
@Suite struct AwayMediaTests {
    private static func defaults(resumeWithin: Int? = nil) -> UserDefaults {
        let name = "AwayMediaTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        if let resumeWithin { defaults.set(resumeWithin, forKey: AwayMedia.resumeWithinKey) }
        return defaults
    }

    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    private static func away(_ media: FakeMedia, clock: Clock, resumeWithin: Int? = nil) -> AwayMedia {
        AwayMedia(media: media.media, defaults: defaults(resumeWithin: resumeWithin), now: { clock.now },
                  statusPoll: .milliseconds(10))
    }

    /// Lets a return's wait for the reader finish.
    private static func settle(_ away: AwayMedia) async {
        await away.resumeTask?.value
    }

    // MARK: - Leaving

    @Test func pausesWhatIsPlayingWhenThePhoneLeaves() {
        let media = FakeMedia(.playing(app: "com.apple.Music"))
        let away = Self.away(media, clock: Clock())
        away.phoneLeft("phone", anotherPhoneHere: false)
        #expect(media.status == .notPlaying(app: "com.apple.Music"))
        #expect(media.sent == [.pause])
        #expect(away.paused?.app == "com.apple.Music")
    }

    @Test func doesNothingWhenOff() {
        let media = FakeMedia(.playing(app: "com.apple.Music"))
        media.isEnabled = false
        let away = Self.away(media, clock: Clock())
        away.phoneLeft("phone", anotherPhoneHere: false)
        #expect(media.sent.isEmpty)
    }

    @Test func anotherPhoneStillHereKeepsItPlaying() {
        let media = FakeMedia(.playing(app: "com.apple.Music"))
        let away = Self.away(media, clock: Clock())
        away.phoneLeft("phone", anotherPhoneHere: true)
        #expect(media.sent.isEmpty)
    }

    @Test func sendsNothingWhenNothingIsKnownToPlay() {
        for status in [NowPlayingStatus.unknown, .notPlaying(app: "com.apple.Music"), .notPlaying(app: nil)] {
            let media = FakeMedia(status)
            let away = Self.away(media, clock: Clock())
            away.phoneLeft("phone", anotherPhoneHere: false)
            #expect(media.sent.isEmpty)
            #expect(away.paused == nil)
        }
    }

    @Test func aNetworkChangeOnTheMacIsNotLeaving() {
        let dropped = Date(timeIntervalSinceReferenceDate: 1000)
        // The Mac's network changed a moment before every phone dropped.
        #expect(!AwayLock.hasLeft(isBack: false, disconnectedAt: dropped, networkChangedAt: dropped.addingTimeInterval(-2)))
        #expect(!AwayLock.hasLeft(isBack: false, disconnectedAt: dropped, networkChangedAt: dropped.addingTimeInterval(10)))
        // The network was steady: the phone went.
        #expect(AwayLock.hasLeft(isBack: false, disconnectedAt: dropped, networkChangedAt: dropped.addingTimeInterval(-600)))
        // Back within the grace: it never left.
        #expect(!AwayLock.hasLeft(isBack: true, disconnectedAt: dropped, networkChangedAt: .distantPast))
    }

    @Test func aConnectionDyingJustAfterWakeIsNotLeaving() {
        let dropped = Date(timeIntervalSinceReferenceDate: 1000)
        // Noticed 40 s after the lid opened: it died while the Mac slept.
        #expect(!AwayLock.hasLeft(isBack: false, disconnectedAt: dropped, networkChangedAt: .distantPast,
                                  wokeAt: dropped.addingTimeInterval(-40)))
        // Long after waking, it's the phone that went.
        #expect(AwayLock.hasLeft(isBack: false, disconnectedAt: dropped, networkChangedAt: .distantPast,
                                 wokeAt: dropped.addingTimeInterval(-600)))
    }

    // MARK: - Coming back

    @Test func playsAgainWhenThePhoneIsBackSoon() async {
        let media = FakeMedia(.playing(app: "com.apple.Music"))
        let clock = Clock()
        let away = Self.away(media, clock: clock)
        away.phoneLeft("phone", anotherPhoneHere: false)
        clock.now += 10 * 60
        away.phoneReturned("phone")
        await Self.settle(away)
        #expect(media.status == .playing(app: "com.apple.Music"))
        #expect(away.paused == nil)
    }

    @Test func staysPausedWhenBackTooLate() async {
        let media = FakeMedia(.playing(app: "com.apple.Music"))
        let clock = Clock()
        let away = Self.away(media, clock: clock, resumeWithin: 15)
        away.phoneLeft("phone", anotherPhoneHere: false)
        clock.now += 16 * 60
        away.phoneReturned("phone")
        await Self.settle(away)
        #expect(media.status == .notPlaying(app: "com.apple.Music"))
        #expect(away.paused == nil)
    }

    @Test func neverPlaysAgainWhenSetToNever() async {
        let media = FakeMedia(.playing(app: "com.apple.Music"))
        let away = Self.away(media, clock: Clock(), resumeWithin: 0)
        away.phoneLeft("phone", anotherPhoneHere: false)
        away.phoneReturned("phone")
        await Self.settle(away)
        #expect(media.sent == [.pause])
    }

    @Test func leavesSomethingElseAlone() async {
        let media = FakeMedia(.playing(app: "com.apple.Music"))
        let away = Self.away(media, clock: Clock())
        away.phoneLeft("phone", anotherPhoneHere: false)
        // Someone at the Mac started a video meanwhile.
        media.status = .notPlaying(app: "com.apple.TV")
        away.phoneReturned("phone")
        await Self.settle(away)
        #expect(media.sent == [.pause])
    }

    @Test func onlyThePhoneThatLeftBringsItBack() async {
        let media = FakeMedia(.playing(app: "com.apple.Music"))
        let away = Self.away(media, clock: Clock())
        away.phoneLeft("phone", anotherPhoneHere: false)
        away.phoneReturned("tablet")
        await Self.settle(away)
        #expect(media.sent == [.pause])
        #expect(away.paused != nil)

        away.forget("phone")
        away.phoneReturned("phone")
        await Self.settle(away)
        #expect(media.sent == [.pause])
    }

    @Test func waitsForTheReaderAfterReconnecting() async {
        let media = FakeMedia(.playing(app: "com.apple.Music"))
        let away = Self.away(media, clock: Clock())
        away.phoneLeft("phone", anotherPhoneHere: false)
        // The reader restarts with the connection: unknown for a moment.
        media.status = .unknown
        away.phoneReturned("phone")
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            media.status = .notPlaying(app: "com.apple.Music")
        }
        await Self.settle(away)
        #expect(media.sent == [.pause, .play])
    }
}
