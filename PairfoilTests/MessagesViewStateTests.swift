//
//  MessagesViewStateTests.swift
//  PairfoilTests
//
//  What the Messages page shows, worked out without drawing it.
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
struct MessagesViewStateTests {
    @Test func selectionAndSearchOutliveThePage() {
        let device = DeviceViewModel(id: "phone", name: "Phone")
        device.messages.choose(42)
        device.messages.searchText = "mom"
        // The page is rebuilt on every visit; the device's state is what it reads.
        #expect(device.messages.selectedThreadId == 42)
        #expect(device.messages.searchText == "mom")
        #expect(device.messages.isSelectionChosen)
    }

    @Test func threadSummariesCarryWhatARowShows() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let mom = SMSConversation(threadId: 1, addresses: ["+15550001111"], messages: [
            SMSMessage(body: "Call me", addresses: ["+15550001111"], date: now.addingTimeInterval(-60), type: 1, threadId: 1, read: false),
            SMSMessage(body: "Café at 5?", addresses: ["+15550001111"], date: now, type: 1, threadId: 1, read: false),
        ])
        let bank = SMSConversation(threadId: 2, addresses: ["AD-HDFCBK-S"], messages: [
            SMSMessage(body: "Your OTP", addresses: ["AD-HDFCBK-S"], date: now.addingTimeInterval(-3600), type: 1, threadId: 2, read: true),
        ])
        let device = DeviceViewModel(id: "phone", name: "Phone", smsThreads: [mom, bank])
        let summaries = device.threadSummaries
        #expect(summaries.map(\.id) == [1, 2])
        #expect(summaries[0].title == "+15550001111")
        #expect(summaries[0].snippet == "Café at 5?")
        #expect(summaries[0].date == now)
        #expect(summaries[0].unreadCount == 2)
        #expect(summaries[1].isSenderID)
        #expect(!summaries[1].isUnread)

        // Search ignores case and accents, and looks at numbers and the last text.
        #expect(ThreadSummary.filter(summaries, by: ThreadSummary.fold("CAFE")).map(\.id) == [1])
        #expect(ThreadSummary.filter(summaries, by: ThreadSummary.fold("hdfc")).map(\.id) == [2])
        #expect(ThreadSummary.filter(summaries, by: ThreadSummary.fold("  ")).count == 2)

        // Built again when what they show changes, and only then.
        #expect(device.threadSummaries == summaries)
        device.markThreadRead(1)
        #expect(device.threadSummaries[0].unreadCount == 0)
    }

    @Test func quickFiltersSplitPeopleFromBusinessesAndFindUnread() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func text(_ id: Int64, _ address: String, read: Bool) -> SMSConversation {
            SMSConversation(threadId: id, addresses: [address], messages: [
                SMSMessage(body: "Hi", addresses: [address], date: now.addingTimeInterval(-Double(id)), type: 1, threadId: id, read: read)
            ])
        }
        let device = DeviceViewModel(id: "phone", name: "Phone", smsThreads: [
            text(1, "+15550001111", read: false), text(2, "AD-HDFCBK-S", read: false), text(3, "+15550002222", read: true)
        ])
        let summaries = device.threadSummaries
        func ids(_ filter: ThreadFilter, _ query: String = "", keeping kept: Int64? = nil) -> [Int64] {
            ThreadSummary.filter(summaries, by: ThreadSummary.fold(query), showing: filter, keeping: kept).map(\.id)
        }
        #expect(ids(.all) == [1, 2, 3])
        #expect(ids(.people) == [1, 3])
        #expect(ids(.businesses) == [2])
        #expect(ids(.unread) == [1, 2])
        // A search looks only within the filter.
        #expect(ids(.people, "hdfc").isEmpty)
        #expect(ids(.businesses, "hdfc") == [2])
        // The conversation opened from Unread stays while it's read.
        #expect(ids(.unread, keeping: 3) == [1, 2, 3])
        #expect(ids(.people, keeping: 2) == [1, 3])
    }

    @Test func theConversationOpenedFromUnreadIsKeptUntilTheFilterChanges() {
        let state = DeviceViewModel(id: "phone", name: "Phone").messages
        state.choose(7)
        #expect(state.keptThreadId == nil)
        state.filter = .unread
        state.choose(7)
        #expect(state.keptThreadId == 7)
        state.choose(8)
        #expect(state.keptThreadId == 8)
        state.filter = .all
        #expect(state.keptThreadId == nil)
    }

    @Test func hasThreadsFollowsTheThreads() {
        let device = DeviceViewModel(id: "phone", name: "Phone")
        #expect(!device.hasThreads)
        device.smsThreads = [SMSConversation(threadId: 1, addresses: ["+1"])]
        #expect(device.hasThreads)
        device.smsThreads = []
        #expect(!device.hasThreads)
    }

    @Test func typedNewMessageGoesToTheRecipientsConversation() {
        let deviceId = "drafts-\(UUID().uuidString)"
        defer { MessageDrafts.forget(deviceId: deviceId) }
        let new = MessageDrafts.key(deviceId: deviceId, threadId: nil)
        let alex = MessageDrafts.key(deviceId: deviceId, threadId: 5)
        MessageDrafts.set("See you at 6", for: new)

        // Picking someone you already text keeps what you typed.
        #expect(MessageDrafts.switching("See you at 6", from: new, to: alex) == "See you at 6")
        #expect(MessageDrafts.text(for: alex) == "See you at 6")
        #expect(MessageDrafts.text(for: new).isEmpty)
        // And removing them again brings it back.
        #expect(MessageDrafts.switching("See you at 6", from: alex, to: new) == "See you at 6")

        // A conversation's own half-typed message wins.
        let sam = MessageDrafts.key(deviceId: deviceId, threadId: 6)
        MessageDrafts.set("Running late", for: sam)
        #expect(MessageDrafts.switching("See you at 6", from: new, to: sam) == "Running late")
        // Opening a composer on its own draft changes nothing.
        #expect(MessageDrafts.switching("", from: sam, to: sam) == "Running late")
    }

    @Test func onlyAChosenConversationCountsAsRead() {
        let state = MessagesState()
        state.showUnchosen(7)
        #expect(state.selectedThreadId == 7)
        #expect(!state.isSelectionChosen)
        state.choose(8)
        #expect(state.isSelectionChosen)
        state.choose(nil)
        #expect(!state.isSelectionChosen)
    }

    @Test func aSentDraftGoesWithItsFilesAndOthersStay() {
        let deviceId = "drafts-\(UUID().uuidString)"
        defer { MessageDrafts.forget(deviceId: deviceId) }
        let sent = MessageDrafts.key(deviceId: deviceId, threadId: 5)
        let other = MessageDrafts.key(deviceId: deviceId, threadId: 6)
        for key in [sent, other] {
            MessageDrafts.set("Hi", for: key)
            MessageDrafts.setAttachments([OutgoingAttachment(fileName: "a.txt", mimeType: "text/plain", data: Data([1]))],
                                         for: key)
        }
        MessageDrafts.clear(sent)
        #expect(MessageDrafts.text(for: sent).isEmpty)
        #expect(MessageDrafts.attachments(for: sent).isEmpty)
        #expect(MessageDrafts.text(for: other) == "Hi")
        #expect(MessageDrafts.attachments(for: other).count == 1)
    }
}
