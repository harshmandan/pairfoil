//
//  MacRinger.swift
//  Pairfoil
//
//  "Ring" in KDE Connect on the phone: the Mac plays a ringtone (the one
//  chosen in Settings) at full volume until it's stopped here, rung again
//  from the phone, or a minute passes. The previous volume and mute setting
//  come back afterwards.
//

import AppKit
import SwiftUI

@MainActor
final class MacRinger {
    static let shared = MacRinger()

    private var sound: NSSound?
    private var panel: NSPanel?
    /// The output turned up for the ring, and how it was.
    private var changedOutput: AudioOutput?
    private var savedVolume: Float32?
    private var savedMute: Bool?
    private var timeout: Task<Void, Never>?

    var isRinging: Bool { sound != nil }

    /// A ring request starts ringing; another one while ringing stops it, as on the phone.
    func toggle(from deviceName: String) {
        if isRinging {
            stop()
        } else {
            start(from: deviceName)
        }
    }

    func start(from deviceName: String) {
        guard !isRinging else { return }
        PairfoilLog("[Ring] \(deviceName) is ringing this Mac")

        if let output = AudioOutput.current() {
            changedOutput = output
            savedVolume = SystemAudio.volume(of: output.id)
            savedMute = SystemAudio.isMuted(output.id)
            SystemAudio.setMuted(false, on: output.id)
            SystemAudio.setVolume(1, on: output.id)
        }

        let sound = Self.ringtone()
        sound?.loops = true
        sound?.play()
        self.sound = sound ?? NSSound()

        showPanel(deviceName: deviceName)
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { self?.stop() }
        }
    }

    func stop() {
        guard isRinging else { return }
        timeout?.cancel()
        timeout = nil
        sound?.stop()
        sound = nil
        // The output that was turned up, which may not be the default now.
        if let output = changedOutput?.find() {
            if let savedVolume { SystemAudio.setVolume(savedVolume, on: output) }
            if let savedMute { SystemAudio.setMuted(savedMute, on: output) }
        }
        changedOutput = nil
        savedVolume = nil
        savedMute = nil
        panel?.close()
        panel = nil
    }

    #if DEBUG
    /// Demo data: the panel alone, with no sound or volume change.
    func showDemoPanel(deviceName: String) {
        showPanel(deviceName: deviceName)
    }
    #endif

    // MARK: - Panel

    private func showPanel(deviceName: String) {
        let view = RingingView(deviceName: deviceName) { [weak self] in self?.stop() }
        let hosting = NSHostingView(rootView: view)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel, .hudWindow, .utilityWindow],
            backing: .buffered, defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.contentView = hosting
        panel.center()
        panel.orderFrontRegardless()
        panel.makeKey()
        self.panel = panel
    }

    // MARK: - Sound

    /// Settings › Devices › Ring This Mac › "Ringtone": a sound file's path,
    /// or nothing for the default. KDE's findthisdevice "ringtone".
    nonisolated static let soundKey = "pairfoil_ring_sound"
    nonisolated static let ringtonesDirectory = URL(fileURLWithPath:
        "/System/Library/PrivateFrameworks/ToneLibrary.framework/Versions/A/Resources/Ringtones", isDirectory: true)

    /// A sound to choose: its file and the name shown.
    nonisolated struct Ringtone: Hashable, Sendable, Identifiable {
        let path: String
        var id: String { path }
        var name: String { (URL(fileURLWithPath: path).lastPathComponent as NSString).deletingPathExtension }
    }

    /// The Mac's ringtones, then its alert sounds, each sorted by name.
    nonisolated static func choices(ringtones: URL = ringtonesDirectory,
                                    sounds: URL = NotificationPreferences.systemSoundsDirectory) -> (ringtones: [Ringtone], sounds: [Ringtone]) {
        func list(_ directory: URL, _ extensions: Set<String>) -> [Ringtone] {
            ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
                .filter { extensions.contains(($0 as NSString).pathExtension.lowercased()) }
                .map { Ringtone(path: directory.appendingPathComponent($0).path) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return (list(ringtones, ["m4r", "m4a", "caf"]), list(sounds, ["aiff", "aif", "caf", "wav"]))
    }

    /// The chosen sound, or the default when none is chosen or its file is gone.
    static func ringtone(defaults: UserDefaults = .standard) -> NSSound? {
        if let path = defaults.string(forKey: soundKey), !path.isEmpty,
           let sound = NSSound(contentsOfFile: path, byReference: true) {
            return sound
        }
        let ringtones = ringtonesDirectory.path + "/"
        for name in ["Opening.m4r", "Radar.m4r", "Alarm.m4r"] {
            if let sound = NSSound(contentsOfFile: ringtones + name, byReference: true) { return sound }
        }
        return NSSound(named: "Glass")
    }

    /// Plays a few seconds of the chosen sound, at the current volume, so
    /// Settings can let you hear it. Playing again stops the last preview.
    private var preview: NSSound?
    private var previewStop: Task<Void, Never>?

    func playPreview() {
        stopPreview()
        guard !isRinging, let sound = Self.ringtone() else { return }
        sound.play()
        preview = sound
        previewStop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.stopPreview() }
        }
    }

    func stopPreview() {
        previewStop?.cancel()
        previewStop = nil
        preview?.stop()
        preview = nil
    }
}

struct RingingView: View {
    let deviceName: String
    let stop: () -> Void
    @State private var pulse = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "bell.and.waves.left.and.right.fill")
                .font(.system(size: 42))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .symbolEffect(.bounce, options: .repeating, value: pulse)
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("Ringing this Mac")
                    .font(.title2.weight(.bold))
                Text("\(deviceName) asked to find this Mac.")
                    .foregroundStyle(.secondary)
            }
            Button(action: stop) {
                Text("Stop").frame(minWidth: 140)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 28)
        .onExitCommand(perform: stop)
        .onAppear { pulse = true }
    }
}
