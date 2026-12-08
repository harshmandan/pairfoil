//
//  SystemAudio.swift
//  Pairfoil
//
//  The Mac's sound output through Core Audio: which device is the default,
//  its volume and mute, and whether anything is playing.
//

import AudioToolbox
import CoreAudio
import Foundation

nonisolated enum SystemAudio {
    static func defaultOutputDevice() -> AudioObjectID? {
        let device = get(kAudioHardwarePropertyDefaultOutputDevice, of: AudioObjectID(kAudioObjectSystemObject),
                         initial: AudioObjectID(kAudioObjectUnknown))
        return device == kAudioObjectUnknown ? nil : device
    }

    static var defaultOutputAddress: AudioObjectPropertyAddress { address(kAudioHardwarePropertyDefaultOutputDevice) }
    static var volumeAddress: AudioObjectPropertyAddress {
        address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
    }
    static var muteAddress: AudioObjectPropertyAddress { address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput) }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// A fixed-size property, or nil if it can't be read.
    private static func get<T>(_ selector: AudioObjectPropertySelector,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                               of object: AudioObjectID, initial: T) -> T? {
        var property = address(selector, scope)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) {
            AudioObjectGetPropertyData(object, &property, 0, nil, &size, $0.baseAddress!)
        }
        return status == noErr ? value : nil
    }

    /// From 0 to 1.
    static func volume(of device: AudioObjectID) -> Float32? {
        get(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput,
            of: device, initial: Float32(0))
    }

    /// From 0 to 100, as KDE Connect sends it.
    static func volumePercent(of device: AudioObjectID) -> Int? {
        volume(of: device).map { Int(($0 * 100).rounded()) }
    }

    static func setVolume(_ value: Float32, on device: AudioObjectID) {
        var address = volumeAddress
        var value = min(max(value, 0), 1)
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    static func isMuted(_ device: AudioObjectID) -> Bool? {
        get(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput, of: device, initial: UInt32(0)).map { $0 != 0 }
    }

    static func setMuted(_ muted: Bool, on device: AudioObjectID) {
        var address = muteAddress
        var value = UInt32(muted ? 1 : 0)
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    /// The device's name, such as "MacBook Air Speakers".
    static func name(of device: AudioObjectID) -> String? {
        guard let name = get(kAudioObjectPropertyName, of: device, initial: Unmanaged<CFString>?.none) ?? nil else { return nil }
        return name.takeRetainedValue() as String
    }

    /// The device's unique ID, which stays the same when it is unplugged and
    /// plugged in again, unlike its object ID.
    static func uid(of device: AudioObjectID) -> String? {
        guard let uid = get(kAudioDevicePropertyDeviceUID, of: device, initial: Unmanaged<CFString>?.none) ?? nil else { return nil }
        return uid.takeRetainedValue() as String
    }

    static var devicesAddress: AudioObjectPropertyAddress { address(kAudioHardwarePropertyDevices) }

    /// Every output the Sound settings offer, in Core Audio's order. Like
    /// desktop KDE Connect on macOS: a device with output streams that can
    /// be the default and isn't hidden, so inputs and the virtual devices
    /// apps install for themselves (Zoom's, Teams') stay out.
    static func outputDevices() -> [AudioObjectID] {
        var property = devicesAddress
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &size, &devices) == noErr else { return [] }
        return devices.filter { device in
            var streams = address(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput)
            var streamsSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &streamsSize) == noErr, streamsSize > 0 else { return false }
            guard (get(kAudioDevicePropertyDeviceCanBeDefaultDevice, scope: kAudioDevicePropertyScopeOutput,
                      of: device, initial: UInt32(0)) ?? 0) != 0 else { return false }
            return (get(kAudioDevicePropertyIsHidden, of: device, initial: UInt32(0)) ?? 0) == 0
        }
    }

    static func setDefaultOutput(_ device: AudioObjectID) {
        var address = defaultOutputAddress
        var device = device
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                   UInt32(MemoryLayout<AudioObjectID>.size), &device)
    }

    /// Whether any app is using the default output right now.
    static func isPlaying() -> Bool {
        guard let device = defaultOutputDevice() else { return false }
        return (get(kAudioDevicePropertyDeviceIsRunningSomewhere, of: device, initial: UInt32(0)) ?? 0) != 0
    }
}

/// Media commands through the system's Now Playing controls, the same path as
/// the keyboard's media keys, but explicit: a pause never starts anything.
nonisolated enum MediaRemote {
    enum Command: UInt32 {
        case play = 0
        case pause = 1
        case togglePlayPause = 2
        case stop = 3
        case nextTrack = 4
        case previousTrack = 5
    }

    private typealias SendCommand = @convention(c) (UInt32, CFDictionary?) -> Bool

    private static let sendCommand: SendCommand? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY),
              let symbol = dlsym(handle, "MRMediaRemoteSendCommand") else { return nil }
        return unsafeBitCast(symbol, to: SendCommand.self)
    }()

    static func send(_ command: Command) {
        _ = sendCommand?(command.rawValue, nil)
    }
}
