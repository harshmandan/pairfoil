//
//  SMSNotificationMatcher.swift
//  Pairfoil
//
//  Which conversation a text-message notification from the phone is about,
//  so clicking it opens that conversation in Messages.
//

import Foundation

enum SMSNotificationMatcher {
    /// Android's text-message apps, by package.
    nonisolated static let smsPackages: Set<String> = [
        "com.google.android.apps.messaging",
        "com.samsung.android.messaging",
        "com.android.messaging",
        "com.android.mms",
        "com.textra",
        "com.moez.QKSMS",
        "dev.octoshrimpy.quik",
        "com.verizon.messaging.vzmsgs"
    ]

    /// Names used when the notification's key has no package in it.
    nonisolated private static let smsAppNames: Set<String> = ["messages", "google messages", "samsung messages", "messaging"]

    /// Whether a phone notification is from a text-message app. KDE Connect
    /// sends the notification's key, "user|package|id|tag|uid"; its package
    /// decides, so a chat app called "Messages" doesn't count. Older senders
    /// use other IDs, and only the app's name is left to go on.
    nonisolated static func isSMSApp(appName: String, notificationId: String) -> Bool {
        let fields = notificationId.split(separator: "|", omittingEmptySubsequences: false)
        if fields.count >= 5, Int(fields[0]) != nil, Int(fields[2]) != nil {
            return smsPackages.contains(fields[1].trimmingCharacters(in: .whitespaces))
        }
        return smsAppNames.contains(appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// The conversation a notification titled `title` (a name or a number)
    /// and saying `text` belongs to, among one phone's threads. Nil when
    /// none or more than one fits: then Messages opens on its list instead
    /// of on the wrong conversation.
    static func threadId(title: String, text: String, threads: [SMSConversation], contacts: ContactBook) -> Int64? {
        Index(threads, contacts: contacts).threadId(title: title, text: text)
    }

    /// One phone's threads by who they're with, so that several titles can be
    /// looked up with each thread's contact found only once.
    struct Index {
        /// One-to-one threads by the end of their number.
        private var byNumber: [String: [SMSConversation]] = [:]
        private var byName: [String: [SMSConversation]] = [:]

        init(_ threads: [SMSConversation], contacts: ContactBook) {
            for thread in threads {
                // The contact's name, the business's, or the address itself.
                let names = DeviceViewModel.unique(thread.addresses).map { address in
                    DeviceViewModel.businessName(address) ?? contacts.contact(for: address)?.name ?? address
                }
                let joined = Self.fold(names.joined(separator: ", "))
                byName[joined, default: []].append(thread)
                guard thread.addresses.count == 1 else { continue }
                let address = Self.fold(thread.addresses[0].trimmingCharacters(in: .whitespaces))
                if address != joined { byName[address, default: []].append(thread) }
                if let key = ContactBook.indexKey(for: thread.addresses[0]) { byNumber[key, default: []].append(thread) }
            }
        }

        private static func fold(_ name: String) -> String { name.folding(options: .caseInsensitive, locale: nil) }

        /// The conversation, or nil when none or more than one fits.
        func threadId(title: String, text: String) -> Int64? {
            let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            // A number, however it's written.
            if let key = ContactBook.indexKey(for: title) {
                let matches = (byNumber[key] ?? []).filter { ContactBook.isSameNumber($0.addresses[0], title) }
                if let found = SMSNotificationMatcher.unique(matches, text: text) { return found }
            }
            return SMSNotificationMatcher.unique(byName[Self.fold(title)] ?? [], text: text)
        }
    }

    /// The one thread among `candidates`, or, when several fit, the one
    /// holding a message with this text.
    private static func unique(_ candidates: [SMSConversation], text: String) -> Int64? {
        if candidates.count == 1 { return candidates[0].threadId }
        guard candidates.count > 1, !text.isEmpty else { return nil }
        let withText = candidates.filter { thread in
            thread.messages.contains { message in
                let body = message.body.trimmingCharacters(in: .whitespacesAndNewlines)
                return !body.isEmpty && (body == text || text.contains(body) || body.contains(text))
            }
        }
        return withText.count == 1 ? withText[0].threadId : nil
    }
}
