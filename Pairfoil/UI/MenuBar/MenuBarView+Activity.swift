//
//  MenuBarView+Activity.swift
//  Pairfoil
//
//  What's waiting on the phone: notifications, unread texts with their
//  quick replies, and a running transfer.
//

import SwiftUI

extension MenuBarView {
    /// Notifications, unread texts and a running transfer: the things you'd
    /// open the window to check.
    @ViewBuilder
    func activity(_ device: DeviceViewModel) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            MenuRow(title: "Notifications", systemImage: "bell",
                    detail: device.notifications.isEmpty ? "None" : "\(device.notifications.count)") {
                open(.notifications, on: device)
            }
            ForEach(device.notifications.prefix(3)) { item in
                PopoverNotificationRow(item: item) { open(.notifications, on: device) }
            }

            let unread = device.unreadMessageCount
            if unread > 0 {
                MenuRow(title: "Messages", systemImage: "message", detail: "\(unread) unread") {
                    open(.messages, on: device)
                }
                if showsUnreadMessages {
                    ForEach(device.recentUnreadThreads(limit: MenuBarMessages.limit)) { thread in
                        PopoverMessageRow(
                            preview: MenuBarMessages.preview(sender: device.title(for: thread), snippet: thread.snippet,
                                                             unreadCount: device.unreadCount(for: thread),
                                                             hidesPreviews: hidesMessagePreviews),
                            date: thread.lastDate,
                            isReplying: replyingThreadBinding(thread.threadId),
                            draft: draftBinding(device: device, threadId: thread.threadId),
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

            if let transfer = device.transfers.first(where: { $0.status == .transferring }) {
                Button { open(.files, on: device) } label: {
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
}
