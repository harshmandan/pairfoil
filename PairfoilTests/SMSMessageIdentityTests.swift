//
//  SMSMessageIdentityTests.swift
//  PairfoilTests
//
//  A message keeps its identity however often the phone re-sends it, and a
//  resync that brings nothing new changes nothing.
//

import Foundation
import Testing
@testable import Pairfoil

struct SMSMessageIdentityTests {
    private func raw(id: Int64?, body: String = "hi", ms: Int64 = 1_700_000_000_000, type: Int = 1, thread: Int64 = 3) -> [String: Any] {
        var raw: [String: Any] = ["thread_id": thread, "date": ms, "type": type, "read": 1,
                                  "body": body, "addresses": [["address": "+15550001111"]]]
        if let id { raw["_id"] = id }
        return raw
    }

    private func parse(_ raw: [String: Any]) throws -> SMSMessage {
        try #require(SMSMessage.from(dictionary: raw))
    }

    @Test func idComesFromThePhone() throws {
        let first = try parse(raw(id: 9))
        let again = try parse(raw(id: 9))
        #expect(first.id == again.id)
        #expect(first == again)
        #expect(try parse(raw(id: 10)).id != first.id)
        // SMS and MMS number their messages separately.
        #expect(try parse(raw(id: 9, ms: 1_700_000_000_001)).id != first.id)
    }

    @Test func idWithoutPhoneIdComesFromWhatItSays() throws {
        let first = try parse(raw(id: nil))
        #expect(try parse(raw(id: nil)).id == first.id)
        #expect(try parse(raw(id: nil, body: "bye")).id != first.id)
        #expect(try parse(raw(id: nil, type: 2)).id != first.id)
    }

    @Test func resyncKeepsMessagesAsTheyWere() throws {
        let page = try (1...5).map { try parse(raw(id: $0, body: "m\($0)", ms: 1_700_000_000_000 + $0 * 1000)) }
        let held = SMSPlugin.merging(page, into: [])
        let resent = try (1...5).map { try parse(raw(id: $0, body: "m\($0)", ms: 1_700_000_000_000 + $0 * 1000)) }
        let merged = SMSPlugin.merging(resent.shuffled(), into: held)
        #expect(merged == held)
        #expect(merged.map(\.id) == held.map(\.id))
    }

    @Test func phoneCopyOfASentMessageKeepsItsRow() throws {
        let sending = SMSMessage(body: "on my way", addresses: ["+15550001111"], date: Date(timeIntervalSince1970: 1_700_000_000),
                                 type: 2, threadId: 3, read: true, assignedId: "local-1")
        let reported = try parse(raw(id: 40, body: "on my way", ms: 1_700_000_002_000, type: 2))
        let merged = SMSPlugin.merging([reported], into: [sending])
        #expect(merged.count == 1)
        #expect(merged[0].id == "local-1")
        #expect(merged[0].phoneId == 40)
        // And re-sent later, still the same row.
        let again = SMSPlugin.merging([try parse(raw(id: 40, body: "on my way", ms: 1_700_000_002_000, type: 2))], into: merged)
        #expect(again == merged)
    }

    @Test func changedMessageIsReplacedUnderItsId() throws {
        let held = SMSPlugin.merging([try parse(raw(id: 9))], into: [])
        var unread = raw(id: 9)
        unread["read"] = 0
        let merged = SMSPlugin.merging([try parse(unread)], into: held)
        #expect(merged[0].id == held[0].id)
        #expect(!merged[0].read)
    }

    @Test func unchangedThreadsAreNotRewritten() throws {
        let message = try parse(raw(id: 9))
        let threads = SMSPlugin.merging([3: [message]], into: [:])
        #expect(threads[3]?.messages.count == 1)
        #expect(SMSPlugin.merging([3: [try parse(raw(id: 9))]], into: threads) == threads)
        let grown = SMSPlugin.merging([3: [try parse(raw(id: 10, ms: 1_700_000_001_000))]], into: threads)
        #expect(grown != threads)
        #expect(grown[3]?.messages.count == 2)
    }
}

/// The plugin publishes only when a batch changed something.
@MainActor
struct SMSPublishTests {
    @Test func resyncThatChangesNothingDoesNotPublish() async throws {
        let suite = "PairfoilTests.SMSPublish.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SMSPublish-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let trustStore = TrustStore(defaults: defaults)
        trustStore.add(device: PairedDevice(deviceId: "phone", deviceName: "Phone", deviceType: .phone, certificateFingerprint: "AA"))
        let plugin = SMSPlugin(readState: SMSReadStateStore(defaults: defaults), attachmentsRoot: root, trustStore: trustStore)

        let packet = NetworkPacket(type: PacketType.smsMessages, body: ["messages": [[
            "_id": 9, "thread_id": 3, "date": 1_700_000_000_000, "type": 1, "read": 0,
            "body": "hello", "addresses": [["address": "+15550001111"]],
        ]]])
        plugin.handleBatchMessages(packet: packet, deviceId: "phone")
        try await waitForMerge()
        let firstRevision = plugin.revision
        #expect(plugin.conversations["phone"]?[3]?.messages.count == 1)

        plugin.handleBatchMessages(packet: packet, deviceId: "phone")
        try await waitForMerge()
        #expect(plugin.revision == firstRevision)
    }

    @Test func threadIsAskedForOncePerConnection() {
        let plugin = SMSPlugin(readState: SMSReadStateStore(defaults: UserDefaults(suiteName: "PairfoilTests.SMSOnce.\(UUID())")!),
                               attachmentsRoot: FileManager.default.temporaryDirectory)
        #expect(plugin.shouldRequestNewest(threadId: 3, deviceId: "phone"))
        #expect(!plugin.shouldRequestNewest(threadId: 3, deviceId: "phone"))
        #expect(plugin.shouldRequestNewest(threadId: 4, deviceId: "phone"))
        // Thread IDs are per phone.
        #expect(plugin.shouldRequestNewest(threadId: 3, deviceId: "tablet"))
        // A new connection asks again, for what arrived while it was away.
        plugin.noteConnected(deviceId: "phone")
        #expect(plugin.shouldRequestNewest(threadId: 3, deviceId: "phone"))
        #expect(!plugin.shouldRequestNewest(threadId: 3, deviceId: "tablet"))
        plugin.forget(deviceId: "tablet")
        #expect(plugin.shouldRequestNewest(threadId: 3, deviceId: "tablet"))
    }

    /// Past the plugin's batching window, and its hop to the main thread.
    private func waitForMerge() async throws {
        try await Task.sleep(for: .milliseconds(700))
    }
}
