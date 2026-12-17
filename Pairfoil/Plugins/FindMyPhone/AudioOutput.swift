//
//  AudioOutput.swift
//  Pairfoil
//
//  A sound output that Pairfoil changed and has to put back. The default
//  output can change meanwhile (AirPods connect), and Core Audio can give
//  another device a gone one's number, so it's found again by its unique ID.
//

import CoreAudio

nonisolated struct AudioOutput: Equatable, Sendable {
    let id: AudioObjectID
    let uid: String?

    /// The default output now.
    static func current() -> AudioOutput? {
        SystemAudio.defaultOutputDevice().map { AudioOutput(id: $0, uid: SystemAudio.uid(of: $0)) }
    }

    /// The device as it's numbered now, or nil when it has gone: then
    /// there's nothing to put back, and no other output is touched.
    func find(uid uidOf: (AudioObjectID) -> String? = SystemAudio.uid,
              outputs: () -> [AudioObjectID] = SystemAudio.outputDevices) -> AudioObjectID? {
        guard let uid else { return nil }
        if uidOf(id) == uid { return id }
        return outputs().first { uidOf($0) == uid }
    }
}
