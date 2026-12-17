//
//  RCSChatStore.swift
//  Pairfoil
//
//  The RCS chats rebuilt from notifications, per device, while the device's
//  "Show RCS chats from notifications" is on. Kept in a file per device so
//  they outlive a restart: the phone can't resend them. Private messages,
//  so the file is the user's alone (0600) and left out of backups, and it
//  goes when the setting is turned off or the device is unpaired.
//

import Foundation

final class RCSChatStore {
    /// The most chats kept per device; the ones quiet longest go first.
    static let chatsPerDevice = 200

    /// Ends with the device ID, so unpairing removes it with the device's
    /// other settings (PairfoilService.removeStoredDefaults).
    nonisolated static func enabledKey(_ deviceId: String) -> String { "pairfoil_rcs_chats_\(deviceId)" }

    private let root: URL
    private let defaults: UserDefaults
    /// Told whenever a device's chats change.
    var onChange: ((String) -> Void)?

    private var chats: [String: [String: RCSChat]] = [:]
    /// Devices whose file has been read (or is being read).
    private var loaded: Set<String> = []
    /// Updates that came while the device's file was still being read,
    /// applied once it's in so they build on the saved chats.
    private var waiting: [String: [RCSChatUpdate]] = [:]

    nonisolated private static let queue = DispatchQueue(label: "com.harshmandan.pairfoil.rcs-chats", qos: .utility)

    init(root: URL, defaults: UserDefaults) {
        self.root = root
        self.defaults = defaults
    }

    // MARK: - Setting

    func isEnabled(_ deviceId: String) -> Bool {
        defaults.bool(forKey: Self.enabledKey(deviceId))
    }

    /// Turning it off erases what was kept: the chats were only ever a
    /// copy of what the phone showed, and off means not keeping them.
    func setEnabled(_ enabled: Bool, deviceId: String) {
        guard enabled != isEnabled(deviceId) else { return }
        if enabled {
            defaults.set(true, forKey: Self.enabledKey(deviceId))
        } else {
            defaults.removeObject(forKey: Self.enabledKey(deviceId))
            erase(deviceId)
        }
        onChange?(deviceId)
    }

    // MARK: - Reading

    /// The device's chats, newest first; empty while the setting is off.
    func chats(for deviceId: String) -> [RCSChat] {
        guard isEnabled(deviceId) else { return [] }
        loadIfNeeded(deviceId)
        return (chats[deviceId] ?? [:]).values.sorted { $0.lastDate > $1.lastDate }
    }

    func chat(_ key: String, deviceId: String) -> RCSChat? {
        chats[deviceId]?[key]
    }

    // MARK: - Changes

    /// A messaging notification arrived or changed. Returns whether a chat changed.
    @discardableResult
    func apply(_ update: RCSChatUpdate, deviceId: String, now: Date = .now) -> Bool {
        guard isEnabled(deviceId) else { return false }
        loadIfNeeded(deviceId)
        if waiting[deviceId] != nil {
            waiting[deviceId]?.append(update)
            return false
        }
        let existing = chats[deviceId]?[update.key]
        let updated = RCSNotifications.applying(update, to: existing, now: now)
        guard updated != existing else { return false }
        store(updated, deviceId: deviceId)
        return true
    }

    /// A reply sent from here, shown until the phone's own copy replaces it.
    func noteSent(_ text: String, chatKey: String, deviceId: String) {
        guard let chat = chats[deviceId]?[chatKey] else { return }
        store(RCSNotifications.sending(text, in: chat), deviceId: deviceId)
    }

    /// Everything in the chat counts as read.
    func markRead(_ chatKey: String, deviceId: String) {
        guard var chat = chats[deviceId]?[chatKey], chat.messages.contains(where: { !$0.read }) else { return }
        for index in chat.messages.indices { chat.messages[index].read = true }
        store(chat, deviceId: deviceId)
    }

    /// The phone stopped showing a chat's notification: read or dismissed
    /// there, so what it showed was seen. Remembered, so the same words in
    /// a later notification count as a new message.
    func notificationRemoved(_ notificationId: String, deviceId: String, now: Date = .now) {
        guard var chat = chats[deviceId]?.values.first(where: { $0.notificationId == notificationId }),
              chat.removedAt == nil else { return }
        let hadUnread = chat.messages.contains { !$0.read }
        chat.removedAt = now
        for index in chat.messages.indices { chat.messages[index].read = true }
        // Nothing shown changed unless something was unread.
        store(chat, deviceId: deviceId, isShown: hadUnread)
    }

    /// Takes out recent messages the SMS store turned out to have: the
    /// text usually lands there a moment after its notification. Only the
    /// last few minutes are looked at; older copies were caught then. This
    /// can't be undone, so a text from someone else never counts, and
    /// neither does a picture, which only its time could match.
    func dropSMSCopies(deviceId: String, threads: some Collection<SMSConversation>,
                       contacts: @autoclosure () -> ContactBook, now: Date = .now) {
        guard let deviceChats = chats[deviceId], !deviceChats.isEmpty else { return }
        let since = now.addingTimeInterval(-RCSNotifications.matchWindow * 5)
        guard deviceChats.values.contains(where: { $0.lastDate >= since }) else { return }
        let index = RCSThreads.SMSIndex(threads, since: since.addingTimeInterval(-RCSNotifications.matchWindow))
        let contacts = contacts()
        let people = SMSNotificationMatcher.Index(threads.filter { !$0.isGroup }, contacts: contacts)
        for chat in deviceChats.values where chat.lastDate >= since {
            let threadId = RCSThreads.smsThreadId(for: chat, among: people)
            var kept = chat
            kept.messages.removeAll {
                $0.date >= since && index.holdsText(of: $0, in: chat, threadId: threadId, contacts: contacts)
            }
            if kept.messages.count != chat.messages.count { store(kept, deviceId: deviceId) }
        }
    }

    /// Unpaired: the chats and their file go.
    func forget(deviceId: String) {
        erase(deviceId)
    }

    // MARK: - Storage

    /// `isShown` is false when only what's kept changed, not what's shown.
    private func store(_ chat: RCSChat, deviceId: String, isShown: Bool = true) {
        var deviceChats = chats[deviceId] ?? [:]
        deviceChats[chat.key] = chat
        if deviceChats.count > Self.chatsPerDevice {
            let quietest = deviceChats.values.sorted { $0.lastDate > $1.lastDate }.dropFirst(Self.chatsPerDevice)
            for old in quietest { deviceChats[old.key] = nil }
        }
        chats[deviceId] = deviceChats
        save(deviceId)
        if isShown { onChange?(deviceId) }
    }

    private func erase(_ deviceId: String) {
        chats[deviceId] = nil
        loaded.remove(deviceId)
        waiting[deviceId] = nil
        guard let url = file(for: deviceId) else { return }
        // After any write still queued, so it can't put the file back.
        Self.queue.sync { try? FileManager.default.removeItem(at: url) }
    }

    func file(for deviceId: String) -> URL? {
        let name = DeviceStorage.folderName(for: deviceId)
        guard !name.isEmpty else { return nil }
        return root.appendingPathComponent(name + ".json")
    }

    private func save(_ deviceId: String) {
        guard let url = file(for: deviceId) else { return }
        let snapshot = Array((chats[deviceId] ?? [:]).values)
        let root = root
        Self.queue.async { Self.write(snapshot, to: url, root: root) }
    }

    nonisolated private static func write(_ chats: [RCSChat], to url: URL, root: URL) {
        guard let data = try? JSONEncoder().encode(chats) else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        // Readable by this user only, and not copied to Time Machine or
        // iCloud: it holds other people's messages.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var target = url
        try? target.setResourceValues(excluded)
    }

    /// Reads a device's file the first time its chats are needed, off the
    /// main thread.
    private func loadIfNeeded(_ deviceId: String) {
        guard loaded.insert(deviceId).inserted, let url = file(for: deviceId) else { return }
        waiting[deviceId] = []
        Self.queue.async {
            let saved = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([RCSChat].self, from: $0) } ?? []
            DispatchQueue.main.async { [weak self] in
                // Turned off or forgotten while the file was read.
                guard let self, self.loaded.contains(deviceId), let updates = self.waiting.removeValue(forKey: deviceId),
                      self.isEnabled(deviceId) else { return }
                var deviceChats = Dictionary(saved.map { ($0.key, $0) }, uniquingKeysWith: { $1 })
                for (key, chat) in self.chats[deviceId] ?? [:] { deviceChats[key] = chat }
                self.chats[deviceId] = deviceChats
                if updates.isEmpty {
                    if !saved.isEmpty { self.onChange?(deviceId) }
                } else {
                    for update in updates { self.apply(update, deviceId: deviceId) }
                }
            }
        }
    }

    /// Starts reading the device's file, so it's in before the phone's
    /// notifications are.
    func preload(_ deviceId: String) {
        if isEnabled(deviceId) { loadIfNeeded(deviceId) }
    }

    /// Tests wait for the reads and writes queued so far.
    nonisolated static func waitForDisk() {
        queue.sync {}
    }
}
