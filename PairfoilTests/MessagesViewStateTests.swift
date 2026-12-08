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
}
