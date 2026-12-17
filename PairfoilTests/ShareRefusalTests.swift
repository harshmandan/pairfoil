//
//  ShareRefusalTests.swift
//  PairfoilTests
//
//  What the Share menu says when it can't send: no device, the chosen one
//  gone, or Share turned off for it. The extension and the app share this.
//

import Foundation
import Testing
@testable import Pairfoil

struct ShareRefusalTests {
    private func target(connected: Bool = true, shareOn: Bool = true) -> ShareRefusal.Target {
        .init(name: "Pixel", isConnected: connected, isShareOn: shareOn)
    }

    @Test func sendsToAConnectedDeviceWithShareOn() {
        #expect(ShareRefusal.reason(for: target()) == nil)
    }

    @Test func noDeviceAtAll() {
        #expect(ShareRefusal.reason(for: nil) == .noDevice)
        #expect(!ShareRefusal.noDevice.title.isEmpty)
        #expect(!ShareRefusal.noDevice.message.isEmpty)
    }

    @Test func shareTurnedOffNamesTheDeviceAndTheSwitch() throws {
        let refusal = try #require(ShareRefusal.reason(for: target(shareOn: false)))
        #expect(refusal == .shareOff(name: "Pixel"))
        #expect(refusal.title.contains("Pixel"))
        #expect(refusal.message.contains("Share"))
    }

    @Test func aDeviceThatLeftIsNotConnectedWhateverItsSwitch() {
        #expect(ShareRefusal.reason(for: target(connected: false)) == .disconnected(name: "Pixel"))
        #expect(ShareRefusal.reason(for: target(connected: false, shareOn: false)) == .disconnected(name: "Pixel"))
        #expect(ShareRefusal.disconnected(name: "Pixel").title.contains("Pixel"))
    }

    @Test func eachReasonSaysSomethingDifferent() {
        let all: [ShareRefusal] = [.noDevice, .disconnected(name: "Pixel"), .shareOff(name: "Pixel")]
        #expect(Set(all.map(\.title)).count == all.count)
        #expect(Set(all.map(\.message)).count == all.count)
    }
}
