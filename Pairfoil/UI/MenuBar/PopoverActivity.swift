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
    /// Texts put away with ×, as the glass menu's: a newer text in the same
    /// conversation shows again.
    @State private var hidden = Set<String>()
    @Environment(\.glassMenuOpenings) private var openings

    var body: some View {
        content
            // Each opening starts with replies closed; what was typed stays.
            .onChange(of: openings) { replyingTo = nil }
    }

    @ViewBuilder private var content: some View {
        let devices = scope.devices.filter { $0.isPluginEnabled(.sms) || $0.isPluginEnabled(.notifications) }
        let items = (showsMessages ? MenuBarFeed.messages(on: devices, hidesPreviews: hidesPreviews) : [])
            .filter { !hidden.contains(GlassMessagesSection.hiddenKey($0)) }
        let unread = MenuBarFeed.unreadMessages(on: devices)
        if !items.isEmpty || unread > 0 {
            VStack(alignment: .leading, spacing: 0) {
                PopoverSectionHeader(String(localized: "Messages"),
                                     detail: unread > 0 ? String(localized: "\(unread) unread") : nil,
                                     detailDot: true,
                                     openTitle: {
                                         closePopover()
                                         appModel.openMessages(deviceId: devices.first?.id)
                                     },
                                     openHelp: String(localized: "Open Messages in the Pairfoil window"))
                ForEach(items) { item in
                    row(item)
                        #if DEBUG
                        .modifier(DebugHoverHighlight(id: "message-\(item.id)", isFirst: item.id == items.first?.id))
                        #endif
                }
            }
            .modifier(PopoverSectionHover())
        }
    }

    @ViewBuilder
    private func row(_ item: MenuBarFeed.MessageItem) -> some View {
        let chip = scope.chip(for: item.deviceId)
        let device = scope.device(item.deviceId)
        // The text's notifications on the phone: what × clears.
        let notes = device.map { GlassMenuFeed.textNotifications(for: item, on: $0) } ?? []
        let markRead: (() -> Void)? = item.threadId.flatMap { threadId in
            device.map { device in { device.markThreadRead(threadId) } }
        }
        let dismiss = {
            for note in notes { device?.dismiss(note) }
            if item.isUnread { markRead?() }
            withAnimation(PopoverMessageRow.replyAnimation) { _ = hidden.insert(GlassMessagesSection.hiddenKey(item)) }
        }
        // A business's sender ID takes no replies.
        if let threadId = item.threadId, !item.isSenderID {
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
                },
                markRead: markRead, dismiss: dismiss)
        } else {
            PopoverMessageRow(item: item, chip: chip, open: {
                closePopover()
                appModel.openMessages(deviceId: item.deviceId, threadId: item.threadId)
            }, markRead: markRead, dismiss: dismiss)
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
    /// Every notification, not just the first few, as the glass menu's.
    @State private var showsAll = false
    @Environment(\.glassMenuOpenings) private var openings

    var body: some View {
        content
            .onChange(of: openings) {
                replyingTo = nil
                showsAll = false
            }
    }

    @ViewBuilder private var content: some View {
        let devices = scope.devices.filter { $0.isPluginEnabled(.notifications) }
        let all = MenuBarFeed.notifications(on: devices)
        let shown = showsAll ? all : Array(all.prefix(MenuBarFeed.rowsShown))
        // Shown even when empty, so it's clear nothing is waiting rather
        // than that notifications aren't coming through.
        VStack(alignment: .leading, spacing: 0) {
                PopoverSectionHeader(String(localized: "Notifications"),
                                     detail: all.isEmpty ? nil : String(localized: "\(all.count) new"),
                                     link: all.contains(where: \.item.isDismissable) ? String(localized: "Clear All") : nil,
                                     linkHelp: String(localized: "Dismiss these notifications on the phone"),
                                     action: { for (device, item) in all where item.isDismissable { device.dismiss(item) } },
                                     openTitle: { if let device = devices.first { open(device, .notifications) } },
                                     openHelp: String(localized: "Open notifications in the Pairfoil window"))
                ForEach(shown, id: \.item.id) { device, item in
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
                    #if DEBUG
                    .modifier(DebugHoverHighlight(id: "notification-\(item.id)",
                                                  isFirst: item.id == shown.first?.item.id))
                    #endif
                }
                if all.count > shown.count {
                    // As Notification Center's: the rest, a click away.
                    let more = all.count - shown.count
                    Button(more == 1 ? String(localized: "1 more notification")
                                     : String(localized: "\(more) more notifications")) {
                        withAnimation(PopoverMessageRow.replyAnimation) { showsAll = true }
                    }
                    .buttonStyle(.link)
                    .font(PopoverMetrics.linkFont)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
                }
                // The glass menu's states, drawn without glass.
                let state = NotificationListState.of(count: all.count,
                                                     isLoading: devices.contains(where: \.isLoadingNotifications),
                                                     isPaused: PairfoilPause.shared.isPaused)
                if state == .loading {
                    // Asked for, not all in yet: the protocol sends no "that's all".
                    GlassStateCard(title: String(localized: "Loading notifications…"),
                                   detail: devices.count == 1
                                       ? String(localized: "Getting what's on \(devices[0].name).")
                                       : String(localized: "Getting what's on your phones."),
                                   isPlainInClassic: true) {
                        ProgressView().controlSize(.small)
                    }
                    .padding(.top, 2)
                } else if state == .empty {
                    GlassStateCard(title: String(localized: "No new notifications"),
                                   detail: devices.count == 1
                                       ? String(localized: "Notifications from \(devices[0].name) show up here.")
                                       : String(localized: "Notifications from your phones show up here.")) {
                        GlassEmptyStackIcon()
                    }
                    .padding(.top, 2)
                }
        }
        .modifier(PopoverSectionHover())
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .pairfoilDebugShowAll)) { _ in showsAll = true }
        #endif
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
