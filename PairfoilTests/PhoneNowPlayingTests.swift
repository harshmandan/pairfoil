//
//  PhoneNowPlayingTests.swift
//  PairfoilTests
//

import AppKit
import Foundation
import MediaPlayer
import Testing
@testable import Pairfoil

struct PhoneNowPlayingTests {
    private func track(_ title: String, playing: Bool) -> NowPlaying {
        var state = NowPlaying()
        state.title = title
        state.isPlaying = playing
        return state
    }

    @Test func showsThePhoneThatIsPlaying() {
        let phones = ["pixel": track("Song", playing: false), "tablet": track("Podcast", playing: true)]
        #expect(PhoneNowPlaying.pick(from: phones, current: nil) == "tablet")
        #expect(PhoneNowPlaying.pick(from: phones, current: "pixel") == "tablet")
    }

    @Test func staysOnTheShownPhoneWhilePausedOrBothPlay() {
        let paused = ["pixel": track("Song", playing: false)]
        #expect(PhoneNowPlaying.pick(from: paused, current: "pixel") == "pixel")

        let both = ["pixel": track("Song", playing: true), "tablet": track("Podcast", playing: true)]
        #expect(PhoneNowPlaying.pick(from: both, current: "tablet") == "tablet")
        #expect(PhoneNowPlaying.pick(from: both, current: "pixel") == "pixel")
    }

    @Test func showsNothingWithoutATrack() {
        #expect(PhoneNowPlaying.pick(from: [:], current: nil) == nil)
        #expect(PhoneNowPlaying.pick(from: ["pixel": NowPlaying()], current: "pixel") == nil)
        // A paused phone that was never shown doesn't take over Now Playing.
        #expect(PhoneNowPlaying.pick(from: ["pixel": track("Song", playing: false)], current: nil) == nil)
    }

    @Test func fillsInTheTrack() {
        var state = track("Midnight City", playing: true)
        state.artist = "M83"
        state.album = "Hurry Up, We're Dreaming"
        state.length = 241_500
        state.position = 30_000
        let info = PhoneNowPlaying.info(for: state)
        #expect(info[MPMediaItemPropertyTitle] as? String == "Midnight City")
        #expect(info[MPMediaItemPropertyArtist] as? String == "M83")
        #expect(info[MPMediaItemPropertyAlbumTitle] as? String == "Hurry Up, We're Dreaming")
        #expect(info[MPMediaItemPropertyPlaybackDuration] as? Double == 241.5)
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 30)
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1)
        #expect(info[MPNowPlayingInfoPropertyIsLiveStream] == nil)
    }

    @Test func pausedAndLiveTracks() {
        let info = PhoneNowPlaying.info(for: track("Radio", playing: false))
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
        #expect(info[MPNowPlayingInfoPropertyIsLiveStream] as? Bool == true)
        #expect(info[MPMediaItemPropertyPlaybackDuration] == nil)
        #expect(info[MPMediaItemPropertyArtist] == nil)
    }

    /// Pairfoil's own Now Playing entry must not be offered back to the
    /// phone as the Mac's media.
    @Test func theMacReaderSkipsPairfoil() throws {
        let ownId = try #require(Bundle.main.bundleIdentifier)
        let own: [String: Any] = ["title": "Song from the phone", "bundleIdentifier": ownId, "playing": true]
        #expect(NowPlayingReader.parse(own) == nil)
        let other: [String: Any] = ["title": "Song on the Mac", "bundleIdentifier": "com.example.Other", "playing": true]
        #expect(NowPlayingReader.parse(other)?.title == "Song on the Mac")
    }
}

struct PhoneArtworkTests {
    /// MediaPlayer asks on a thread of its own, which crashed the app.
    @Test func canBeAskedForOffTheMainThread() async throws {
        let context = try #require(CGContext(data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let size = await withCheckedContinuation { (continuation: CheckedContinuation<CGSize?, Never>) in
            Thread.detachNewThread {
                let artwork = PhoneNowPlaying.artwork(image)
                continuation.resume(returning: artwork.image(at: CGSize(width: 8, height: 4))?.size)
            }
        }
        #expect(size == CGSize(width: 8, height: 4))
    }
}
