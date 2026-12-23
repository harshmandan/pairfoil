//
//  PhoneNotification.swift
//  Pairfoil
//
//  A notification showing on the phone, mirrored here.
//

import Foundation

/// An Android notification's key, which KDE Connect sends as its ID:
/// "user|package|id|tag|uid". Nil for an ID in another form, as older
/// senders use.
nonisolated struct AndroidNotificationKey: Equatable, Sendable {
    let package: String

    init?(_ id: String) {
        let fields = id.split(separator: "|", omittingEmptySubsequences: false)
        guard fields.count >= 5, Int(fields[0]) != nil, Int(fields[2]) != nil else { return nil }
        package = fields[1].trimmingCharacters(in: .whitespaces)
        if package.isEmpty { return nil }
    }
}

/// A notification currently showing on the phone, mirrored for the in-app list.
nonisolated struct PhoneNotification: Identifiable, Hashable, Sendable {
    let id: String
    let deviceId: String
    let appName: String
    let title: String
    let text: String
    let date: Date
    /// Present when the phone accepts an inline reply (messaging apps).
    let replyId: String?
    let isDismissable: Bool
    /// The notification's own buttons on the phone ("Mark as read", "Mute").
    var actions: [String] = []
    /// A chat notification's recent messages, oldest first.
    var conversation: [ConversationLine] = []
    /// A group chat's name; nil for a one-to-one chat.
    var groupName: String? = nil
    /// The title the phone sent. A chat's `title` is rewritten to its first
    /// sender, who can be the phone's owner; the RCS chats key on this.
    var rawTitle: String? = nil
    var chatTitle: String { rawTitle ?? title }
    /// Android 15 replaced the text with "Sensitive notification content hidden".
    var isRedacted = false

    /// In place of a hidden notification's text, and its banner's button.
    static let hiddenText = String(localized: "Android hid this notification's text")
    static let showHiddenTitle = String(localized: "Show Text")
    /// The text as a list or a banner shows it.
    var shownText: String { isRedacted ? Self.hiddenText : text }

    struct ConversationLine: Hashable, Sendable {
        let sender: String
        let content: String
    }

    /// A chat's lines as they're shown: each with its sender's name only
    /// where the sender changes. The first sender is the title.
    static func namingSenders(_ conversation: [ConversationLine], title: String) -> [(name: String?, content: String)] {
        var previous = title
        return conversation.map { line in
            guard !line.sender.isEmpty, line.sender != previous else { return (nil, line.content) }
            previous = line.sender
            return (line.sender, line.content)
        }
    }

    /// The Android package, from the notification's key; nil for a key in
    /// another form.
    var packageName: String? { AndroidNotificationKey(id)?.package }

    /// What an app's glyph is stored under: its package, so two apps with
    /// the same name don't share one, else its name.
    var glyphKey: String { packageName ?? appName }

    /// From Android itself, which uses a different icon for each kind of
    /// notification (battery, Wi-Fi, USB), so its icon belongs to the
    /// notification, not to an app.
    var isFromSystem: Bool {
        if let packageName { return packageName == "android" || packageName == "com.android.systemui" }
        return appName == "Android System" || appName == "System UI"
    }

    /// Which chat or thread it belongs to, for grouping banners.
    var threadKey: String { "\(glyphKey)|\(groupName ?? title)" }
    /// A one-time verification code found in the title or text.
    var code: String? = nil
    /// Artwork supplied by the phone; it may be a contact photo rather than an app logo.
    var imageData: Data? = nil {
        didSet { imageIsGlyph = imageData.map(NotificationImages.isGlyph) ?? false }
    }
    /// The artwork is the app's flat status-bar icon rather than a picture.
    private(set) var imageIsGlyph = false

    init(id: String, deviceId: String, appName: String, title: String, text: String, date: Date,
                replyId: String?, isDismissable: Bool, code: String? = nil, imageData: Data? = nil,
                actions: [String] = []) {
        self.id = id
        self.deviceId = deviceId
        self.appName = appName
        self.title = title
        self.text = text
        self.date = date
        self.replyId = replyId
        self.isDismissable = isDismissable
        self.code = code
        self.imageData = imageData
        self.imageIsGlyph = imageData.map(NotificationImages.isGlyph) ?? false
        self.actions = actions
    }
}
