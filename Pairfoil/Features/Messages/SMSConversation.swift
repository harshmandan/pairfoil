//
//  SMSConversation.swift
//  Pairfoil
//
//  Data model representing an SMS conversation thread.
//

import Foundation

struct SMSConversation: Identifiable, Sendable, Equatable {
    var id: Int64 { threadId }
    let threadId: Int64
    var addresses: [String]
    var messages: [SMSMessage]

    init(threadId: Int64, addresses: [String] = [], messages: [SMSMessage] = []) {
        self.threadId = threadId
        self.addresses = addresses
        self.messages = messages
    }

    var lastMessage: SMSMessage? {
        messages.last
    }

    var title: String {
        if !addresses.isEmpty {
            return addresses.joined(separator: ", ")
        }
        return "Conversation \(threadId)"
    }

    /// More than one other person takes part. The phone can list one
    /// address twice, which isn't a group.
    var isGroup: Bool {
        Set(addresses).count > 1
    }

    /// Whether a message in a group carries its sender's name: incoming, and
    /// not straight after another message from the same person.
    func showsSender(of message: SMSMessage, after previous: SMSMessage?) -> Bool {
        guard isGroup, let sender = message.sender else { return false }
        guard let previousSender = previous?.sender else { return true }
        // Sender names such as "Mom" aren't numbers, so compare them as written too.
        return sender != previousSender && !ContactBook.isSameNumber(sender, previousSender)
    }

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
