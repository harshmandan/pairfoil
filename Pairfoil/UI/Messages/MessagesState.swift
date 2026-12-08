//
//  MessagesState.swift
//  Pairfoil
//
//  Where the Messages page is for one device: the open conversation and the
//  search. Kept by the device's view model rather than the page, because the
//  page is rebuilt each time you switch sections, and with it went the
//  conversation you were reading and your search.
//

import Observation

@Observable
@MainActor
final class MessagesState {
    /// Stands for the new message in the list's selection.
    static let draftTag = Int64.min

    /// The open conversation, or `draftTag` while writing a new message.
    private(set) var selectedThreadId: Int64?
    /// Whether someone chose the open conversation, as opposed to the page
    /// opening on the newest one. Only a chosen conversation is marked read
    /// by being open: landing on the newest thread cleared its unread dot
    /// before anyone had looked at it.
    private(set) var isSelectionChosen = false
    var searchText = ""
    var isComposing = false
    /// The conversation to go back to when a new message is cancelled.
    var threadBeforeComposing: Int64?
    /// Who a new message went to, until its conversation shows up to select.
    /// Several for a group.
    var pendingRecipients: [String]?

    /// Opens a conversation someone chose: clicked, arrowed to, asked for
    /// from a notification, or started by a new message.
    func choose(_ threadId: Int64?) {
        isSelectionChosen = threadId != nil
        selectedThreadId = threadId
    }

    /// Opens a conversation nobody chose yet, so the page isn't empty.
    func showUnchosen(_ threadId: Int64?) {
        isSelectionChosen = false
        selectedThreadId = threadId
    }
}
