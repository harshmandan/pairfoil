//
//  RCSChat.swift
//  Pairfoil
//
//  RCS chats rebuilt from the phone's mirrored notifications. KDE Connect
//  reads texts from Android's SMS/MMS store, and RCS isn't in it: Google
//  Messages and Samsung Messages keep RCS to themselves, with no API to read
//  or send it. Their notifications still arrive here, carrying each recent
//  message with its sender (KDE Connect sends MessagingStyle's messages as
//  `conversation`, and a group's name as `groupName`), and an inline reply
//  to one goes out as RCS. So what arrives while connected can be shown,
//  and answered while its notification is still up. There is no history.
//

import Foundation

/// One message of an RCS chat, as a notification showed it.
nonisolated struct RCSMessage: Codable, Equatable, Sendable, Identifiable {
    let id: String
    /// Who wrote an incoming message, by the name the phone showed; nil for
    /// one this phone's owner wrote.
    var sender: String?
    let body: String
    /// When the notification carrying it was posted: Android's messages
    /// carry their own time, but KDE Connect doesn't send it.
    let date: Date
    let isOutgoing: Bool
    var read: Bool

    init(id: String = UUID().uuidString, sender: String?, body: String, date: Date, isOutgoing: Bool, read: Bool) {
        self.id = id
        self.sender = sender
        self.body = body
        self.date = date
        self.isOutgoing = isOutgoing
        self.read = read
    }
}

/// A chat kept from notifications: a person's or a group's.
nonisolated struct RCSChat: Codable, Equatable, Sendable {
    /// The app, whether it's a group, and the chat's name: the only thing
    /// that stays the same across a chat's notifications.
    let key: String
    /// The group's name, or the person's as the phone shows it.
    var title: String
    let isGroup: Bool
    /// Oldest first.
    var messages: [RCSMessage] = []
    /// The lines the phone last showed for this chat. Each update resends
    /// every message still in the notification, so only what follows these
    /// is new.
    var lastLines: [RCSLine] = []
    /// The phone notification the chat last came from, so its going away
    /// (read or dismissed on the phone) can mark the chat read.
    var notificationId: String?
    /// When the phone took that notification down; nil while it shows.
    /// Optional, as the ones above are, so files saved before it still read.
    var removedAt: Date?

    var lastDate: Date { messages.last?.date ?? .distantPast }
}

/// A message as a notification lists it.
nonisolated struct RCSLine: Codable, Equatable, Hashable, Sendable {
    let sender: String
    let content: String
}

/// What one messaging-app notification says about a chat.
nonisolated struct RCSChatUpdate: Equatable, Sendable {
    let key: String
    let title: String
    let isGroup: Bool
    /// Oldest first, as the phone listed them.
    let lines: [RCSLine]
    let notificationId: String
    let date: Date
    let replyId: String?
}

nonisolated enum RCSNotifications {
    /// The messaging apps that carry RCS. Other SMS apps can't, so their
    /// notifications are only ever copies of texts already in the SMS store.
    static let packages: Set<String> = [
        "com.google.android.apps.messaging",
        "com.samsung.android.messaging",
    ]

    /// How KDE Connect names a message with no sender. MessagingStyle leaves
    /// the person out for the phone's owner, so this is the owner's own
    /// message (NotificationsPlugin.kt getMessageAt). English only: the
    /// phone's language decides it, and other languages fall back to the
    /// checks in `isOwn`.
    static let ownSenderNames: Set<String> = ["unknown sender", "you", "me"]

    /// The chat a notification is about, or nil when it isn't a chat
    /// message from an RCS-capable app: another app, a "message not sent"
    /// alert, Android's hidden content, or one with no title to key it by.
    /// SMS copies aren't told apart here; nothing in the notification says
    /// SMS or RCS, so that's left to comparing with the SMS store.
    static func chatUpdate(from notification: PhoneNotification) -> RCSChatUpdate? {
        guard let package = notification.packageName, packages.contains(package),
              !notification.isRedacted else { return nil }
        // A chat message has its messages listed, or at least a reply box.
        // Delivery failures and "sending…" notices have neither.
        guard !notification.conversation.isEmpty || notification.replyId != nil else { return nil }

        let isGroup = notification.groupName != nil
        let title = cleanTitle(notification.groupName ?? notification.chatTitle)
        guard !title.isEmpty else { return nil }

        var lines = notification.conversation.map { RCSLine(sender: $0.sender, content: $0.content) }
        if lines.isEmpty {
            // Before Android 7 KDE Connect sends no list, only the latest
            // text. A group's is "Sender: text"; a person's is just the text.
            let text = notification.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            if isGroup, let split = splitSender(text) {
                lines = [RCSLine(sender: split.sender, content: split.content)]
            } else {
                lines = [RCSLine(sender: isGroup ? "" : title, content: text)]
            }
        }
        lines = lines.filter { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !lines.isEmpty else { return nil }
        return RCSChatUpdate(key: key(package: package, isGroup: isGroup, title: title), title: title, isGroup: isGroup,
                             lines: lines, notificationId: notification.id, date: notification.date,
                             replyId: notification.replyId)
    }

    static func key(package: String, isGroup: Bool, title: String) -> String {
        "\(package)|\(isGroup ? "group" : "person")|\(title.lowercased())"
    }

    /// The title without the unread count some phones add to a group's
    /// name ("Climbing (3)"; KDE notes it in a FIXME): with it, each new
    /// message would start a new chat.
    static func cleanTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: #"\s*\(\d{1,3}\)$"#, options: .regularExpression),
              range.lowerBound != trimmed.startIndex else { return trimmed }
        return String(trimmed[..<range.lowerBound])
    }

    /// "Alex: see you there" as its sender and text. Only a short name
    /// before the first colon counts, so a text like "Note: bring cash" in
    /// a person's chat isn't split (only group texts are split at all).
    static func splitSender(_ text: String) -> (sender: String, content: String)? {
        guard let colon = text.range(of: ": ") else { return nil }
        let sender = text[..<colon.lowerBound].trimmingCharacters(in: .whitespaces)
        let content = text[colon.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sender.isEmpty, sender.count <= 40, !sender.contains("\n"), !content.isEmpty else { return nil }
        return (sender, content)
    }

    /// Whether a line is the phone owner's own message. KDE's own label for
    /// it in English; in a person's chat, any sender but that person (the
    /// phone names the owner "You" or by their own name); in a group, from a
    /// name not known to be someone else's (`others`, lowercased), a text
    /// just sent from this Mac. Someone known can send the same words back.
    static func isOwn(_ line: RCSLine, chatTitle: String, isGroup: Bool, recentlySent: [String],
                      others: Set<String> = []) -> Bool {
        let sender = line.sender.trimmingCharacters(in: .whitespaces)
        if ownSenderNames.contains(sender.lowercased()) { return true }
        if !isGroup, !sender.isEmpty { return sender.caseInsensitiveCompare(chatTitle) != .orderedSame }
        if others.contains(sender.lowercased()) { return false }
        return recentlySent.contains(normalized(line.content))
    }

    /// Text as compared with other copies of it: spaces evened out.
    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// How many lines at the start of `incoming` are the last ones already
    /// seen: the phone resends the whole list on every update, and again
    /// when it reconnects.
    static func overlap(seen: [RCSLine], incoming: [RCSLine]) -> Int {
        var count = min(seen.count, incoming.count)
        while count > 0 {
            if Array(seen.suffix(count)) == Array(incoming.prefix(count)) { return count }
            count -= 1
        }
        return 0
    }

    /// The most messages kept per chat, oldest dropped first.
    static let messagesPerChat = 500
    /// How far a sent copy may be from the phone's echo of it, or an SMS
    /// from the notification for the same text.
    static let matchWindow: TimeInterval = 120

    /// An app can take a notification down and put the same one up again at
    /// once. Within this long, the same lines are that, not a new message.
    static let repostWindow: TimeInterval = 2

    /// The chat after an update: the lines not seen before added, the phone
    /// owner's own lines as sent (unless sent from here and already shown).
    /// `now` is when it arrived.
    static func applying(_ update: RCSChatUpdate, to existing: RCSChat?, now: Date = .now) -> RCSChat {
        var chat = existing ?? RCSChat(key: update.key, title: update.title, isGroup: update.isGroup)
        chat.title = update.title
        chat.notificationId = update.notificationId
        var fresh = update.lines.dropFirst(overlap(seen: chat.lastLines, incoming: update.lines))
        // Seen before, every line, but the notification that showed them was
        // taken down, so this one was put up for something new: the same
        // words again. A resend after reconnecting isn't this: the phone
        // only resends what it never took down.
        if fresh.isEmpty, let removedAt = chat.removedAt, now.timeIntervalSince(removedAt) >= repostWindow {
            fresh = update.lines.suffix(1).filter {
                !isOwn($0, chatTitle: chat.title, isGroup: chat.isGroup, recentlySent: [])
            }[...]
        }
        chat.removedAt = nil
        chat.lastLines = update.lines

        // Sent from here lately, and not yet seen coming back.
        var unechoed = chat.messages.filter {
            $0.isOutgoing && abs($0.date.timeIntervalSince(update.date)) <= matchWindow * 5
        }.map { normalized($0.body) }
        // Who is known to be someone else: whoever has written here, and,
        // once the phone has called its owner by a name known here, everyone
        // with another name.
        var others = Set(chat.messages.compactMap { $0.isOutgoing ? nil : $0.sender?.lowercased() })
        let names = Set(update.lines.map { $0.sender.trimmingCharacters(in: .whitespaces).lowercased() })
        if !names.isDisjoint(with: ownSenderNames) { others.formUnion(names.subtracting(ownSenderNames)) }
        others.remove("")
        var date = update.date
        for line in fresh {
            // Kept in order: the lines share one post time.
            if let last = chat.messages.last?.date, date <= last { date = last.addingTimeInterval(0.001) }
            if isOwn(line, chatTitle: chat.title, isGroup: chat.isGroup, recentlySent: unechoed, others: others) {
                if let index = unechoed.firstIndex(of: normalized(line.content)) {
                    // The phone showing a reply sent from here: already shown.
                    unechoed.remove(at: index)
                    continue
                }
                chat.messages.append(RCSMessage(sender: nil, body: line.content, date: date, isOutgoing: true, read: true))
            } else {
                let sender = line.sender.trimmingCharacters(in: .whitespaces)
                chat.messages.append(RCSMessage(sender: sender.isEmpty ? nil : sender, body: line.content,
                                                date: date, isOutgoing: false, read: false))
                if !sender.isEmpty { others.insert(sender.lowercased()) }
            }
            date = date.addingTimeInterval(0.001)
        }
        if chat.messages.count > messagesPerChat { chat.messages.removeFirst(chat.messages.count - messagesPerChat) }
        return chat
    }

    /// A reply sent from here through the chat's notification, shown at once.
    static func sending(_ text: String, in chat: RCSChat, date: Date = .now) -> RCSChat {
        var chat = chat
        let when = max(date, chat.lastDate.addingTimeInterval(0.001))
        chat.messages.append(RCSMessage(sender: nil, body: text, date: when, isOutgoing: true, read: true))
        if chat.messages.count > messagesPerChat { chat.messages.removeFirst(chat.messages.count - messagesPerChat) }
        return chat
    }
}
