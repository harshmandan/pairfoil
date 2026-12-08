//
//  PopoverActivity.swift
//  Pairfoil
//
//  What's waiting on the phone: notifications, unread texts with their
//  quick replies, and a running transfer, each a group under its own small
//  label. Each is a view of its own, so a transfer's progress redraws its
//  row and not the texts' previews, which look up contacts.
//

import SwiftUI

/// The latest few notifications, and the way to the rest.
struct PopoverNotifications: View {
    let device: DeviceViewModel
    let open: (DeviceSection) -> Void

    /// As many as a glance takes in; the window has the rest.
    private static let shown = 3

    var body: some View {
        let notifications = device.notifications
        PopoverSectionLabel(title: String(localized: "Notifications"),
                            detail: notifications.isEmpty ? nil : notifications.count.formatted())
        if notifications.isEmpty {
            MenuRow(title: String(localized: "No Notifications"), focusID: "notifications-none") { open(.notifications) }
        }
        ForEach(notifications.prefix(Self.shown)) { item in
            PopoverNotificationRow(item: item,
                                   glyph: item.isFromSystem && item.imageIsGlyph ? item.imageData : device.glyph(for: item)) {
                open(.notifications)
            }
        }
        if notifications.count > Self.shown {
            MenuRow(title: String(localized: "Show All Notifications…")) { open(.notifications) }
        }
    }
}

/// Unread texts: the count, and when turned on in Settings the newest
/// unread conversations with a reply field each.
struct PopoverUnreadMessages: View {
    let device: DeviceViewModel
    let appModel: PairfoilAppModel
    let open: (DeviceSection) -> Void
    let closePopover: () -> Void
    @AppStorage(MenuBarMessages.settingKey) private var showsUnreadMessages = true
    @AppStorage(MenuBarMessages.hidePreviewsKey) private var hidesMessagePreviews = false
    /// The conversation whose reply field is open, if any. Kept while the
    /// popover closes, since the popover itself is kept.
    @State private var replyingThreadId: Int64?

    var body: some View {
        let unread = device.unreadMessageCount
        if unread > 0 {
            PopoverSectionLabel(title: String(localized: "Messages"), detail: String(localized: "\(unread) unread"))
            if showsUnreadMessages {
                ForEach(device.recentUnreadThreads(limit: MenuBarMessages.limit)) { thread in
                    PopoverMessageRow(
                        preview: MenuBarMessages.preview(sender: device.title(for: thread), snippet: thread.snippet,
                                                         unreadCount: device.unreadCount(for: thread),
                                                         hidesPreviews: hidesMessagePreviews),
                        threadId: thread.threadId,
                        date: thread.lastDate,
                        isReplying: Binding($replyingThreadId, is: thread.threadId),
                        draft: draftBinding(threadId: thread.threadId),
                        open: {
                            closePopover()
                            appModel.openMessages(deviceId: device.id, threadId: thread.threadId)
                        },
                        send: {
                            if appModel.sendQuickReply(deviceId: device.id, threadId: thread.threadId) {
                                replyingThreadId = nil
                            }
                        }
                    )
                }
            }
            MenuRow(title: String(localized: "Open Messages…")) { open(.messages) }
        }
    }

    private func draftBinding(threadId: Int64) -> Binding<String> {
        Binding(get: { appModel.quickReplyDraft(deviceId: device.id, threadId: threadId) },
                set: { appModel.setQuickReplyDraft($0, deviceId: device.id, threadId: threadId) })
    }
}

/// The file on the move, with its progress: the one part of the popover
/// that changes many times a second.
struct PopoverTransferRow: View {
    let device: DeviceViewModel
    let open: (DeviceSection) -> Void

    var body: some View {
        if let transfer = device.activeTransfer {
            PopoverSectionLabel(title: String(localized: "Transfers"))
            VStack(alignment: .leading, spacing: 2) {
                MenuRow(title: transfer.filename,
                        subtitle: transfer.direction == .incoming
                            ? String(localized: "Receiving from \(device.name)")
                            : String(localized: "Sending to \(device.name)"),
                        icon: .round(transfer.direction == .incoming ? "arrow.down" : "arrow.up", isOn: true),
                        detail: (transfer.progress).formatted(.percent.precision(.fractionLength(0))),
                        focusID: "transfer") { open(.files) }
                ProgressView(value: transfer.progress)
                    .controlSize(.mini)
                    .padding(.leading, PopoverMetrics.textInset + PopoverMetrics.iconSize + 9)
                    .padding(.trailing, PopoverMetrics.textInset)
                    .padding(.bottom, 3)
                    .accessibilityHidden(true)
            }
        }
    }
}
