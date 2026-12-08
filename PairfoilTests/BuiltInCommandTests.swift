//
//  BuiltInCommandTests.swift
//  PairfoilTests
//
//  Every system action is faked: nothing here locks, sleeps or changes the
//  sound or appearance of the Mac running the tests.
//

import Foundation
import IOKit.pwr_mgt
import Testing
@testable import Pairfoil

@MainActor
private final class FakeControls: MacControls {
    var actions: [String] = []
    var canLock = true, canSleepDisplay = true, canSleep = true
    var darkMode: DarkModeResult = .dark
    var volume: Float? = 0.5
    var muted: Bool? = false
    var playing: NowPlayingStatus = .unknown
    var batteryStatus: MacBatteryStatus?
    var boot: Date?

    func lockScreen() -> Bool { actions.append("lock"); return canLock }
    func sleepDisplay() -> Bool { actions.append("displayOff"); return canSleepDisplay }
    func sleepSoon() -> Bool { actions.append("sleep"); return canSleep }
    func toggleDarkMode() async -> DarkModeResult { actions.append("darkMode"); return darkMode }
    func outputVolume() -> Float? { volume }
    func setOutputVolume(_ value: Float) -> Bool {
        guard volume != nil else { return false }
        actions.append("volume \(Int((value * 100).rounded()))")
        volume = value
        return true
    }
    func isMuted() -> Bool? { muted }
    func setMuted(_ value: Bool) -> Bool {
        guard muted != nil else { return false }
        actions.append(value ? "mute" : "unmute")
        muted = value
        return true
    }
    func nowPlaying() -> NowPlayingStatus { playing }
    func togglePlayPause() { actions.append("playPause") }
    func battery() -> MacBatteryStatus? { batteryStatus }
    func bootTime() -> Date? { boot }
}

@MainActor
private final class NoPower: PowerAssertions {
    func preventIdleSleep(reason: String) -> IOPMAssertionID? { 1 }
    func release(_ id: IOPMAssertionID) {}
}

@MainActor
@Suite struct BuiltInCommandTests {
    private let controls = FakeControls()
    private let now = Date(timeIntervalSince1970: 1_796_739_600)

    private func actions() -> BuiltInActions {
        BuiltInActions(keepAwake: KeepAwake(power: NoPower()), controls: controls,
                       now: { [now] in now }, locale: Locale(identifier: "en_GB"))
    }

    /// The reply, which all but Dark Mode give at once.
    private func reply(_ command: BuiltInCommand) -> BuiltInReply? {
        var result: BuiltInReply?
        actions().perform(command, deviceName: "Pixel", done: { result = $0 })
        return result
    }

    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "BuiltInCommandTests-\(UUID().uuidString)")!
    }

    // MARK: - IDs and names

    @Test func everyIdIsReservedUniqueAndUnlikeAShortcut() {
        let ids = BuiltInCommand.allCases.map(\.rawValue)
        #expect(Set(ids).count == ids.count)
        #expect(ids.allSatisfy { BuiltInCommand.isReserved($0) && $0.hasPrefix("pairfoil:") })
        #expect(!ids.contains { $0.hasPrefix(RunCommandPlugin.shortcutPrefix) })
        let names = BuiltInCommand.allCases.map(\.name)
        #expect(Set(names).count == names.count)
        // Short enough for one line in the phone's list.
        #expect(names.allSatisfy { $0.count <= 18 })
        #expect(BuiltInCommand.allCases.allSatisfy { $0.summary.hasPrefix("Built into Pairfoil: ") })
    }

    @Test func aSavedCommandCantTakeABuiltInsKey() {
        let plugin = RunCommandPlugin(defaults: freshDefaults(), keepAwake: KeepAwake(power: NoPower()), controls: controls)
        for builtIn in BuiltInCommand.allCases {
            plugin.addCommand(RemoteCommand(id: builtIn.rawValue, name: "Impostor", command: "touch /tmp/x"))
        }
        #expect(!plugin.phoneCommands.contains { $0.name == "Impostor" })
        plugin.startCommand(key: BuiltInCommand.lock.rawValue, connection: nil)
        // The key runs the built-in, never the impostor's shell command.
        #expect(controls.actions == ["lock"])
        #expect(plugin.commandLogs[BuiltInCommand.lock.rawValue] == ["Mac locked"])
    }

    // MARK: - Turning them on and off

    @Test func theDefaultsKeepTheListShort() {
        let settings = BuiltInCommandSettings(defaults: freshDefaults())
        #expect(settings.enabled == [.status, .keepAwake, .allowSleep, .lock, .displayOff, .macStatus, .mute])
        // Off by default: can't be undone from the phone, needs a permission,
        // or repeats the phone's media controls.
        for command in [BuiltInCommand.sleep, .darkMode, .volumeUp, .volumeDown, .volumeHalf, .playPause] {
            #expect(!settings.isEnabled(command))
        }
    }

    @Test func aChoiceIsKeptAndOnlyChoicesAreStored() {
        let defaults = freshDefaults()
        let settings = BuiltInCommandSettings(defaults: defaults)
        settings.setEnabled(false, for: .lock)
        settings.setEnabled(true, for: .darkMode)
        #expect(!settings.isEnabled(.lock))
        #expect(settings.isEnabled(.darkMode))
        #expect(defaults.dictionary(forKey: BuiltInCommandSettings.key) as? [String: Bool]
            == ["pairfoil:lock": false, "pairfoil:dark-mode": true])
        // Another reader of the same defaults sees the same.
        #expect(BuiltInCommandSettings(defaults: defaults).enabled.contains(.darkMode))
    }

    @Test func thePhoneListFollowsTheSettings() {
        let defaults = freshDefaults()
        let plugin = RunCommandPlugin(defaults: defaults, keepAwake: KeepAwake(power: NoPower()), controls: controls)
        let builtInIds = { plugin.phoneCommands.map(\.id).filter(BuiltInCommand.isReserved) }
        #expect(builtInIds() == BuiltInCommandSettings(defaults: defaults).enabled.map(\.rawValue))
        plugin.builtInSettings.setEnabled(false, for: .lock)
        plugin.builtInSettings.setEnabled(true, for: .sleep)
        #expect(!builtInIds().contains(BuiltInCommand.lock.rawValue))
        #expect(builtInIds().contains(BuiltInCommand.sleep.rawValue))
    }

    @Test func aTurnedOffBuiltInRefusesWithAReplyAndDoesNothing() {
        let defaults = freshDefaults()
        let plugin = RunCommandPlugin(defaults: defaults, keepAwake: KeepAwake(power: NoPower()), controls: controls)
        plugin.builtInSettings.setEnabled(false, for: .lock)
        var sent: [NetworkPacket] = []
        // A phone with an older list can still send the key.
        plugin.run(.lock, deviceName: "Pixel", send: { sent.append($0) })
        #expect(controls.actions.isEmpty)
        #expect(sent.count == 3)
        guard sent.count == 3 else { return }
        #expect(sent[1].stringArray(for: "stderr") == ["“Lock Mac” is turned off in Pairfoil’s settings"])
        #expect(!sent[2].bool(for: "success"))
    }

    // MARK: - Each handler

    @Test func lockDisplayAndSleep() {
        #expect(reply(.lock) == BuiltInReply(output: ["Mac locked"]))
        #expect(reply(.displayOff) == BuiltInReply(output: ["Display off"]))
        #expect(reply(.sleep) == BuiltInReply(output: ["Mac going to sleep"]))
        #expect(controls.actions == ["lock", "displayOff", "sleep"])

        controls.canLock = false
        controls.canSleepDisplay = false
        controls.canSleep = false
        #expect(reply(.lock) == .failure("Couldn't lock the Mac"))
        #expect(reply(.displayOff) == .failure("Couldn't turn the display off"))
        #expect(reply(.sleep) == .failure("Couldn't put the Mac to sleep"))
    }

    @Test func volumeMovesInKeyboardStepsAndUnmutes() {
        controls.volume = 0.5
        controls.muted = true
        #expect(reply(.volumeUp) == BuiltInReply(output: ["Volume 56%"]))
        #expect(controls.muted == false)
        #expect(reply(.volumeDown) == BuiltInReply(output: ["Volume 50%"]))
        #expect(reply(.volumeDown) == BuiltInReply(output: ["Volume 44%"]))

        // A volume between steps snaps to the next one, and stays in range.
        controls.volume = 0.99
        #expect(reply(.volumeUp) == BuiltInReply(output: ["Volume 100%"]))
        controls.volume = 0.01
        #expect(reply(.volumeDown) == BuiltInReply(output: ["Volume 0%"]))

        controls.volume = 0.9
        controls.muted = true
        #expect(reply(.volumeHalf) == BuiltInReply(output: ["Volume 50%"]))
        #expect(controls.muted == false)
    }

    @Test func anOutputWithoutVolumeSaysSo() {
        controls.volume = nil
        for command in [BuiltInCommand.volumeUp, .volumeDown, .volumeHalf] {
            #expect(reply(command) == .failure("This sound output has no volume control"))
        }
        #expect(controls.actions.isEmpty)
    }

    @Test func muteTogglesAndSaysTheVolumeWhenUnmuted() {
        controls.volume = 0.4
        controls.muted = false
        #expect(reply(.mute) == BuiltInReply(output: ["Muted"]))
        #expect(controls.muted == true)
        #expect(reply(.mute) == BuiltInReply(output: ["Volume 40%"]))
        #expect(controls.muted == false)

        controls.muted = nil
        #expect(reply(.mute) == .failure("This sound output can't be muted"))
    }

    @Test func playPauseNamesTheAppAndNeverStartsMusicFromNothing() {
        controls.playing = .playing(app: "Spotify")
        #expect(reply(.playPause) == BuiltInReply(output: ["Paused Spotify"]))
        controls.playing = .notPlaying(app: "Spotify")
        #expect(reply(.playPause) == BuiltInReply(output: ["Playing Spotify"]))
        controls.playing = .unknown
        #expect(reply(.playPause) == BuiltInReply(output: ["Sent play/pause"]))
        #expect(controls.actions == ["playPause", "playPause", "playPause"])

        controls.playing = .notPlaying(app: nil)
        #expect(reply(.playPause) == BuiltInReply(output: ["Nothing to play or pause"]))
        #expect(controls.actions.count == 3)
    }

    @Test func macStatusGivesBatteryVolumeAndUptime() {
        controls.batteryStatus = MacBatteryStatus(charge: 82, isCharging: true, batteryCount: 1)
        controls.volume = 0.4
        controls.boot = now.addingTimeInterval(-3 * 86_400 - 3600)
        #expect(reply(.macStatus) == BuiltInReply(output: ["Battery 82%, plugged in · Volume 40% · Up 3 days"]))

        controls.batteryStatus = MacBatteryStatus(charge: 15, isCharging: false, batteryCount: 1)
        controls.muted = true
        controls.boot = now.addingTimeInterval(-5 * 3600)
        #expect(reply(.macStatus) == BuiltInReply(output: ["Battery 15%, on battery · Volume 40%, muted · Up 5 hours"]))

        // A desktop Mac has no battery; a fresh boot still reads in minutes.
        controls.batteryStatus = nil
        controls.volume = nil
        controls.boot = now.addingTimeInterval(-10)
        #expect(reply(.macStatus) == BuiltInReply(output: ["Up 1 minute"]))
    }

    @Test(arguments: [(DarkModeResult.dark, BuiltInReply(output: ["Dark Mode on"])),
                      (.light, BuiltInReply(output: ["Light Mode on"])),
                      (.notAllowed, .failure("Pairfoil may not control System Events. Allow it on the Mac in System Settings › Privacy & Security › Automation.")),
                      (.failed, .failure("Couldn't change the appearance"))])
    func darkModeRepliesForEachOutcome(_ result: DarkModeResult, _ expected: BuiltInReply) async {
        controls.darkMode = result
        let reply = await withCheckedContinuation { continuation in
            actions().perform(.darkMode, deviceName: "Pixel", done: { continuation.resume(returning: $0) })
        }
        #expect(reply == expected)
        #expect(controls.actions == ["darkMode"])
    }

    @Test func darkModeReadsOsascriptsAnswer() {
        #expect(SystemMacControls.darkModeResult(exitCode: 0, stdout: "true\n", stderr: "") == .dark)
        #expect(SystemMacControls.darkModeResult(exitCode: 0, stdout: "false\n", stderr: "") == .light)
        #expect(SystemMacControls.darkModeResult(
            exitCode: 1, stdout: "",
            stderr: "execution error: Not authorized to send Apple events to System Events. (-1743)") == .notAllowed)
        #expect(SystemMacControls.darkModeResult(exitCode: 1, stdout: "", stderr: "(-1744)") == .notAllowed)
        #expect(SystemMacControls.darkModeResult(exitCode: 1, stdout: "", stderr: "(-1712)") == .failed)
        #expect(SystemMacControls.darkModeResult(exitCode: 0, stdout: "missing value", stderr: "") == .failed)
    }

    // MARK: - Through the Run Command path

    @Test func aBuiltInReachesThePhoneAsStartedOutputFinished() {
        let defaults = freshDefaults()
        let plugin = RunCommandPlugin(defaults: defaults, keepAwake: KeepAwake(power: NoPower()), controls: controls)
        var sent: [NetworkPacket] = []
        controls.volume = 0.4
        plugin.run(.mute, deviceName: "Pixel", send: { sent.append($0) })
        #expect(sent.count == 3)
        guard sent.count == 3 else { return }
        #expect(sent.allSatisfy { $0.type == PacketType.runcommandOutput })
        #expect(sent[0].bool(for: "commandStarted"))
        #expect(sent[0].string(for: "command") == BuiltInCommand.mute.summary)
        #expect(sent[1].stringArray(for: "stdout") == ["Muted"])
        #expect(sent[2].bool(for: "success"))

        controls.muted = nil
        sent = []
        plugin.run(.mute, deviceName: "Pixel", send: { sent.append($0) })
        guard sent.count == 3 else { Issue.record("Expected three packets"); return }
        #expect(sent[1].stringArray(for: "stderr") == ["This sound output can't be muted"])
        #expect(sent[2].int(for: "exitCode") == 1)
        #expect(plugin.commandLogs[BuiltInCommand.mute.rawValue]
            == ["Muted", "stderr: This sound output can't be muted"])
    }
}
