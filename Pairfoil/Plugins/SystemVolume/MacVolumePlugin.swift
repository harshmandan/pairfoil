//
//  MacVolumePlugin.swift
//  Pairfoil
//
//  KDE Connect's volume panel on the phone, controlling this Mac. Like
//  desktop KDE Connect on macOS, the Mac lists every sound output as a
//  "sink", with its volume, mute, and whether it's the one in use; the phone
//  sets each one's volume and mute and picks which one plays. The phone
//  hears whenever any of that changes here, however it changed.
//

import CoreAudio
import Foundation

/// One output as the phone sees it.
nonisolated struct AudioSink: Equatable, Sendable {
    /// The phone's key for it: the device's UID, which survives unplugging,
    /// so a change the phone sends lands on the device it meant.
    var name: String
    var description: String
    /// 0 to 100.
    var volume: Int
    var muted: Bool
    /// The Mac's current output. Exactly one sink has it, when any does.
    var isDefault: Bool

    var body: [String: Any] {
        ["name": name, "description": description, "volume": volume, "muted": muted,
         "maxVolume": 100, "enabled": isDefault]
    }
}

/// What the phone asked to change on one sink.
nonisolated struct SinkChange: Equatable, Sendable {
    var name: String
    var volume: Int?
    var muted: Bool?
    /// Only "enabled": true means anything: a Mac always has one output in
    /// use, so the phone can choose another but not turn this one off.
    var makeDefault: Bool

    init(name: String, volume: Int? = nil, muted: Bool? = nil, makeDefault: Bool = false) {
        self.name = name
        self.volume = volume
        self.muted = muted
        self.makeDefault = makeDefault
    }

    init?(packet: NetworkPacket) {
        guard let name = packet.string(for: "name") else { return nil }
        self.init(name: name,
                  volume: packet.has("volume") ? min(max(packet.int(for: "volume"), 0), 100) : nil,
                  muted: packet.has("muted") ? packet.bool(for: "muted") : nil,
                  makeDefault: packet.bool(for: "enabled"))
    }
}

/// The Mac's outputs, replaceable so tests needn't change the real sound.
nonisolated protocol AudioOutputs: Sendable {
    func sinks() -> [AudioSink]
    func setVolume(_ percent: Int, sink: String)
    func setMuted(_ muted: Bool, sink: String)
    func makeDefault(sink: String)
}

nonisolated struct CoreAudioOutputs: AudioOutputs {
    func sinks() -> [AudioSink] {
        let current = SystemAudio.defaultOutputDevice()
        return SystemAudio.outputDevices().compactMap { device in
            guard let uid = SystemAudio.uid(of: device) else { return nil }
            return AudioSink(name: uid,
                             description: SystemAudio.name(of: device) ?? "Mac",
                             // An output without its own volume, such as
                             // HDMI, plays at full volume.
                             volume: SystemAudio.volumePercent(of: device) ?? 100,
                             muted: SystemAudio.isMuted(device) ?? false,
                             isDefault: device == current)
        }
    }

    func setVolume(_ percent: Int, sink: String) {
        device(sink).map { SystemAudio.setVolume(Float32(percent) / 100, on: $0) }
    }

    func setMuted(_ muted: Bool, sink: String) {
        device(sink).map { SystemAudio.setMuted(muted, on: $0) }
    }

    func makeDefault(sink: String) {
        device(sink).map(SystemAudio.setDefaultOutput)
    }

    private func device(_ uid: String) -> AudioObjectID? {
        SystemAudio.outputDevices().first { SystemAudio.uid(of: $0) == uid }
    }
}

nonisolated final class MacVolumePlugin: PairfoilPlugin, @unchecked Sendable {
    let supportedPacketTypes = [PacketType.systemvolumeRequest]

    private let outputs: any AudioOutputs
    // Everything below is touched only on `queue`.
    private let queue = DispatchQueue(label: "com.harshmandan.pairfoil.macvolume")
    private var connections: [String: DeviceConnection] = [:]
    private var listening = false
    private var watchedDevices: Set<AudioObjectID> = []
    /// What the phones were last told, by sink name.
    private var lastSent: [String: AudioSink] = [:]

    init(outputs: any AudioOutputs = CoreAudioOutputs()) {
        self.outputs = outputs
    }

    /// KDE Connect on Android never asks for the list; like desktop KDE
    /// Connect, the Mac sends it as soon as the phone connects.
    func onConnected(connection: DeviceConnection) {
        guard let id = connection.peerDeviceInfo?.deviceId else { return }
        queue.async {
            self.connections[id] = connection
            self.startListening()
            connection.send(packet: self.sinkList())
        }
    }

    func onDisconnected(connection: DeviceConnection) {
        guard let id = connection.peerDeviceInfo?.deviceId else { return }
        queue.async { if self.connections[id] === connection { self.connections[id] = nil } }
    }

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        queue.async {
            if packet.has("requestSinks") {
                PairfoilLog("[MacVolume] \(connection.peerDeviceInfo?.deviceName ?? "Phone") asked for this Mac's outputs")
                self.startListening()
                connection.send(packet: self.sinkList())
                return
            }
            guard let change = SinkChange(packet: packet) else { return }
            Self.apply(change, to: self.outputs)
        }
    }

    /// Makes the phone's change, if the sink is still one of the Mac's
    /// outputs. The listeners then tell the phone how it came out.
    static func apply(_ change: SinkChange, to outputs: any AudioOutputs) {
        guard outputs.sinks().contains(where: { $0.name == change.name }) else {
            PairfoilLog("[MacVolume] The phone changed an output this Mac no longer has")
            return
        }
        if let volume = change.volume { outputs.setVolume(volume, sink: change.name) }
        if let muted = change.muted { outputs.setMuted(muted, sink: change.name) }
        if change.makeDefault { outputs.makeDefault(sink: change.name) }
    }

    static func sinkListPacket(_ sinks: [AudioSink]) -> NetworkPacket {
        NetworkPacket(type: PacketType.systemvolume, body: ["sinkList": sinks.map(\.body)])
    }

    /// The packets that tell the phone what changed since `old`: the whole
    /// list when outputs came, went, were renamed or another took over,
    /// otherwise one packet per sink whose volume or mute moved.
    static func updates(from old: [String: AudioSink], to sinks: [AudioSink]) -> [NetworkPacket] {
        let unchangedList = sinks.count == old.count && sinks.allSatisfy { sink in
            old[sink.name].map { $0.description == sink.description && $0.isDefault == sink.isDefault } ?? false
        }
        guard unchangedList else { return [sinkListPacket(sinks)] }
        return sinks.filter { old[$0.name] != $0 }.map {
            NetworkPacket(type: PacketType.systemvolume, body: ["name": $0.name, "volume": $0.volume, "muted": $0.muted])
        }
    }

    // MARK: - Reports

    private func sinkList() -> NetworkPacket {
        let sinks = outputs.sinks()
        lastSent = Dictionary(sinks.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        return Self.sinkListPacket(sinks)
    }

    /// Tells every connected phone what changed, if anything did. With none
    /// connected the Mac's outputs aren't even read: the listeners stay, and
    /// a phone gets the whole list when it connects.
    func reportChanges() {
        guard !connections.isEmpty else { return }
        let sinks = outputs.sinks()
        let packets = Self.updates(from: lastSent, to: sinks)
        lastSent = Dictionary(sinks.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for packet in packets {
            for connection in connections.values { connection.send(packet: packet) }
        }
    }

    // MARK: - Core Audio listeners

    private func startListening() {
        guard !listening else { return }
        listening = true
        // Another output chosen, or one plugged in or out.
        for var address in [SystemAudio.defaultOutputAddress, SystemAudio.devicesAddress] {
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue) { [weak self] _, _ in
                guard let self else { return }
                self.watchOutputs()
                self.reportChanges()
            }
        }
        watchOutputs()
    }

    /// Listens to the volume and mute of every output not yet listened to.
    /// A device that goes away takes its listeners with it.
    private func watchOutputs() {
        let devices = Set(SystemAudio.outputDevices())
        watchedDevices.formIntersection(devices)
        for device in devices.subtracting(watchedDevices) {
            watchedDevices.insert(device)
            for var address in [SystemAudio.volumeAddress, SystemAudio.muteAddress] {
                AudioObjectAddPropertyListenerBlock(device, &address, queue) { [weak self] _, _ in
                    self?.reportChanges()
                }
            }
        }
    }
}
