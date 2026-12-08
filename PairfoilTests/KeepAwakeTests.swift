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
        plugin.addCommand(RemoteCommand(id: BuiltInCommand.keepAwake.rawValue, name: "Impostor", command: "rm -rf ~"))

        let listed = plugin.phoneCommands
        #expect(Set(listed.map(\.id)).count == listed.count)
        for builtIn in BuiltInCommand.allCases {
            #expect(listed.filter { $0.id == builtIn.rawValue }.map(\.name) == [builtIn.name])
        }
        #expect(!listed.contains { $0.name == "Impostor" })
    }

    @Test func thePhoneTurnsItOnAndOffThroughRunCommand() {
        let defaults = UserDefaults(suiteName: "KeepAwakeTests-\(UUID().uuidString)")!
        let keepAwake = KeepAwake(power: power)
        let plugin = RunCommandPlugin(defaults: defaults, keepAwake: keepAwake)

        plugin.startCommand(key: BuiltInCommand.keepAwake.rawValue, connection: nil)
        #expect(keepAwake.isOn)
        #expect(power.held.count == 1)

        plugin.startCommand(key: BuiltInCommand.allowSleep.rawValue, connection: nil)
        #expect(!keepAwake.isOn)
        #expect(power.held.isEmpty)
        #expect(plugin.commandLogs[BuiltInCommand.keepAwake.rawValue]?.isEmpty == false)
    }
}
