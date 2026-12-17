//
//  MediaRateLoopShuffleTests.swift
//  PairfoilTests
//
//  Playback speed, repeat and shuffle, both ways: the phone's players
//  (mprisremote) and this Mac's (mpriscontrol).
//

import Foundation
import MediaPlayer
import Testing
@testable import Pairfoil

struct MediaRateLoopShuffleTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func report(_ body: [String: Any]) -> NetworkPacket {
        NetworkPacket(type: PacketType.mpris, body: ["player": "Pocket Casts"].merging(body) { _, new in new })
    }

    // MARK: - The phone's players

    @Test func readsRateLoopAndShuffle() {
        let state = NowPlaying.applying(report([
            "title": "Episode", "isPlaying": true, "pos": 10_000, "length": 600_000,
            "rate": 1.5, "loopStatus": "Playlist", "shuffle": true,
        ]), to: NowPlaying(), at: start)
        #expect(state.rate == 1.5)
        #expect(state.loopStatus == "Playlist")
        #expect(state.shuffle == true)
        #expect(state.position == 10_000)
        #expect(state.positionDate == start)
    }

    /// Android's own players report neither, and then there are no buttons.
    @Test func noLoopOrShuffleUntilReported() {
        let state = NowPlaying.applying(report(["title": "Song", "isPlaying": true, "rate": 1.0]), to: NowPlaying(), at: start)
        #expect(state.loopStatus == nil)
        #expect(state.shuffle == nil)
        // A later partial report keeps what an earlier one said.
        let withLoop = NowPlaying.applying(report(["loopStatus": "Track", "shuffle": false]), to: state, at: start)
        let later = NowPlaying.applying(report(["volume": 40]), to: withLoop, at: start)
        #expect(later.loopStatus == "Track")
        #expect(later.shuffle == false)
    }

    @Test func positionRunsAtTheReportedRate() {
        let state = NowPlaying.applying(report([
            "isPlaying": true, "pos": 60_000, "length": 600_000, "rate": 2.0,
        ]), to: NowPlaying(), at: start)
        // Ten seconds at 2x is twenty seconds of the episode.
        #expect(state.position(at: start.addingTimeInterval(10)) == 80_000)
        // Never past the end.
        #expect(state.position(at: start.addingTimeInterval(1_000)) == 600_000)
    }

    @Test func pausedPositionStaysPut() {
        let state = NowPlaying.applying(report([
            "isPlaying": false, "pos": 60_000, "length": 600_000, "rate": 1.5,
        ]), to: NowPlaying(), at: start)
        #expect(state.position(at: start.addingTimeInterval(30)) == 60_000)
    }

    /// Without the rate the old code counted at 1x, a third behind at 1.5x.
    @Test func defaultRateIsNormalSpeed() {
        let state = NowPlaying.applying(report(["isPlaying": true, "pos": 0, "length": 600_000]), to: NowPlaying(), at: start)
        #expect(state.rate == 1)
        #expect(state.position(at: start.addingTimeInterval(5)) == 5_000)
    }

    /// A speed change without a position: the time so far ran at the old
    /// speed, as KDE's MprisRemotePlayer does it.
    @Test func rateChangeKeepsTimeSoFar() {
        let playing = NowPlaying.applying(report(["isPlaying": true, "pos": 0, "length": 600_000, "rate": 1.0]),
                                          to: NowPlaying(), at: start)
        let faster = NowPlaying.applying(report(["rate": 2.0]), to: playing, at: start.addingTimeInterval(10))
        #expect(faster.position(at: start.addingTimeInterval(10)) == 10_000)
        #expect(faster.position(at: start.addingTimeInterval(15)) == 20_000)
    }

    @Test func zeroRateIsIgnored() {
        let playing = NowPlaying.applying(report(["isPlaying": true, "pos": 0, "rate": 1.5]), to: NowPlaying(), at: start)
        let bogus = NowPlaying.applying(report(["rate": 0.0]), to: playing, at: start)
        #expect(bogus.rate == 1.5)
    }

    @Test func pausingWithoutAPositionFreezesWhereItGot() {
        let playing = NowPlaying.applying(report(["isPlaying": true, "pos": 0, "length": 600_000]), to: NowPlaying(), at: start)
        let paused = NowPlaying.applying(report(["isPlaying": false]), to: playing, at: start.addingTimeInterval(7))
        #expect(paused.position(at: start.addingTimeInterval(100)) == 7_000)
    }

    @Test func repeatCyclesAsOnAndroid() {
        #expect(NowPlaying.loopStatus(after: "None") == "Track")
        #expect(NowPlaying.loopStatus(after: "Track") == "Playlist")
        #expect(NowPlaying.loopStatus(after: "Playlist") == "None")
        #expect(NowPlaying.loopStatus(after: nil) == "None")
    }

    @Test func nowPlayingInfoUsesTheRate() {
        var state = NowPlaying.applying(report([
            "title": "Episode", "isPlaying": true, "pos": 30_000, "length": 600_000, "rate": 1.5,
        ]), to: NowPlaying(), at: start)
        var info = PhoneNowPlaying.info(for: state, at: start.addingTimeInterval(2))
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.5)
        #expect(info[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1)
        // Run forward to when the info is handed over: 2 s at 1.5x.
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 33)

        state.isPlaying = false
        info = PhoneNowPlaying.info(for: state, at: start)
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
    }

    @Test func repeatTypesMapBothWays() {
        for status in ["None", "Track", "Playlist"] {
            #expect(PhoneNowPlaying.loopStatus(for: PhoneNowPlaying.repeatType(for: status)) == status)
        }
        #expect(PhoneNowPlaying.repeatType(for: nil) == .off)
    }

    @Test func progressTimesFormat() {
        #expect(MediaProgress.format(187_000) == "3:07")
        #expect(MediaProgress.format(3_727_000) == "1:02:07")
        #expect(MediaProgress.format(-5) == "0:00")
    }

    // MARK: - This Mac's player

    private func macTrack() -> MacNowPlaying {
        var state = MacNowPlaying()
        state.title = "Song"
        state.app = "com.apple.Music"
        state.isPlaying = true
        state.duration = 200
        return state
    }

    @Test func readsTheMacsRateRepeatAndShuffle() {
        let payload: [String: Any] = ["title": "Song", "bundleIdentifier": "com.apple.Music", "playing": true,
                                      "playbackRate": 1.25, "repeatMode": 3, "shuffleMode": 1]
        let state = NowPlayingReader.parse(payload)
        #expect(state?.rate == 1.25)
        #expect(state?.repeatMode == 3)
        #expect(state?.shuffleMode == 1)

        // Paused reads as 0, which isn't a speed.
        let paused = NowPlayingReader.parse(["title": "Song", "bundleIdentifier": "com.apple.Music", "playbackRate": 0])
        #expect(paused?.rate == 1)
        #expect(paused?.repeatMode == nil)
    }

    @Test func sendsRateLoopAndShuffleToThePhone() {
        var state = macTrack()
        state.rate = 2
        state.repeatMode = 2
        state.shuffleMode = 3
        let body = MacMediaPlugin.nowPlayingBody(state, volume: 50, isPlaying: true)
        #expect(body["rate"] as? Double == 2)
        #expect(body["loopStatus"] as? String == "Track")
        #expect(body["shuffle"] as? Bool == true)
    }

    /// An app that doesn't report repeat or shuffle gets no buttons on the phone.
    @Test func leavesOutWhatTheAppDoesntReport() {
        let body = MacMediaPlugin.nowPlayingBody(macTrack(), volume: 50, isPlaying: true)
        #expect(body["rate"] as? Double == 1)
        #expect(body["loopStatus"] == nil)
        #expect(body["shuffle"] == nil)

        let nothing = MacMediaPlugin.nowPlayingBody(nil, volume: 50, isPlaying: false)
        #expect(nothing["rate"] == nil)
        #expect(nothing["loopStatus"] == nil)
    }

    @Test func macRepeatAndShuffleModesMapBothWays() {
        for status in ["None", "Track", "Playlist"] {
            #expect(MacNowPlaying.loopStatus(repeatMode: MacNowPlaying.repeatMode(loopStatus: status)) == status)
        }
        #expect(MacNowPlaying.loopStatus(repeatMode: 0) == nil)
        #expect(MacNowPlaying.repeatMode(loopStatus: "Sideways") == nil)
        #expect(MacNowPlaying.shuffle(shuffleMode: 2) == true)
        #expect(MacNowPlaying.shuffle(shuffleMode: 1) == false)
        #expect(MacNowPlaying.shuffle(shuffleMode: 0) == nil)
        #expect(MacNowPlaying.shuffleMode(shuffle: true) == 3)
        #expect(MacNowPlaying.shuffleMode(shuffle: false) == 1)
    }

    @Test func macPositionRunsAtItsRate() {
        var state = macTrack()
        state.rate = 2
        state.elapsed = 10
        state.timestamp = Date().addingTimeInterval(-5)
        #expect(abs(state.position - 20) < 0.5)
    }
}

struct NowPlayingRepeatTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1000)

    private func playing(at elapsed: Double, time: Date) -> MacNowPlaying {
        var state = MacNowPlaying()
        state.title = "Song"
        state.isPlaying = true
        state.duration = 200
        state.elapsed = elapsed
        state.timestamp = time
        return state
    }

    @Test func aRepeatWithOnlyANewTimestampIsNotNew() {
        let old = playing(at: 10, time: start)
        let new = playing(at: 15, time: start.addingTimeInterval(5))
        #expect(!NowPlayingReader.differs(new, from: old))
    }

    @Test func aSeekIsNew() {
        let old = playing(at: 10, time: start)
        let new = playing(at: 90, time: start.addingTimeInterval(5))
        #expect(NowPlayingReader.differs(new, from: old))
    }

    @Test func aPauseIsNew() {
        let old = playing(at: 10, time: start)
        var new = playing(at: 15, time: start.addingTimeInterval(5))
        new.isPlaying = false
        #expect(NowPlayingReader.differs(new, from: old))
    }
}
