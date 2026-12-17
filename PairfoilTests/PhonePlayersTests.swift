//
//  PhonePlayersTests.swift
//  PairfoilTests
//

import Foundation
import Testing
@testable import Pairfoil

struct PhonePlayersTests {
    @Test @MainActor func aClosedPlayerLeavesNothingOnShow() {
        var podcast = NowPlaying(), music = NowPlaying()
        podcast.player = "Podcasts"
        music.player = "Music"
        var phone = MediaControlPlugin.PhoneMedia(nowPlaying: podcast, players: ["Podcasts", "Music"], chosenPlayer: "Podcasts",
                                                  albumArt: Data([1]), playerStates: ["Podcasts": podcast, "Music": music],
                                                  artURLByPlayer: ["Podcasts": "p", "Music": "m"], albumArtURL: "p")
        var same = phone
        same.keepOnly(["Music", "Podcasts"])
        #expect(same.nowPlaying == podcast && same.albumArt != nil && same.chosenPlayer == "Podcasts")

        phone.keepOnly(["Music"])
        #expect(phone.nowPlaying == nil && phone.albumArt == nil && phone.albumArtURL == nil && phone.chosenPlayer == nil)
        #expect(phone.playerStates.keys.sorted() == ["Music"])
        #expect(phone.artURLByPlayer == ["Music": "m"])
        #expect(MediaControlPlugin.playerToShow(chosen: nil, shown: nil, states: phone.playerStates, order: phone.players) == "Music")
    }
}
