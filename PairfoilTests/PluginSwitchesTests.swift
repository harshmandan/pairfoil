//
//  PluginSwitchesTests.swift
//  PairfoilTests
//
//  Per-device plugin switches: the catalog matches the plugins and what we
//  advertise, everything starts on, the old clipboard and notification
//  switches carry over, and a plugin that's off neither hears from nor
//  speaks to its device.
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
struct PluginSwitchesTests {
    private let phone = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
    private let other = "ffffeeeeddddccccbbbbaaaa99998888"

    private func device(_ states: [PluginID: Bool] = [:]) -> PairedDevice {
        var device = PairedDevice(deviceId: phone, deviceName: "Pixel", deviceType: .phone, certificateFingerprint: "AA")
        for (id, on) in states { device[plugin: id] = on }
        return device
    }

    // MARK: - Catalog

    @Test func everyPluginHasOneCatalogEntry() {
        #expect(Set(PluginCatalog.all.map(\.id)) == Set(PluginID.allCases))
        #expect(PluginCatalog.all.count == PluginID.allCases.count)
        for id in PluginID.allCases {
            #expect(id.info.id == id)
            #expect(!String(localized: id.info.name).isEmpty)
        }
    }

    /// A capability without an owner can't be switched off; one owned but
    /// not advertised is a catalog entry gone stale.
    @Test func catalogCoversExactlyWhatIsAdvertised() {
        let incoming = PluginCatalog.all.reduce(into: Set<String>()) { $0.formUnion($1.incoming) }
        let outgoing = PluginCatalog.all.reduce(into: Set<String>()) { $0.formUnion($1.outgoing) }
        #expect(incoming == DeviceInfo.defaultIncomingCapabilities)
        #expect(outgoing == DeviceInfo.defaultOutgoingCapabilities)
    }

    @Test func onlyPingIsCore() {
        #expect(PluginCatalog.all.filter(\.isCore).map(\.id) == [.ping])
    }

    @Test func everyPluginObjectIsRegistered() throws {
        let fixture = try ForgettingFixture()
        defer { fixture.cleanUp() }
        let service = fixture.service
        let registry = service.pluginRegistry
        #expect(Set(registry.map(\.id)) == Set(PluginID.allCases))
        for plugin in service.plugins {
            let ids = registry.filter { $0.plugin === plugin }.map(\.id)
            #expect(!ids.isEmpty, "\(type(of: plugin)) has no catalog entry")
            // What the object handles is what its entries say they receive.
            let claimed = ids.reduce(into: Set<String>()) { $0.formUnion($1.info.incoming) }
            #expect(Set(plugin.supportedPacketTypes) == claimed, "\(type(of: plugin))")
        }
    }

    // MARK: - Defaults and migration

    @Test func everythingStartsOn() {
        let fresh = device()
        #expect(fresh.disabledPlugins.isEmpty)
        #expect(fresh.isClipboardSyncEnabled)
        #expect(fresh.isNotificationSyncEnabled)
        let caps = PluginCatalog.capabilities(for: fresh)
        #expect(caps.incoming == DeviceInfo.defaultIncomingCapabilities)
        #expect(caps.outgoing == DeviceInfo.defaultOutgoingCapabilities)
    }

    /// A device as an older version stored it.
    private func legacyJSON(clipboard: Bool, notifications: Bool) -> Data {
        Data("""
        {"deviceId":"\(phone)","deviceName":"Pixel","deviceType":"phone","certificateFingerprint":"AA",
         "pairedDate":700000000,"isClipboardSyncEnabled":\(clipboard),"isNotificationSyncEnabled":\(notifications)}
        """.utf8)
    }

    @Test func oldDevicesWithBothSwitchesOnHaveEverythingOn() throws {
        let decoded = try JSONDecoder().decode(PairedDevice.self, from: legacyJSON(clipboard: true, notifications: true))
        #expect(decoded.disabledPlugins.isEmpty)
        #expect(decoded.sendsClipboardAutomatically)
        #expect(decoded.pairedDate == Date(timeIntervalSinceReferenceDate: 700000000))
    }

    /// Notifications off meant ignoring the phone's notifications: now the
    /// plugin is off. Clipboard off only stopped sending copies by itself,
    /// so the plugin stays on and only that option goes off.
    @Test func oldSwitchesCarryOver() throws {
        let decoded = try JSONDecoder().decode(PairedDevice.self, from: legacyJSON(clipboard: false, notifications: false))
        #expect(decoded.disabledPlugins == [.notifications])
        #expect(!decoded.isNotificationSyncEnabled)
        #expect(decoded.isPluginEnabled(.clipboard))
        #expect(!decoded.sendsClipboardAutomatically)
        #expect(!decoded.isClipboardSyncEnabled)
    }

    @Test func switchesSurviveSavingAndAnOlderVersionCanReadThem() throws {
        var saved = device([.mousepad: false, .notifications: false])
        saved.sendsClipboardAutomatically = false
        let data = try JSONEncoder().encode(saved)
        let decoded = try JSONDecoder().decode(PairedDevice.self, from: data)
        #expect(decoded.disabledPlugins == [.mousepad, .notifications])
        #expect(!decoded.sendsClipboardAutomatically)
        // The keys an older version requires are still written.
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["isClipboardSyncEnabled"] as? Bool == false)
        #expect(object["isNotificationSyncEnabled"] as? Bool == false)
    }

    /// A stored choice for a plugin this version doesn't know is kept.
    @Test func unknownPluginStatesAreKept() throws {
        var saved = device()
        saved.pluginStates["someFuturePlugin"] = false
        let decoded = try JSONDecoder().decode(PairedDevice.self, from: JSONEncoder().encode(saved))
        #expect(decoded.pluginStates["someFuturePlugin"] == false)
        #expect(decoded.disabledPlugins.isEmpty)
    }

    @Test func corePluginsCantBeTurnedOff() {
        let pinged = device([.ping: false])
        #expect(pinged.isPluginEnabled(.ping))
        #expect(pinged.pluginStates.isEmpty)
    }

    @Test func clipboardOffStopsAutomaticCopies() {
        let off = device([.clipboard: false])
        #expect(off.sendsClipboardAutomatically)
        #expect(!off.isClipboardSyncEnabled)
    }

    // MARK: - Packets in

    @Test func packetsForAPluginThatIsOffAreDropped() throws {
        let fixture = try ForgettingFixture()
        defer { fixture.cleanUp() }
        fixture.pair(phone)
        fixture.pair(other)
        let service = fixture.service
        #expect(service.handlers(for: PacketType.battery, from: phone).contains { $0 === service.batteryPlugin })

        fixture.trustStore.updateSetting(deviceId: phone, \.[plugin: .battery], to: false)
        #expect(service.handlers(for: PacketType.battery, from: phone).isEmpty)
        // Only for that device.
        #expect(service.handlers(for: PacketType.battery, from: other).contains { $0 === service.batteryPlugin })
        // Ping can't be turned off.
        fixture.trustStore.updateSetting(deviceId: phone, \.[plugin: .ping], to: false)
        #expect(!service.handlers(for: PacketType.ping, from: phone).isEmpty)

        fixture.trustStore.updateSetting(deviceId: phone, \.[plugin: .battery], to: true)
        #expect(!service.handlers(for: PacketType.battery, from: phone).isEmpty)
    }

    /// The phone ringing this Mac and this Mac ringing the phone are one
    /// object here but two switches, as in KDE.
    @Test func ringThisMacIsSeparateFromFindMyPhone() throws {
        let fixture = try ForgettingFixture()
        defer { fixture.cleanUp() }
        fixture.pair(phone)
        let service = fixture.service
        fixture.trustStore.updateSetting(deviceId: phone, \.[plugin: .findthisdevice], to: false)
        #expect(service.handlers(for: PacketType.findmyphoneRequest, from: phone).isEmpty)
        #expect(PluginCatalog.allowsSending(PacketType.findmyphoneRequest, to: fixture.trustStore.pairedDevice(for: phone)))
        // The object still runs: it rings the phone.
        #expect(service.runsPlugin(service.findMyPhonePlugin, for: phone))

        fixture.trustStore.updateSetting(deviceId: phone, \.[plugin: .findmyphone], to: false)
        #expect(!service.runsPlugin(service.findMyPhonePlugin, for: phone))
    }

    @Test func pluginsThatAreOffArentStarted() throws {
        let fixture = try ForgettingFixture()
        defer { fixture.cleanUp() }
        fixture.pair(phone)
        let service = fixture.service
        #expect(service.plugins(runningFor: phone).count == service.plugins.count)
        fixture.trustStore.updateSetting(deviceId: phone, \.[plugin: .mousepad], to: false)
        fixture.trustStore.updateSetting(deviceId: phone, \.[plugin: .sms], to: false)
        let running = service.plugins(runningFor: phone)
        #expect(!running.contains { $0 === service.mousepadPlugin })
        #expect(!running.contains { $0 === service.smsPlugin })
        #expect(running.count == service.plugins.count - 2)
    }

    // MARK: - Packets out

    @Test func sendingFollowsTheSwitches() {
        let off = device([.mousepad: false, .notifications: false, .sms: false])
        #expect(!PluginCatalog.allowsSending(PacketType.mousepadKeyboardstate, to: off))
        #expect(!PluginCatalog.allowsSending(PacketType.notificationRequest, to: off))
        #expect(!PluginCatalog.allowsSending(PacketType.notificationReply, to: off))
        #expect(!PluginCatalog.allowsSending(PacketType.smsRequestConversations, to: off))
        #expect(PluginCatalog.allowsSending(PacketType.battery, to: off))
        // The protocol's own packets belong to no plugin and always go.
        #expect(PluginCatalog.allowsSending(PacketType.identity, to: off))
        #expect(PluginCatalog.allowsSending(PacketType.pair, to: off))
        // A device that isn't paired gets the defaults.
        #expect(PluginCatalog.allowsSending(PacketType.mousepadKeyboardstate, to: nil))
    }

    // MARK: - What's advertised

    @Test func capabilitiesLeaveOutWhatIsOff() {
        let caps = PluginCatalog.capabilities(for: device([.notifications: false, .findthisdevice: false, .mpriscontrol: false]))
        #expect(!caps.incoming.contains(PacketType.notification))
        #expect(!caps.outgoing.contains(PacketType.notificationRequest))
        #expect(!caps.outgoing.contains(PacketType.notificationReply))
        #expect(!caps.outgoing.contains(PacketType.notificationAction))
        // The phone may no longer ring this Mac, but this Mac may ring it.
        #expect(!caps.incoming.contains(PacketType.findmyphoneRequest))
        #expect(caps.outgoing.contains(PacketType.findmyphoneRequest))
        // mpris goes both ways for two plugins: this Mac's media is off,
        // the phone's isn't.
        #expect(!caps.incoming.contains(PacketType.mprisRequest))
        #expect(!caps.outgoing.contains(PacketType.mpris))
        #expect(caps.incoming.contains(PacketType.mpris))
        #expect(caps.outgoing.contains(PacketType.mprisRequest))
        #expect(caps.incoming.contains(PacketType.ping))
    }

    @Test func identityPacketIsPerDevice() throws {
        let fixture = try ForgettingFixture()
        defer { fixture.cleanUp() }
        fixture.pair(phone)
        fixture.pair(other)
        fixture.trustStore.updateSetting(deviceId: phone, \.[plugin: .mousepad], to: false)
        let me = DeviceInfo(deviceId: "0123456789abcdef0123456789abcdef", deviceName: "Mac")

        let toPhone = me.fullIdentityPacket(for: phone, trustStore: fixture.trustStore)
        #expect(!toPhone.stringArray(for: "incomingCapabilities").contains(PacketType.mousepadRequest))
        #expect(!toPhone.stringArray(for: "outgoingCapabilities").contains(PacketType.mousepadKeyboardstate))

        let toOther = me.fullIdentityPacket(for: other, trustStore: fixture.trustStore)
        #expect(Set(toOther.stringArray(for: "incomingCapabilities")) == DeviceInfo.defaultIncomingCapabilities)
        // Before we know who it is, everything.
        let toUnknown = me.fullIdentityPacket(for: nil, trustStore: fixture.trustStore)
        #expect(Set(toUnknown.stringArray(for: "outgoingCapabilities")) == DeviceInfo.defaultOutgoingCapabilities)
    }
}
