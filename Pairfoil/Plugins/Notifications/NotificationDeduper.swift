//
//  NotificationDeduper.swift
//  Pairfoil
//
//  Some Android apps post the same notification twice under two IDs, or
//  cancel one and post it again at once, and KDE Connect forwards both
//  (KDE bug 529902). Here one with the same app, title and text as one
//  already listed, or one that alerted a few seconds ago, makes no second
//  banner or sound.
//

import Foundation

nonisolated struct NotificationDeduper: Sendable {
    /// How long after a banner the same words don't alert again. Long enough
    /// for an app's repost, short enough that a real repeat ("Are you
    /// there?" a minute later) still alerts.
    static let window: TimeInterval = 5

    enum Handling: Equatable {
        /// A copy of one already listed: neither listed nor shown. Kept
        /// aside, and listed if the one it copies goes first.
        case hide
        /// Listed; a banner and sound only when `alerts`.
        case list(alerts: Bool)
    }

    /// When each app+title+text last alerted, by device.
    private var alerted: [String: [String: Date]] = [:]
    /// Hidden copies by device, then by their own ID.
    private var hidden: [String: [String: PhoneNotification]] = [:]

    /// What it's compared by: the app (its package where known, so two
    /// apps of the same name stay apart), the title and the text.
    static func fingerprint(of item: PhoneNotification) -> String {
        [item.glyphKey, item.title, item.text]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: "\u{1F}")
    }

    /// How to treat a notification the phone just sent. `previous` is the
    /// listed one with its ID, for an update; `listed` is everything listed
    /// for its device before it. `silent` is the phone's own flag.
    mutating func handle(_ item: PhoneNotification, previous: PhoneNotification?, listed: [PhoneNotification],
                         silent: Bool, now: Date) -> Handling {
        let device = item.deviceId
        let print = Self.fingerprint(of: item)
        alerted[device] = alerted[device]?.filter { now.timeIntervalSince($0.value) < Self.window }

        let copiesAnother = listed.contains { $0.id != item.id && Self.fingerprint(of: $0) == print }
        // Only a new one is hidden. One already listed that now reads like
        // another stays listed, so it never vanishes mid-update; it just
        // doesn't alert.
        if copiesAnother, previous == nil {
            hidden[device, default: [:]][item.id] = item
            return .hide
        }
        // No longer a copy (its words changed, or the other went).
        hidden[device]?[item.id] = nil
        if copiesAnother { return .list(alerts: false) }

        // An update the phone wants to alert, with nothing new to say.
        if let previous, Self.fingerprint(of: previous) == print { return .list(alerts: false) }
        if silent { return .list(alerts: false) }
        if let last = alerted[device]?[print], now.timeIntervalSince(last) < Self.window {
            return .list(alerts: false)
        }
        alerted[device, default: [:]][print] = now
        return .list(alerts: true)
    }

    /// The phone dropped a notification. If it was listed and a hidden copy
    /// of it is still on the phone, that copy is returned, to be listed in
    /// its place without a banner, so it isn't lost.
    mutating func removed(id: String, deviceId: String, listedItem: PhoneNotification?) -> PhoneNotification? {
        hidden[deviceId]?[id] = nil
        guard let listedItem else { return nil }
        let print = Self.fingerprint(of: listedItem)
        guard let standIn = hidden[deviceId]?.values.filter({ Self.fingerprint(of: $0) == print })
            .max(by: { $0.date < $1.date }) else { return nil }
        hidden[deviceId]?[standIn.id] = nil
        return standIn
    }

    /// Forgets the hidden copies of a notification and returns their IDs:
    /// dismissing it on the Mac dismisses them on the phone as well, or the
    /// first copy would take its place straight away.
    mutating func takeCopies(of item: PhoneNotification) -> [String] {
        let print = Self.fingerprint(of: item)
        let ids = (hidden[item.deviceId] ?? [:]).values.filter { Self.fingerprint(of: $0) == print }.map(\.id)
        for id in ids { hidden[item.deviceId]?[id] = nil }
        return ids.sorted()
    }

    func hasCopies(of item: PhoneNotification) -> Bool {
        let print = Self.fingerprint(of: item)
        return hidden[item.deviceId]?.values.contains { Self.fingerprint(of: $0) == print } ?? false
    }

    /// Takes out the hidden ones that nothing listed says any more, because
    /// what they copied has changed its words: they're to be listed, or
    /// they'd never be seen. Of several the same, the newest; the others
    /// stay hidden as its copies.
    mutating func takeStrays(deviceId: String, listed: [PhoneNotification]) -> [PhoneNotification] {
        var shown = Set(listed.map(Self.fingerprint))
        var strays: [PhoneNotification] = []
        for item in (hidden[deviceId] ?? [:]).values.sorted(by: { ($0.date, $0.id) > ($1.date, $1.id) })
        where shown.insert(Self.fingerprint(of: item)).inserted {
            hidden[deviceId]?[item.id] = nil
            strays.append(item)
        }
        return strays
    }

    mutating func removeDevice(_ deviceId: String) {
        alerted[deviceId] = nil
        hidden[deviceId] = nil
    }

    /// Whether this ID is a hidden copy, for tests and logs.
    func isHidden(id: String, deviceId: String) -> Bool {
        hidden[deviceId]?[id] != nil
    }
}
