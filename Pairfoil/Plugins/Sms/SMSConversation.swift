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
    /// each number is written. `ownNumber` is this phone's own, which a
    /// group may list besides them.
    func isWith(_ numbers: [String], ownNumber: String? = nil) -> Bool {
        let people = Self.unique(numbers)
        var mine = Self.unique(addresses)
        if let ownNumber, mine.count == people.count + 1 {
            mine.removeAll { ContactBook.isSameNumber($0, ownNumber) }
        }
        guard !people.isEmpty, mine.count == people.count else { return false }
        return people.allSatisfy { person in mine.contains { ContactBook.isSameNumber($0, person) } }
            && mine.allSatisfy { address in people.contains { ContactBook.isSameNumber($0, address) } }
    }

    /// The conversation a text to exactly these numbers belongs in, among
    /// one phone's threads, or nil to start a new one. Everything that looks
    /// for a conversation by its people goes through here: the thread found
    /// is also where later replies go, so a wrong one texts a stranger.
    ///
    /// A thread with just these people wins. Failing that, a group that
    /// also lists this phone's own number is the same group. An RCS-only
    /// chat never counts: a text can't go into it.
    static func thread(with numbers: [String], in threads: [SMSConversation]) -> SMSConversation? {
        let people = unique(numbers)
        // Cheap checks first: a phone can have thousands of threads.
        if let exact = threads.first(where: { !$0.isRCSOnly && $0.addresses.count >= people.count && $0.isWith(people) }) {
            return exact
        }
        // A one-to-one text is never a group with that person in it.
        guard people.count > 1, let own = ownNumber(in: threads) else { return nil }
        return threads.first { !$0.isRCSOnly && $0.addresses.count > people.count && $0.isWith(people, ownNumber: own) }
    }

    /// This phone's own number, as far as its groups give it away: the one
    /// address in every group, when there are at least two groups to judge
    /// by. Nil when several fit (a friend may be in every group too), or
    /// when that number has a conversation of its own or has written a
    /// message, which make it someone else's.
    static func ownNumber(in threads: [SMSConversation]) -> String? {
        let texts = threads.filter { !$0.isRCSOnly }
        let groups = texts.map { (thread: $0, people: unique($0.addresses)) }.filter { $0.people.count > 1 }
        guard groups.count > 1 else { return nil }
        let everywhere = groups.dropFirst().reduce(groups[0].people) { common, group in
            common.filter { number in group.people.contains { ContactBook.isSameNumber($0, number) } }
        }
        guard everywhere.count == 1, let own = everywhere.first else { return nil }
        let isSomeoneElse = texts.contains { thread in
            unique(thread.addresses).count == 1 && ContactBook.isSameNumber(thread.addresses[0], own)
        } || groups.contains { group in
            group.thread.messages.contains { $0.sender.map { ContactBook.isSameNumber($0, own) } ?? false }
        }
        return isSomeoneElse ? nil : own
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
