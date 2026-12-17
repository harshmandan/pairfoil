//
//  PopoverActivity.swift
//  Pairfoil
//
//  What's waiting on the phones, each a section under its own title:
//  texts under Messages, everything else under Notifications (a text never
//  shows in both), and a running transfer. Each is a view of its own, so a
//  transfer's progress redraws its row and not the texts' previews, which
//  look up contacts.
//

import SwiftUI

/// The newest texts and conversations, read or not, and the way to the rest.
struct PopoverMessagesSection: View {
    let scope: PopoverScope
    let menu: MenuModel
    @AppStorage(MenuBarMessages.settingKey) private var showsMessages = true
    @AppStorage(MenuBarMessages.hidePreviewsKey) private var hidesPreviews = false

    var body: some View {
        let messages = menu.messages
        let content = messages.content(of: scope, showsItems: showsMessages, hidesPreviews: hidesPreviews)
        if !content.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                PopoverSectionHeader(MenuMessages.title,
                                     detail: content.unread > 0 ? content.unreadLabel : nil,
                                     detailDot: true,
                                     openTitle: { menu.openMessages(deviceId: content.devices.first?.id) },
                                     openHelp: MenuMessages.openHelp)
                ForEach(content.items) { item in
                    row(item, in: messages)
                        #if DEBUG
                        .modifier(DebugHoverHighlight(id: "message-\(item.id)", isFirst: item.id == content.items.first?.id))
                        #endif
                }
            }
            .modifier(PopoverSectionHover())
        }
    }

    private func row(_ item: MenuBarFeed.MessageItem, in messages: MenuMessages) -> some View {
        let device = scope.device(item.deviceId)
        return PopoverMessageRow(
            item: item, chip: scope.chip(for: item.deviceId),
            isReplying: messages.canReply(to: item) ? Binding(Bindable(messages).openItem, is: item.id) : nil,
            draft: messages.draft(for: item),
            open: { menu.openMessages(deviceId: item.deviceId, threadId: item.threadId) },
            send: { messages.send(to: item) },
            markRead: item.threadId.flatMap { threadId in device.map { device in { device.markThreadRead(threadId) } } },
            dismiss: { messages.dismiss(item, on: device) })
    }
}

/// The latest notifications other than texts, with Clear.
struct PopoverNotificationsSection: View {
    let scope: PopoverScope
    let menu: MenuModel

    var body: some View {
        let notifications = menu.notifications
        let content = notifications.content(of: scope, isPaused: PairfoilPause.shared.isPaused)
        VStack(alignment: .leading, spacing: 0) {
            PopoverSectionHeader(MenuNotifications.title,
                                 detail: content.all.isEmpty ? nil : content.countLabel,
                                 link: content.clearTitle,
                                 linkHelp: MenuNotifications.clearHelp,
                                 action: content.clear,
                                 openTitle: { if let device = content.devices.first { menu.open(.notifications, on: device) } },
                                 openHelp: MenuNotifications.openHelp)
            ForEach(content.shown, id: \.item.id) { device, item in
                row(item, on: device, in: notifications)
                    #if DEBUG
                    .modifier(DebugHoverHighlight(id: "notification-\(item.id)",
                                                  isFirst: item.id == content.shown.first?.item.id))
                    #endif
            }
            if let more = content.moreTitle {
                Button(more, action: notifications.showAll)
                    .buttonStyle(.link)
                    .font(PopoverMetrics.linkFont)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
            }
            // The glass menu's states, drawn without glass.
            MenuNotificationsStateCard(content: content)
                .padding(.top, 2)
        }
        .modifier(PopoverSectionHover())
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .pairfoilDebugShowAll)) { _ in notifications.showAll() }
        #endif
    }

    private func row(_ item: PhoneNotification, on device: DeviceViewModel,
                     in notifications: MenuNotifications) -> some View {
        let icon = device.icon(for: item)
        return PopoverNotificationRow(
            item: item, glyph: icon.glyph, picture: icon.picture,
            chip: scope.chip(for: device.id),
            isReplying: item.replyId == nil ? nil : Binding(Bindable(notifications).openItem, is: item.id),
            draft: notifications.draft(for: item),
            open: { menu.open(.notifications, on: device) },
            send: { notifications.send($0, to: item, on: device) },
            perform: { device.perform($0, on: item) },
            dismiss: { device.dismiss(item) })
    }
}

/// The file on the move, with its progress: the one part of the popover
/// that changes many times a second.
struct PopoverTransferSection: View {
    let device: DeviceViewModel
    let open: (DeviceSection) -> Void

    var body: some View {
        if let transfer = device.activeTransfer {
            VStack(alignment: .leading, spacing: 0) {
                PopoverSectionHeader(String(localized: "Transfers"),
                                     detail: transfer.progress.formatted(.percent.precision(.fractionLength(0))),
                                     link: String(localized: "Show All"),
                                     linkHelp: String(localized: "Open transfers in the Pairfoil window"),
                                     action: { open(.files) })
                // Named by its phone: with two phones sending, rows of one name
                // kept the arrow keys on the first.
                PopoverRow(focusID: "transfer-\(device.id)",
                           accessibilityLabel: transfer.filename,
                           accessibilityValue: transfer.progress.formatted(.percent.precision(.fractionLength(0)))) {
                    open(.files)
                } content: {
                    HStack(spacing: 10) {
                        Image(systemName: transfer.direction == .incoming ? "arrow.down" : "arrow.up")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: PopoverMetrics.iconSize, height: PopoverMetrics.iconSize)
                            .background(Circle().fill(.tint))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(transfer.filename)
                                .font(PopoverMetrics.titleFont)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            ProgressView(value: transfer.progress)
                                .controlSize(.mini)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            .modifier(PopoverSectionHover())
        }
    }
}

#if DEBUG
/// Draws the row as hovered while the debug hover is on; otherwise leaves
/// whatever highlight it inherits.
private struct DebugHoverHighlight: ViewModifier {
    let id: String
    let isFirst: Bool

    func body(content: Content) -> some View {
        if isFirst && DebugHover.shared.isOn {
            content.environment(\.forcedHighlight, id)
        } else {
            content
        }
    }
}
#endif
