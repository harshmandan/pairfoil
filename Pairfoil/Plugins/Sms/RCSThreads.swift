//
//  RCSThreads.swift
//  Pairfoil
//
//  RCS chats among the SMS threads, as Messages shows them: a person's
//  chat inside their SMS thread when there is one, a group's (and anyone
//  without an SMS thread) as a thread of its own. Messages the SMS store
//  also has are left out: Google Messages notifies SMS and RCS alike, so a
//  notification can't say which it was, but a text that's in the SMS store
//  wasn't RCS.
//

import Foundation

enum RCSThreads {
    /// The thread ID of a chat with no SMS thread: below zero, where the
    /// phone never numbers a thread, and stable, so what was read and the
    /// half-typed reply stay with it. Never `Int64.min`, which stands for a
    /// new message in the list's selection.
    nonisolated static func threadId(for key: String) -> Int64 {
        // FNV-1a: Swift's own hash changes every launch.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return -Int64(hash & 0x3fff_ffff_ffff_ffff) - 1
    }

    nonisolated static func isRCSOnly(threadId: Int64) -> Bool { threadId < 0 && threadId != Int64.min }

    /// Recent SMS and MMS by their text, to find a notification's copy.
    struct SMSIndex {
        struct Entry {
            let date: Date
            let threadId: Int64
            let isOutgoing: Bool
            let isGroup: Bool
            /// Who the text is with: in a group, who wrote it, if not the
            /// phone's owner.
            let address: String?
        }
        private var byText: [String: [Entry]] = [:]
        /// Pictures with no words, by thread: the notification says "Photo".
        private var pictures: [Int64: [Date]] = [:]

        /// Only messages from `since` on: older ones can't be copies.
        init(_ threads: some Sequence<SMSConversation>, since: Date) {
            for thread in threads where thread.lastDate >= since {
                for message in thread.messages.reversed() {
                    guard message.date >= since else { break }
                    let text = RCSNotifications.normalized(message.body)
                    if text.isEmpty {
                        if !message.attachments.isEmpty { pictures[thread.threadId, default: []].append(message.date) }
                        continue
                    }
                    byText[text, default: []].append(Entry(date: message.date, threadId: thread.threadId,
                                                           isOutgoing: message.isOutgoing, isGroup: thread.isGroup,
                                                           address: thread.isGroup ? message.sender : thread.addresses.first))
                }
            }
        }

        /// Whether the SMS store holds this message: the same words, the
        /// same way, close in time, in a thread of the same kind. In the
        /// person's own thread when it's known; when it isn't, any thread
        /// not known to be with someone else, since the name may not have
        /// matched.
        func holdsText(of message: RCSMessage, in chat: RCSChat, threadId: Int64?, contacts: ContactBook) -> Bool {
            let entries = byText[RCSNotifications.normalized(message.body)] ?? []
            return entries.contains { entry in
                guard entry.isOutgoing == message.isOutgoing, entry.isGroup == chat.isGroup,
                      abs(entry.date.timeIntervalSince(message.date)) <= RCSNotifications.matchWindow else { return false }
                if let threadId { return entry.threadId == threadId }
                guard let address = entry.address, let name = chat.isGroup ? message.sender : chat.title else { return true }
                return RCSThreads.couldBe(address, named: name, contacts: contacts)
            }
        }

        /// Whether it's a text's copy, or an MMS picture's, which the
        /// notification calls "Photo" in the phone's language: that only in
        /// the person's own thread.
        func holds(_ message: RCSMessage, in chat: RCSChat, threadId: Int64?, contacts: ContactBook) -> Bool {
            if holdsText(of: message, in: chat, threadId: threadId, contacts: contacts) { return true }
            guard let threadId, let dates = pictures[threadId] else { return false }
            return dates.contains { abs($0.timeIntervalSince(message.date)) <= RCSNotifications.matchWindow }
        }
    }

    /// Whether a text's address may be the person a notification names.
    /// False only when it's known to be someone else: another number, or a
    /// contact whose name isn't this one, in full or in part ("Alex" for
    /// "Alex Rivera"). A number with no contact could be anyone.
    static func couldBe(_ address: String, named name: String, contacts: ContactBook) -> Bool {
        if ContactBook.isPhoneNumber(name), ContactBook.isPhoneNumber(address) {
            return ContactBook.isSameNumber(name, address)
        }
        guard let known = contacts.contact(for: address)?.name ?? DeviceViewModel.businessName(address) else { return true }
        func words(_ text: String) -> Set<String> {
            Set(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .split { !$0.isLetter && !$0.isNumber }.map(String.init))
        }
        let a = words(known), b = words(name)
        // Nothing to compare, as in a name of emoji only.
        guard !a.isEmpty, !b.isEmpty else { return true }
        return a.isSubset(of: b) || b.isSubset(of: a)
    }

    /// The SMS thread of a person's chat, when there's one that fits.
    static func smsThreadId(for chat: RCSChat, among people: SMSNotificationMatcher.Index) -> Int64? {
        guard !chat.isGroup else { return nil }
        return people.threadId(title: chat.title, text: chat.messages.last { !$0.isOutgoing }?.body ?? "")
    }

    /// The SMS threads with the RCS chats added. Each thread an RCS chat
    /// went into carries the chat's key, which the composer uses to reply.
    static func merging(_ chats: [RCSChat], into threads: [Int64: SMSConversation],
                        contacts: ContactBook) -> [Int64: SMSConversation] {
        guard !chats.isEmpty else { return threads }
        var threads = threads
        let oldest = chats.compactMap { $0.messages.first?.date }.min() ?? .distantFuture
        let index = SMSIndex(threads.values, since: oldest.addingTimeInterval(-RCSNotifications.matchWindow))
        // Each thread's contact is looked up once here, not once per chat.
        let people = SMSNotificationMatcher.Index(threads.values.filter { !$0.isGroup }, contacts: contacts)

        for chat in chats {
            let smsThreadId = smsThreadId(for: chat, among: people)
            let kept = chat.messages.filter { !index.holds($0, in: chat, threadId: smsThreadId, contacts: contacts) }
            guard !kept.isEmpty else { continue }

            if let smsThreadId, var thread = threads[smsThreadId] {
                let added = kept.map { message(from: $0, chat: chat, threadId: smsThreadId) }
                thread.messages = (thread.messages + added).sorted { $0.date < $1.date }
                thread.rcsChatKey = chat.key
                threads[smsThreadId] = thread
            } else {
                let id = threadId(for: chat.key)
                // A group's people, by name, as its messages name them.
                let senders = DeviceViewModel.unique(kept.compactMap(\.sender))
                var thread = SMSConversation(threadId: id, addresses: chat.isGroup ? senders : [chat.title],
                                             messages: kept.map { message(from: $0, chat: chat, threadId: id) })
                thread.rcsChatKey = chat.key
                thread.rcsTitle = chat.title
                thread.isRCSGroup = chat.isGroup
                threads[id] = thread
            }
        }
        return threads
    }

    /// An RCS message as Messages draws a text. An incoming one is "from"
    /// its sender's name, which is what a group's bubbles are labelled with.
    static func message(from message: RCSMessage, chat: RCSChat, threadId: Int64) -> SMSMessage {
        var sms = SMSMessage(body: message.body,
                             addresses: message.isOutgoing ? [] : [message.sender ?? chat.title],
                             date: message.date, type: message.isOutgoing ? 2 : 1, threadId: threadId,
                             read: message.read, assignedId: "rcs-\(message.id)")
        sms.isRCS = true
        return sms
    }

    /// How a conversation's message field sends.
    enum ReplyMode: Equatable {
        /// As a text, the usual way.
        case sms
        /// Through the chat's notification on the phone, which the app sends as RCS.
        case notification(PhoneNotification)
        /// Can't be answered from here. `smsPossible` when the thread also
        /// has SMS, so a text can still go if the person chooses it.
        case unavailable(smsPossible: Bool)
    }

    /// How to reply in `thread`. An RCS chat is answered through its
    /// notification while the phone still shows one with a reply box (its
    /// reply ID changes with each update, so the newest is used). Without
    /// one there's no way to send RCS, and it never silently goes as SMS
    /// instead: a group would get a text it can't thread, or a person a
    /// text they'd see apart from the chat.
    static func replyMode(for thread: SMSConversation, notifications: [PhoneNotification],
                          choseSMS: Bool = false) -> ReplyMode {
        guard let key = thread.rcsChatKey else { return .sms }
        let isRCSOnly = isRCSOnly(threadId: thread.threadId)
        // A person's thread whose latest message is a text goes on as one.
        if !isRCSOnly, thread.messages.last?.isRCS != true { return .sms }
        if choseSMS, !isRCSOnly { return .sms }
        let active = notifications
            .filter { $0.replyId != nil && RCSNotifications.chatUpdate(from: $0)?.key == key }
            .max { $0.date < $1.date }
        if let active { return .notification(active) }
        return .unavailable(smsPossible: !isRCSOnly)
    }
}
