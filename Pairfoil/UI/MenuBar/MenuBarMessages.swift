//
//  MenuBarMessages.swift
//  Pairfoil
//
//  Unread texts in the menu bar popover, answered without opening the
//  window. Off unless turned on in Settings, and their names and words can
//  be kept off the screen.
//

import Foundation

enum MenuBarMessages {
    /// Settings › General. On unless turned off: the popover lists the
    /// newest unread conversations, not just their count.
    static let settingKey = "pairfoil_menubar_unread_messages"
    /// Shows "New Message" in place of who texted and what they said.
    static let hidePreviewsKey = "pairfoil_menubar_hide_message_previews"
    /// How many conversations the popover lists.
    static let limit = 3

    struct Preview: Equatable {
        let title: String
        let snippet: String
    }

    /// What a conversation's row says: who and what, or with previews
    /// hidden only how many texts are waiting.
    static func preview(sender: String, snippet: String, unreadCount: Int, hidesPreviews: Bool) -> Preview {
        if hidesPreviews {
            let count = max(1, unreadCount)
            return Preview(title: String(localized: "New Message"), snippet: count == 1 ? String(localized: "1 unread message") : String(localized: "\(count) unread messages"))
        }
        let sender = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        // A text's line breaks become spaces: a preview on two lines would
        // otherwise stop at the first break ("Sent Rs.2150.00…").
        let snippet = snippet.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return Preview(title: sender.isEmpty ? String(localized: "Message") : sender, snippet: snippet.isEmpty ? String(localized: "Attachment") : snippet)
    }
}
