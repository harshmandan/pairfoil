//
//  DoNotDisturbTests.swift
//  PairfoilTests
//
//  The phone's Do Not Disturb, per the still-unmerged proposals
//  kdeconnect-kde!1062 and kdeconnect-android!786: the packets, what the
//  plugin keeps, and when a Focus turns the phone's Do Not Disturb on or off.
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
struct DoNotDisturbTests {
    private let phone = "a1b2c3d4e5f60718293a4b5c6d7e8f90"

    private func freshDefaults() -> UserDefaults {
        let name = "pairfoil-dnd-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    /// A packet as it arrives: through JSON, as the phone sends it.
    private func received(_ json: String) throws -> NetworkPacket {
        try NetworkPacket.unserialize(from: Data(json.utf8))
    }

    // MARK: - Packets

    @Test func readsTheStateThePhoneSends() throws {
        let packet = try received("""
        {"id":1,"type":"kdeconnect.dnd","body":{"enabled":true,"filter":"alarms","canControl":true}}
        """)
        let state = try #require(PhoneDoNotDisturb(packet: packet))
        #expect(state == PhoneDoNotDisturb(isEnabled: true, filter: .alarms, canControl: true))
    }

    /// KDE's defaults: off, "unknown", no control.
    @Test func missingFieldsGetKDEsDefaults() throws {
        let state = try #require(PhoneDoNotDisturb(packet: try received("""
        {"id":1,"type":"kdeconnect.dnd","body":{}}
        """)))
        #expect(state == PhoneDoNotDisturb(isEnabled: false, filter: .unknown, canControl: false))
        let odd = try #require(PhoneDoNotDisturb(packet: try received("""
        {"id":1,"type":"kdeconnect.dnd","body":{"enabled":false,"filter":"something-new","canControl":false}}
        """)))
        #expect(odd.filter == .unknown)
    }

    @Test(arguments: ["all", "priority", "alarms", "none", "unknown"])
    func readsEveryFilterName(name: String) {
        let packet = NetworkPacket(type: PacketType.dnd, body: ["enabled": name != "all", "filter": name])
        #expect(PhoneDoNotDisturb(packet: packet)?.filter.rawValue == name)
    }

    @Test func ignoresOtherPacketTypes() {
        #expect(PhoneDoNotDisturb(packet: NetworkPacket(type: PacketType.dndRequest, body: ["enabled": true])) == nil)
    }

    @Test func buildsTheRequestsTheMRDescribes() throws {
        let on = DoNotDisturbRequest.setEnabled(true)
        #expect(on.type == "kdeconnect.dnd.request")
        #expect(on.body["enabled"] as? Bool == true)
        #expect(on.body.count == 1)
        #expect(DoNotDisturbRequest.setEnabled(false).body["enabled"] as? Bool == false)

        let ask = DoNotDisturbRequest.state()
        #expect(ask.type == "kdeconnect.dnd.request")
        #expect(ask.body["request"] as? Bool == true)
        // Asking must not also switch it.
        #expect(ask.body["enabled"] == nil)

        // And they survive the wire as Bools, not numbers.
        let wire = try #require(String(data: try on.serialize(), encoding: .utf8))
        #expect(wire.contains("\"enabled\":true"))
    }

    @Test func isAdvertisedInTheRightDirection() {
        #expect(DeviceInfo.defaultIncomingCapabilities.contains("kdeconnect.dnd"))
        #expect(DeviceInfo.defaultOutgoingCapabilities.contains("kdeconnect.dnd.request"))
        #expect(!DeviceInfo.defaultOutgoingCapabilities.contains("kdeconnect.dnd"))
        #expect(!DeviceInfo.defaultIncomingCapabilities.contains("kdeconnect.dnd.request"))
        #expect(PluginID.dnd.rawValue == "dnd")
        #expect(PluginCatalog.owners(ofIncoming: PacketType.dnd).map(\.id) == [.dnd])
    }

    // MARK: - Focus decisions

    private typealias Sync = DoNotDisturbFocusSync
    private let off = PhoneDoNotDisturb(isEnabled: false, filter: .all)
    private let on = PhoneDoNotDisturb(isEnabled: true, filter: .priority)

    @Test func nothingHappensBeforeThePhoneReports() {
        #expect(Sync.decide(focusWantsOn: true, phone: nil, claim: nil) == .nothing)
        #expect(Sync.decide(focusWantsOn: false, phone: nil, claim: .confirmed) == .nothing)
    }

    @Test func aFocusTurnsItOn() {
        #expect(Sync.decide(focusWantsOn: true, phone: off, claim: nil) == .turnOn)
    }

    @Test func aFocusLeavesTheUsersOwnDoNotDisturbAlone() {
        // Already on: not claimed, so the Focus ending won't turn it off.
        #expect(Sync.decide(focusWantsOn: true, phone: on, claim: nil) == .nothing)
        #expect(Sync.decide(focusWantsOn: false, phone: on, claim: nil) == .nothing)
    }

    @Test func aPhoneThatCantBeControlledIsLeftAlone() {
        var locked = off
        locked.canControl = false
        #expect(Sync.decide(focusWantsOn: true, phone: locked, claim: nil) == .nothing)
        var lockedOn = on
        lockedOn.canControl = false
        // Access taken away during the Focus: nothing can be undone, so let go.
        #expect(Sync.decide(focusWantsOn: false, phone: lockedOn, claim: .confirmed) == .release)
    }

    @Test func theFocusEndingTurnsOffOnlyWhatItTurnedOn() {
        #expect(Sync.decide(focusWantsOn: false, phone: on, claim: .confirmed) == .turnOff)
        #expect(Sync.decide(focusWantsOn: false, phone: off, claim: .confirmed) == .release)
        #expect(Sync.decide(focusWantsOn: false, phone: off, claim: nil) == .nothing)
    }

    /// The phone's "off" from before the request can arrive after it.
    @Test func anOffReportInFlightDoesntUndoARequest() {
        #expect(Sync.decide(focusWantsOn: true, phone: off, claim: .requested) == .nothing)
        #expect(Sync.claim(.requested, after: off) == .requested)
        #expect(Sync.claim(.requested, after: on) == .confirmed)
        // A Focus that ends before the phone confirmed still turns it off.
        #expect(Sync.decide(focusWantsOn: false, phone: off, claim: .requested) == .turnOff)
    }

    @Test func turningItOffOnThePhoneDuringAFocusIsRespected() {
        #expect(Sync.decide(focusWantsOn: true, phone: off, claim: .confirmed) == .release)
        // Once let go, the Focus doesn't turn it back on until it next starts.
        #expect(Sync.claim(nil, after: off) == nil)
    }

    @Test func theFocusFlagIsKeptInTheDefaults() {
        let defaults = freshDefaults()
        #expect(!Sync.focusWantsDoNotDisturb(in: defaults))
        Sync.setFocusWantsDoNotDisturb(true, in: defaults)
        #expect(Sync.focusWantsDoNotDisturb(in: defaults))
        Sync.setFocusWantsDoNotDisturb(false, in: defaults)
        #expect(defaults.object(forKey: Sync.focusKey) == nil)
    }

    // MARK: - The plugin

    /// A plugin talking to a stand-in phone that records what it's sent.
    private final class Phone {
        var sent: [NetworkPacket] = []
        var enabledRequests: [Bool] { sent.compactMap { $0.body["enabled"] as? Bool } }
    }

    private func connected(_ plugin: DoNotDisturbPlugin) -> Phone {
        let fake = Phone()
        plugin.attach(deviceId: phone) { fake.sent.append($0) }
        return fake
    }

    @Test func asksForTheStateOnConnect() {
        let plugin = DoNotDisturbPlugin(defaults: freshDefaults())
        let fake = connected(plugin)
        #expect(fake.sent.count == 1)
        #expect(fake.sent.first?.body["request"] as? Bool == true)
    }

    @Test func keepsWhatThePhoneReportsUntilItLeaves() {
        let plugin = DoNotDisturbPlugin(defaults: freshDefaults())
        _ = connected(plugin)
        #expect(plugin.states[phone] == nil)
        plugin.receive(on, from: phone)
        #expect(plugin.states[phone] == on)
        plugin.receive(off, from: phone)
        #expect(plugin.states[phone] == off)
        plugin.detach(deviceId: phone)
        #expect(plugin.states[phone] == nil)
    }

    @Test func switchingByHandSendsTheRequestAndDropsTheFocusClaim() {
        let defaults = freshDefaults()
        Sync.setFocusWantsDoNotDisturb(true, in: defaults)
        let plugin = DoNotDisturbPlugin(defaults: defaults)
        let fake = connected(plugin)
        plugin.receive(off, from: phone)
        #expect(plugin.isClaimedByFocus(phone))
        plugin.setEnabled(false, deviceId: phone)
        #expect(!plugin.isClaimedByFocus(phone))
        #expect(fake.enabledRequests == [true, false])
    }

    @Test func followsAFocusOnAndOff() {
        let defaults = freshDefaults()
        let plugin = DoNotDisturbPlugin(defaults: defaults)
        let fake = connected(plugin)
        plugin.receive(off, from: phone)
        #expect(fake.enabledRequests.isEmpty)

        Sync.setFocusWantsDoNotDisturb(true, in: defaults)
        plugin.focusChanged()
        #expect(fake.enabledRequests == [true])
        // The stale "off", then the phone confirming.
        plugin.receive(off, from: phone)
        plugin.receive(on, from: phone)
        #expect(fake.enabledRequests == [true])

        Sync.setFocusWantsDoNotDisturb(false, in: defaults)
        plugin.focusChanged()
        #expect(fake.enabledRequests == [true, false])
        #expect(!plugin.isClaimedByFocus(phone))
        plugin.receive(off, from: phone)
        #expect(fake.enabledRequests == [true, false])
    }

    /// The Focus ends while the phone is away: it's turned off when the
    /// phone is back, even after Pairfoil restarted.
    @Test func catchesUpWhenThePhoneComesBack() {
        let defaults = freshDefaults()
        Sync.setFocusWantsDoNotDisturb(true, in: defaults)
        let plugin = DoNotDisturbPlugin(defaults: defaults)
        _ = connected(plugin)
        plugin.receive(off, from: phone)
        plugin.receive(on, from: phone)
        plugin.detach(deviceId: phone)
        Sync.setFocusWantsDoNotDisturb(false, in: defaults)
        plugin.focusChanged()

        let restarted = DoNotDisturbPlugin(defaults: defaults)
        let fake = connected(restarted)
        restarted.receive(on, from: phone)
        #expect(fake.enabledRequests == [false])
    }

    @Test func forgettingTheDeviceDropsItsStateAndClaim() {
        let defaults = freshDefaults()
        Sync.setFocusWantsDoNotDisturb(true, in: defaults)
        let plugin = DoNotDisturbPlugin(defaults: defaults)
        _ = connected(plugin)
        plugin.receive(off, from: phone)
        plugin.forget(deviceId: phone)
        #expect(plugin.states[phone] == nil)
        #expect(!plugin.isClaimedByFocus(phone))
        #expect(!DoNotDisturbPlugin(defaults: defaults).isClaimedByFocus(phone))
    }
}
