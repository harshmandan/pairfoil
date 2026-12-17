//
//  PhoneNowPlaying.swift
//  Pairfoil
//
//  What's playing on the phone, shown in macOS Now Playing (Control Center,
//  the menu bar's Now Playing, and apps that read it), with its play,
//  pause, skip and scrub controls sent back to the phone. As KDE Connect
//  desktop does on macOS.
//

import AppKit
import Combine
import MediaPlayer

@MainActor
final class PhoneNowPlaying {
    static let shared = PhoneNowPlaying()

    /// Settings › General. On unless turned off.
    static let settingKey = "pairfoil_phone_now_playing"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true }

    private var subscription: AnyCancellable?
    private var settingObserver: DefaultsKeyObserver?
    private var deviceId: String?
    private var shown: NowPlaying?
    private var shownArt: Data?
    private var commandsAdded = false

    func start() {
        guard subscription == nil else { return }
        let service = PairfoilService.shared
        subscription = service.mediaControlPlugin.objectWillChange
            .throttle(for: .milliseconds(200), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.update() }
        // Its own setting only: every write anywhere in the app (a battery
        // report saves one) used to run this. Called back on the main actor
        // without blocking the thread that wrote.
        settingObserver = DefaultsKeyObserver(key: Self.settingKey) { [weak self] in
            self?.update()
        }
    }

    /// The phone to show: one that's playing, staying on the one already
    /// shown when several play; otherwise the one already shown while it
    /// still has a track. A paused phone that isn't shown never takes over.
    nonisolated static func pick(from nowPlaying: [String: NowPlaying], current: String?) -> String? {
        let playing = nowPlaying.filter { !$0.value.title.isEmpty && $0.value.isPlaying }
        if let current, playing[current] != nil { return current }
        if let first = playing.keys.sorted().first { return first }
        if let current, nowPlaying[current]?.title.isEmpty == false { return current }
        return nil
    }

    /// The Now Playing fields for a phone's track, artwork aside.
    /// `now` is when the info is handed over: macOS runs the elapsed time on
    /// from then at the playback rate, so both must be the phone's.
    nonisolated static func info(for track: NowPlaying, at now: Date = Date()) -> [String: Any] {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            // At 1 for a podcast playing at 2x, the scrubber in Control
            // Center fell behind by a second every second.
            MPNowPlayingInfoPropertyPlaybackRate: track.isPlaying ? track.rate : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if !track.artist.isEmpty { info[MPMediaItemPropertyArtist] = track.artist }
        if !track.album.isEmpty { info[MPMediaItemPropertyAlbumTitle] = track.album }
        if track.length > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = Double(track.length) / 1000
            // The update can come a moment after the report (it's throttled),
            // so the position is run forward to now.
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(min(max(track.position(at: now), 0), track.length)) / 1000
        } else {
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
        }
        return info
    }

    /// MediaPlayer asks for the picture on a thread of its own, hence
    /// `@Sendable`: a closure made here would otherwise belong to the main
    /// actor, and being called off it crashes the app. A CGImage never
    /// changes, so it can be handed across; each asker gets its own NSImage.
    nonisolated static func artwork(_ image: CGImage) -> MPMediaItemArtwork {
        let size = CGSize(width: image.width, height: image.height)
        return MPMediaItemArtwork(boundsSize: size) { @Sendable _ in NSImage(cgImage: image, size: size) }
    }

    private func update() {
        let plugin = PairfoilService.shared.mediaControlPlugin
        guard Self.isEnabled,
              let id = Self.pick(from: plugin.nowPlaying, current: deviceId),
              let track = plugin.nowPlaying[id] else {
            clear()
            return
        }
        addCommandsOnce()
        let art = plugin.media[id]?.albumArt
        guard id != deviceId || track != shown || art != shownArt else { return }
        deviceId = id
        shown = track
        shownArt = art

        var info = Self.info(for: track)
        if let art, let image = ImageCache.image(art, key: "now-playing-\(id)", maxPixels: 600)?
            .cgImage(forProposedRect: nil, context: nil, hints: nil) {
            info[MPMediaItemPropertyArtwork] = Self.artwork(image)
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = track.isPlaying ? .playing : .paused

        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.isEnabled = track.canPlay
        commands.pauseCommand.isEnabled = track.canPause
        commands.togglePlayPauseCommand.isEnabled = track.canPlay || track.canPause
        commands.nextTrackCommand.isEnabled = track.canGoNext
        commands.previousTrackCommand.isEnabled = track.canGoPrevious
        commands.changePlaybackPositionCommand.isEnabled = track.canSeek && track.length > 0
        // Only for a player that reports them; one that doesn't would
        // ignore the change and the switch would lie.
        commands.changeRepeatModeCommand.isEnabled = track.loopStatus != nil
        commands.changeRepeatModeCommand.currentRepeatType = Self.repeatType(for: track.loopStatus)
        commands.changeShuffleModeCommand.isEnabled = track.shuffle != nil
        commands.changeShuffleModeCommand.currentShuffleType = track.shuffle == true ? .items : .off
    }

    /// MPRIS loop status as macOS's repeat type, and back.
    nonisolated static func repeatType(for loopStatus: String?) -> MPRepeatType {
        switch loopStatus {
        case "Track": .one
        case "Playlist": .all
        default: .off
        }
    }

    nonisolated static func loopStatus(for repeatType: MPRepeatType) -> String {
        switch repeatType {
        case .one: "Track"
        case .all: "Playlist"
        default: "None"
        }
    }

    private func clear() {
        guard deviceId != nil else { return }
        deviceId = nil
        shown = nil
        shownArt = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        // Nothing shown: the media keys and Control Center have nothing to control.
        let commands = MPRemoteCommandCenter.shared()
        for command in [commands.playCommand, commands.pauseCommand, commands.togglePlayPauseCommand,
                        commands.nextTrackCommand, commands.previousTrackCommand,
                        commands.changePlaybackPositionCommand, commands.changeRepeatModeCommand,
                        commands.changeShuffleModeCommand] as [MPRemoteCommand] {
            command.isEnabled = false
        }
    }

    private func addCommandsOnce() {
        guard !commandsAdded else { return }
        commandsAdded = true
        let commands = MPRemoteCommandCenter.shared()
        let actions: [(MPRemoteCommand, String)] = [
            (commands.playCommand, "Play"),
            (commands.pauseCommand, "Pause"),
            (commands.togglePlayPauseCommand, "PlayPause"),
            (commands.nextTrackCommand, "Next"),
            (commands.previousTrackCommand, "Previous"),
        ]
        for (command, action) in actions {
            command.addTarget { [weak self] _ in
                guard let deviceId = self?.deviceId else { return .noActionableNowPlayingItem }
                PairfoilService.shared.mediaAction(action, deviceId: deviceId)
                return .success
            }
        }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let deviceId = self?.deviceId,
                  let event = event as? MPChangePlaybackPositionCommandEvent,
                  let connection = PairfoilService.shared.connection(for: deviceId, plugin: .mprisremote) else { return .commandFailed }
            PairfoilService.shared.mediaControlPlugin.setPosition(milliseconds: Int(event.positionTime * 1000), connection: connection)
            return .success
        }
        commands.changeRepeatModeCommand.addTarget { [weak self] event in
            guard let deviceId = self?.deviceId,
                  let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            PairfoilService.shared.setMediaLoopStatus(Self.loopStatus(for: event.repeatType), deviceId: deviceId)
            return .success
        }
        commands.changeShuffleModeCommand.addTarget { [weak self] event in
            guard let deviceId = self?.deviceId,
                  let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            PairfoilService.shared.setMediaShuffle(event.shuffleType != .off, deviceId: deviceId)
            return .success
        }
    }
}
