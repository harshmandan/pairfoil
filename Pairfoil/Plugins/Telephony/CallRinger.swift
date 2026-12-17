//
//  CallRinger.swift
//  Pairfoil
//
//  Rings this Mac, on loop, while the phone rings for a call. Off by
//  default. It stops when the call is answered, ends or is missed, when the
//  ringer is silenced from the Mac, or when the phone drops.
//

import AppKit

@MainActor
final class CallRinger {
    static let shared = CallRinger()

    /// Settings › General › Calls & Media.
    static let settingKey = "pairfoil_ring_for_calls"

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: settingKey) }

    /// Something that plays until stopped. Tests count these instead of
    /// making noise.
    typealias Playing = () -> Void

    /// A phone that never says the call ended still can't ring forever.
    static let longestRing: Duration = .seconds(90)

    private let isEnabled: () -> Bool
    private let play: () -> Playing?
    private var ringingDevice: String?
    private var stopSound: Playing?
    private var timeout: Task<Void, Never>?

    var isRinging: Bool { ringingDevice != nil }

    init(isEnabled: (() -> Bool)? = nil, play: (() -> Playing?)? = nil) {
        self.isEnabled = isEnabled ?? { CallRinger.isEnabled }
        self.play = play ?? CallRinger.playRingtone
    }

    /// The Ring This Mac ringtone, at the current volume: unlike Ring This
    /// Mac, a call doesn't turn the volume up.
    private static func playRingtone() -> Playing? {
        guard let sound = MacRinger.ringtone() else { return nil }
        sound.loops = true
        sound.play()
        return { sound.stop() }
    }

    func start(deviceId: String) {
        // One ring at a time, and none over Ring This Mac's.
        guard isEnabled(), ringingDevice == nil, !MacRinger.shared.isRinging else { return }
        ringingDevice = deviceId
        stopSound = play()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: Self.longestRing)
            if !Task.isCancelled { self?.stop(deviceId: deviceId) }
        }
    }

    /// Stops the ring for this phone; another phone's ring goes on.
    func stop(deviceId: String) {
        guard ringingDevice == deviceId else { return }
        timeout?.cancel()
        timeout = nil
        stopSound?()
        stopSound = nil
        ringingDevice = nil
    }
}
