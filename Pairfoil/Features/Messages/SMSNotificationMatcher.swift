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
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !threads.isEmpty else { return nil }

        // A number, however it's written.
        if let key = ContactBook.key(for: title) {
            let matches = threads.filter { $0.addresses.count == 1 && ContactBook.key(for: $0.addresses[0]) == key }
            if let found = unique(matches, text: text) { return found }
        }

        // A name: the contact's, the business's, or the address itself.
        let matches = threads.filter { thread in
            let names = DeviceViewModel.unique(thread.addresses).map { address in
                DeviceViewModel.businessName(address) ?? contacts.contact(for: address)?.name ?? address
            }
            if names.joined(separator: ", ").caseInsensitiveCompare(title) == .orderedSame { return true }
            return thread.addresses.count == 1
                && thread.addresses[0].trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(title) == .orderedSame
        }
        return unique(matches, text: text)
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
