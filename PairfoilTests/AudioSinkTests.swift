//
//  AudioSinkTests.swift
//  PairfoilTests
//

import Foundation
import Testing
@testable import Pairfoil

/// Outputs kept in memory, changed as Core Audio would change them.
private final class FakeOutputs: AudioOutputs, @unchecked Sendable {
    // Only touched from the test's own thread.
    var list: [AudioSink]
    init(_ list: [AudioSink]) { self.list = list }

    func sinks() -> [AudioSink] { list }
    func setVolume(_ percent: Int, sink: String) { edit(sink) { $0.volume = percent } }
    func setMuted(_ muted: Bool, sink: String) { edit(sink) { $0.muted = muted } }
    func makeDefault(sink: String) {
        for index in list.indices { list[index].isDefault = list[index].name == sink }
    }
    private func edit(_ name: String, _ change: (inout AudioSink) -> Void) {
        guard let index = list.firstIndex(where: { $0.name == name }) else { return }
        change(&list[index])
    }
}

@Suite struct AudioSinkTests {
    private static let speakers = AudioSink(name: "BuiltInSpeakerDevice", description: "MacBook Pro Speakers",
                                            volume: 40, muted: false, isDefault: true)
    private static let headphones = AudioSink(name: "AirPods-UID", description: "AirPods Pro",
                                              volume: 70, muted: false, isDefault: false)

    @Test func theListCarriesEveryOutputAsKDESendsIt() {
        let packet = MacVolumePlugin.sinkListPacket([Self.speakers, Self.headphones])
        #expect(packet.type == PacketType.systemvolume)
        let sinks = packet.objectArray(for: "sinkList")
        #expect(sinks.count == 2)
        #expect(sinks[0]["name"] as? String == "BuiltInSpeakerDevice")
        #expect(sinks[0]["description"] as? String == "MacBook Pro Speakers")
        #expect(sinks[0]["volume"] as? Int == 40)
        #expect(sinks[0]["muted"] as? Bool == false)
        #expect(sinks[0]["maxVolume"] as? Int == 100)
        #expect(sinks[0]["enabled"] as? Bool == true)
        #expect(sinks[1]["enabled"] as? Bool == false)
    }

    @Test func thePhoneSetsOneOutputsVolumeAndMute() throws {
        let outputs = FakeOutputs([Self.speakers, Self.headphones])
        let packet = NetworkPacket(type: PacketType.systemvolumeRequest,
                                   body: ["name": "AirPods-UID", "volume": 25, "muted": true])
        MacVolumePlugin.apply(try #require(SinkChange(packet: packet)), to: outputs)
        #expect(outputs.list[1].volume == 25)
        #expect(outputs.list[1].muted)
        #expect(outputs.list[0] == Self.speakers)
    }

    @Test func thePhonePicksTheOutput() throws {
        let outputs = FakeOutputs([Self.speakers, Self.headphones])
        let packet = NetworkPacket(type: PacketType.systemvolumeRequest, body: ["name": "AirPods-UID", "enabled": true])
        MacVolumePlugin.apply(try #require(SinkChange(packet: packet)), to: outputs)
        #expect(outputs.list.map(\.isDefault) == [false, true])
    }

    @Test func turningTheCurrentOutputOffDoesNothing() throws {
        let outputs = FakeOutputs([Self.speakers, Self.headphones])
        let packet = NetworkPacket(type: PacketType.systemvolumeRequest, body: ["name": "BuiltInSpeakerDevice", "enabled": false])
        MacVolumePlugin.apply(try #require(SinkChange(packet: packet)), to: outputs)
        #expect(outputs.list.map(\.isDefault) == [true, false])
    }

    @Test func aVolumeOutOfRangeIsClampedAndAnUnknownOutputIgnored() throws {
        let high = try #require(SinkChange(packet: NetworkPacket(type: PacketType.systemvolumeRequest,
                                                                 body: ["name": "x", "volume": 150])))
        #expect(high.volume == 100)
        let outputs = FakeOutputs([Self.speakers])
        MacVolumePlugin.apply(SinkChange(name: "Gone-UID", volume: 10, makeDefault: true), to: outputs)
        #expect(outputs.list == [Self.speakers])
        #expect(SinkChange(packet: NetworkPacket(type: PacketType.systemvolumeRequest, body: ["volume": 10])) == nil)
    }

    @Test func aVolumeChangeSendsOnlyThatOutput() {
        let old = [Self.speakers.name: Self.speakers, Self.headphones.name: Self.headphones]
        var louder = Self.headphones
        louder.volume = 90
        let packets = MacVolumePlugin.updates(from: old, to: [Self.speakers, louder])
        #expect(packets.count == 1)
        #expect(packets.first?.string(for: "name") == "AirPods-UID")
        #expect(packets.first?.int(for: "volume") == 90)
        #expect(packets.first?.has("sinkList") == false)
        #expect(MacVolumePlugin.updates(from: old, to: [Self.speakers, Self.headphones]).isEmpty)
    }

    @Test func anOutputComingGoingOrTakingOverSendsTheWholeList() {
        let old = [Self.speakers.name: Self.speakers]
        // Plugged in.
        #expect(MacVolumePlugin.updates(from: old, to: [Self.speakers, Self.headphones]).first?.has("sinkList") == true)
        // Chosen as the output.
        var notDefault = Self.speakers
        notDefault.isDefault = false
        #expect(MacVolumePlugin.updates(from: old, to: [notDefault]).first?.has("sinkList") == true)
        // Unplugged.
        #expect(MacVolumePlugin.updates(from: old, to: []).first?.has("sinkList") == true)
    }
}

struct VolumeWithoutAPhoneTests {
    private final class CountingOutputs: AudioOutputs, @unchecked Sendable {
        // Only touched from the test's own thread.
        var reads = 0
        func sinks() -> [AudioSink] { reads += 1; return [] }
        func setVolume(_ percent: Int, sink: String) {}
        func setMuted(_ muted: Bool, sink: String) {}
        func makeDefault(sink: String) {}
    }

    @Test func outputsAreNotReadWithNoPhoneConnected() {
        let outputs = CountingOutputs()
        MacVolumePlugin(outputs: outputs).reportChanges()
        #expect(outputs.reads == 0)
    }
}
