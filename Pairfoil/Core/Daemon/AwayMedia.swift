//
//  AwayMedia.swift
//  Pairfoil
//
//  Optionally pauses what's playing on the Mac when the phone leaves, and
//  plays it again if the phone is back soon. AwayLock decides that the
//  phone left (gone for half a minute, and not because the Mac changed
//  networks); this decides what to do about the music.
//

import Foundation

@MainActor
final class AwayMedia {
    static let shared: AwayMedia = {
        // The calls' explicit play and pause, which never start what's
        // stopped. Its own switch, not "Pause media during calls".
        var media = CallMediaPauser.Media.system
        media.isEnabled = { UserDefaults.standard.bool(forKey: AwayMedia.settingKey) }
        return AwayMedia(media: media)
    }()

    /// Settings › General › "Pause media when your phone leaves". Off by default.
    nonisolated static let settingKey = "pairfoil_pause_media_when_phone_leaves"
    /// How long the Now Playing reader keeps running after the last phone
    /// drops: past AwayLock's half-minute grace, so what's playing is still
    /// known when the phone is judged gone.
    nonisolated static let readerLinger: TimeInterval = 45
    /// Minutes within which the phone coming back plays it again; 0 never
    /// does. 15 by default: back from lunch, not back the next morning.
    static let resumeWithinKey = "pairfoil_resume_media_within_minutes"
    static let defaultResumeWithin = 15
    static let resumeChoices = [0, 5, 15, 30, 60]

    /// What this paused, so it plays that and nothing else, and only for
    /// the phone whose leaving paused it.
    nonisolated struct Paused: Equatable, Sendable {
        let app: String
        let deviceId: String
        let at: Date
    }

    private let media: CallMediaPauser.Media
    private let defaults: UserDefaults
    private let now: () -> Date
    private let statusPoll: Duration
    private(set) var paused: Paused?
    /// Waiting for the reader before playing again.
    private(set) var resumeTask: Task<Void, Never>?

    /// Tests pass their own media, defaults and clock.
    init(media: CallMediaPauser.Media, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
         statusPoll: Duration = .milliseconds(250)) {
        self.media = media
        self.defaults = defaults
        self.now = now
        self.statusPoll = statusPoll
    }

    var isEnabled: Bool { media.isEnabled() }

    private var resumeWithin: Int {
        defaults.object(forKey: Self.resumeWithinKey) as? Int ?? Self.defaultResumeWithin
    }

    /// AwayLock decided this phone left. With another phone still here,
    /// someone is too, so nothing pauses.
    func phoneLeft(_ deviceId: String, anotherPhoneHere: Bool) {
        guard media.isEnabled(), !anotherPhoneHere, paused == nil else { return }
        resumeTask?.cancel()
        // Only what's known to be playing, as for calls: "unknown" is no
        // reason to send anything.
        guard case .playing(let app) = media.status() else { return }
        media.send(.pause)
        paused = Paused(app: app, deviceId: deviceId, at: now())
        PairfoilLog("[AwayMedia] Paused \(app): the phone left")
    }

    /// A verified connection from this phone again. The Now Playing reader
    /// starts with that connection and takes a moment to report, so this
    /// waits for it, briefly, rather than deciding on "unknown".
    func phoneReturned(_ deviceId: String) {
        guard let paused, paused.deviceId == deviceId else { return }
        self.paused = nil
        let returnedAt = now()
        resumeTask?.cancel()
        resumeTask = Task {
            var status = media.status()
            for _ in 0..<12 where status == .unknown {
                try? await Task.sleep(for: statusPoll)
                guard !Task.isCancelled else { return }
                status = media.status()
            }
            guard Self.shouldResume(paused, status: status, now: returnedAt, withinMinutes: resumeWithin) else {
                PairfoilLog("[AwayMedia] The phone is back; leaving \(paused.app) paused")
                return
            }
            media.send(.play)
            PairfoilLog("[AwayMedia] Resumed \(paused.app): the phone is back")
        }
    }

    /// An unpaired phone's return plays nothing.
    func forget(_ deviceId: String) {
        guard paused?.deviceId == deviceId else { return }
        paused = nil
        resumeTask?.cancel()
    }

    /// Play again only soon enough, and only the same app, still paused:
    /// if the person started something else, or nothing is Now Playing,
    /// play would start what they didn't choose.
    nonisolated static func shouldResume(_ paused: Paused, status: NowPlayingStatus, now: Date,
                                         withinMinutes: Int) -> Bool {
        guard withinMinutes > 0, now.timeIntervalSince(paused.at) <= TimeInterval(withinMinutes * 60) else { return false }
        return status == .notPlaying(app: paused.app)
    }
}
