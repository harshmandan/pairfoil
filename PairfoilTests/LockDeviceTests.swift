//
//  LockDeviceTests.swift
//  PairfoilTests
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
private final class FakeScreenLock: ScreenLocking {
    var isLocked = false
    var canLock = true
    private(set) var lockCalls = 0
    func lock() -> Bool {
        lockCalls += 1
        if canLock { isLocked = true }
        return canLock
    }
}

@MainActor
@Suite struct LockDeviceTests {
    private let screen = FakeScreenLock()
    private let defaults = UserDefaults(suiteName: "LockDeviceTests-\(UUID().uuidString)")!

    private func plugin() -> LockDevicePlugin {
        LockDevicePlugin(locker: screen, defaults: defaults, settle: .zero)
    }

    private func request(_ body: [String: Any]) -> NetworkPacket {
        NetworkPacket(type: PacketType.lockRequest, body: body)
    }

    /// Each reply's body, for comparing.
    private func bodies(_ packets: [NetworkPacket]) -> [[String: Bool]] {
        packets.map { packet in
            #expect(packet.type == PacketType.lock)
            return packet.body.compactMapValues { $0 as? Bool }
        }
    }

    @Test func lockingLocksAndReportsTheResultThenTheState() async {
        let replies = await plugin().replies(to: request(["setLocked": true]), from: "Pixel")
        #expect(screen.lockCalls == 1)
        #expect(bodies(replies) == [["lockResult": true], ["isLocked": true]])
    }

    @Test func askingOnlyReportsTheState() async {
        screen.isLocked = true
        let replies = await plugin().replies(to: request(["requestLocked": true]), from: "Pixel")
        #expect(screen.lockCalls == 0)
        #expect(bodies(replies) == [["isLocked": true]])
    }

    @Test func unlockingCantBeDoneSoTheRealStateIsSent() async {
        screen.isLocked = true
        let replies = await plugin().replies(to: request(["setLocked": false]), from: "Pixel")
        #expect(screen.lockCalls == 0)
        #expect(bodies(replies) == [["isLocked": true]])
    }

    @Test func turnedOffInSettingsNothingLocks() async {
        defaults.set(false, forKey: LockDevicePlugin.settingKey)
        let replies = await plugin().replies(to: request(["setLocked": true]), from: "Pixel")
        #expect(screen.lockCalls == 0)
        #expect(bodies(replies) == [["lockResult": false], ["isLocked": false]])
    }

    @Test func aFailedLockIsReportedAsFailed() async {
        screen.canLock = false
        let replies = await plugin().replies(to: request(["setLocked": true]), from: "Pixel")
        #expect(bodies(replies) == [["lockResult": false], ["isLocked": false]])
    }

    @Test func anAlreadyLockedMacIsntLockedAgain() async {
        screen.isLocked = true
        let replies = await plugin().replies(to: request(["setLocked": true]), from: "Pixel")
        #expect(screen.lockCalls == 0)
        #expect(bodies(replies) == [["lockResult": true], ["isLocked": true]])
    }

    @Test func aRequestWithNeitherKeyIsIgnored() async {
        #expect(await plugin().replies(to: request([:]), from: "Pixel").isEmpty)
    }
}
