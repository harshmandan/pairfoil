//
//  SMSConversation.swift
//  Pairfoil
//
//  Data model representing an SMS conversation thread.
//

import Foundation

// nonisolated like SMSMessage: a plain value, built and read on any thread.
nonisolated struct SMSConversation: Identifiable, Sendable, Equatable {
    var id: Int64 { threadId }
    let threadId: Int64
    var addresses: [String] = []
    var messages: [SMSMessage] = []
    /// The RCS chat whose messages were added here, if any (see RCSThreads).
    var rcsChatKey: String? = nil
    /// An RCS-only thread's name: the group's, or the person's as the
    /// phone showed it. Its addresses are names, not numbers.
    var rcsTitle: String? = nil
    /// An RCS group, which is one even before a second person has written.
    var isRCSGroup = false

    var lastMessage: SMSMessage? {
        messages.last
    }

    var title: String {
        if let rcsTitle { return rcsTitle }
        if !addresses.isEmpty {
            return addresses.joined(separator: ", ")
        }
        return String(localized: "Conversation \(threadId)")
    }

    /// More than one other person takes part. The phone can list one
    /// address twice, which isn't a group.
    var isGroup: Bool {
        isRCSGroup || Set(addresses).count > 1
    }

    /// Whether this is the conversation with exactly these people, however
    /// each number is written. A group may also list this phone's own
    /// number, which Pairfoil doesn't know, so a group may have one address
    /// more; a one-to-one conversation must match exactly, or a group with
    /// the person in it would pass for it.
    func isWith(_ numbers: [String]) -> Bool {
        let people = Self.unique(numbers)
        let mine = Self.unique(addresses)
        guard !people.isEmpty, !mine.isEmpty else { return false }
        let extra = people.count > 1 ? 1 : 0
        guard mine.count >= people.count, mine.count <= people.count + extra else { return false }
        return people.allSatisfy { person in mine.contains { ContactBook.isSameNumber($0, person) } }
    }

    /// Numbers with each person once, however their number was written.
    static func unique(_ numbers: [String]) -> [String] {
        numbers.reduce(into: []) { result, number in
            if !result.contains(where: { ContactBook.isSameNumber($0, number) }) { result.append(number) }
        }
    }

    /// Whether a message in a group carries its sender's name: incoming, and
    /// not straight after another message from the same person.
    func showsSender(of message: SMSMessage, after previous: SMSMessage?) -> Bool {
        guard isGroup, let sender = message.sender else { return false }
        guard let previousSender = previous?.sender else { return true }
        // Sender names such as "Mom" aren't numbers, so compare them as written too.
        return sender != previousSender && !ContactBook.isSameNumber(sender, previousSender)
    }

    /// Only the RCS chat: there's no SMS thread on the phone behind it.
    var isRCSOnly: Bool { rcsTitle != nil }

    /// Whether the list marks it RCS: an RCS-only thread, or one whose
    /// latest message came from an RCS chat.
    var showsRCS: Bool { isRCSOnly || lastMessage?.isRCS == true }

    var snippet: String {
        lastMessage?.body ?? ""
    }

    var unreadCount: Int {
        unreadCount(readUpTo: nil)
    }

    /// Incoming texts the phone reports unread and that weren't read on this
    /// Mac: everything up to `watermark` was.
    func unreadCount(readUpTo watermark: ThreadReadWatermark?) -> Int {
        messages.reduce(0) { count, message in
            message.read || message.isOutgoing || watermark?.covers(message) == true ? count : count + 1
        }
    }

    var lastDate: Date {
        lastMessage?.date ?? Date.distantPast
    }
}
