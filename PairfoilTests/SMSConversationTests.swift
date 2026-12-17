//
//  SMSConversationTests.swift
//  PairfoilTests
//

import Foundation
import Testing
@testable import Pairfoil

struct SMSConversationTests {
    private func message(_ type: Int, _ addresses: [String]) -> SMSMessage {
        SMSMessage(body: "Hi", addresses: addresses, date: .now, type: type, threadId: 7, read: true)
    }

    @Test func incomingMessagesNameTheFirstAddressAsSender() {
        #expect(message(1, ["+33 6 12 34 56 78", "+33 6 98 76 54 32"]).sender == "+33 6 12 34 56 78")
        #expect(message(2, ["+33 6 12 34 56 78", "+33 6 98 76 54 32"]).sender == nil)
    }

    @Test func groupsNameEachNewSender() {
        let group = SMSConversation(threadId: 7, addresses: ["+33612345678", "+33698765432"])
        let fromAlex = message(1, ["+33612345678", "+33698765432"])
        let fromAlexAgain = message(1, ["06 12 34 56 78", "+33698765432"])
        let fromSam = message(1, ["+33698765432", "+33612345678"])
        let mine = message(2, ["+33612345678", "+33698765432"])

        #expect(group.showsSender(of: fromAlex, after: nil))
        #expect(!group.showsSender(of: fromAlexAgain, after: fromAlex))
        #expect(group.showsSender(of: fromSam, after: fromAlex))
        #expect(group.showsSender(of: fromAlex, after: mine))
        #expect(!group.showsSender(of: mine, after: fromSam))
    }

    @Test func groupsNameSendersTheyHaveNoNumberFor() {
        let group = SMSConversation(threadId: 7, addresses: ["Mom", "Dad"])
        let fromMom = message(1, ["Mom", "Dad"])
        let fromDad = message(1, ["Dad", "Mom"])
        #expect(!group.showsSender(of: fromMom, after: fromMom))
        #expect(group.showsSender(of: fromDad, after: fromMom))
    }

    @Test func draftsAndFailedTextsAreOurs() {
        let draft = message(3, ["+33612345678"])
        let failed = message(5, ["+33612345678"])
        #expect(draft.isOutgoing && draft.isDraft && !draft.isFailed)
        #expect(failed.isOutgoing && failed.isFailed && !failed.isDraft)
        #expect(draft.sender == nil)
        #expect(!message(2, ["+33612345678"]).isFailed)
    }

    @Test func draftsAreNeverUnread() {
        let unread = { (type: Int) in
            SMSMessage(body: "Hi", addresses: ["+1"], date: .now, type: type, threadId: 7, read: false)
        }
        let thread = SMSConversation(threadId: 7, addresses: ["+1"], messages: [unread(1), unread(3), unread(5)])
        #expect(thread.unreadCount == 1)
    }

    @Test func failedCopyReplacesTheOneBeingSent() {
        let sending = SMSMessage(body: "Hi", addresses: ["+1"], date: Date(timeIntervalSince1970: 1_700_000_000),
                                 type: 2, threadId: 7, read: true, assignedId: "local-1")
        var failed = SMSMessage(body: "Hi", addresses: ["+1"], date: Date(timeIntervalSince1970: 1_700_000_001),
                                type: 5, threadId: 7, read: true)
        failed.phoneId = 12
        let merged = SMSPlugin.merging([failed], into: [sending])
        #expect(merged.count == 1)
        #expect(merged[0].isFailed)
        #expect(merged[0].id == "local-1")

        // A draft with the same words is a message of its own.
        var draft = SMSMessage(body: "Hi", addresses: ["+1"], date: Date(timeIntervalSince1970: 1_700_000_001),
                               type: 3, threadId: 7, read: true)
        draft.phoneId = 13
        #expect(SMSPlugin.merging([draft], into: [sending]).count == 2)
    }

    @Test func oneToOneConversationsNameNobody() {
        let single = SMSConversation(threadId: 8, addresses: ["+33612345678"])
        #expect(!single.showsSender(of: message(1, ["+33612345678"]), after: nil))
        // The phone can list the one address twice.
        let doubled = SMSConversation(threadId: 9, addresses: ["+33612345678", "+33612345678"])
        #expect(!doubled.showsSender(of: message(1, ["+33612345678"]), after: nil))
    }
}
