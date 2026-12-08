//
//  SMSRetryTests.swift
//  PairfoilTests
//
//  Sending a failed text again.
//

import Foundation
import Testing
@testable import Pairfoil

struct SMSRetryTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func failed(_ body: String = "Running late", phoneId: Int64 = 40, at offset: TimeInterval = 0) -> SMSMessage {
        var message = SMSMessage(body: body, addresses: ["+1"], date: start.addingTimeInterval(offset),
                                 type: 5, threadId: 7, read: true, subId: 2)
        message.phoneId = phoneId
        return message
    }

    private func sending(_ body: String = "Running late", at offset: TimeInterval) -> SMSMessage {
        SMSMessage(body: body, addresses: ["+1"], date: start.addingTimeInterval(offset), type: 2, threadId: 7,
                   read: true, subId: 2, assignedId: "local-retry")
    }

    @Test func onlyFailedTextsWithWordsCanBeRetried() {
        #expect(SMSPlugin.canRetry(failed()))
        #expect(!SMSPlugin.canRetry(failed("")))
        var sent = failed()
        sent = SMSMessage(body: sent.body, addresses: sent.addresses, date: sent.date, type: 2, threadId: 7, read: true)
        #expect(!SMSPlugin.canRetry(sent))
    }

    @Test func retryReplacesTheFailedCopyWithTheNewSend() {
        let before = SMSMessage(body: "Hi", addresses: ["+1"], date: start.addingTimeInterval(-60), type: 1,
                                threadId: 7, read: true)
        let failedCopy = failed()
        let after = SMSMessage(body: "Where are you?", addresses: ["+1"], date: start.addingTimeInterval(30), type: 1,
                               threadId: 7, read: true)
        let retry = sending(at: 300)

        let thread = SMSPlugin.retrying(failedCopy.id, with: retry, in: [before, failedCopy, after])
        #expect(thread.map(\.id) == [before.id, after.id, "local-retry"])
        #expect(thread.filter(\.isFailed).isEmpty)
    }

    /// The phone keeps the failed copy and reports it again on every resync;
    /// it mustn't come back beside the retry, nor take the retry's place.
    @Test func aRetriedFailureStaysGoneAfterAResync() {
        let failedCopy = failed()
        let retry = sending(at: 60)
        let thread = SMSPlugin.retrying(failedCopy.id, with: retry, in: [failedCopy])
        let retried: Set<SMSMessage.PhoneKey> = [failedCopy.phoneKey!]

        let resync = SMSPlugin.droppingRetried([failedCopy], retried: retried)
        #expect(resync.isEmpty)
        let merged = SMSPlugin.merging(resync, into: thread)
        #expect(merged.map(\.id) == ["local-retry"])
        #expect(!merged[0].isFailed)

        // Other texts still come through.
        var other = failed("Another", phoneId: 41, at: 10)
        other = SMSMessage(body: other.body, addresses: other.addresses, date: other.date, type: 1, threadId: 7, read: true)
        #expect(SMSPlugin.droppingRetried([failedCopy, other], retried: retried).map(\.body) == ["Another"])
    }

    @Test func theRetryTakesThePhonesCopyWhenItIsSent() {
        let retry = sending(at: 60)
        var sent = SMSMessage(body: "Running late", addresses: ["+1"], date: start.addingTimeInterval(62), type: 2,
                              threadId: 7, read: true, subId: 2)
        sent.phoneId = 42
        let merged = SMSPlugin.merging([sent], into: [retry])
        #expect(merged.count == 1)
        #expect(merged[0].id == "local-retry")
        #expect(merged[0].phoneId == 42)
    }

    /// And when it fails again, it shows failed once more, ready to retry.
    @Test func aRetryThatFailsAgainCanBeRetried() {
        let retry = sending(at: 60)
        let failedAgain = failed(phoneId: 43, at: 61)
        let merged = SMSPlugin.merging([failedAgain], into: [retry])
        #expect(merged.count == 1)
        #expect(merged[0].isFailed && SMSPlugin.canRetry(merged[0]))
    }
}
