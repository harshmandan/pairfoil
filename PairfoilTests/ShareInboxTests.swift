//
//  ShareInboxTests.swift
//  PairfoilTests
//

import Testing
@testable import Pairfoil

struct ShareInboxTests {
    @Test func sharedItemsWaitForTheirPhoneAtLaunch() {
        #expect(ShareInbox.waits(for: "a", connected: [], elapsed: .seconds(10)))
        #expect(ShareInbox.waits(for: "a", connected: ["b"], elapsed: .seconds(10)))
        #expect(!ShareInbox.waits(for: "a", connected: ["a"], elapsed: .seconds(1)))
        #expect(ShareInbox.waits(for: nil, connected: ["a"], elapsed: .seconds(1)))
        #expect(!ShareInbox.waits(for: nil, connected: ["a"], elapsed: .seconds(5)))
        #expect(ShareInbox.waits(for: nil, connected: [], elapsed: .seconds(10)))
        #expect(!ShareInbox.waits(for: "a", connected: [], elapsed: ShareInbox.launchWait))
    }
}
