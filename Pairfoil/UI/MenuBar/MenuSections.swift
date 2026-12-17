//
//  MenuSections.swift
//  Pairfoil
//
//  What Messages and Notifications do in either menu style: what they list,
//  which row is open, replying, dismissing and their words. The styles draw
//  the rows their own way.
//

import Observation
import SwiftUI

/// Opening a reply, taking a row off, showing the rest. Short, as macOS
/// opens a banner's reply. Reduce Motion turns it off.
enum MenuAnimation {
    static let rows = Animation.smooth(duration: 0.25)
}

/// The newest texts and conversations, read or not.
@MainActor @Observable
final class MenuMessages {
    struct Content {
        let devices: [DeviceViewModel]
        let items: [MenuBarFeed.MessageItem]
        let unread: Int
        var isEmpty: Bool { items.isEmpty && unread == 0 }
        var unreadLabel: String { String(localized: "\(unread) unread") }
    }

    static let title = String(localized: "Messages")
    static let openHelp = String(localized: "Open Messages in the Pairfoil window")

    @ObservationIgnored private let appModel: PairfoilAppModel
    /// The text whose reply is open (classic) or whose card is expanded
    /// (glass), if any.
    var openItem: String?
    /// Texts put away with ×, by conversation and time: a newer text in the
    /// same conversation shows again.
    private var hidden = Set<String>()

    init(appModel: PairfoilAppModel) { self.appModel = appModel }

    /// `showsItems` off lists none, and leaves only the unread count.
    func content(of scope: PopoverScope, showsItems: Bool, hidesPreviews: Bool) -> Content {
        let devices = scope.devices.filter { $0.isPluginEnabled(.sms) || $0.isPluginEnabled(.notifications) }
        let items = showsItems ? MenuBarFeed.messages(on: devices, hidesPreviews: hidesPreviews) : []
        return Content(devices: devices, items: items.filter { !hidden.contains(Self.hiddenKey($0)) },
                       unread: MenuBarFeed.unreadMessages(on: devices))
    }

    private static func hiddenKey(_ item: MenuBarFeed.MessageItem) -> String {
        "\(item.id)@\(item.date.timeIntervalSinceReferenceDate)"
    }

    /// The conversation a reply goes to. Nil for a text known only by its
    /// notification, and for a business's sender ID, which takes no replies.
    private func replyThread(_ item: MenuBarFeed.MessageItem) -> Int64? { item.isSenderID ? nil : item.threadId }

    func canReply(to item: MenuBarFeed.MessageItem) -> Bool { replyThread(item) != nil }

    /// What's typed in reply, kept while the menu closes and opens again.
    func draft(for item: MenuBarFeed.MessageItem) -> Binding<String>? {
        guard let threadId = replyThread(item) else { return nil }
        let appModel = appModel
        return Binding(get: { appModel.quickReplyDraft(deviceId: item.deviceId, threadId: threadId) },
                       set: { appModel.setQuickReplyDraft($0, deviceId: item.deviceId, threadId: threadId) })
    }

    /// Sends the draft, which the app model keeps, and closes the reply.
    func send(to item: MenuBarFeed.MessageItem) {
        guard let threadId = replyThread(item),
              appModel.sendQuickReply(deviceId: item.deviceId, threadId: threadId) else { return }
        withAnimation(MenuAnimation.rows) { openItem = nil }
    }

    /// Copy for a code, Reply, and Mark as Read for any unread text, a
    /// code's too.
    func actions(for item: MenuBarFeed.MessageItem, on device: DeviceViewModel?) -> [GlassCardAction] {
        var actions: [GlassCardAction] = []
        if let code = item.code { actions.append(.copy(code)) }
        if canReply(to: item) { actions.append(.reply()) }
        if item.isUnread, let threadId = item.threadId, let device {
            actions.append(GlassCardAction(title: String(localized: "Mark as Read"),
                                           kind: .perform { device.markThreadRead(threadId) }))
        }
        return actions
    }

    /// The ×, which every text has: marks it read, clears it on the phone,
    /// and takes it off the menu until another comes.
    func dismiss(_ item: MenuBarFeed.MessageItem, on device: DeviceViewModel?) {
        if let device {
            for note in GlassMenuFeed.textNotifications(for: item, on: device) { device.dismiss(note) }
            if item.isUnread, let threadId = item.threadId { device.markThreadRead(threadId) }
        }
        withAnimation(MenuAnimation.rows) { _ = hidden.insert(Self.hiddenKey(item)) }
    }

    /// Each opening starts with replies closed; what was typed stays.
    func startFresh() {
        if openItem != nil { openItem = nil }
    }
}

/// Everything but texts.
@MainActor @Observable
final class MenuNotifications {
    struct Content {
        let devices: [DeviceViewModel]
        let all: [(device: DeviceViewModel, item: PhoneNotification)]
        let shown: [(device: DeviceViewModel, item: PhoneNotification)]
        let state: NotificationListState

        var countLabel: String { String(localized: "\(all.count) new") }
        /// Clear All, when there's one the phone lets go of.
        var clearTitle: String? { all.contains(where: \.item.isDismissable) ? String(localized: "Clear All") : nil }

        /// "2 more notifications"; nil when they all show.
        var moreTitle: String? {
            let more = all.count - shown.count
            guard more > 0 else { return nil }
            return more == 1 ? String(localized: "1 more notification") : String(localized: "\(more) more notifications")
        }

        @MainActor func clear() {
            for (device, item) in all where item.isDismissable { device.dismiss(item) }
        }
    }

    static let title = String(localized: "Notifications")
    static let clearHelp = String(localized: "Dismiss these notifications on the phone")
    static let openHelp = String(localized: "Open notifications in the Pairfoil window")

    /// The notification whose reply is open (classic) or whose card is
    /// expanded (glass), if any.
    var openItem: String?
    /// Every notification, not just the first few, until the menu closes.
    private(set) var showsAll = false
    private var drafts: [String: String] = [:]

    func content(of scope: PopoverScope, isPaused: Bool) -> Content {
        let devices = scope.devices.filter { $0.isPluginEnabled(.notifications) }
        let all = MenuBarFeed.notifications(on: devices)
        return Content(devices: devices, all: all, shown: showsAll ? all : Array(all.prefix(MenuBarFeed.rowsShown)),
                       state: .of(count: all.count, isLoading: devices.contains(where: \.isLoadingNotifications),
                                  isPaused: isPaused))
    }

    /// As Notification Center's: the rest, a click away.
    func showAll() {
        withAnimation(MenuAnimation.rows) { showsAll = true }
    }

    func draft(for item: PhoneNotification) -> Binding<String> {
        Binding(get: { self.drafts[item.id, default: ""] },
                set: { self.drafts[item.id] = $0.isEmpty ? nil : $0 })
    }

    func send(_ text: String, to item: PhoneNotification, on device: DeviceViewModel) {
        device.reply(to: item, text: text)
        drafts[item.id] = nil
        withAnimation(MenuAnimation.rows) { openItem = nil }
    }

    /// Each opening starts with replies closed and the first few rows; what
    /// was typed stays.
    func startFresh() {
        if openItem != nil { openItem = nil }
        if showsAll { showsAll = false }
    }
}

/// In place of the rows: loading, or nothing there. Shown even when empty,
/// so it's clear nothing is waiting rather than that notifications aren't
/// coming through. Nothing while there are rows, or the paused banner.
struct MenuNotificationsStateCard: View {
    let content: MenuNotifications.Content

    /// The phone's name, with only one to name.
    private var phone: String? { content.devices.count == 1 ? content.devices[0].name : nil }

    var body: some View {
        switch content.state {
        case .loading:
            // Asked for, not all in yet: the protocol sends no "that's all".
            GlassStateCard(title: String(localized: "Loading notifications…"),
                           detail: phone.map { String(localized: "Getting what's on \($0).") }
                               ?? String(localized: "Getting what's on your phones."),
                           isPlainInClassic: true) {
                ProgressView().controlSize(.small)
            }
        case .empty:
            GlassStateCard(title: String(localized: "No new notifications"),
                           detail: phone.map { String(localized: "Notifications from \($0) show up here.") }
                               ?? String(localized: "Notifications from your phones show up here.")) {
                GlassEmptyStackIcon()
            }
        case .list, .paused:
            EmptyView()
        }
    }
}
