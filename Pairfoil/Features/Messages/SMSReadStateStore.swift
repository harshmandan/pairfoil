//
//  SMSReadStateStore.swift
//  Pairfoil
//
//  Which texts have been read on this Mac, kept across reconnects and
//  restarts. KDE Connect can't mark a text read on the phone: Android lets
//  only the default SMS app change its messages. So a conversation read
//  here is remembered here, as the newest message seen in it.
//

import Foundation

/// The newest message read in a thread: it and everything before it count
/// as read. Messages are ordered by time, then by the phone's ID for two
/// in the same millisecond.
nonisolated struct ThreadReadWatermark: Codable, Equatable, Sendable {
    var milliseconds: Int64
    var phoneId: Int64?

    init(milliseconds: Int64, phoneId: Int64? = nil) {
        self.milliseconds = milliseconds
        self.phoneId = phoneId
    }

    /// The watermark for having read every message in `messages`; nil when
    /// there are none.
    init?(newestOf messages: [SMSMessage]) {
        guard let newest = messages.max(by: Self.isEarlier) else { return nil }
        self.init(milliseconds: newest.milliseconds, phoneId: newest.phoneId)
    }

    /// Whether `message` was read here: it's this one or older.
    func covers(_ message: SMSMessage) -> Bool {
        if message.milliseconds != milliseconds { return message.milliseconds < milliseconds }
        // Same millisecond: by the phone's ID when both have one. Without
        // one, a watermark with no ID covers everything in its millisecond.
        if let id = message.phoneId, let phoneId { return id <= phoneId }
        return phoneId == nil
    }

    /// The later of two watermarks.
    func merged(with other: ThreadReadWatermark) -> ThreadReadWatermark {
        if other.milliseconds != milliseconds { return other.milliseconds > milliseconds ? other : self }
        let ids = [phoneId, other.phoneId].compactMap { $0 }
        return ThreadReadWatermark(milliseconds: milliseconds, phoneId: ids.max())
    }

    private static func isEarlier(_ lhs: SMSMessage, _ rhs: SMSMessage) -> Bool {
        if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds < rhs.milliseconds }
        return (lhs.phoneId ?? .min) < (rhs.phoneId ?? .min)
    }
}

/// Read watermarks by device, then thread, saved in the user defaults.
/// Thread IDs are only unique on one phone, as in SMSPlugin.
nonisolated final class SMSReadStateStore: @unchecked Sendable {
    static let shared = SMSReadStateStore()
    static let defaultsKey = "pairfoil_sms_read_watermarks"

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var watermarks: [String: [Int64: ThreadReadWatermark]]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.watermarks = Self.load(from: defaults)
    }

    func watermarks(for deviceId: String) -> [Int64: ThreadReadWatermark] {
        lock.withLock { watermarks[deviceId] ?? [:] }
    }

    func watermark(deviceId: String, threadId: Int64) -> ThreadReadWatermark? {
        lock.withLock { watermarks[deviceId]?[threadId] }
    }

    /// Marks everything in `messages` read. A watermark only moves forward:
    /// reading an older page doesn't make newer texts unread again.
    /// Returns whether anything changed.
    @discardableResult
    func markRead(deviceId: String, threadId: Int64, messages: [SMSMessage]) -> Bool {
        guard let newest = ThreadReadWatermark(newestOf: messages) else { return false }
        return lock.withLock {
            let existing = watermarks[deviceId]?[threadId]
            let updated = existing.map { $0.merged(with: newest) } ?? newest
            guard updated != existing else { return false }
            watermarks[deviceId, default: [:]][threadId] = updated
            save()
            return true
        }
    }

    func isRead(deviceId: String, message: SMSMessage) -> Bool {
        watermark(deviceId: deviceId, threadId: message.threadId)?.covers(message) ?? false
    }

    /// Forgets a device's watermarks, as when it's unpaired.
    func removeDevice(_ deviceId: String) {
        lock.withLock {
            guard watermarks.removeValue(forKey: deviceId) != nil else { return }
            save()
        }
    }

    // MARK: - Storage

    /// Called with the lock held. JSON keys are strings, so thread IDs are
    /// written as text.
    private func save() {
        let encodable = watermarks.mapValues { threads in
            Dictionary(uniqueKeysWithValues: threads.map { (String($0.key), $0.value) })
        }
        if let data = try? JSONEncoder().encode(encodable) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    private static func load(from defaults: UserDefaults) -> [String: [Int64: ThreadReadWatermark]] {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([String: [String: ThreadReadWatermark]].self, from: data)
        else { return [:] }
        return decoded.compactMapValues { threads in
            let byId = Dictionary(uniqueKeysWithValues: threads.compactMap { key, value in Int64(key).map { ($0, value) } })
            return byId.isEmpty ? nil : byId
        }
    }
}
