//
//  SMSReadStateTests.swift
//  PairfoilTests
//
//  Texts read on this Mac stay read across reconnects and restarts, and a
//  newer text is unread again.
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
@Suite(.serialized)
struct SMSReadStateTests {
    private func makeStore() throws -> (SMSReadStateStore, UserDefaults, String) {
        let suite = "PairfoilTests.SMSRead.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (SMSReadStateStore(defaults: defaults), defaults, suite)
    }

    private func message(id: Int64?, ms: Int64, thread: Int64 = 7, type: Int = 1, read: Bool = false) -> SMSMessage {
        var message = SMSMessage(body: "m\(ms)", addresses: ["+15550001111"],
                                 date: Date(timeIntervalSince1970: Double(ms) / 1000),
                                 type: type, threadId: thread, read: read)
        message.phoneId = id
        return message
    }

    @Test func watermarkSurvivesRestartAndANewerTextIsUnreadAgain() throws {
        let (store, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let t1: Int64 = 1_700_000_010_000
        let first = message(id: 50, ms: t1)
        #expect(store.markRead(deviceId: "pixel", threadId: 7, messages: [first]))

        // A fresh store on the same defaults, as after a restart.
        let reloaded = SMSReadStateStore(defaults: defaults)
        #expect(reloaded.isRead(deviceId: "pixel", message: first))
        // Another phone's thread 7 is a different conversation.
        #expect(!reloaded.isRead(deviceId: "other", message: first))

        #expect(!reloaded.isRead(deviceId: "pixel", message: message(id: 51, ms: t1 + 10_000)))
        // Same millisecond, higher phone ID: newer, so unread.
        #expect(!reloaded.isRead(deviceId: "pixel", message: message(id: 51, ms: t1)))
        #expect(reloaded.isRead(deviceId: "pixel", message: message(id: 49, ms: t1)))
    }

    @Test func watermarkOnlyMovesForward() throws {
        let (store, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let newer = message(id: 2, ms: 2_000)
        store.markRead(deviceId: "pixel", threadId: 7, messages: [message(id: 1, ms: 1_000), newer])
        // Reading an older page again changes nothing.
        #expect(!store.markRead(deviceId: "pixel", threadId: 7, messages: [message(id: 1, ms: 1_000)]))
        #expect(store.isRead(deviceId: "pixel", message: newer))
        #expect(store.watermark(deviceId: "pixel", threadId: 7) == ThreadReadWatermark(milliseconds: 2_000, phoneId: 2))
    }

    @Test func forgettingADeviceClearsItsWatermarks() throws {
        let (store, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let text = message(id: 1, ms: 1_000)
        store.markRead(deviceId: "pixel", threadId: 7, messages: [text])
        store.removeDevice("pixel")
        #expect(!SMSReadStateStore(defaults: defaults).isRead(deviceId: "pixel", message: text))
    }

    @Test func unreadCountLeavesOutWhatWasReadHereAndOutgoingTexts() {
        let thread = SMSConversation(threadId: 7, addresses: ["+15550001111"], messages: [
            message(id: 1, ms: 1_000),
            message(id: 2, ms: 2_000, type: 2),
            message(id: 3, ms: 3_000),
            message(id: 4, ms: 4_000, read: true),
            message(id: 5, ms: 5_000)
        ])
        #expect(thread.unreadCount == 3)
        #expect(thread.unreadCount(readUpTo: ThreadReadWatermark(milliseconds: 3_000, phoneId: 3)) == 1)
        #expect(thread.unreadCount(readUpTo: ThreadReadWatermark(newestOf: thread.messages)) == 0)
    }

    @Test func pluginMarksAThreadReadAndKeepsItAcrossAReconnect() throws {
        let (store, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let plugin = SMSPlugin(readState: store)
        // The phone's copy, as merged after a sync.
        let texts = [message(id: 1, ms: 1_000), message(id: 2, ms: 2_000)]
        plugin.markThreadRead(threadId: 7, deviceId: "pixel")
        #expect(store.watermark(deviceId: "pixel", threadId: 7) == nil, "nothing loaded, nothing marked")

        let device = DeviceViewModel(id: "pixel", name: "Pixel",
                                     smsThreads: [SMSConversation(threadId: 7, addresses: ["+15550001111"], messages: texts)])
        #expect(device.unreadMessageCount == 2)
        device.markThreadRead(7)
        #expect(device.unreadMessageCount == 0)
        #expect(device.unreadCount(for: device.smsThreads[0]) == 0)

        // The watermarks a reconnected device is given come from the store.
        store.markRead(deviceId: "pixel", threadId: 7, messages: texts)
        let reconnected = DeviceViewModel(id: "pixel", name: "Pixel")
        reconnected.readWatermarks = plugin.readState.watermarks(for: "pixel")
        let newer = message(id: 3, ms: 3_000)
        let thread = SMSConversation(threadId: 7, addresses: ["+15550001111"], messages: texts + [newer])
        #expect(reconnected.unreadCount(for: thread) == 1)
    }
}
