//
//  KeepAwakeTests.swift
//  PairfoilTests
//

import Foundation
import IOKit.pwr_mgt
import Testing
@testable import Pairfoil

@MainActor
private final class FakePower: PowerAssertions {
    var refuses = false
    private var next: IOPMAssertionID = 1
    private(set) var held: Set<IOPMAssertionID> = []
    private(set) var taken = 0

    func preventIdleSleep(reason: String) -> IOPMAssertionID? {
        guard !refuses else { return nil }
        taken += 1
        defer { next += 1 }
        held.insert(next)
        return next
    }

    func release(_ id: IOPMAssertionID) { held.remove(id) }
}

@MainActor
@Suite struct KeepAwakeTests {
    private let power = FakePower()

    @Test func turningOnHoldsOneAssertionUntilTurnedOff() {
        let keepAwake = KeepAwake(power: power)
        #expect(!keepAwake.isOn)
        #expect(keepAwake.turnOn(requestedBy: "Pixel"))
        // Asked again: still the one assertion, not a second to leak.
        #expect(keepAwake.turnOn(requestedBy: "Pixel"))
        #expect(power.taken == 1)
        #expect(power.held.count == 1)
        #expect(keepAwake.isOn)
        #expect(keepAwake.requestedBy == "Pixel")

        keepAwake.turnOff()
        #expect(!keepAwake.isOn)
        #expect(power.held.isEmpty)
        #expect(keepAwake.requestedBy == nil)
        // Turning off twice is harmless.
        keepAwake.turnOff()
        #expect(power.held.isEmpty)
    }

    @Test func aRefusedAssertionLeavesItOff() {
        power.refuses = true
        let keepAwake = KeepAwake(power: power)
        #expect(!keepAwake.turnOn(requestedBy: "Pixel"))
        #expect(!keepAwake.isOn)
        #expect(keepAwake.requestedBy == nil)
    }

    @Test func theBuiltInsCantCollideWithOtherCommands() {
        let ids = BuiltInCommand.allCases.map(\.rawValue)
        #expect(Set(ids).count == ids.count)
        #expect(ids.allSatisfy { BuiltInCommand.isReserved($0) })
        #expect(!ids.contains { $0.hasPrefix(RunCommandPlugin.shortcutPrefix) })
        #expect(!RemoteCommand.defaultCommands.contains { BuiltInCommand.isReserved($0.id) })
        // A new command's ID is a UUID, never reserved.
        #expect(!BuiltInCommand.isReserved(RemoteCommand(name: "x", command: "y").id))
    }

    @Test func thePhoneListOffersTheBuiltInsOnceAndNoImpostor() {
        let defaults = UserDefaults(suiteName: "KeepAwakeTests-\(UUID().uuidString)")!
        let plugin = RunCommandPlugin(defaults: defaults, keepAwake: KeepAwake(power: power))
        plugin.addCommand(RemoteCommand(id: BuiltInCommand.keepAwake.rawValue, name: "Impostor", command: "rm -rf ~"), deviceId: "phone")

        let listed = plugin.phoneCommands(for: "phone")
        #expect(Set(listed.map(\.id)).count == listed.count)
        for builtIn in BuiltInCommand.allCases {
            #expect(listed.filter { $0.id == builtIn.rawValue }.map(\.name) == (builtIn.isOnByDefault ? [builtIn.name] : []))
        }
        #expect(!listed.contains { $0.name == "Impostor" })
    }

    @Test func thePhoneTurnsItOnAndOffThroughRunCommand() {
        let defaults = UserDefaults(suiteName: "KeepAwakeTests-\(UUID().uuidString)")!
        let keepAwake = KeepAwake(power: power)
        let plugin = RunCommandPlugin(defaults: defaults, keepAwake: keepAwake)

        plugin.startCommand(key: BuiltInCommand.keepAwake.rawValue, deviceId: "phone", connection: nil)
        #expect(keepAwake.isOn)
        #expect(power.held.count == 1)

        plugin.startCommand(key: BuiltInCommand.allowSleep.rawValue, deviceId: "phone", connection: nil)
        #expect(!keepAwake.isOn)
        #expect(power.held.isEmpty)
        #expect(plugin.commandLogs[BuiltInCommand.keepAwake.rawValue]?.isEmpty == false)
    }

    // MARK: - Status replies

    private static let gb = Locale(identifier: "en_GB")
    private static let utc = TimeZone(identifier: "UTC")!
    /// 2026-12-08 14:20 UTC.
    private static let afternoon = Date(timeIntervalSince1970: 1_796_739_600)

    @Test func theStatusSaysSleepingNormallyWhenOff() {
        let keepAwake = KeepAwake(power: power, now: { Self.afternoon })
        #expect(keepAwake.statusText(locale: Self.gb, timeZone: Self.utc) == "Sleeping normally")
        keepAwake.turnOn(requestedBy: "Pixel 9 Pro")
        keepAwake.turnOff()
        #expect(keepAwake.statusText(locale: Self.gb, timeZone: Self.utc) == "Sleeping normally")
    }

    @Test func theStatusSaysSinceWhenAndWhoInTheUsersTimeFormat() {
        var clock = Self.afternoon
        let keepAwake = KeepAwake(power: power, now: { clock })
        keepAwake.turnOn(requestedBy: "Pixel 9 Pro")
        #expect(keepAwake.since == Self.afternoon)
        #expect(keepAwake.statusText(locale: Self.gb, timeZone: Self.utc) == "Kept awake since 14:20 (from Pixel 9 Pro)")
        // A 12-hour locale gets its own format.
        #expect(keepAwake.statusText(locale: Locale(identifier: "en_US"), timeZone: Self.utc)
            .replacingOccurrences(of: "\u{202F}", with: " ") == "Kept awake since 2:20 PM (from Pixel 9 Pro)")

        // Asked again later: still kept awake since the first time.
        clock = Self.afternoon.addingTimeInterval(3600)
        keepAwake.turnOn(requestedBy: "Pixel 9 Pro")
        #expect(keepAwake.since == Self.afternoon)

        // The next day, the date is given too.
        clock = Self.afternoon.addingTimeInterval(24 * 3600)
        let text = keepAwake.statusText(locale: Self.gb, timeZone: Self.utc)
        #expect(text.hasPrefix("Kept awake since 8 Dec"))
        #expect(text.hasSuffix("14:20 (from Pixel 9 Pro)"))
    }

    nonisolated private static let awakeCommands: [BuiltInCommand] = [.status, .keepAwake, .allowSleep]

    @Test func theThreeAwakeBuiltInsAreReservedAndListedStatusFirst() {
        #expect(Array(BuiltInCommand.allCases.prefix(3)) == Self.awakeCommands)
        #expect(Self.awakeCommands.map(\.rawValue)
            == ["pairfoil:awake-status", "pairfoil:keep-awake", "pairfoil:allow-sleep"])
        // The phone sorts by name; in English the status comes first.
        let names = Self.awakeCommands.map(\.name)
        #expect(names == ["Is Mac awake?", "Keep Mac awake", "Let Mac sleep"])
        #expect(names.sorted { $0.lowercased() < $1.lowercased() } == names)

        // A saved command can't take any of their keys, and running the key
        // runs the built-in, not the impostor.
        let defaults = UserDefaults(suiteName: "KeepAwakeTests-\(UUID().uuidString)")!
        let keepAwake = KeepAwake(power: power)
        let plugin = RunCommandPlugin(defaults: defaults, keepAwake: keepAwake)
        for builtIn in BuiltInCommand.allCases {
            plugin.addCommand(RemoteCommand(id: builtIn.rawValue, name: "Impostor", command: "touch /tmp/x"), deviceId: "phone")
        }
        #expect(Array(plugin.phoneCommands(for: "phone").filter { BuiltInCommand.isReserved($0.id) }.map(\.name).prefix(3)) == names)
        #expect(!plugin.phoneCommands(for: "phone").contains { $0.name == "Impostor" })
        plugin.startCommand(key: BuiltInCommand.status.rawValue, deviceId: "phone", connection: nil)
        #expect(plugin.commandLogs[BuiltInCommand.status.rawValue] == ["Sleeping normally"])
    }

    @Test(arguments: awakeCommands)
    func eachAwakeBuiltInRepliesWithTheStateItLeaves(_ builtIn: BuiltInCommand) throws {
        let defaults = UserDefaults(suiteName: "KeepAwakeTests-\(UUID().uuidString)")!
        let keepAwake = KeepAwake(power: power)
        let plugin = RunCommandPlugin(defaults: defaults, keepAwake: keepAwake)
        var sent: [NetworkPacket] = []

        plugin.run(builtIn, deviceId: "phone", deviceName: "Pixel 9 Pro", send: { sent.append($0) })

        #expect(sent.map(\.type) == Array(repeating: PacketType.runcommandOutput, count: 3))
        #expect(sent.count == 3)
        guard sent.count == 3 else { return }
        let id = sent[0].int(for: "id")
        #expect(sent.allSatisfy { $0.int(for: "id") == id })
        #expect(sent[0].bool(for: "commandStarted"))
        #expect(sent[0].string(for: "command") == builtIn.summary)
        #expect(sent[1].bool(for: "commandOutput"))
        #expect(sent[1].stringArray(for: "stdout") == [keepAwake.statusText()])
        #expect(sent[1].stringArray(for: "stderr").isEmpty)
        #expect(sent[2].bool(for: "commandFinished"))
        #expect(sent[2].bool(for: "success"))
        #expect(sent[2].int(for: "exitCode") == 0)
        #expect(keepAwake.isOn == (builtIn == .keepAwake))
        let stdout = try #require(sent[1].stringArray(for: "stdout").first)
        #expect(stdout.hasPrefix("Kept awake since") == (builtIn == .keepAwake))
        #expect(stdout.hasSuffix("(from Pixel 9 Pro)") == (builtIn == .keepAwake))
    }

    @Test func aRefusalReachesThePhoneAsAFailure() {
        power.refuses = true
        let defaults = UserDefaults(suiteName: "KeepAwakeTests-\(UUID().uuidString)")!
        let plugin = RunCommandPlugin(defaults: defaults, keepAwake: KeepAwake(power: power))
        var sent: [NetworkPacket] = []
        plugin.run(.keepAwake, deviceId: "phone", deviceName: "Pixel", send: { sent.append($0) })
        #expect(sent.count == 3)
        guard sent.count == 3 else { return }
        #expect(sent[1].stringArray(for: "stdout") == ["Sleeping normally"])
        #expect(sent[1].stringArray(for: "stderr") == ["macOS refused to keep this Mac awake"])
        #expect(!sent[2].bool(for: "success"))
        #expect(sent[2].int(for: "exitCode") == 1)
    }
}
