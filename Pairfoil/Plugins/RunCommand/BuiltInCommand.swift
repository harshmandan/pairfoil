//
//  BuiltInCommand.swift
//  Pairfoil
//
//  Pairfoil's own entries in the phone's Run Command list. They run in the
//  app, never through a shell, and answer with one short line, so the phone
//  shows what happened as it would for a shell command's output.
//
//  Left out on purpose:
//  - Restart and Shut Down: one stray tap on the phone would lose unsaved
//    work, and the phone has no way to ask "are you sure?".
//  - Screenshot to the phone: needs Screen Recording access, which macOS
//    asks for again every month; too much to ask for a phone shortcut.
//  - Open the phone's last copied link: clipboard sync already brings it.
//  - Wi-Fi name in "Mac status": macOS only gives it to apps with Location
//    Services access.
//

import AppKit
import Foundation

/// Entries Pairfoil adds to the phone's Run Command list and runs itself.
/// Their IDs start with a prefix no other command can have: the user's own
/// commands get UUIDs, shortcuts get "shortcut:", and a saved command that
/// somehow carries the prefix is left out, so a key never means two things.
/// The phone lists commands by name, so names are short and the awake ones
/// sit together as "Is Mac awake?", "Keep Mac awake", "Let Mac sleep" in
/// English: the status first, to check before changing it.
enum BuiltInCommand: String, CaseIterable {
    case status = "pairfoil:awake-status"
    case keepAwake = "pairfoil:keep-awake"
    case allowSleep = "pairfoil:allow-sleep"
    case lock = "pairfoil:lock"
    case displayOff = "pairfoil:display-off"
    case sleep = "pairfoil:sleep"
    case macStatus = "pairfoil:mac-status"
    case mute = "pairfoil:mute"
    case volumeUp = "pairfoil:volume-up"
    case volumeDown = "pairfoil:volume-down"
    case volumeHalf = "pairfoil:volume-50"
    case playPause = "pairfoil:play-pause"
    case darkMode = "pairfoil:dark-mode"

    nonisolated static let prefix = "pairfoil:"

    nonisolated static func isReserved(_ id: String) -> Bool { id.hasPrefix(prefix) }

    var name: String {
        switch self {
        case .status: String(localized: "Is Mac awake?")
        case .keepAwake: String(localized: "Keep Mac awake")
        case .allowSleep: String(localized: "Let Mac sleep")
        case .lock: String(localized: "Lock Mac")
        case .displayOff: String(localized: "Display off")
        case .sleep: String(localized: "Sleep Mac")
        case .macStatus: String(localized: "Mac status")
        case .mute: String(localized: "Mute/unmute")
        case .volumeUp: String(localized: "Volume up")
        case .volumeDown: String(localized: "Volume down")
        case .volumeHalf: String(localized: "Volume 50%")
        case .playPause: String(localized: "Play/pause")
        case .darkMode: String(localized: "Dark Mode on/off")
        }
    }

    /// The phone shows this under the name, where a shell command would be.
    var summary: String {
        switch self {
        case .status: String(localized: "Built into Pairfoil: tells whether the Mac is kept awake")
        case .keepAwake: String(localized: "Built into Pairfoil: stops the Mac sleeping when idle")
        case .allowSleep: String(localized: "Built into Pairfoil: lets the Mac sleep again")
        case .lock: String(localized: "Built into Pairfoil: locks the Mac")
        case .displayOff: String(localized: "Built into Pairfoil: turns the display off; the Mac stays on")
        case .sleep: String(localized: "Built into Pairfoil: puts the Mac to sleep")
        case .macStatus: String(localized: "Built into Pairfoil: battery, volume and uptime")
        case .mute: String(localized: "Built into Pairfoil: mutes or unmutes the Mac")
        case .volumeUp: String(localized: "Built into Pairfoil: turns the Mac's volume up")
        case .volumeDown: String(localized: "Built into Pairfoil: turns the Mac's volume down")
        case .volumeHalf: String(localized: "Built into Pairfoil: sets the Mac's volume to 50%")
        case .playPause: String(localized: "Built into Pairfoil: plays or pauses media on the Mac")
        case .darkMode: String(localized: "Built into Pairfoil: switches between Light and Dark Mode")
        }
    }

    /// On until the user turns it off. The ones off by default either can't
    /// be undone from the phone (once asleep, the Mac drops off the network),
    /// need a permission, or repeat what the phone's media controls already do.
    var isOnByDefault: Bool {
        switch self {
        case .status, .keepAwake, .allowSleep, .lock, .displayOff, .macStatus, .mute: true
        case .sleep, .volumeUp, .volumeDown, .volumeHalf, .playPause, .darkMode: false
        }
    }

    /// What Settings says before it's turned on: a permission it needs, or
    /// a catch. The names say the rest.
    var settingsNote: String? {
        switch self {
        case .darkMode: String(localized: "Needs permission to control System Events (Privacy & Security › Automation).")
        case .sleep: String(localized: "Once asleep, the Mac leaves the network, so the phone can't wake it.")
        case .lock: String(localized: "Locks at once, as Control-Command-Q does.")
        case .displayOff: String(localized: "The Mac stays on and connected.")
        default: nil
        }
    }

    var command: RemoteCommand { RemoteCommand(id: rawValue, name: name, command: summary) }

    /// The plugin that does the same thing, which must be on for the phone
    /// as well: one switch decides whether a phone may lock this Mac, set
    /// its sound or control its media, however the phone asks.
    var requiredPlugin: PluginID? {
        switch self {
        case .lock: .lockdevice
        case .mute, .volumeUp, .volumeDown, .volumeHalf: .systemvolume
        case .playPause: .mpriscontrol
        case .status, .keepAwake, .allowSleep, .displayOff, .sleep, .macStatus, .darkMode: nil
        }
    }
}

/// Which built-ins a phone is offered. Only the user's own choices are
/// stored, so one they never touched follows its default.
struct BuiltInCommandSettings {
    /// One set of choices per phone, named after it so unpairing removes it.
    nonisolated static func key(for deviceId: String) -> String { "pairfoil_builtin_commands_\(deviceId)" }
    let defaults: UserDefaults
    let deviceId: String

    private var key: String { Self.key(for: deviceId) }
    private var choices: [String: Bool] { defaults.dictionary(forKey: key) as? [String: Bool] ?? [:] }

    func isEnabled(_ command: BuiltInCommand) -> Bool { choices[command.rawValue] ?? command.isOnByDefault }

    func setEnabled(_ enabled: Bool, for command: BuiltInCommand) {
        var choices = choices
        choices[command.rawValue] = enabled
        defaults.set(choices, forKey: key)
    }

    var enabled: [BuiltInCommand] { BuiltInCommand.allCases.filter(isEnabled) }
}

// MARK: - The Mac's controls

nonisolated enum DarkModeResult: Equatable, Sendable {
    case dark, light
    /// Automation access to System Events was refused or never given.
    case notAllowed
    case failed
}

/// What the built-ins do to the Mac, replaceable so tests never lock, sleep
/// or change the real Mac's sound or appearance.
@MainActor
protocol MacControls {
    /// False when macOS gave no way to do it.
    func lockScreen() -> Bool
    func sleepDisplay() -> Bool
    /// Sleeps a moment later, not now: the reply has to reach the phone
    /// before the Mac drops off the network.
    func sleepSoon() -> Bool
    func toggleDarkMode() async -> DarkModeResult
    /// The default output's volume, 0 to 1, or nil when it has none.
    func outputVolume() -> Float?
    func setOutputVolume(_ volume: Float) -> Bool
    /// Nil when the default output can't be muted.
    func isMuted() -> Bool?
    func setMuted(_ muted: Bool) -> Bool
    func nowPlaying() -> NowPlayingStatus
    func togglePlayPause()
    func battery() -> MacBatteryStatus?
    func bootTime() -> Date?
}

struct SystemMacControls: MacControls {
    /// A test that forgets to pass its own controls must still never lock
    /// or sleep the Mac running it.
    private static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    private func allowed(_ action: String) -> Bool {
        guard Self.isTesting else { return true }
        PairfoilLog("[BuiltInCommand] Not running \(action) under tests")
        return false
    }

    func lockScreen() -> Bool {
        guard allowed("lock"), let lock = Self.lockScreenImmediate else { return false }
        _ = lock()
        return true
    }

    func sleepDisplay() -> Bool {
        guard allowed("display sleep") else { return false }
        return Self.pmset("displaysleepnow")
    }

    func sleepSoon() -> Bool {
        guard allowed("sleep"), FileManager.default.isExecutableFile(atPath: Self.pmsetPath) else { return false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { _ = Self.pmset("sleepnow") }
        return true
    }

    func toggleDarkMode() async -> DarkModeResult {
        guard allowed("appearance change") else { return .failed }
        return await Self.appearanceScript(toggle: true)
    }

    func outputVolume() -> Float? {
        SystemAudio.defaultOutputDevice().flatMap { SystemAudio.volume(of: $0) }
    }

    func setOutputVolume(_ volume: Float) -> Bool {
        guard allowed("volume change"), let device = SystemAudio.defaultOutputDevice(),
              SystemAudio.volume(of: device) != nil else { return false }
        SystemAudio.setVolume(volume, on: device)
        return true
    }

    func isMuted() -> Bool? {
        SystemAudio.defaultOutputDevice().flatMap { SystemAudio.isMuted($0) }
    }

    func setMuted(_ muted: Bool) -> Bool {
        guard allowed("mute"), let device = SystemAudio.defaultOutputDevice(),
              SystemAudio.isMuted(device) != nil else { return false }
        SystemAudio.setMuted(muted, on: device)
        return true
    }

    func nowPlaying() -> NowPlayingStatus { NowPlayingReader.shared.status() }

    func togglePlayPause() {
        guard allowed("play/pause") else { return }
        // The adapter reaches players that ignore Pairfoil's own MediaRemote
        // calls; no key press, so no Accessibility access is needed.
        if !NowPlayingReader.shared.send(.togglePlayPause) { MediaRemote.send(.togglePlayPause) }
    }

    func battery() -> MacBatteryStatus? { MacBattery.status() }

    /// From the kernel's boot time, as ProcessInfo's uptime stops while the
    /// Mac sleeps and so undercounts a laptop's.
    func bootTime() -> Date? {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(boot.tv_sec) + TimeInterval(boot.tv_usec) / 1_000_000)
    }

    // MARK: Helpers

    private typealias LockScreen = @convention(c) () -> Int32

    /// The lock that Control-Command-Q uses. Private, but it needs no
    /// permission, unlike pressing those keys or scripting the menu.
    private static let lockScreenImmediate: LockScreen? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let symbol = dlsym(handle, "SACLockScreenImmediate") else { return nil }
        return unsafeBitCast(symbol, to: LockScreen.self)
    }()

    private static let pmsetPath = "/usr/bin/pmset"

    /// pmset with a fixed argument, no shell: it sleeps the display or the
    /// Mac without admin rights, which the IOKit calls behind it don't all allow.
    @discardableResult
    private static func pmset(_ argument: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: pmsetPath)
        process.arguments = [argument]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return (try? process.run()) != nil
    }

    /// Reads, or flips and reads, Dark Mode through System Events, the only
    /// public way to change it. Run with osascript off the main thread: the
    /// first time macOS asks the user, and that question can wait minutes.
    nonisolated static func appearanceScript(toggle: Bool) async -> DarkModeResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                var lines = ["tell application \"System Events\" to tell appearance preferences"]
                if toggle { lines.append("set dark mode to not dark mode") }
                lines += ["return dark mode", "end tell"]
                process.arguments = lines.flatMap { ["-e", $0] }
                let out = Pipe(), err = Pipe()
                process.standardOutput = out
                process.standardError = err
                guard (try? process.run()) != nil else { return continuation.resume(returning: .failed) }
                let stdout = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                let stderr = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                continuation.resume(returning: darkModeResult(exitCode: process.terminationStatus,
                                                              stdout: stdout, stderr: stderr))
            }
        }
    }

    /// osascript's answer: "true" or "false", or an error naming -1743 (the
    /// user said no) or -1744 (macOS would have to ask).
    nonisolated static func darkModeResult(exitCode: Int32, stdout: String, stderr: String) -> DarkModeResult {
        if stderr.contains("-1743") || stderr.contains("-1744") { return .notAllowed }
        guard exitCode == 0 else { return .failed }
        switch stdout.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "true": return .dark
        case "false": return .light
        default: return .failed
        }
    }
}

// MARK: - Running them

/// What a built-in tells the phone: its output lines, and errors, which make
/// it count as failed.
nonisolated struct BuiltInReply: Equatable, Sendable {
    var output: [String]
    var errors: [String] = []

    static func failure(_ error: String) -> BuiltInReply { BuiltInReply(output: [], errors: [error]) }
}

/// Does what each built-in says and words the reply.
struct BuiltInActions {
    let keepAwake: KeepAwake
    let controls: any MacControls
    /// Tests fix these for the uptime in "Mac status".
    var now: () -> Date = Date.init
    var locale: Locale = .autoupdatingCurrent

    /// The keyboard's volume step, so the phone moves it as the keys do.
    static let volumeStep: Float = 1 / 16

    /// Calls `done` once, at once for all but Dark Mode, which waits on
    /// System Events.
    func perform(_ command: BuiltInCommand, deviceName: String, done: @escaping (BuiltInReply) -> Void) {
        switch command {
        case .status:
            done(BuiltInReply(output: [keepAwake.statusText()]))
        case .keepAwake:
            let refused = !keepAwake.turnOn(requestedBy: deviceName)
            done(BuiltInReply(output: [keepAwake.statusText()],
                              errors: refused ? [String(localized: "macOS refused to keep this Mac awake")] : []))
        case .allowSleep:
            keepAwake.turnOff()
            done(BuiltInReply(output: [keepAwake.statusText()]))
        case .lock:
            done(controls.lockScreen() ? BuiltInReply(output: [String(localized: "Mac locked")])
                 : .failure(String(localized: "Couldn't lock the Mac")))
        case .displayOff:
            done(controls.sleepDisplay() ? BuiltInReply(output: [String(localized: "Display off")])
                 : .failure(String(localized: "Couldn't turn the display off")))
        case .sleep:
            done(controls.sleepSoon() ? BuiltInReply(output: [String(localized: "Mac going to sleep")])
                 : .failure(String(localized: "Couldn't put the Mac to sleep")))
        case .macStatus:
            done(BuiltInReply(output: [macStatus()]))
        case .mute:
            done(toggleMute())
        case .volumeUp:
            done(setVolume { min(1, (($0 / Self.volumeStep).rounded() + 1) * Self.volumeStep) })
        case .volumeDown:
            done(setVolume { max(0, (($0 / Self.volumeStep).rounded() - 1) * Self.volumeStep) })
        case .volumeHalf:
            done(setVolume { _ in 0.5 })
        case .playPause:
            done(playPause())
        case .darkMode:
            // Main-actor work throughout: the task inherits the caller's actor.
            Task {
                done(Self.darkModeReply(await controls.toggleDarkMode()))
            }
        }
    }

    static func darkModeReply(_ result: DarkModeResult) -> BuiltInReply {
        switch result {
        case .dark: BuiltInReply(output: [String(localized: "Dark Mode on")])
        case .light: BuiltInReply(output: [String(localized: "Light Mode on")])
        case .notAllowed: .failure(String(localized: "Pairfoil may not control System Events. Allow it on the Mac in System Settings › Privacy & Security › Automation."))
        case .failed: .failure(String(localized: "Couldn't change the appearance"))
        }
    }

    // MARK: Sound

    private static func percent(_ volume: Float) -> Int { Int((volume * 100).rounded()) }

    private var noVolume: BuiltInReply { .failure(String(localized: "This sound output has no volume control")) }

    /// "Volume 56%", or "Volume 56%, muted" when it is.
    private func volumeLine() -> String? {
        guard let volume = controls.outputVolume() else { return nil }
        let percent = Self.percent(volume)
        return controls.isMuted() == true ? String(localized: "Volume \(percent)%, muted")
            : String(localized: "Volume \(percent)%")
    }

    /// Changing the volume unmutes, as the keyboard's keys do: whoever asks
    /// for sound wants to hear it.
    private func setVolume(_ change: (Float) -> Float) -> BuiltInReply {
        guard let volume = controls.outputVolume(), controls.setOutputVolume(change(volume)) else { return noVolume }
        if controls.isMuted() == true { _ = controls.setMuted(false) }
        return volumeLine().map { BuiltInReply(output: [$0]) } ?? noVolume
    }

    private func toggleMute() -> BuiltInReply {
        guard let muted = controls.isMuted(), controls.setMuted(!muted) else {
            return .failure(String(localized: "This sound output can't be muted"))
        }
        if !muted { return BuiltInReply(output: [String(localized: "Muted")]) }
        return BuiltInReply(output: [volumeLine() ?? String(localized: "Unmuted")])
    }

    private func playPause() -> BuiltInReply {
        let status = controls.nowPlaying()
        // With no Now Playing app, play could open Music; nothing to pause
        // either, so nothing is sent.
        if case .notPlaying(app: nil) = status {
            return BuiltInReply(output: [String(localized: "Nothing to play or pause")])
        }
        controls.togglePlayPause()
        switch status {
        case .playing(let app): return BuiltInReply(output: [String(localized: "Paused \(app)")])
        case .notPlaying(let app?): return BuiltInReply(output: [String(localized: "Playing \(app)")])
        default: return BuiltInReply(output: [String(localized: "Sent play/pause")])
        }
    }

    // MARK: Status

    /// "Battery 82%, plugged in · Volume 40% · Up 3 days", leaving out
    /// what this Mac doesn't have.
    func macStatus() -> String {
        var parts: [String] = []
        if let battery = controls.battery() {
            parts.append(battery.isCharging ? String(localized: "Battery \(battery.charge)%, plugged in")
                         : String(localized: "Battery \(battery.charge)%, on battery"))
        }
        if let volume = volumeLine() { parts.append(volume) }
        if let boot = controls.bootTime(), let uptime = uptimeText(since: boot) {
            parts.append(String(localized: "Up \(uptime)"))
        }
        return parts.joined(separator: " · ")
    }

    /// The largest whole unit only ("3 days", "5 hours"): the phone's line is short.
    private func uptimeText(since boot: Date) -> String? {
        let formatter = DateComponentsFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        formatter.calendar = calendar
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.maximumUnitCount = 1
        formatter.unitsStyle = .full
        return formatter.string(from: max(60, now().timeIntervalSince(boot)))
    }
}
