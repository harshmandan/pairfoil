//
//  PopoverActivity.swift
//  Pairfoil
//
//  What's waiting on the phone: notifications, unread texts with their
//  quick replies, and a running transfer. Each is a view of its own, so a
//  transfer's progress redraws its row and not the texts' previews, which
//  look up contacts.
//

import SwiftUI

/// The Notifications row and the latest few.
struct PopoverNotifications: View {
    let device: DeviceViewModel
    let open: (DeviceSection) -> Void

    var body: some View {
        MenuRow(title: "Notifications", systemImage: "bell",
                detail: device.notifications.isEmpty ? "None" : "\(device.notifications.count)") {
            open(.notifications)
        }
        ForEach(device.notifications.prefix(3)) { item in
            PopoverNotificationRow(item: item) { open(.notifications) }
        }
    }
}

/// The Messages row while texts are unread, and when turned on in
/// Settings, the newest unread conversations with a reply field each.
struct PopoverUnreadMessages: View {
    let device: DeviceViewModel
    let appModel: PairfoilAppModel
    let open: (DeviceSection) -> Void
    let closePopover: () -> Void
    @AppStorage(MenuBarMessages.settingKey) private var showsUnreadMessages = false
    @AppStorage(MenuBarMessages.hidePreviewsKey) private var hidesMessagePreviews = false
    /// The conversation whose reply field is open, if any. Kept while the
    /// popover closes, since the popover itself is kept.
    @State private var replyingThreadId: Int64?

    var body: some View {
        let unread = device.unreadMessageCount
        if unread > 0 {
            MenuRow(title: "Messages", systemImage: "message", detail: "\(unread) unread") {
                open(.messages)
            }
            if showsUnreadMessages {
                ForEach(device.recentUnreadThreads(limit: MenuBarMessages.limit)) { thread in
                    PopoverMessageRow(
                        preview: MenuBarMessages.preview(sender: device.title(for: thread), snippet: thread.snippet,
                                                         unreadCount: device.unreadCount(for: thread),
                                                         hidesPreviews: hidesMessagePreviews),
                        date: thread.lastDate,
                        isReplying: replyingThreadBinding(thread.threadId),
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
        }
    }

    private func replyingThreadBinding(_ threadId: Int64) -> Binding<Bool> {
        Binding(get: { replyingThreadId == threadId },
                set: { replyingThreadId = $0 ? threadId : (replyingThreadId == threadId ? nil : replyingThreadId) })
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
            Button { open(.files) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Label {
                        Text(transfer.filename)
                    } icon: {
                        Image(systemName: transfer.direction == .incoming ? "arrow.down.circle" : "arrow.up.circle")
                            .frame(width: 20)
                    }
                    .lineLimit(1)
                    .truncationMode(.middle)
                    ProgressView(value: transfer.progress)
                        .controlSize(.small)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(transfer.filename), \(Int(transfer.progress * 100)) percent")
        }
    }
}
