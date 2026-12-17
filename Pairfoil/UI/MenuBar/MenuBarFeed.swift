//
//  MenuBarFeed.swift
//  Pairfoil
//
//  What the popover's sections list, worked out apart from the views so
//  tests can reach it: texts under Messages and everything else under
//  Notifications (never both), the phones' colours, the short names on
//  their chips, and the short times beside each row.
//

import SwiftUI

enum MenuBarFeed {
    /// Rows per section: as many as a glance takes in; the window has the rest.
    static let rowsShown = 3

    // MARK: - Messages

    /// One row under Messages: a conversation, or a text the phone showed
    /// as a notification that no conversation here holds yet (a sign-in
    /// code from a sender the SMS list hasn't caught up with).
    struct MessageItem: Identifiable, Equatable {
        enum Source: Equatable {
            case thread(Int64)
            case notification(PhoneNotification)
        }

        let deviceId: String
        let source: Source
        let title: String
        let snippet: String
        let date: Date
        let isUnread: Bool
        /// A one-time code in the text, to copy without opening anything.
        let code: String?
        let photo: Data?
        let isSenderID: Bool

        var id: String {
            switch source {
            case .thread(let threadId): "\(deviceId)|thread|\(threadId)"
            case .notification(let note): "\(deviceId)|note|\(note.id)"
            }
        }

        var threadId: Int64? {
            if case .thread(let threadId) = source { return threadId }
            return nil
        }
    }

    /// Whether a notification is a text, which Messages shows instead.
    static func isText(_ notification: PhoneNotification) -> Bool {
        SMSNotificationMatcher.isSMSApp(appName: notification.appName, notificationId: notification.id)
    }

    /// The newest conversations and loose texts across `devices`, newest
    /// first. With previews hidden only unread ones are listed, as "New
    /// Message", and no code is shown.
    static func messages(on devices: [DeviceViewModel], limit: Int = rowsShown,
                         hidesPreviews: Bool = false) -> [MessageItem] {
        var items: [MessageItem] = []
        for device in devices {
            let threads = device.isPluginEnabled(.sms) ? device.smsThreads : []
            // A text's notification and its conversation are one row: the
            // conversation's, with the notification's code.
            var codes: [Int64: String] = [:]
            for note in device.notifications where isText(note) {
                if let threadId = SMSNotificationMatcher.threadId(title: note.title, text: note.text,
                                                                  threads: threads, contacts: device.contacts) {
                    if let code = note.code, codes[threadId] == nil { codes[threadId] = code }
                    continue
                }
                let preview = MenuBarMessages.preview(sender: note.title, snippet: note.text, unreadCount: 1,
                                                      hidesPreviews: hidesPreviews)
                items.append(MessageItem(deviceId: device.id, source: .notification(note), title: preview.title,
                                         snippet: preview.snippet, date: note.date, isUnread: true,
                                         code: hidesPreviews ? nil : note.code, photo: nil,
                                         isSenderID: !hidesPreviews && DeviceViewModel.looksLikeSenderID(note.title)))
            }
            // Threads are kept newest first, so only the first few can make it.
            for thread in threads.prefix(limit) {
                let unread = device.unreadCount(for: thread)
                if hidesPreviews && unread == 0 { continue }
                let preview = MenuBarMessages.preview(sender: device.title(for: thread), snippet: thread.snippet,
                                                      unreadCount: unread, hidesPreviews: hidesPreviews)
                items.append(MessageItem(deviceId: device.id, source: .thread(thread.threadId), title: preview.title,
                                         snippet: preview.snippet, date: thread.lastDate, isUnread: unread > 0,
                                         code: hidesPreviews ? nil : codes[thread.threadId],
                                         photo: hidesPreviews ? nil : device.photo(for: thread),
                                         isSenderID: !hidesPreviews && (device.isSenderID(thread)
                                             || thread.addresses.contains(where: DeviceViewModel.looksLikeSenderID))))
            }
        }
        return Array(items.sorted { $0.date > $1.date }.prefix(max(0, limit)))
    }

    /// Unread texts, counting a text's notification that no conversation
    /// holds as one more.
    static func unreadMessages(on devices: [DeviceViewModel]) -> Int {
        devices.reduce(0) { total, device in
            let threads = device.isPluginEnabled(.sms) ? device.smsThreads : []
            let loose = device.notifications.filter { note in
                isText(note) && SMSNotificationMatcher.threadId(title: note.title, text: note.text,
                                                                threads: threads, contacts: device.contacts) == nil
            }
            return total + device.unreadMessageCount + loose.count
        }
    }

    // MARK: - Notifications

    /// Everything but texts, newest first, each with its phone.
    static func notifications(on devices: [DeviceViewModel]) -> [(device: DeviceViewModel, item: PhoneNotification)] {
        devices
            .flatMap { device in device.notifications.filter { !isText($0) }.map { (device: device, item: $0) } }
            .sorted { $0.item.date > $1.item.date }
    }

    // MARK: - Phones

    /// Each phone's colour, a place in `palette`, by when it was paired:
    /// the first phone gets the first colour, and a phone keeps its colour
    /// as others connect and leave. Phones with no pairing date (demo data)
    /// follow, in the order given.
    static func colorIndices(for phones: [(id: String, pairedDate: Date?)]) -> [String: Int] {
        let ordered = phones.enumerated().sorted { a, b in
            switch (a.element.pairedDate, b.element.pairedDate) {
            case let (x?, y?) where x != y: x < y
            case (_?, nil): true
            case (nil, _?): false
            default: a.offset < b.offset
            }
        }
        var indices: [String: Int] = [:]
        for (index, phone) in ordered.enumerated() { indices[phone.element.id] = index % palette.count }
        return indices
    }

    /// Distinct system colours, so they follow light and dark.
    static let palette: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .indigo, .brown]

    /// A chip's name for a phone: its first word ("Pixel" for "Pixel 9
    /// Pro"), or the whole name when that is one word.
    static func shortName(_ name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        return words.first.map(String.init) ?? name
    }

    // MARK: - Times

    /// "now", "2m", "30m", then the time today, "Yesterday", a weekday or a
    /// date, as Notification Center and Messages put them beside a name.
    static func shortTime(_ date: Date, now: Date = .now) -> String {
        let age = now.timeIntervalSince(date)
        if age < 60 { return String(localized: "now", comment: "Menu bar: a message or notification that just came") }
        if age < 3600 {
            return Duration.seconds(Int(age / 60) * 60).formatted(.units(allowed: [.minutes], width: .narrow))
        }
        return MessageDate.short(date, now: now)
    }

    // MARK: - Pause

    /// The paused banner's second line: "Until 11:40 PM · 48 min left", or
    /// "Until you resume" for a pause with no end.
    static func pauseDetail(until end: Date, now: Date = .now, calendar: Calendar = .autoupdatingCurrent) -> String {
        guard end != PauseState.indefinitely else { return String(localized: "Until you resume") }
        let time = calendar.isDate(end, inSameDayAs: now)
            ? end.formatted(date: .omitted, time: .shortened)
            : end.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        let minutes = max(1, Int((end.timeIntervalSince(now) / 60).rounded(.up)))
        let left = Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
        return String(localized: "Until \(time) · \(left) left")
    }
}
