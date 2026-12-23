//
//  NotificationPlugin.swift
//  Pairfoil
//

import AppKit
import Combine
import UserNotifications

final class NotificationPlugin: NSObject, ObservableObject, PairfoilPlugin, UNUserNotificationCenterDelegate {
    /// Active phone notifications per device, newest first.
    @Published private(set) var notifications: [String: [PhoneNotification]] = [:]
    /// Each app's status-bar glyph, by device then package (app name for
    /// glyphs saved before packages were used). The phone sends
    /// it for a notification with no picture of its own, and it is the one
    /// image that stands for the app rather than for a person, so it's kept
    /// and shown for every notification from that app.
    @Published private(set) var appGlyphs: [String: [String: Data]] = [:]
    /// Phones whose notifications were just asked for and may still be
    /// coming in.
    @Published private(set) var loading = Set<String>()

    // Only the phone's notifications. notification.request and .reply are
    // what this plugin sends; receiving them is KDE's sendnotifications.
    let supportedPacketTypes = [PacketType.notification]

    private let images: NotificationImages
    private var imageTracker = NotificationImageTracker()
    private var deduper = NotificationDeduper()
    /// Holds one file of glyphs per device.
    private let glyphsDirectory: URL

    private var activeConnections: [String: DeviceConnection] = [:]
    /// Given each notification from an RCS-capable messaging app, as it
    /// arrives or changes, for Messages' RCS chats (SMSPlugin decides).
    var onMessagingNotification: ((PhoneNotification) -> Void)?
    /// Given the device and ID of a notification the phone took down.
    var onNotificationRemoved: ((String, String) -> Void)?
    /// Whether a device's conversations are here, so a text can be marked read.
    var hasConversations: ((String) -> Bool)?
    /// Devices whose notifications are being mirrored right now.
    private var syncingDevices: Set<String> = []
    private var settingsObserver: AnyCancellable?

    /// Tests pass their own folders so they never touch the real caches.
    init(imagesDirectory: URL? = NotificationImages.defaultDirectory,
         glyphsDirectory: URL = DeviceStorage.standard.appGlyphsRoot,
         preferences: NotificationPreferences = .shared) {
        images = NotificationImages(directory: imagesDirectory)
        self.glyphsDirectory = glyphsDirectory
        self.preferences = preferences
        super.init()
        setupNotificationCategories()
        UNUserNotificationCenter.current().delegate = self
        // "Show phone notifications" can change while the phone is connected.
        settingsObserver = TrustStore.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applySyncSettings() }
    }

    private static let replyAction = "PAIRFOIL_REPLY_ACTION"
    private static let pairAcceptAction = "PAIRFOIL_PAIR_ACCEPT_ACTION"
    private static let pairRejectAction = "PAIRFOIL_PAIR_REJECT_ACTION"
    private static let copyCodeAction = "PAIRFOIL_COPY_CODE_ACTION"
    private static let markReadAction = "PAIRFOIL_MARK_READ_ACTION"
    private static let showHiddenAction = "PAIRFOIL_SHOW_HIDDEN_ACTION"
    private let preferences: NotificationPreferences

    private func setupNotificationCategories() {
        let reply = UNTextInputNotificationAction(identifier: Self.replyAction, title: String(localized: "Reply"), options: [],
                                                  textInputButtonTitle: String(localized: "Send"), textInputPlaceholder: String(localized: "Type a reply..."))
        let copyCode = UNNotificationAction(identifier: Self.copyCodeAction, title: String(localized: "Copy Code"), options: [])
        let markRead = UNNotificationAction(identifier: Self.markReadAction, title: String(localized: "Mark as Read"), options: [])
        // In front: it opens the window that sets it up.
        let showHidden = UNNotificationAction(identifier: Self.showHiddenAction, title: PhoneNotification.showHiddenTitle,
                                              options: [.foreground])
        func category(_ id: String, _ actions: [UNNotificationAction],
                      options: UNNotificationCategoryOptions = []) -> UNNotificationCategory {
            UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [], options: options)
        }
        // macOS shows a banner's action as a button only when it has one;
        // two or more fold under Options. So each phone notification gets
        // its one most useful action, and closing the banner dismisses it on
        // the phone (customDismissAction), as KDE Connect on Linux does.
        // Muting an app is in the window's Notifications page. Reply is
        // offered only where the phone offered it; typing into a field that
        // goes nowhere loses the text.
        UNUserNotificationCenter.current().setNotificationCategories([
            category(Self.plainCategory, [], options: .customDismissAction),
            category(Self.replyCategory, [reply], options: .customDismissAction),
            category(Self.codeCategory, [copyCode], options: .customDismissAction),
            // A code is what's wanted from a text that has one.
            category(Self.codeReplyCategory, [copyCode], options: .customDismissAction),
            // A text that can't be answered, such as a business's.
            category(Self.textCategory, [markRead], options: .customDismissAction),
            // Android hid what it says.
            category(Self.hiddenCategory, [showHidden], options: .customDismissAction),
            category("PAIRFOIL_PAIR_REQUEST_CATEGORY", [
                UNNotificationAction(identifier: Self.pairAcceptAction, title: String(localized: "Accept"), options: [.foreground]),
                UNNotificationAction(identifier: Self.pairRejectAction, title: String(localized: "Reject"), options: [.destructive])
            ]),
            category(TelephonyPlugin.callCategory, [
                UNNotificationAction(identifier: TelephonyPlugin.muteAction, title: String(localized: "Mute Ringer"), options: [])
            ]),
            category(SharePlugin.receivedCategory, [
                UNNotificationAction(identifier: SharePlugin.openAction, title: String(localized: "Open"), options: []),
                UNNotificationAction(identifier: SharePlugin.showInFinderAction, title: String(localized: "Show in Finder"), options: [])
            ])
        ])
    }

    /// The phone sends what it's showing one packet at a time and nothing
    /// after the last, and right after connecting it can be busy for a
    /// while: 20 s and 56 s seen, a dozing phone holding all its packets.
    /// So the list counts as loading until the notifications have come and
    /// then stopped for `loadingQuiet`, or for `loadingLimit` if none come.
    /// Only then are banners for anything else cleared.
    static let loadingLimit: TimeInterval = 60
    static let loadingQuiet: TimeInterval = 2
    /// How long a banner waits for its picture before showing without it.
    static let imageWait: TimeInterval = 1

    nonisolated static let plainCategory = "PAIRFOIL_NOTIFICATION_CATEGORY"
    nonisolated static let replyCategory = "PAIRFOIL_REPLY_CATEGORY"
    nonisolated static let codeCategory = "PAIRFOIL_CODE_CATEGORY"
    nonisolated static let codeReplyCategory = "PAIRFOIL_CODE_REPLY_CATEGORY"

    nonisolated static let textCategory = "PAIRFOIL_TEXT_CATEGORY"

    nonisolated static let hiddenCategory = "PAIRFOIL_HIDDEN_CATEGORY"

    /// `isText`: a text message whose conversation can be marked read.
    /// `isHidden`: Android hid the text, so there's nothing to reply to yet.
    nonisolated static func category(hasCode: Bool, hasReply: Bool, isText: Bool, isHidden: Bool = false) -> String {
        if isHidden, !hasCode { return hiddenCategory }
        return switch (hasCode, hasReply) {
        case (false, false): isText ? textCategory : plainCategory
        case (false, true): replyCategory
        case (true, false): codeCategory
        case (true, true): codeReplyCategory
        }
    }

    func onConnected(connection: DeviceConnection) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId,
              let paired = TrustStore.shared.pairedDevice(for: deviceId) else {
            return
        }
        // Kept even with mirroring off, so turning it on later works without
        // a reconnect.
        activeConnections[deviceId] = connection
        loadGlyphsIfNeeded(for: deviceId)
        if paired.isNotificationSyncEnabled {
            startSync(deviceId: deviceId, connection: connection)
            // Asked now rather than at launch: there's a phone whose
            // notifications it's for.
            Permissions.shared.askForNotificationsIfNeeded()
        }
    }

    /// The phone keeps showing what it showed; only the connection moves.
    /// Asking again would have it resend every notification and picture.
    func onConnectionReplaced(old: DeviceConnection, new: DeviceConnection) {
        guard let deviceId = new.peerDeviceInfo?.deviceId else { return }
        guard activeConnections[deviceId] != nil else {
            onConnected(connection: new)
            return
        }
        activeConnections[deviceId] = new
    }

    private func startSync(deviceId: String, connection: DeviceConnection) {
        syncingDevices.insert(deviceId)
        // Kept on purpose, though `request` is called deprecated: what KDE
        // deprecated is a phone asking a desktop for its notifications (KDE's
        // plugin warns "Maybe the paired client is very old?" on receiving
        // one). KDE Connect for Android still sends what it's already
        // showing only when asked this way (its NotificationsPlugin answers
        // `request: true` with every active notification, silent), nothing
        // replaces it, and KDE's desktop still sends it on every connect.
        // Without it, notifications already on the phone never appear here.
        connection.send(packet: NetworkPacket(
            type: PacketType.notificationRequest,
            body: ["request": true]
        ))
        // The phone answers with each notification as a packet of its own and
        // nothing after the last, so until the settle time is up the list
        // may still be filling: the menu says it's loading meanwhile.
        loading.insert(deviceId)
        scheduleLoadingEnd(deviceId: deviceId, connection: connection, after: Self.loadingLimit)
    }

    /// Which end of loading is the current one, per device: each packet
    /// that comes in while loading moves the end later.
    private var loadingGeneration: [String: Int] = [:]

    private func scheduleLoadingEnd(deviceId: String, connection: DeviceConnection, after delay: TimeInterval) {
        let generation = (loadingGeneration[deviceId] ?? 0) + 1
        loadingGeneration[deviceId] = generation
        let connectionId = ObjectIdentifier(connection)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.loadingGeneration[deviceId] == generation else { return }
            self.loading.remove(deviceId)
            // The phone answered with everything it is showing: a banner for
            // anything else was dismissed while we were apart.
            guard self.activeConnections[deviceId].map(ObjectIdentifier.init) == connectionId,
                  self.syncingDevices.contains(deviceId) else { return }
            self.removeDeliveredBanners(deviceId: deviceId, keepingListed: true)
        }
    }

    /// Follows "Show phone notifications" being switched while connected.
    private func applySyncSettings() {
        for (deviceId, connection) in activeConnections {
            let enabled = TrustStore.shared.pairedDevice(for: deviceId)?.isNotificationSyncEnabled == true
            if enabled, !syncingDevices.contains(deviceId) {
                startSync(deviceId: deviceId, connection: connection)
            } else if !enabled, syncingDevices.remove(deviceId) != nil {
                imageTracker.removeDevice(deviceId)
                deduper.removeDevice(deviceId)
                notifications[deviceId] = nil
                removeDeliveredBanners(deviceId: deviceId, keepingListed: false)
            }
        }
    }

    /// Takes this device's banners out of Notification Center: all of them,
    /// or only those the phone is no longer showing.
    private func removeDeliveredBanners(deviceId: String, keepingListed: Bool) {
        let prefix = Self.identifier(deviceId: deviceId, id: "")
        // @Sendable: UserNotifications calls this on its own queue, not the main actor.
        UNUserNotificationCenter.current().getDeliveredNotifications { @Sendable [weak self] delivered in
            let identifiers = delivered.map(\.request.identifier).filter { $0.hasPrefix(prefix) }
            guard !identifiers.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // Read here, not before the fetch, so one that arrived meanwhile is kept.
                let listed = keepingListed
                    ? Set((self.notifications[deviceId] ?? []).map { Self.identifier(deviceId: deviceId, id: $0.id) })
                    : []
                let stale = identifiers.filter { !listed.contains($0) }
                guard !stale.isEmpty else { return }
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: stale)
                PairfoilLog("[NotificationPlugin] Removed \(stale.count) banner(s) no longer on the phone")
            }
        }
    }

    func onDisconnected(connection: DeviceConnection) {
        if let deviceId = connection.peerDeviceInfo?.deviceId {
            if activeConnections[deviceId] === connection {
                activeConnections.removeValue(forKey: deviceId)
                syncingDevices.remove(deviceId)
                loading.remove(deviceId)
                imageTracker.removeDevice(deviceId)
                // The phone resends what it shows, copies included, when it's back.
                deduper.removeDevice(deviceId)
                // The artwork cache stays: after a reconnect the phone names
                // pictures it already sent by hash and doesn't send them again.
                // The phone re-sends everything it is still showing on reconnect.
                notifications[deviceId] = nil
            }
        }
    }

    /// The device was unpaired: its notifications, their banners, the
    /// pictures the phone sent and the apps' glyphs all go.
    func forget(deviceId: String) {
        activeConnections.removeValue(forKey: deviceId)
        syncingDevices.remove(deviceId)
        imageTracker.removeDevice(deviceId)
        deduper.removeDevice(deviceId)
        preferences.forget(deviceId: deviceId)
        if notifications[deviceId] != nil { notifications[deviceId] = nil }
        if appGlyphs[deviceId] != nil { appGlyphs[deviceId] = nil }
        images.removeDevice(deviceId)
        if let url = glyphFile(for: deviceId) {
            // After any save still queued, so it can't write the file back.
            Self.glyphQueue.sync { try? FileManager.default.removeItem(at: url) }
        }
    }

    // MARK: - Actions

    /// Whether the picture with this hash is already stored.
    func hasImage(deviceId: String, hash: String) -> Bool {
        images.image(deviceId: deviceId, hash: hash) != nil
    }

    /// Sends an inline reply for a notification that offered one.
    func reply(to notification: PhoneNotification, text: String) {
        guard let replyId = notification.replyId,
              let connection = activeConnections[notification.deviceId] else { return }
        sendReply(replyId: replyId, text: text, deviceId: notification.deviceId, over: connection)
    }

    private func sendReply(replyId: String, text: String, deviceId: String, over connection: DeviceConnection) {
        connection.send(packet: NetworkPacket(
            type: PacketType.notificationReply,
            body: ["requestReplyId": replyId, "message": text]
        ))
        PairfoilLog("[NotificationPlugin] Sent notification reply to \(deviceId)")
    }

    // MARK: - App glyphs

    private static let glyphQueue = DispatchQueue(label: "com.harshmandan.pairfoil.app-glyphs", qos: .utility)

    func glyphFile(for deviceId: String) -> URL? {
        // The ID comes from the peer; only a plain one names a file.
        guard !deviceId.isEmpty, deviceId.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { return nil }
        try? FileManager.default.createDirectory(at: glyphsDirectory, withIntermediateDirectories: true)
        return glyphsDirectory.appendingPathComponent(deviceId + ".plist")
    }

    /// Reads a device's saved glyphs the first time they're needed.
    private func loadGlyphsIfNeeded(for deviceId: String) {
        guard appGlyphs[deviceId] == nil else { return }
        appGlyphs[deviceId] = [:]
        guard let url = glyphFile(for: deviceId) else { return }
        Self.glyphQueue.async {
            guard let data = try? Data(contentsOf: url),
                  let saved = try? PropertyListDecoder().decode([String: Data].self, from: data) else { return }
            DispatchQueue.main.async {
                // Forgotten while the file was read: it stays forgotten.
                guard self.appGlyphs[deviceId] != nil else { return }
                // What arrived meanwhile is newer than what was saved.
                self.appGlyphs[deviceId] = saved.merging(self.appGlyphs[deviceId] ?? [:]) { _, new in new }
            }
        }
    }

    private func rememberGlyph(of item: PhoneNotification) {
        loadGlyphsIfNeeded(for: item.deviceId)
        guard item.imageIsGlyph, !item.isFromSystem, let glyph = item.imageData,
              appGlyphs[item.deviceId]?[item.glyphKey] != glyph else { return }
        appGlyphs[item.deviceId, default: [:]][item.glyphKey] = glyph
        guard let url = glyphFile(for: item.deviceId), let glyphs = appGlyphs[item.deviceId] else { return }
        Self.glyphQueue.async {
            if let data = try? PropertyListEncoder().encode(glyphs) { try? data.write(to: url, options: .atomic) }
        }
    }

    // MARK: - Muted apps

    /// Stops banners and sounds for this notification's app from this phone,
    /// and clears the banners it already left in Notification Center; its
    /// notifications stay in the list.
    func muteApp(of notification: PhoneNotification) {
        let key = notification.glyphKey, deviceId = notification.deviceId
        preferences.mute(key: key, name: notification.appName, deviceId: deviceId)
        let banners = (notifications[deviceId] ?? [])
            .filter { $0.glyphKey == key }
            .map { Self.identifier(deviceId: deviceId, id: $0.id) }
        if !banners.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: banners) }
        PairfoilLog("[NotificationPlugin] Muted \(notification.appName) on this Mac")
    }

    func unmuteApp(of notification: PhoneNotification) {
        preferences.unmute(key: notification.glyphKey, deviceId: notification.deviceId)
    }

    // MARK: - Filters

    /// Adds a word filter for the device and takes down the banners it
    /// catches that are still in Notification Center; the notifications
    /// themselves stay listed, marked Filtered.
    @discardableResult
    func addFilter(_ rule: NotificationFilterRule, deviceId: String) -> Bool {
        guard preferences.addFilter(rule, deviceId: deviceId) else { return false }
        let banners = (notifications[deviceId] ?? [])
            .filter(rule.matches)
            .map { Self.identifier(deviceId: deviceId, id: $0.id) }
        if !banners.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: banners) }
        PairfoilLog("[NotificationPlugin] Added a notification filter")
        return true
    }

    /// Presses one of the notification's own buttons on the phone.
    func perform(_ action: String, on notification: PhoneNotification) {
        guard let connection = activeConnections[notification.deviceId] else { return }
        connection.send(packet: NetworkPacket(
            type: PacketType.notificationAction,
            body: ["key": notification.id, "action": action]
        ))
        PairfoilLog("[NotificationPlugin] Sent notification action to \(notification.deviceId)")
    }

    /// Asks the phone to dismiss a notification; the phone confirms with a cancel packet.
    func dismiss(_ notification: PhoneNotification) {
        dismiss(id: notification.id, deviceId: notification.deviceId, over: activeConnections[notification.deviceId])
    }

    private func dismiss(id: String, deviceId: String, over connection: DeviceConnection?) {
        let copies = notifications[deviceId]?.first { $0.id == id }.map { deduper.takeCopies(of: $0) } ?? []
        for target in [id] + copies {
            connection?.send(packet: NetworkPacket(
                type: PacketType.notificationRequest,
                body: ["cancel": target]
            ))
        }
        removeLocally(id: id, deviceId: deviceId)
    }

    /// Puts a verification code on the clipboard.
    static func copyToPasteboard(_ code: String) {
        DispatchQueue.main.async {
            writeCode(code, to: .general)
        }
    }

    /// The nspasteboard.org markers for a one-time code. Concealed keeps it
    /// out of our own clipboard sync and of other devices; transient keeps
    /// clipboard-history apps from storing it.
    nonisolated static let oneTimeCodeMarkers: [NSPasteboard.PasteboardType] = [
        .init("org.nspasteboard.ConcealedType"),
        .init("org.nspasteboard.TransientType"),
    ]

    nonisolated static func writeCode(_ code: String, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.declareTypes([.string] + oneTimeCodeMarkers, owner: nil)
        pasteboard.setString(code, forType: .string)
        // The markers only need to be present; their content is ignored.
        for marker in oneTimeCodeMarkers {
            pasteboard.setData(Data(), forType: marker)
        }
    }

    private func removeLocally(id: String, deviceId: String) {
        imageTracker.remove(.init(deviceId: deviceId, notificationId: id))
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.identifier(deviceId: deviceId, id: id)])
        notifications[deviceId]?.removeAll { $0.id == id }
    }

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        guard packet.type == PacketType.notification else { return }

        guard let deviceId = connection.peerDeviceInfo?.deviceId,
              let paired = TrustStore.shared.pairedDevice(for: deviceId),
              paired.isNotificationSyncEnabled else {
            return
        }

        // The phone's answer is still coming in: loading ends once it stops.
        if loading.contains(deviceId) {
            scheduleLoadingEnd(deviceId: deviceId, connection: connection, after: Self.loadingQuiet)
        }

        let isCancel = packet.bool(for: "isCancel")
        guard let notifId = packet.string(for: "id") else { return }

        if isCancel {
            let listed = notifications[deviceId]?.first { $0.id == notifId }
            removeLocally(id: notifId, deviceId: deviceId)
            onNotificationRemoved?(deviceId, notifId)
            // A copy hidden behind it is still on the phone: listed now, quietly.
            if let standIn = deduper.removed(id: notifId, deviceId: deviceId, listedItem: listed) {
                listQuietly([standIn], deviceId: deviceId)
            }
            return
        }

        let item = Self.notification(from: packet, id: notifId, deviceId: deviceId,
                                     image: images.image(deviceId: deviceId, hash: packet.string(for: "payloadHash")))
        rememberGlyph(of: item)
        // Before the deduper, which may hide it: the chat still wants it.
        if let package = item.packageName, RCSNotifications.packages.contains(package) {
            onMessagingNotification?(item)
        }
        var list = notifications[deviceId] ?? []
        let previous = list.first { $0.id == notifId }
        let isUpdate = previous != nil
        // The phone marks an update that shouldn't alert again (a download's
        // progress, a timer) and the current notifications it sends on
        // request as silent. The deduper also quiets a repeat of the same
        // words, and hides a second copy of one already listed.
        let silent: Bool
        switch deduper.handle(item, previous: previous, listed: list, silent: packet.bool(for: "silent"), now: Date()) {
        case .hide:
            PairfoilLog("[NotificationPlugin] Skipped a copy of a notification from \(item.appName) already shown")
            return
        case .list(let alerts):
            // A muted app's notifications, and those a word filter catches,
            // are listed but never alert.
            silent = !alerts || preferences.isMuted(item) || preferences.isFiltered(item)
        }
        if item.isRedacted, previous?.isRedacted != true {
            preferences.noteHiddenNotification(deviceId, isNew: !packet.bool(for: "silent"))
        }
        list.removeAll { $0.id == notifId }
        list.insert(item, at: 0)
        list.sort { $0.date > $1.date }
        notifications[deviceId] = list
        // A copy hidden behind its old words may be a copy no more. An app
        // that posts everything twice updates the copy a moment later, so
        // that gets its chance first.
        if let previous, deduper.hasCopies(of: previous),
           NotificationDeduper.fingerprint(of: previous) != NotificationDeduper.fingerprint(of: item) {
            DispatchQueue.main.asyncAfter(deadline: .now() + NotificationDeduper.window) { [weak self] in
                guard let self, let listed = self.notifications[deviceId] else { return }
                self.listQuietly(self.deduper.takeStrays(deviceId: deviceId, listed: listed), deviceId: deviceId)
            }
        }

        let key = NotificationImageTracker.Key(deviceId: deviceId, notificationId: notifId)
        let suppressNativeDuplicate = NativeNotificationFilter.shouldSuppress(item)
        let waitForImage = !silent && !suppressNativeDuplicate && item.imageData == nil && Self.expectsImage(packet)
        let hash = packet.string(for: "payloadHash")

        // An update that doesn't alert still refreshes its banner, quietly.
        // One whose new words a filter catches loses the banner it had, as
        // adding the filter would have taken it down.
        if silent {
            let token = imageTracker.refresh(key, packetId: packet.id, hash: hash)
            // An alert still waiting for the picture needn't, once it's here.
            if item.imageData != nil { finishWaiting(key, token: token) }
            if isUpdate, preferences.isFiltered(item) {
                UNUserNotificationCenter.current().removeDeliveredNotifications(
                    withIdentifiers: [Self.identifier(deviceId: deviceId, id: notifId)])
            } else if isUpdate, !suppressNativeDuplicate {
                updateDeliveredBanner(item)
            }
            return
        }
        let token = imageTracker.begin(key, packetId: packet.id, hash: hash, waiting: waitForImage)
        // Keep mirrored WhatsApp items without duplicating native alerts.
        if suppressNativeDuplicate { return }

        if let code = item.code, UserDefaults.standard.bool(forKey: OneTimeCode.autoCopyKey) {
            Self.copyToPasteboard(code)
            PairfoilLog("[NotificationPlugin] Copied a verification code from \(item.appName)")
        }

        if waitForImage {
            // Never hold up an alert for a slow/broken image transfer. A late
            // image enriches the in-app list without posting a second banner.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.imageWait) { [weak self] in
                self?.finishWaiting(key, token: token)
            }
        } else {
            post(item)
        }
    }

    /// Lists notifications that were hidden as copies, with no banner.
    private func listQuietly(_ items: [PhoneNotification], deviceId: String) {
        guard !items.isEmpty else { return }
        notifications[deviceId] = ((notifications[deviceId] ?? []) + items).sorted { $0.date > $1.date }
    }

    /// What a notification packet says, as a notification: its chat lines,
    /// hidden text and any sign-in code worked out. `image` is its picture,
    /// when already stored.
    nonisolated static func notification(from packet: NetworkPacket, id notifId: String, deviceId: String, image: Data?) -> PhoneNotification {
        let appName = packet.string(for: "appName") ?? "Notification"
        let rawTitle = packet.string(for: "title") ?? ""
        var title = rawTitle
        var text = packet.string(for: "text") ?? (packet.string(for: "ticker") ?? "")
        // A chat sends its recent messages with their senders, as the
        // desktop app shows them: the chat's name as the title, then each
        // message under its sender.
        let groupName = packet.string(for: "groupName").flatMap { $0.isEmpty ? nil : $0 }
        let conversation = packet.objectArray(for: "conversation").compactMap { line -> PhoneNotification.ConversationLine? in
            guard let content = line["content"] as? String, !content.isEmpty else { return nil }
            return .init(sender: line["sender"] as? String ?? "", content: content)
        }
        if let first = conversation.first {
            title = groupName ?? (first.sender.isEmpty ? title : first.sender)
            text = Self.plainText(of: conversation, title: title)
        }
        let isRedacted = Self.isRedacted(text)
        let actions = packet.stringArray(for: "actions").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let replyId = packet.string(for: "requestReplyId").flatMap { $0.isEmpty ? nil : $0 }
        let timeMillis = packet.int64(for: "time")

        var item = PhoneNotification(
            id: notifId,
            deviceId: deviceId,
            appName: appName,
            title: title,
            text: text,
            date: timeMillis > 0 ? Date(timeIntervalSince1970: TimeInterval(timeMillis) / 1000) : Date(),
            replyId: replyId,
            isDismissable: packet.bool(for: "isClearable", default: true),
            // Hidden text has nothing to find, and a "Copy 123456" button
            // carries the code when the text doesn't.
            code: isRedacted ? OneTimeCode.find(inAction: actions) : (OneTimeCode.find(in: title + "\n" + text) ?? OneTimeCode.find(inAction: actions)),
            imageData: image,
            // The phone can send a button with no title; there's nothing to show for it.
            actions: actions
        )
        item.conversation = conversation
        item.groupName = groupName
        item.rawTitle = rawTitle
        item.isRedacted = isRedacted
        return item
    }

    nonisolated static func expectsImage(_ packet: NetworkPacket) -> Bool {
        guard let size = packet.payloadSize, size > 0, size <= NotificationImages.maximumPayloadSize else { return false }
        return packet.payloadPort != nil
    }

    func handlePayload(connection: DeviceConnection, packet: NetworkPacket, fileURL: URL) {
        guard packet.type == PacketType.notification,
              let deviceId = connection.peerDeviceInfo?.deviceId,
              activeConnections[deviceId] === connection,
              TrustStore.shared.pairedDevice(for: deviceId)?.isNotificationSyncEnabled == true,
              let id = packet.string(for: "id") else { return }
        let key = NotificationImageTracker.Key(deviceId: deviceId, notificationId: id)
        guard let token = imageTracker.token(for: key, packetId: packet.id, hash: packet.string(for: "payloadHash")) else { return }
        // The file is removed when this returns, so it's read here (it is
        // at most 1 MB). Decoding and re-encoding it happens off the main thread.
        guard let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= NotificationImages.maximumPayloadSize,
              let data = try? Data(contentsOf: fileURL) else {
            finishWaiting(key, token: token)
            return
        }
        let hash = packet.string(for: "payloadHash")
        let connectionId = ObjectIdentifier(connection)
        Self.imageQueue.async { [weak self] in
            let png = NotificationImages.normalized(data)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.activeConnections[deviceId].map(ObjectIdentifier.init) == connectionId else { return }
                if let png {
                    self.images.keep(png, deviceId: deviceId, hash: hash)
                    if let index = self.notifications[deviceId]?.firstIndex(where: { $0.id == id }) {
                        self.notifications[deviceId]?[index].imageData = png
                        if let item = self.notifications[deviceId]?[index] { self.rememberGlyph(of: item) }
                    }
                }
                self.finishWaiting(key, token: token)
            }
        }
    }

    private static let imageQueue = DispatchQueue(label: "com.harshmandan.pairfoil.notification-decode", qos: .userInitiated)

    func handlePayloadFailure(connection: DeviceConnection, packet: NetworkPacket, error: Error) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId,
              activeConnections[deviceId] === connection,
              let id = packet.string(for: "id") else { return }
        let key = NotificationImageTracker.Key(deviceId: deviceId, notificationId: id)
        if let token = imageTracker.token(for: key, packetId: packet.id) {
            finishWaiting(key, token: token)
        }
    }

    private func finishWaiting(_ key: NotificationImageTracker.Key, token: UUID) {
        guard imageTracker.takeWaiting(key, token: token),
              TrustStore.shared.pairedDevice(for: key.deviceId)?.isNotificationSyncEnabled == true,
              let item = notifications[key.deviceId]?.first(where: { $0.id == key.notificationId }) else { return }
        post(item)
    }

    // Device IDs scope both image revisions and Notification Center identifiers.
    nonisolated static func identifier(deviceId: String, id: String) -> String {
        "android:\(deviceId.utf8.count):\(deviceId)\(id)"
    }

    /// Replaces a banner still in Notification Center with the new text,
    /// without a sound or a new banner. One that was cleared stays cleared.
    private func updateDeliveredBanner(_ item: PhoneNotification) {
        let identifier = Self.identifier(deviceId: item.deviceId, id: item.id)
        // @Sendable: UserNotifications calls this on its own queue, not the main actor.
        UNUserNotificationCenter.current().getDeliveredNotifications { @Sendable [weak self] delivered in
            guard delivered.contains(where: { $0.request.identifier == identifier }) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let current = self.notifications[item.deviceId]?.first(where: { $0.id == item.id }) else { return }
                self.post(current, quietly: true)
            }
        }
    }

    private func post(_ item: PhoneNotification, quietly: Bool = false) {
        // Recheck after an image wait: WhatsApp may have launched meanwhile.
        // Also rechecked: the app may have been muted during an image wait.
        guard !NativeNotificationFilter.shouldSuppress(item), quietly || !preferences.isMuted(item),
              !preferences.isFiltered(item) else { return }
        // A Focus filter can hold back the banner; the in-app list keeps it.
        guard FocusNotificationFilter.allowsBanner(for: item) else { return }
        // Paused from the menu bar: the list keeps it, the banner waits.
        guard quietly || !PauseState.isPaused() else { return }
        let content = UNMutableNotificationContent()
        content.title = item.title.isEmpty ? item.appName : "\(item.appName): \(item.title)"
        content.body = item.shownText
        content.sound = quietly ? nil : NotificationPreferences.notificationSound(for: preferences.sound)
        if quietly { content.interruptionLevel = .passive }
        // A chat's banners stack together in Notification Center.
        content.threadIdentifier = "\(item.deviceId)|\(item.threadKey)"
        content.categoryIdentifier = Self.category(
            hasCode: item.code != nil, hasReply: item.replyId != nil,
            isText: SMSNotificationMatcher.isSMSApp(appName: item.appName, notificationId: item.id)
                && hasConversations?(item.deviceId) == true,
            isHidden: item.isRedacted)
        content.userInfo = [
            "deviceId": item.deviceId,
            "notifId": item.id,
            "appName": item.appName,
            "title": item.title,
            "text": item.text,
            "replyId": item.replyId ?? "",
            "code": item.code ?? "",
        ]
        if let code = item.code {
            content.subtitle = UserDefaults.standard.bool(forKey: OneTimeCode.autoCopyKey)
                ? String(localized: "Code \(code) copied")
                : String(localized: "Code \(code)")
        }

        // A photo as it is; an app's glyph or icon on the tile the menu bar
        // draws it on. Bare, a white glyph vanished on a light banner.
        let picture = item.imageData.flatMap { data in
            item.imageIsGlyph || NotificationImages.isIconOnClearBackground(data)
                ? NotificationImages.tiled(data, isGlyph: item.imageIsGlyph) : data
        }
        let prepared = picture.flatMap { NotificationImages.attachment($0) }
        if let prepared { content.attachments = [prepared.attachment] }

        let request = UNNotificationRequest(
            identifier: Self.identifier(deviceId: item.deviceId, id: item.id),
            content: content,
            trigger: nil
        )

        let key = NotificationImageTracker.Key(deviceId: item.deviceId, notificationId: item.id)
        let token = imageTracker.currentToken(for: key)
        Task { @MainActor [weak self] in
            // Keep the source until scheduling has finished: the system moves
            // the file when adding the request, not when creating the attachment.
            defer { prepared?.removeSource() }
            guard let self else { return }
            @MainActor func isStillWanted() -> Bool {
                self.imageTracker.currentToken(for: key) == token
                    && self.notifications[item.deviceId]?.contains(where: { $0.id == item.id }) == true
                    && TrustStore.shared.pairedDevice(for: item.deviceId)?.isNotificationSyncEnabled == true
                    && !NativeNotificationFilter.shouldSuppress(item)
                    && (quietly || !self.preferences.isMuted(item))
                    && !self.preferences.isFiltered(item)
            }
            guard isStillWanted() else { return }
            do {
                try await UNUserNotificationCenter.current().add(request)
                // A quiet update while this was being posted found no banner
                // to change, so it's made now.
                if !quietly, let current = self.notifications[item.deviceId]?.first(where: { $0.id == item.id }),
                   current.title != item.title || current.text != item.text || current.replyId != item.replyId {
                    self.post(current, quietly: true)
                }
            } catch {
                PairfoilLog("[NotificationPlugin] Failed to display notification: \(error)")
                guard prepared != nil, isStillWanted() else { return }
                // A rejected attachment must not suppress the text notification.
                content.attachments = []
                let fallback = UNNotificationRequest(identifier: request.identifier, content: content, trigger: nil)
                do {
                    try await UNUserNotificationCenter.current().add(fallback)
                } catch {
                    PairfoilLog("[NotificationPlugin] Text fallback failed: \(error)")
                }
            }
        }
    }

    // UNUserNotificationCenterDelegate
    //
    // UNUserNotificationCenter calls its delegate on its own callout queue,
    // not the main thread. `willPresent` touches no state, so it answers on
    // that queue. `didReceive` is the async variant: Swift's thunk runs it on
    // the main actor and calls the completion handler when it returns, so
    // the body needs no hops of its own.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.notification.request.content.categoryIdentifier == UpdateController.notificationCategory {
            UpdateController.shared.showWindow()
            return
        }

        if response.actionIdentifier == Self.pairAcceptAction {
            let info = response.notification.request.content.userInfo
            let deviceId = info["deviceId"] as? String ?? ""
            let fingerprint = info["fingerprint"] as? String
            PairfoilService.shared.acceptIncomingPairRequest(deviceId: deviceId, fingerprint: fingerprint)
            return
        } else if response.actionIdentifier == Self.pairRejectAction {
            PairfoilService.shared.rejectIncomingPairRequest()
            return
        }

        let userInfo = response.notification.request.content.userInfo
        if response.actionIdentifier == TelephonyPlugin.muteAction {
            if let deviceId = userInfo["deviceId"] as? String {
                TelephonyPlugin.muteRinger(deviceId: deviceId)
            }
            return
        }

        // A received file: Open opens it; Show in Finder, or a click on the
        // banner, shows it in Finder. Local, so it works once the phone has gone.
        if response.notification.request.content.categoryIdentifier == SharePlugin.receivedCategory {
            if response.actionIdentifier == SharePlugin.openAction {
                SharePlugin.openReceivedFiles(from: userInfo)
                return
            }
            if response.actionIdentifier == SharePlugin.showInFinderAction
                || response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                SharePlugin.showReceivedFiles(from: userInfo)
                return
            }
        }

        // Copying needs no connection: the code is in the notification.
        if response.actionIdentifier == Self.copyCodeAction {
            if let code = userInfo["code"] as? String, !code.isEmpty {
                Self.copyToPasteboard(code)
            }
            return
        }

        if response.actionIdentifier == Self.showHiddenAction {
            if let deviceId = userInfo["deviceId"] as? String { HiddenTextWindow.shared.show(deviceId: deviceId) }
            return
        }

        // Kept on this Mac, like the menu's Mark as Read, so it works once
        // the phone has gone.
        if response.actionIdentifier == Self.markReadAction {
            if let route = Self.messagesRoute(for: userInfo, body: response.notification.request.content.body),
               let deviceId = route.deviceId,
               let threadId = threadId(title: route.title, text: route.text, userInfo: userInfo, deviceId: deviceId) {
                if let device = PairfoilAppModel.shared.connectedDevices.first(where: { $0.id == deviceId }) {
                    device.markThreadRead(threadId)
                } else {
                    PairfoilService.shared.markThreadRead(threadId, on: deviceId)
                }
            }
            return
        }

        // Opening the Mac app is a local action, so it also works if the
        // phone has disconnected since this notification was delivered.
        if let id = userInfo["notifId"] as? String,
           let bundleIdentifier = NativeNotificationFilter.applicationForDefaultAction(
               response.actionIdentifier,
               appName: userInfo["appName"] as? String ?? "",
               notificationId: id
           ) {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
                PairfoilLog("[NotificationPlugin] Native WhatsApp is not installed")
                return
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            do {
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            } catch {
                PairfoilLog("[NotificationPlugin] Could not open native WhatsApp: \(error)")
            }
            return
        }

        // A text: open its conversation in Messages, or the list when it
        // can't be told which. Local, so it works once the phone has gone.
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let route = Self.messagesRoute(for: userInfo, body: response.notification.request.content.body) {
            let deviceId = route.deviceId ?? PairfoilAppModel.shared.primaryDevice?.id
            let threadId = deviceId.flatMap {
                threadId(title: route.title, text: route.text, userInfo: userInfo, deviceId: $0)
            }
            PairfoilAppModel.shared.openMessages(deviceId: deviceId, threadId: threadId)
            return
        }

        guard let deviceId = userInfo["deviceId"] as? String,
              let connection = activeConnections[deviceId] else {
            // The phone has gone since the banner was shown. A typed reply
            // must not vanish without a word.
            if response is UNTextInputNotificationResponse {
                Self.postReplyNotSent(appName: userInfo["appName"] as? String ?? "")
            }
            return
        }

        if let textResponse = response as? UNTextInputNotificationResponse,
           let replyId = userInfo["replyId"] as? String, !replyId.isEmpty {
            sendReply(replyId: replyId, text: textResponse.userText, deviceId: deviceId, over: connection)
        } else if response.actionIdentifier == UNNotificationDismissActionIdentifier,
                  let notifId = userInfo["notifId"] as? String {
            dismiss(id: notifId, deviceId: deviceId, over: connection)
            // Not the ID: apps put names and chats in it.
            PairfoilLog("[NotificationPlugin] Sent dismiss request to \(deviceId)")
        }
    }

    /// The Messages thread a text's notification is from, or nil when it
    /// can't be told which.
    private func threadId(title: String, text: String, userInfo: [AnyHashable: Any], deviceId: String) -> Int64? {
        let service = PairfoilService.shared
        return SMSNotificationMatcher.threadId(
            title: title, text: text,
            threads: Array((service.smsPlugin.conversations[deviceId] ?? [:]).values),
            contacts: service.contactsPlugin.books[deviceId] ?? ContactBook()
        ) ?? rcsThreadId(notificationId: userInfo["notifId"] as? String, deviceId: deviceId)
    }

    /// The Messages thread of an RCS chat this notification is from, while
    /// the phone still shows it: a group's name matches no SMS thread.
    private func rcsThreadId(notificationId: String?, deviceId: String) -> Int64? {
        guard let notificationId,
              let item = notifications[deviceId]?.first(where: { $0.id == notificationId }),
              let key = RCSNotifications.chatUpdate(from: item)?.key else { return nil }
        return PairfoilAppModel.shared.connectedDevices.first { $0.id == deviceId }?
            .smsThreads.first { $0.rcsChatKey == key }?.threadId
    }

    /// Who a text-message notification is from and what it says, or nil
    /// for any other notification. Both the phone's own notifications from
    /// a text-message app and the telephony plugin's "Message from" banner.
    nonisolated static func messagesRoute(for userInfo: [AnyHashable: Any], body: String)
        -> (deviceId: String?, title: String, text: String)? {
        let deviceId = (userInfo["deviceId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let text = userInfo["text"] as? String ?? body
        if userInfo[TelephonyPlugin.smsMarker] as? Bool == true {
            // The number finds the thread more surely than a contact's name.
            let number = (userInfo["phoneNumber"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            return (deviceId, number.isEmpty ? userInfo["contactName"] as? String ?? "" : number, text)
        }
        guard SMSNotificationMatcher.isSMSApp(appName: userInfo["appName"] as? String ?? "",
                                              notificationId: userInfo["notifId"] as? String ?? "") else { return nil }
        return (deviceId, userInfo["title"] as? String ?? "", text)
    }

    private static func postReplyNotSent(appName: String) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Reply Not Sent")
        content.body = appName.isEmpty
            ? String(localized: "The phone isn't connected. Reply again once it's back.")
            : String(localized: "The phone isn't connected. Reply in \(appName) once it's back.")
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "pairfoil-reply-not-sent", content: content, trigger: nil))
    }

    /// A chat as text for a banner: each message, with its sender's name
    /// before it when the sender changes. The first sender is the title.
    nonisolated static func plainText(of conversation: [PhoneNotification.ConversationLine], title: String) -> String {
        PhoneNotification.namingSenders(conversation, title: title)
            .map { line in line.name.map { "\($0): \(line.content)" } ?? line.content }
            .joined(separator: "\n")
    }

    /// Android 15 hides the content of notifications it thinks are
    /// sensitive (codes, mostly) from apps like KDE Connect.
    nonisolated static func isRedacted(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare("Sensitive notification content hidden") == .orderedSame
    }
}
