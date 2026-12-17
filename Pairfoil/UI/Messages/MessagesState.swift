//
//  MessagesState.swift
//  Pairfoil
//
//  Where the Messages page is for one device: the open conversation and the
//  search. Kept by the device's view model rather than the page, because the
//  page is rebuilt each time you switch sections, and with it went the
//  conversation you were reading and your search.
//

import Foundation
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
    /// Which conversations the list shows.
    var filter = ThreadFilter.all {
        didSet { if filter != oldValue { keptThreadId = nil } }
    }
    /// The conversation opened from the unread ones: it stays listed while
    /// it's open, though opening it marked it read.
    private(set) var keptThreadId: Int64?
    /// The list's width, which the search field in the toolbar takes.
    var listWidth: CGFloat = 0
    var isComposing = false
    /// The conversation to go back to when a new message is cancelled.
    var threadBeforeComposing: Int64?
    /// Who a new message went to, until its conversation shows up to select.
    /// Several for a group.
    var pendingRecipients: [String]?
    /// An `sms:` link waiting for the page to show it.
    var link: SMSLink?
    /// Who the new message being started is to, as a link named them; taken
    /// by the new message when it appears.
    var composeRecipients: [String] = []
    /// Changes whenever a link starts a new message, so one already open
    /// starts over with the link's people.
    private(set) var composeRevision = 0
    /// Changes whenever a link put text in a draft, so a composer already
    /// showing that draft reads it again.
    private(set) var prefillRevision = 0

    /// Hands a link to the page, which shows it now if it's open, or when it opens.
    func open(_ link: SMSLink) {
        self.link = link
    }

    /// What a link left for a new message: who it's to, once.
    func takeComposeRecipients() -> [String] {
        defer { composeRecipients = [] }
        return composeRecipients
    }

    /// Shows the link's conversation, or a new message to its people when
    /// there's none yet, with its text in the field. Nothing is sent.
    func showLink(in device: DeviceViewModel) {
        guard let link else { return }
        self.link = nil
        let existing = SMSConversation.thread(with: link.recipients, in: device.smsThreads)
        if let body = link.body {
            MessageDrafts.set(body, for: MessageDrafts.key(deviceId: device.id, threadId: existing?.threadId))
        }
        if let existing {
            isComposing = false
            choose(existing.threadId)
        } else {
            composeRecipients = link.recipients
            if selectedThreadId != Self.draftTag { threadBeforeComposing = selectedThreadId }
            pendingRecipients = nil
            isComposing = true
            choose(Self.draftTag)
            composeRevision += 1
        }
        prefillRevision += 1
    }

    /// Opens a conversation someone chose: clicked, arrowed to, asked for
    /// from a notification, or started by a new message.
    func choose(_ threadId: Int64?) {
        isSelectionChosen = threadId != nil
        keptThreadId = filter == .unread ? threadId : nil
        selectedThreadId = threadId
    }

    /// Opens a conversation nobody chose yet, so the page isn't empty.
    func showUnchosen(_ threadId: Int64?) {
        isSelectionChosen = false
        selectedThreadId = threadId
    }
}
