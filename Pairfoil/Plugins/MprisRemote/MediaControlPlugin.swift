//
//  MediaControlPlugin.swift
//  Pairfoil
//

import Foundation
import Combine

/// What the phone's media player is currently doing.
nonisolated struct NowPlaying: Sendable, Equatable {
    var player: String = ""
    var title: String = ""
    var artist: String = ""
    var album: String = ""

    /// Track length in milliseconds, 0 when unknown (live streams).
    var length: Int = 0
    /// Playback position in milliseconds.
    var position: Int = 0

    var isPlaying: Bool = false
    var volume: Int = 0

    var canPlay: Bool = false
    var canPause: Bool = false
    var canGoNext: Bool = false
    var canGoPrevious: Bool = false
    var canSeek: Bool = false

    /// Playback speed, 1 for normal. The phone reports it so the position
    /// can be run forward between reports; counting at 1x left a podcast
    /// at 1.5x or 2x drifting further behind the phone every second.
    var rate: Double = 1
    /// When `position` was reported, to run it forward from. Nil for a
    /// position nobody reported (a track made in a test), which stays put.
    var positionDate: Date?

    /// "None", "Track" or "Playlist"; nil when the player doesn't say, and
    /// then there's no repeat button, as on the phone.
    var loopStatus: String?
    /// Nil when the player doesn't say, and then there's no shuffle button.
    var shuffle: Bool?

    /// Where playback is at `date`, in milliseconds: the reported position
    /// run forward at the reported speed while playing, never past the end.
    func position(at date: Date) -> Int {
        guard isPlaying, let positionDate else { return position }
        let elapsed = max(0, date.timeIntervalSince(positionDate)) * 1000 * rate
        let now = position + Int(elapsed)
        return length > 0 ? min(now, length) : now
    }

    /// The repeat setting a press on the repeat button moves to, in the
    /// order KDE Connect for Android cycles it.
    static func loopStatus(after current: String?) -> String {
        switch current {
        case "None": "Track"
        case "Track": "Playlist"
        default: "None"
        }
    }

    /// A player's state after one of its `kdeconnect.mpris` reports. Only
    /// the fields the packet has change: the phone sends a partial report
    /// when, say, only the volume moved.
    static func applying(_ packet: NetworkPacket, to old: NowPlaying, at now: Date = Date()) -> NowPlaying {
        var state = old
        if let title = packet.string(for: "title") { state.title = title }
        if let artist = packet.string(for: "artist") { state.artist = artist }
        if let album = packet.string(for: "album") { state.album = album }
        if packet.has("length") { state.length = packet.int(for: "length") }
        if packet.has("volume") { state.volume = packet.int(for: "volume") }
        let bools: [(String, WritableKeyPath<NowPlaying, Bool>)] = [
            ("isPlaying", \.isPlaying), ("canPlay", \.canPlay), ("canPause", \.canPause),
            ("canGoNext", \.canGoNext), ("canGoPrevious", \.canGoPrevious), ("canSeek", \.canSeek),
        ]
        for (key, field) in bools where packet.has(key) { state[keyPath: field] = packet.bool(for: key) }
        if let loop = packet.string(for: "loopStatus") { state.loopStatus = loop }
        if packet.has("shuffle") { state.shuffle = packet.bool(for: "shuffle") }

        // A speed of 0 or less isn't a speed (KDE ignores it too). Android
        // reports 1 while paused, so pausing doesn't lose the speed.
        let reported = packet.double(for: "rate", default: old.rate)
        let rate = reported > 0 ? reported : old.rate

        if packet.has("pos") {
            state.position = packet.int(for: "pos")
            state.positionDate = now
        } else if rate != old.rate || state.isPlaying != old.isPlaying {
            // The time so far ran at the old speed, or while playing; only
            // what comes next runs at the new speed (KDE does the same).
            state.position = old.position(at: now)
            state.positionDate = now
        }
        state.rate = rate
        return state
    }
}

/// Controls the phone's media player (upstream's `mprisremote`).
///
/// Commands go out as `kdeconnect.mpris.request`; state comes back as
/// `kdeconnect.mpris`. Album art, when offered, arrives as a separate payload
/// flagged by `transferringAlbumArt`.
final class MediaControlPlugin: ObservableObject, PairfoilPlugin {

    let supportedPacketTypes = [PacketType.mpris]

    /// What one phone's media players are doing.
    struct PhoneMedia {
        /// The shown player's track.
        var nowPlaying: NowPlaying?
        /// Players advertised by the phone.
        var players: [String] = []
        /// The player chosen in the picker; none means follow whichever is playing.
        var chosenPlayer: String?
        /// Album art for the shown track, from the payload when offered.
        var albumArt: Data?
        /// Each player's state. The phone reports each player separately;
        /// merging them made the display flip between apps.
        var playerStates: [String: NowPlaying] = [:]
        /// Each player's art URL.
        var artURLByPlayer: [String: String] = [:]
        /// The art the current track points to, as the phone names it.
        var albumArtURL: String?

        /// The phone's list of players: one that isn't on it has been closed,
        /// and nothing of it stays on show.
        mutating func keepOnly(_ list: [String]) {
            players = list
            playerStates = playerStates.filter { list.contains($0.key) }
            artURLByPlayer = artURLByPlayer.filter { list.contains($0.key) }
            if let chosen = chosenPlayer, !list.contains(chosen) { chosenPlayer = nil }
            if let shown = nowPlaying?.player, !list.contains(shown) {
                nowPlaying = nil
                albumArt = nil
                albumArtURL = nil
            }
        }

        /// Whether anything a reader sees differs; the rest is bookkeeping.
        func looksSame(as other: PhoneMedia) -> Bool {
            nowPlaying == other.nowPlaying && players == other.players
                && chosenPlayer == other.chosenPlayer && albumArt == other.albumArt
        }
    }

    /// By device id. Changes are announced only when something shown changes,
    /// not for every report from a player that isn't shown.
    private(set) var media: [String: PhoneMedia] = [:]

    /// The shown player's track, per device id.
    var nowPlaying: [String: NowPlaying] {
        media.compactMapValues(\.nowPlaying)
    }

    private func store(_ updated: PhoneMedia, for deviceId: String) {
        if !updated.looksSame(as: media[deviceId] ?? PhoneMedia()) { objectWillChange.send() }
        media[deviceId] = updated
    }

    func onConnected(connection: DeviceConnection) {
        requestState(connection: connection)
    }

    /// Its state belongs to the device, not the connection, and is kept.
    func onConnectionReplaced(old: DeviceConnection, new: DeviceConnection) {}

    /// Everything goes but the player chosen in the picker.
    func onDisconnected(connection: DeviceConnection) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId else { return }
        store(PhoneMedia(chosenPlayer: media[deviceId]?.chosenPlayer), for: deviceId)
    }

    /// The device was unpaired: the player chosen for it goes too. Now
    /// Playing follows this change and stops showing the phone's track.
    /// The last few tracks' art per phone, by the phone's URL for it: a
    /// reconnect or a switch back to another player shows it without asking
    /// the phone to send it again. Kept across connections, gone on unpair.
    private var artCache: [String: [(url: String, art: Data)]] = [:]
    private static let artKept = 8

    private func keepArt(_ art: Data, url: String, deviceId: String) {
        var kept = artCache[deviceId, default: []].filter { $0.url != url }
        kept.append((url, art))
        artCache[deviceId] = Array(kept.suffix(Self.artKept))
    }

    func forget(deviceId: String) {
        artCache[deviceId] = nil
        guard media[deviceId] != nil else { return }
        objectWillChange.send()
        media[deviceId] = nil
    }

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId else { return }
        var phone = media[deviceId] ?? PhoneMedia()
        defer { store(phone, for: deviceId) }

        if packet.body["playerList"] != nil {
            let playerList = packet.stringArray(for: "playerList")
            let known = Set(phone.playerStates.keys)
            phone.keepOnly(playerList)
            // Each player answers for itself, so a new one is asked directly.
            for player in playerList where !known.contains(player) {
                requestNowPlaying(of: player, connection: connection)
            }
            // The one shown may have been closed: another takes its place.
            showCurrentPlayer(&phone, connection: connection)
        }

        guard let player = packet.string(for: "player"), !player.isEmpty else { return }
        var state = NowPlaying.applying(packet, to: phone.playerStates[player] ?? NowPlaying())
        state.player = player

        phone.playerStates[player] = state
        if let url = packet.string(for: "albumArtUrl"), !packet.bool(for: "transferringAlbumArt") {
            phone.artURLByPlayer[player] = url
        }
        showCurrentPlayer(&phone, connection: connection)
    }

    nonisolated static func playerToShow(chosen: String?, shown: String?, states: [String: NowPlaying], order: [String]) -> String? {
        if let chosen, states[chosen] != nil { return chosen }
        if let shown, states[shown]?.isPlaying == true { return shown }
        if let playing = order.first(where: { states[$0]?.isPlaying == true }) { return playing }
        if let shown, states[shown] != nil { return shown }
        return order.first { states[$0] != nil } ?? states.keys.sorted().first
    }

    /// Shows the player to show: the one chosen, else the one shown while it
    /// plays, else any that's playing, else the one shown, else the first.
    private func showCurrentPlayer(_ phone: inout PhoneMedia, connection: DeviceConnection) {
        guard let name = Self.playerToShow(chosen: phone.chosenPlayer, shown: phone.nowPlaying?.player,
                                           states: phone.playerStates, order: phone.players),
              let state = phone.playerStates[name] else { return }
        phone.nowPlaying = state

        // The phone names the track's art by URL and sends the image only when
        // asked for that URL, as a payload on a later packet.
        if let url = phone.artURLByPlayer[name], url != phone.albumArtURL {
            phone.albumArtURL = url
            if url.isEmpty {
                phone.albumArt = nil
            } else if let deviceId = connection.peerDeviceInfo?.deviceId, let art = artCache[deviceId]?.last(where: { $0.url == url })?.art {
                // Shown before, on this connection or an earlier one.
                phone.albumArt = art
            } else {
                connection.send(packet: NetworkPacket(
                    type: PacketType.mprisRequest,
                    body: ["player": name, "albumArtUrl": url]
                ))
            }
        }
    }

    /// Shows and controls this player; nil goes back to following whichever
    /// is playing.
    func choosePlayer(_ player: String?, connection: DeviceConnection) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId else { return }
        var phone = media[deviceId] ?? PhoneMedia()
        phone.chosenPlayer = player
        showCurrentPlayer(&phone, connection: connection)
        store(phone, for: deviceId)
        if let player { requestNowPlaying(of: player, connection: connection) }
    }

    private func requestNowPlaying(of player: String, connection: DeviceConnection) {
        connection.send(packet: NetworkPacket(
            type: PacketType.mprisRequest,
            body: ["player": player, "requestNowPlaying": true, "requestVolume": true]
        ))
    }

    func handlePayload(connection: DeviceConnection, packet: NetworkPacket, fileURL: URL) {
        guard packet.type == PacketType.mpris,
              let deviceId = connection.peerDeviceInfo?.deviceId,
              packet.bool(for: "transferringAlbumArt"),
              // Art for a track that's already been replaced is stale.
              let url = packet.string(for: "albumArtUrl"), url == media[deviceId]?.albumArtURL else { return }
        // The file is removed when this returns; it's moved aside at once
        // (cheap) and read off the main thread.
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("pairfoil-art-\(UUID().uuidString)")
        guard (try? FileManager.default.moveItem(at: fileURL, to: kept)) != nil else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let data = try? Data(contentsOf: kept)
            try? FileManager.default.removeItem(at: kept)
            DispatchQueue.main.async { [weak self] in
                guard let self, let data, var phone = self.media[deviceId], phone.albumArtURL == url else { return }
                phone.albumArt = data
                self.store(phone, for: deviceId)
                self.keepArt(data, url: url, deviceId: deviceId)
            }
        }
    }

    // MARK: - Commands

    func requestState(connection: DeviceConnection) {
        let packet = NetworkPacket(
            type: PacketType.mprisRequest,
            // The list alone, as KDE Connect desktop asks: each player is
            // asked for its state by name when the list comes back, and
            // these two without a player went unused.
            body: ["requestPlayerList": true]
        )
        connection.send(packet: packet)
    }

    /// Sends a transport action: Play, Pause, PlayPause, Next or Previous.
    func sendAction(_ action: String, connection: DeviceConnection) {
        sendToShownPlayer(["action": action], connection: connection)
    }

    func setVolume(_ volume: Int, connection: DeviceConnection) {
        sendToShownPlayer(["setVolume": max(0, min(100, volume))], connection: connection)
    }

    /// Moves to a position in the track, in milliseconds. The phone takes
    /// only an absolute position; it ignores a relative `Seek`.
    func setPosition(milliseconds: Int, connection: DeviceConnection) {
        sendToShownPlayer(["SetPosition": max(0, milliseconds)], connection: connection)
    }

    /// "None", "Track" or "Playlist". Offered only for a player that
    /// reported `loopStatus`; a KDE Connect desktop applies it over MPRIS.
    func setLoopStatus(_ status: String, connection: DeviceConnection) {
        sendToShownPlayer(["setLoopStatus": status], connection: connection)
    }

    /// Offered only for a player that reported `shuffle`.
    func setShuffle(_ on: Bool, connection: DeviceConnection) {
        sendToShownPlayer(["setShuffle": on], connection: connection)
    }

    private func sendToShownPlayer(_ body: [String: Any], connection: DeviceConnection) {
        var body = body
        if let player = currentPlayer(connection: connection) {
            body["player"] = player
        }
        connection.send(packet: NetworkPacket(type: PacketType.mprisRequest, body: body))
    }

    private func currentPlayer(connection: DeviceConnection) -> String? {
        guard let deviceId = connection.peerDeviceInfo?.deviceId,
              let player = media[deviceId]?.nowPlaying?.player,
              !player.isEmpty else { return nil }
        return player
    }
}
