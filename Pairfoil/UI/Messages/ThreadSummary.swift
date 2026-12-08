//
//  ThreadSummary.swift
//  Pairfoil
//
//  One row of the thread list, worked out once. A row used to look up the
//  contact for its title twice, its photo, whether it's a business and its
//  unread count on every redraw, and a search did the title lookup for every
//  thread on every keystroke.
//

import Foundation

struct ThreadSummary: Identifiable, Equatable {
    let id: Int64
    let title: String
    let snippet: String
    let date: Date
    let unreadCount: Int
    /// The contact's photo for a one-to-one thread.
    let photo: Data?
    let isSenderID: Bool
    /// The name, the numbers and the last text, folded, for search.
    let searchKey: String

    var isUnread: Bool { unreadCount > 0 }

    @MainActor
    init(thread: SMSConversation, device: DeviceViewModel) {
        id = thread.id
        title = device.title(for: thread)
        snippet = thread.snippet
        date = thread.lastDate
        unreadCount = device.unreadCount(for: thread)
        photo = device.photo(for: thread)
        isSenderID = device.isSenderID(thread)
        searchKey = Self.fold([title, thread.title, snippet].joined(separator: "\n"))
    }

    /// Text as a search compares it: case and accents don't matter, as with
    /// `localizedCaseInsensitiveContains`, which this replaces.
    static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    /// The summaries a search keeps. `query` is already folded.
    static func filter(_ summaries: [ThreadSummary], by query: String) -> [ThreadSummary] {
        guard !query.isEmpty else { return summaries }
        return summaries.filter { $0.searchKey.contains(query) }
    }
}
