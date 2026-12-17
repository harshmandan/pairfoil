//
//  CallMediaPauserTests.swift
//  PairfoilTests
//
//  The pauser must only ever pause what is known to be playing, and only
//  resume what it paused. A wrong guess here starts music during a call.
//

import Foundation
import Testing
@testable import Pairfoil

/// A Now Playing app that obeys commands, and records what it was sent.
@MainActor
final class FakeMedia {
    var status: NowPlayingStatus
    var sent: [MediaRemote.Command] = []
    var toggles = 0
    /// Safari-like: ignores explicit commands, only the ⏯ key works.
    var ignoresCommands = false
    var isEnabled = true
    var options = CallMediaPauser.Options()
    var output = "speakers"
    var muted = ["speakers": false, "headphones": true]

    init(_ status: NowPlayingStatus) { self.status = status }

    var media: CallMediaPauser.Media {
        CallMediaPauser.Media(
            status: { self.status },
            send: { command in
                self.sent.append(command)
                guard !self.ignoresCommands else { return }
                self.apply(command)
            },
            pressPlayPause: {
                self.toggles += 1
                self.apply(.togglePlayPause)
                return true
            },
            isEnabled: { self.isEnabled },
            options: { self.options },
            mute: {
                let output = self.output
                guard self.muted[output] == false else { return nil }
                self.muted[output] = true
                return { self.muted[output] = false }
            }
        )
    }

    private func apply(_ command: MediaRemote.Command) {
        switch (command, status) {
        case (.pause, .playing(let app)), (.togglePlayPause, .playing(let app)):
            status = .notPlaying(app: app)
        case (.play, .notPlaying(let app?)), (.togglePlayPause, .notPlaying(let app?)):
            status = .playing(app: app)
        default:
            break
        }
    }

    func pauser() -> CallMediaPauser {
        CallMediaPauser(media: media, resumeDelay: .milliseconds(20), checkDelay: .milliseconds(20))
    }
}

@MainActor
@Suite struct CallMediaPauserTests {
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(150))
    }

    /// Waits for `condition` instead of a fixed time: under load (several
    /// builds at once) the pauser's short delays and main-actor hops can take
    /// longer than any fixed sleep.
    private func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func pausesWhatIsPlayingAndResumesItAfterTheCall() async throws {
        let fake = FakeMedia(.playing(app: "com.apple.Music"))
        let pauser = fake.pauser()

        pauser.callStarted("phone")
        #expect(fake.sent == [.pause])
        #expect(fake.status == .notPlaying(app: "com.apple.Music"))
        #expect(pauser.pausedApp == "com.apple.Music")

        pauser.callEnded("phone")
        try await settle()
        #expect(fake.sent == [.pause, .play])
        #expect(fake.status == .playing(app: "com.apple.Music"))
        #expect(pauser.pausedApp == nil)
        #expect(fake.toggles == 0)
    }

    @Test func doesNothingWhenNothingIsPlaying() async throws {
        let fake = FakeMedia(.notPlaying(app: "com.apple.Music"))
        let pauser = fake.pauser()
        pauser.callStarted("phone")
        pauser.callEnded("phone")
        try await settle()
        #expect(fake.sent.isEmpty)
        #expect(fake.toggles == 0)
        #expect(fake.status == .notPlaying(app: "com.apple.Music"))
    }

    @Test func doesNothingWhenTheStateIsUnknown() async throws {
        let fake = FakeMedia(.unknown)
        let pauser = fake.pauser()
        pauser.callStarted("phone")
        pauser.callEnded("phone")
        try await settle()
        #expect(fake.sent.isEmpty)
        #expect(fake.toggles == 0)
    }

    @Test func doesNothingWhenTurnedOff() async throws {
        let fake = FakeMedia(.playing(app: "com.apple.Music"))
        fake.isEnabled = false
        let pauser = fake.pauser()
        pauser.callStarted("phone")
        pauser.callEnded("phone")
        try await settle()
        #expect(fake.sent.isEmpty)
        #expect(fake.status == .playing(app: "com.apple.Music"))
    }

    @Test func staysPausedFromRingingToTalking() async throws {
        let fake = FakeMedia(.playing(app: "com.apple.Music"))
        let pauser = fake.pauser()
        pauser.callStarted("phone")      // ringing
        pauser.callEnded("phone")        // ringing ends as the call is answered
        pauser.callStarted("phone")      // talking
        try await settle()
        #expect(fake.sent == [.pause])
        #expect(fake.status == .notPlaying(app: "com.apple.Music"))
        pauser.callEnded("phone")
        try await settle()
        #expect(fake.status == .playing(app: "com.apple.Music"))
    }

    @Test func waitsForTheLastPhone() async throws {
        let fake = FakeMedia(.playing(app: "com.apple.Music"))
        let pauser = fake.pauser()
        pauser.callStarted("a")
        pauser.callStarted("b")
        pauser.callEnded("a")
        try await settle()
        #expect(fake.status == .notPlaying(app: "com.apple.Music"))
        pauser.callEnded("b")
        try await settle()
        #expect(fake.status == .playing(app: "com.apple.Music"))
    }

    @Test func leavesAnotherAppAloneAfterTheCall() async throws {
        let fake = FakeMedia(.playing(app: "com.apple.Music"))
        let pauser = fake.pauser()
        pauser.callStarted("phone")
        fake.status = .notPlaying(app: "com.spotify.client")
        pauser.callEnded("phone")
        try await settle()
        #expect(fake.sent == [.pause])
        #expect(fake.status == .notPlaying(app: "com.spotify.client"))
    }

    @Test func leavesWhatTheUserStartedDuringTheCall() async throws {
        let fake = FakeMedia(.playing(app: "com.apple.Music"))
        let pauser = fake.pauser()
        pauser.callStarted("phone")
        fake.status = .playing(app: "com.apple.Safari")
        pauser.callEnded("phone")
        try await settle()
        #expect(fake.sent == [.pause])
        #expect(fake.toggles == 0)
    }

    @Test func pressesTheKeyOnlyForAPlayerThatIgnoredTheCommand() async throws {
        let fake = FakeMedia(.playing(app: "com.apple.Safari"))
        fake.ignoresCommands = true
        let pauser = fake.pauser()
        pauser.callStarted("phone")
        try await waitUntil { fake.toggles == 1 }
        #expect(fake.toggles == 1)
        #expect(fake.status == .notPlaying(app: "com.apple.Safari"))
        pauser.callEnded("phone")
        try await waitUntil { fake.toggles == 2 }
        #expect(fake.toggles == 2)
        #expect(fake.status == .playing(app: "com.apple.Safari"))
    }

    @Test func resumesWithAnExplicitPlayWhenTheReaderStopped() async throws {
        let fake = FakeMedia(.playing(app: "com.apple.Music"))
        let pauser = fake.pauser()
        pauser.callStarted("phone")
        // The phone dropped and the reader stopped with it.
        fake.status = .unknown
        pauser.callEnded("phone")
        try await settle()
        #expect(fake.sent == [.pause, .play])
        #expect(fake.toggles == 0)
    }

    // MARK: - KDE's pausemusic options

    @Test func onlyOnceAnsweredLeavesRingingAlone() async throws {
        let media = FakeMedia(.playing(app: "Music"))
        media.options.pausesWhenRinging = false
        let pauser = media.pauser()
        pauser.callStarted("phone")
        #expect(media.sent.isEmpty)
        pauser.callStarted("phone", answered: true)
        #expect(media.sent == [.pause])
        pauser.callEnded("phone")
        try await settle()
        #expect(media.sent == [.pause, .play])
    }

    @Test func mutingInsteadOfPausingUnmutesAfterwards() async throws {
        let media = FakeMedia(.playing(app: "Music"))
        media.options.mutes = true
        let pauser = media.pauser()
        pauser.callStarted("phone")
        #expect(media.muted["speakers"] == true)
        #expect(media.sent.isEmpty)
        // Headphones the user keeps muted, connected during the call: only
        // what was muted for it is unmuted.
        media.output = "headphones"
        pauser.callEnded("phone")
        try await settle()
        #expect(media.muted == ["speakers": false, "headphones": true])
    }

    @Test func aMacMutedByTheUserStaysMuted() async throws {
        let media = FakeMedia(.playing(app: "Music"))
        media.options.mutes = true
        media.muted["speakers"] = true
        let pauser = media.pauser()
        pauser.callStarted("phone")
        pauser.callEnded("phone")
        try await settle()
        #expect(media.muted["speakers"] == true)
        #expect(!pauser.mutedForCall)
    }

    @Test func notResumingLeavesItPaused() async throws {
        let media = FakeMedia(.playing(app: "Music"))
        media.options.resumes = false
        let pauser = media.pauser()
        pauser.callStarted("phone")
        pauser.callEnded("phone")
        try await settle()
        #expect(media.sent == [.pause])
        #expect(pauser.pausedApp == nil)
    }
}

struct AudioOutputTests {
    @Test func findsTheSameOutputOrNone() {
        let speakers = AudioOutput(id: 10, uid: "speakers")
        #expect(speakers.find(uid: { [10: "speakers", 11: "headphones"][$0] }, outputs: { [11, 10] }) == 10)
        // Plugged in again under a new number, its old one now another's.
        #expect(speakers.find(uid: { [10: "headphones", 12: "speakers"][$0] }, outputs: { [10, 12] }) == 12)
        // Gone: no other output is touched.
        #expect(speakers.find(uid: { [10: "headphones"][$0] }, outputs: { [10] }) == nil)
        #expect(AudioOutput(id: 10, uid: nil).find(uid: { _ in nil }, outputs: { [10] }) == nil)
    }
}
