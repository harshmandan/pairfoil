//
//  NotificationFilter.swift
//  Pairfoil
//
//  Settings › Notifications › Filters: words or phrases that keep a phone
//  notification from alerting on this Mac, optionally for one app only.
//  Like muting, a filter is this Mac's alone and doesn't hide anything:
//  a filtered notification is still listed, marked Filtered, so a rule
//  that catches more than meant never loses a message without trace.
//

import Foundation

/// One filter: notifications whose title or text contains `phrase` don't
/// get a banner or a sound. Stored per device.
nonisolated struct NotificationFilterRule: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var phrase: String
    /// The app it applies to, as `PhoneNotification.glyphKey` (the Android
    /// package where known), or nil for every app. A package, not a name,
    /// so a look-alike app's notifications aren't caught by mistake.
    var appKey: String?
    /// The app's name when the rule was made, for Settings to show.
    var appName: String?

    /// Case, accents and full-width forms are ignored: "cafe" catches
    /// "Café" and "CAFÉ", as people type without them. Plain substring
    /// matching, not whole words: scripts like Chinese and Japanese have no
    /// spaces to find words by, and "contains" is what mail rules do too.
    func matches(appKey itemAppKey: String, title: String, text: String) -> Bool {
        let needle = Self.folded(phrase.trimmingCharacters(in: .whitespacesAndNewlines))
        // An empty rule would catch everything; it catches nothing.
        guard !needle.isEmpty else { return false }
        if let appKey, appKey != itemAppKey { return false }
        return Self.folded(title).contains(needle) || Self.folded(text).contains(needle)
    }

    func matches(_ item: PhoneNotification) -> Bool {
        matches(appKey: item.glyphKey, title: item.title, text: item.text)
    }

    /// Whether the rule could ever match: one of only spaces can't.
    var isUsable: Bool { !phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Folded with no locale, so the result doesn't change with the Mac's
    /// language. Runs of spaces and line breaks count as one space: a
    /// phrase shouldn't miss because a sender typed two spaces or the
    /// phone wrapped the line.
    static func folded(_ string: String) -> String {
        string.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// What a new rule from a notification starts with: its title, which is
    /// what usually repeats (a shop's "Sale", an app's "Sync complete"), or
    /// the start of its text when it has none. The user edits it before saving.
    static func suggestedPhrase(for item: PhoneNotification) -> String {
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty, title != item.appName { return title }
        let firstLine = item.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return String(firstLine.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
    }
}

extension Array where Element == NotificationFilterRule {
    /// The first rule that catches the notification, if any.
    nonisolated func firstMatch(for item: PhoneNotification) -> NotificationFilterRule? {
        first { $0.matches(item) }
    }
}
