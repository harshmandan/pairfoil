//
//  MacMediaPlugin.swift
//  Pairfoil
//
//  This Mac as a media player in KDE Connect's Multimedia control on the
//  phone: play, pause, next and previous for whatever is playing on the Mac,
//  and its volume. Like desktop KDE Connect on Windows, it's one player that
//  drives the system's media controls rather than one per app. The phone's
//  volume tab for this Mac lives in that same screen, so it needs this player
//  to exist at all.
//
//  What's playing comes from NowPlayingReader. Where macOS won't tell, the
//  phone still gets the controls and the volume, without a title.
//
//  MediaControlPlugin is the other direction: this Mac controlling the phone.
//

import Foundation

nonisolated final class MacMediaPlugin: PairfoilPlugin, @unchecked Sendable {
    static let playerName = "This Mac"

    let supportedPacketTypes = [PacketType.mprisRequest]

    private let queue = DispatchQueue(label: "com.harshmandan.pairfoil.macmedia")
    private var connections: [String: DeviceConnection] = [:]
    private let reader = NowPlayingReader.shared

    init() {
        reader.onChange = { [weak self] state in
            guard let self else { return }
            self.queue.async {
                let packet = self.nowPlaying(state)
                for connection in self.connections.values { connection.send(packet: packet) }
            }
        }
    }

    /// The reader runs only while a phone is connected.
    func onConnected(connection: DeviceConnection) {
        guard let id = connection.peerDeviceInfo?.deviceId else { return }
        queue.async {
            if self.connections.isEmpty { self.reader.start() }
            self.connections[id] = connection
        }
    }

    func onDisconnected(connection: DeviceConnection) {
        guard let id = connection.peerDeviceInfo?.deviceId else { return }
        queue.async {
            guard self.connections[id] === connection else { return }
            self.connections[id] = nil
            if self.connections.isEmpty { self.stopReaderWhenIdle() }
        }
    }

    /// Pausing the Mac's media when the phone leaves (AwayMedia) needs to
    /// know what's playing half a minute after the last phone dropped, so
    /// with that on the reader stays a little longer. On the queue.
    private func stopReaderWhenIdle() {
        guard UserDefaults.standard.bool(forKey: AwayMedia.settingKey) else {
            reader.stop()
            return
        }
        queue.asyncAfter(deadline: .now() + AwayMedia.readerLinger) {
            if self.connections.isEmpty { self.reader.stop() }
        }
    }

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        queue.async { self.handle(packet, from: connection) }
    }

    private func handle(_ packet: NetworkPacket, from connection: DeviceConnection) {
        if packet.bool(for: "requestPlayerList") || packet.string(for: "player") != Self.playerName {
            PairfoilLog("[MacMedia] \(connection.peerDeviceInfo?.deviceName ?? "Phone") asked for this Mac's players")
            connection.send(packet: NetworkPacket(type: PacketType.mpris, body: [
                "playerList": [Self.playerName],
                "supportAlbumArtPayload": true,
            ]))
            return
        }

        // The phone asks for the artwork named in a now-playing report.
        if let url = packet.string(for: "albumArtUrl") {
            sendArtwork(url, to: connection)
            return
        }

        if let action = packet.string(for: "action") {
            perform(action)
            // Report the new state once the player has reacted.
            queue.asyncAfter(deadline: .now() + 0.8) { connection.send(packet: self.nowPlaying(self.reader.state())) }
        }

        // "SetPosition" is milliseconds into the track; "Seek" moves by microseconds.
        if packet.has("SetPosition") {
            reader.seek(to: Double(packet.int64(for: "SetPosition")) / 1000)
        } else if packet.has("Seek"), let state = reader.state() {
            reader.seek(to: state.position + Double(packet.int64(for: "Seek")) / 1_000_000)
        }

        // From the repeat and shuffle buttons KDE Connect for Android shows
        // once this player reports loopStatus and shuffle. The reader's
        // stream then reports the new mode, which goes back to the phone.
        if let loop = packet.string(for: "setLoopStatus"), let mode = MacNowPlaying.repeatMode(loopStatus: loop) {
            reader.setRepeat(mode: mode)
        }
        if packet.has("setShuffle") {
            reader.setShuffle(mode: MacNowPlaying.shuffleMode(shuffle: packet.bool(for: "setShuffle")))
        }

        if packet.has("setVolume"), let device = SystemAudio.defaultOutputDevice() {
            SystemAudio.setVolume(Float32(packet.int(for: "setVolume")) / 100, on: device)
        }

        if packet.bool(for: "requestNowPlaying") || packet.bool(for: "requestVolume") {
            connection.send(packet: nowPlaying(reader.state()))
        }
    }

    /// Media keys, which every player obeys (Safari ignores MediaRemote
    /// commands from other apps). There's only a toggle key, so Play and
    /// Pause press it only when the state is the other one, and nothing is
    /// pressed with nothing playing, since ⏯ would then open Music.
    private func perform(_ action: String) {
        let state = reader.state()
        let isPlaying = state?.isPlaying ?? SystemAudio.isPlaying()
        let hasPlayer = state != nil || isPlaying
        let key: InputSynthesizer.MediaKey?
        let fallback: MediaRemote.Command
        switch action {
        case "PlayPause": (key, fallback) = (hasPlayer ? .playPause : nil, .togglePlayPause)
        case "Play": (key, fallback) = (hasPlayer && !isPlaying ? .playPause : nil, .play)
        case "Pause", "Stop": (key, fallback) = (isPlaying ? .playPause : nil, .pause)
        case "Next": (key, fallback) = (hasPlayer ? .next : nil, .nextTrack)
        case "Previous": (key, fallback) = (hasPlayer ? .previous : nil, .previousTrack)
        default: return
        }
        guard let key else { return }
        if !InputSynthesizer.shared.pressMediaKey(key) {
            PairfoilLog("[MacMedia] No Accessibility access for media keys; some players will ignore \(action)")
            MediaRemote.send(fallback)
        }
    }

    private func nowPlaying(_ state: MacNowPlaying?) -> NetworkPacket {
        let volume = SystemAudio.defaultOutputDevice().flatMap(SystemAudio.volumePercent(of:)) ?? 0
        return NetworkPacket(type: PacketType.mpris, body: Self.nowPlayingBody(
            state, volume: volume, isPlaying: state?.isPlaying ?? SystemAudio.isPlaying()))
    }

    /// The `kdeconnect.mpris` report for what's playing; `isPlaying` is the
    /// system's guess when the reader can't tell.
    static func nowPlayingBody(_ state: MacNowPlaying?, volume: Int, isPlaying: Bool) -> [String: Any] {
        var body: [String: Any] = [
            "player": Self.playerName,
            "title": state?.title ?? String(localized: "Media on this Mac"),
            "artist": state?.artist ?? "",
            "album": state?.album ?? "",
            "isPlaying": isPlaying,
            "canPause": true,
            "canPlay": true,
            "canGoNext": true,
            "canGoPrevious": true,
            // Safari ignores seeking from other apps.
            "canSeek": (state?.duration ?? 0) > 0 && state?.app != "com.apple.Safari",
            // Milliseconds.
            "pos": Int64((state?.position ?? 0) * 1000),
            "length": Int64((state?.duration ?? 0) * 1000),
            "volume": volume,
            "albumArtUrl": state?.artworkURL ?? "",
        ]
        guard let state else { return body }
        // The phone runs the position forward at this speed between
        // reports; without it a video at 2x fell behind on the phone.
        body["rate"] = state.rate
        // Sent only when the app says, as KDE does for MPRIS players: the
        // phone shows the repeat and shuffle buttons for a player that sent them.
        if let loop = MacNowPlaying.loopStatus(repeatMode: state.repeatMode) { body["loopStatus"] = loop }
        if let shuffle = MacNowPlaying.shuffle(shuffleMode: state.shuffleMode) { body["shuffle"] = shuffle }
        return body
    }

    // MARK: - Artwork

    private var uploaders: [UUID: PayloadUploader] = [:]

    /// Sends the artwork as a payload, the way KDE Connect transfers files.
    private func sendArtwork(_ url: String, to connection: DeviceConnection) {
        guard let artwork = reader.artwork(named: url) else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("pairfoil-artwork-\(UUID().uuidString)")
        guard (try? artwork.write(to: file)) != nil else { return }

        let id = UUID()
        let uploader = PayloadUploader()
        uploaders[id] = uploader
        uploader.start(
            fileURL: file,
            expectedPeerFingerprint: connection.peerCertificateFingerprint,
            onReady: { offer in
                connection.send(packet: NetworkPacket(
                    type: PacketType.mpris,
                    body: ["player": Self.playerName, "transferringAlbumArt": true, "albumArtUrl": url],
                    payloadSize: offer.size,
                    payloadTransferInfo: ["port": Int(offer.port)]
                ))
            },
            onProgress: { _ in },
            onComplete: { [weak self] _ in
                try? FileManager.default.removeItem(at: file)
                self?.queue.async { [weak self] in self?.uploaders[id] = nil }
            }
        )
    }
}
