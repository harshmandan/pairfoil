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
    /// An RCS chat from notifications, or a thread whose latest message is one.
    let isRCS: Bool
    /// The name, the numbers and the last text, folded, for search.
    let searchKey: String

    var isUnread: Bool { unreadCount > 0 }

    /// The row as VoiceOver says it: who, how many are unread, and the last
    /// message. The time is the row's value, said after it.
    var spokenLabel: String {
        Self.spokenLabel(title: title, unreadCount: unreadCount, snippet: snippet)
    }

    /// "Alex, 2 unread, last message: See you at 8".
    static func spokenLabel(title: String, unreadCount: Int, snippet: String) -> String {
        var parts = [title]
        if unreadCount > 0 {
            parts.append(String(localized: "\(unreadCount) unread", comment: "VoiceOver: unread texts in a conversation"))
        }
        if !snippet.isEmpty {
            parts.append(String(localized: "last message: \(snippet)", comment: "VoiceOver: the newest text in a conversation"))
        }
        return parts.joined(separator: ", ")
    }

    @MainActor
    init(thread: SMSConversation, device: DeviceViewModel) {
        id = thread.id
        title = device.title(for: thread)
        snippet = thread.snippet
        date = thread.lastDate
        unreadCount = device.unreadCount(for: thread)
        photo = device.photo(for: thread)
        isSenderID = device.isSenderID(thread)
        isRCS = thread.showsRCS
        searchKey = Self.fold([title, thread.title, snippet].joined(separator: "\n"))
    }

    /// Text as a search compares it: case and accents don't matter, as with
    /// `localizedCaseInsensitiveContains`, which this replaces.
    static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    /// The summaries a filter and a search keep. `query` is already folded.
    /// `kept` is listed under Unread even once it's read.
    static func filter(_ summaries: [ThreadSummary], by query: String, showing filter: ThreadFilter = .all,
                       keeping kept: Int64? = nil) -> [ThreadSummary] {
        guard !query.isEmpty || filter != .all else { return summaries }
        return summaries.filter {
            (filter.includes($0) || (filter == .unread && $0.id == kept)) && (query.isEmpty || $0.searchKey.contains(query))
        }
    }
}

/// The list's quick filters, as Mail has for its inbox.
enum ThreadFilter: CaseIterable, Identifiable {
    case all, people, businesses, unread

    var id: Self { self }

    var title: String {
        switch self {
        case .all: String(localized: "All", comment: "Messages filter: every conversation")
        case .people: String(localized: "People", comment: "Messages filter: conversations, without businesses")
        case .businesses: String(localized: "Businesses", comment: "Messages filter: texts from sender IDs")
        case .unread: String(localized: "Unread", comment: "Messages filter: conversations with unread texts")
        }
    }

    var systemImage: String {
        switch self {
        case .all: "tray.fill"
        case .people: "person.fill"
        case .businesses: "building.2.fill"
        case .unread: "envelope.badge.fill"
        }
    }

    /// What the list says when nothing matches.
    var emptyTitle: String {
        switch self {
        case .all: String(localized: "No Conversations")
        case .people: String(localized: "No Conversations with People")
        case .businesses: String(localized: "No Texts from Businesses")
        case .unread: String(localized: "No Unread Messages")
        }
    }

    func includes(_ summary: ThreadSummary) -> Bool {
        switch self {
        case .all: true
        case .people: !summary.isSenderID
        case .businesses: summary.isSenderID
        case .unread: summary.isUnread
        }
    }
}
