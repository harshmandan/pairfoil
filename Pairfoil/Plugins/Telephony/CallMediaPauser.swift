//
//  CallMediaPauser.swift
//  Pairfoil
//
//  Pauses whatever is playing on the Mac while the phone rings or a call is
//  under way, and resumes it afterwards, like desktop KDE Connect's "Pause
//  media during calls" (plugins/pausemusic). As there, it can wait until a
//  call is answered, mute this Mac instead of pausing, and leave things as
//  they are after the call. It only resumes what it paused itself.
//

import Foundation

@MainActor
final class CallMediaPauser {
    static let shared = CallMediaPauser(media: .system)

    /// Settings › Devices › Calls › "Pause media during calls". On by default.
    static let settingKey = "pairfoil_pause_media_during_calls"
    /// Pause as soon as the phone rings (the default), or only once the
    /// call is answered. KDE's "condition".
    nonisolated static let whenRingingKey = "pairfoil_pause_media_when_ringing"
    /// Mute this Mac instead of pausing players. KDE's "actions".
    nonisolated static let mutesKey = "pairfoil_mute_during_calls"
    /// Play or unmute again once the call ends. KDE's "resume". On by default.
    nonisolated static let resumesKey = "pairfoil_resume_media_after_calls"

    /// The choices beside the switch, read when a call starts and ends.
    nonisolated struct Options: Equatable, Sendable {
        var pausesWhenRinging = true
        var mutes = false
        var resumes = true

        static func load(from defaults: UserDefaults) -> Options {
            Options(pausesWhenRinging: defaults.object(forKey: whenRingingKey) as? Bool ?? true,
                    mutes: defaults.bool(forKey: mutesKey),
                    resumes: defaults.object(forKey: resumesKey) as? Bool ?? true)
        }
    }

    /// What's playing and how to control it; tests pass their own.
    struct Media {
        var status: () -> NowPlayingStatus
        /// An explicit play or pause, which never starts what is stopped
        /// or stops what is playing.
        var send: (MediaRemote.Command) -> Void
        /// The ⏯ key, for players that ignore commands from other apps
        /// (Safari). False without Accessibility access.
        var pressPlayPause: () -> Bool
        var isEnabled: () -> Bool
        var options: () -> Options = { Options() }
        /// Mutes this Mac's output and returns what unmutes that same one,
        /// as the default can change during the call. Nil when it's muted
        /// already or can't be.
        var mute: () -> (() -> Void)? = { nil }

        static let system = Media(
            status: { NowPlayingReader.shared.status() },
            send: { command in
                if !NowPlayingReader.shared.send(command) { MediaRemote.send(command) }
            },
            pressPlayPause: { InputSynthesizer.shared.pressMediaKey(.playPause) },
            isEnabled: { UserDefaults.standard.object(forKey: CallMediaPauser.settingKey) as? Bool ?? true },
            options: { Options.load(from: .standard) },
            mute: {
                guard let output = AudioOutput.current(), SystemAudio.isMuted(output.id) == false else { return nil }
                SystemAudio.setMuted(true, on: output.id)
                return { if let device = output.find() { SystemAudio.setMuted(false, on: device) } }
            }
        )
    }

    private let media: Media
    private let resumeDelay: Duration
    private let checkDelay: Duration

    /// Phones with a call ringing or under way. Keyed by phone, not by event:
    /// an answered call goes from ringing to talking, and the phone only ends
    /// the last one.
    private(set) var activeCalls = Set<String>()
    /// The app Pairfoil paused, so it resumes that one and nothing else.
    private(set) var pausedApp: String?
    /// Pairfoil muted this Mac for the call, so it unmutes only then.
    var mutedForCall: Bool { unmute != nil }
    private var unmute: (() -> Void)?
    private var resumeTask: Task<Void, Never>?
    private var checkTask: Task<Void, Never>?

    init(media: Media, resumeDelay: Duration = .seconds(2), checkDelay: Duration = .seconds(1)) {
        self.media = media
        self.resumeDelay = resumeDelay
        self.checkDelay = checkDelay
    }

    /// A call rang or was answered (`answered`, the phone's "talking").
    func callStarted(_ key: String, answered: Bool = false) {
        activeCalls.insert(key)
        resumeTask?.cancel()
        resumeTask = nil
        guard media.isEnabled() else { return }
        let options = media.options()
        // Set to wait for an answer: ringing alone changes nothing.
        guard answered || options.pausesWhenRinging else { return }
        if options.mutes {
            // Muted already (by the user, or by Pairfoil for another call):
            // leave it, and don't unmute it afterwards.
            guard !mutedForCall, let unmute = media.mute() else { return }
            self.unmute = unmute
            PairfoilLog("[Calls] Muted this Mac for a call")
            return
        }
        guard pausedApp == nil else { return }
        // Only something known to be playing is paused. "Unknown" (the
        // reader isn't running or hasn't reported) does nothing: guessing
        // from whether the audio device is busy, and pressing ⏯ on that
        // guess, used to start music when a call rang.
        guard case .playing(let app) = media.status() else { return }
        media.send(.pause)
        pausedApp = app
        PairfoilLog("[Calls] Paused \(app) for a call")
        verify(after: .pause, app: app)
    }

    func callEnded(_ key: String) {
        activeCalls.remove(key)
        guard activeCalls.isEmpty, pausedApp != nil || mutedForCall else { return }
        // Ringing ends just before "talking" starts when a call is answered;
        // waiting a moment keeps the music from blipping back on in between.
        resumeTask?.cancel()
        resumeTask = Task {
            try? await Task.sleep(for: resumeDelay)
            guard !Task.isCancelled, activeCalls.isEmpty else { return }
            let resumes = media.options().resumes
            if let unmute {
                self.unmute = nil
                if resumes {
                    unmute()
                    PairfoilLog("[Calls] Unmuted this Mac after the call")
                }
            }
            guard let app = pausedApp else { return }
            pausedApp = nil
            if resumes { resume(app) }
        }
    }

    private func resume(_ app: String) {
        switch media.status() {
        case .playing:
            // The user started something during the call; leave it be.
            PairfoilLog("[Calls] Something is already playing; not resuming \(app)")
        case .notPlaying(let current) where current != app:
            // Another app (or nothing) is Now Playing now; play would start it.
            PairfoilLog("[Calls] \(app) is no longer the Now Playing app; not resuming it")
        case .notPlaying:
            media.send(.play)
            PairfoilLog("[Calls] Resumed \(app) after the call")
            verify(after: .play, app: app)
        case .unknown:
            // The reader stopped, as when the phone dropped mid-call. An
            // explicit play is still safe: it never pauses anything.
            media.send(.play)
            PairfoilLog("[Calls] Resumed media after the call")
        }
    }

    /// Some players (Safari) ignore commands from other apps. If the state
    /// hasn't moved a moment later, and the same app is still the one Now
    /// Playing, the ⏯ key flips it: the state is known, so the toggle goes
    /// the right way.
    private func verify(after command: MediaRemote.Command, app: String) {
        checkTask?.cancel()
        checkTask = Task {
            try? await Task.sleep(for: checkDelay)
            guard !Task.isCancelled else { return }
            let status = media.status()
            switch command {
            case .pause:
                guard pausedApp == app, status == .playing(app: app) else { return }
            case .play:
                guard pausedApp == nil, activeCalls.isEmpty, status == .notPlaying(app: app) else { return }
            default:
                return
            }
            if media.pressPlayPause() {
                PairfoilLog("[Calls] \(app) ignored the command; pressed ⏯ instead")
            }
        }
    }
}
