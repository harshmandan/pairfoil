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

/// The phones a section draws from: one on a phone's tab, every connected
/// one on the All tab, where each row carries its phone's chip.
struct PopoverScope {
    let devices: [DeviceViewModel]
    /// Each paired phone's place in `MenuBarFeed.palette`.
    let tints: [String: Int]
    let showsChips: Bool

    func tint(for device: DeviceViewModel) -> Color {
        MenuBarFeed.palette[tints[device.id] ?? 0]
    }

    func chip(for deviceId: String) -> PhoneChip.Info? {
        guard showsChips, let device = devices.first(where: { $0.id == deviceId }) else { return nil }
        return PhoneChip.Info(name: MenuBarFeed.shortName(device.name), systemImage: device.deviceType.systemImageName,
                              tint: tint(for: device))
    }

    func device(_ id: String) -> DeviceViewModel? {
        devices.first { $0.id == id }
    }
}

/// The newest texts and conversations, read or not, and the way to the rest.
struct PopoverMessagesSection: View {
    let scope: PopoverScope
    let appModel: PairfoilAppModel
    let open: (DeviceViewModel, DeviceSection) -> Void
    let closePopover: () -> Void
    @AppStorage(MenuBarMessages.settingKey) private var showsMessages = true
    @AppStorage(MenuBarMessages.hidePreviewsKey) private var hidesPreviews = false
    /// The conversation whose reply field is open, if any. Kept while the
    /// popover closes, since the popover itself is kept.
    @State private var replyingTo: String?

    var body: some View {
        let devices = scope.devices.filter { $0.isPluginEnabled(.sms) || $0.isPluginEnabled(.notifications) }
        let items = showsMessages ? MenuBarFeed.messages(on: devices, hidesPreviews: hidesPreviews) : []
        let unread = MenuBarFeed.unreadMessages(on: devices)
        if !items.isEmpty || unread > 0 {
            VStack(alignment: .leading, spacing: 0) {
                PopoverSectionHeader(String(localized: "Messages"),
                                     detail: unread > 0 ? String(localized: "\(unread) unread") : nil,
                                     link: String(localized: "Open Messages"),
                                     linkHelp: String(localized: "Open Messages in the Pairfoil window")) {
                    if let device = devices.first { open(device, .messages) }
                }
                ForEach(items) { item in
                    row(item)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ item: MenuBarFeed.MessageItem) -> some View {
        let chip = scope.chip(for: item.deviceId)
        if let threadId = item.threadId {
            PopoverMessageRow(
                item: item, chip: chip,
                isReplying: Binding($replyingTo, is: item.id),
                draft: Binding(get: { appModel.quickReplyDraft(deviceId: item.deviceId, threadId: threadId) },
                               set: { appModel.setQuickReplyDraft($0, deviceId: item.deviceId, threadId: threadId) }),
                open: {
                    closePopover()
                    appModel.openMessages(deviceId: item.deviceId, threadId: threadId)
                },
                send: {
                    if appModel.sendQuickReply(deviceId: item.deviceId, threadId: threadId) {
                        withAnimation(PopoverMessageRow.replyAnimation) { replyingTo = nil }
                    }
                })
        } else {
            PopoverMessageRow(item: item, chip: chip) {
                closePopover()
                appModel.openMessages(deviceId: item.deviceId)
            }
        }
    }
}

/// The latest notifications other than texts, with Clear.
struct PopoverNotificationsSection: View {
    let scope: PopoverScope
    let open: (DeviceViewModel, DeviceSection) -> Void
    /// The notification whose reply field is open, and what's typed in
    /// each; kept while the popover closes, since the popover is kept.
    @State private var replyingTo: String?
    @State private var drafts: [String: String] = [:]

    var body: some View {
        let devices = scope.devices.filter { $0.isPluginEnabled(.notifications) }
        let all = MenuBarFeed.notifications(on: devices)
        // Shown even when empty, so it's clear nothing is waiting rather
        // than that notifications aren't coming through.
        VStack(alignment: .leading, spacing: 0) {
                PopoverSectionHeader(String(localized: "Notifications"),
                                     detail: all.isEmpty ? nil : String(localized: "\(all.count) new"),
                                     link: all.contains(where: \.item.isDismissable) ? String(localized: "Clear") : nil,
                                     linkHelp: String(localized: "Dismiss these notifications on the phone")) {
                    for (device, item) in all where item.isDismissable { device.dismiss(item) }
                }
                ForEach(all.prefix(MenuBarFeed.rowsShown), id: \.item.id) { device, item in
                    let icon = device.icon(for: item)
                    PopoverNotificationRow(
                        item: item, glyph: icon.glyph, picture: icon.picture,
                        chip: scope.chip(for: device.id),
                        isReplying: item.replyId == nil ? nil : Binding($replyingTo, is: item.id),
                        draft: Binding(get: { drafts[item.id, default: ""] }, set: { drafts[item.id] = $0 }),
                        open: { open(device, .notifications) },
                        send: { text in
                            device.reply(to: item, text: text)
                            drafts[item.id] = nil
                            withAnimation(PopoverMessageRow.replyAnimation) { replyingTo = nil }
                        },
                        perform: { device.perform($0, on: item) },
                        dismiss: { device.dismiss(item) })
                }
                if all.isEmpty {
                    Text("You’re all caught up on your phone.")
                        .font(PopoverMetrics.statusFont)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, PopoverMetrics.textInset)
                        .padding(.vertical, 4)
                }
        }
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
                                     detail: transfer.progress.formatted(.percent.precision(.fractionLength(0))))
                PopoverRow(focusID: "transfer",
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
        }
    }
}
