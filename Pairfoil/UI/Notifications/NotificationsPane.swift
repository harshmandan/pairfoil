//
//  NotificationsPane.swift
//  Pairfoil
//

import SwiftUI

struct NotificationsPane: View {
    let device: DeviceViewModel
    /// Opens another page of the device: Messages, from the note at the end.
    var onSelectSection: (DeviceSection) -> Void = { _ in }
    @State private var isConfirmingDismissAll = false
    /// The notification whose reply field is open. One at a time, so
    /// there's never a question of which field Return and Escape are for.
    @State private var replyingTo: PhoneNotification.ID?
    /// The notification a new filter is being made from.
    @State private var filteringLike: PhoneNotification?
    /// Rows have no insets of their own: the inset list style already keeps
    /// each row in from the sides, so a row is exactly its card, and a swipe
    /// uncovers Dismiss right at the card's edge. (`contentMargins` would
    /// move the margin, but List ignores it.)
    static let rowInsets = EdgeInsets()

    /// Space above the first app's name, and between one app's card and
    /// the next app's name.
    static let firstGroupTop: CGFloat = 16
    static let groupSpacing: CGFloat = 28

    var body: some View {
        let listed = device.windowNotifications
        let state = NotificationListState.of(count: listed.count, isLoading: device.isLoadingNotifications,
                                             isPaused: PairfoilPause.shared.isPaused)
        Group {
            if state == .loading {
                // As the menus show it, from the same decision.
                ContentUnavailableView {
                    Label {
                        Text("Loading Notifications…")
                    } icon: {
                        ProgressView().controlSize(.large)
                    }
                } description: {
                    Text("Getting what's on \(device.name).")
                }
            } else if state != .list {
                ContentUnavailableView(
                    "No Notifications",
                    systemImage: "bell.slash",
                    description: Text("Notifications on \(device.name) show up here and in Notification Center. Turn on notification sync in KDE Connect on your phone if they don't.")
                )
            } else {
                list(listed)
            }
        }
        // "Pixel 9 Pro · 4 new" under the page's name, as Mail puts a
        // mailbox's count under its name.
        .toolbar {
            PageHeader(String(localized: "Notifications"),
                       subtitle: listed.isEmpty ? device.name : String(localized: "\(device.name) · \(listed.count) new"))
        }
    }

    private func list(_ listed: [PhoneNotification]) -> some View {
        let groups = WindowNotifications.groups(listed)
        // A list, so a row can be swiped away with two fingers as on the
        // phone. Each app is one card under its icon and name, so it's
        // plain which app a row belongs to and where that app's rows end.
        return List {
            ForEach(Array(groups.enumerated()), id: \.element.app) { groupIndex, group in
                GroupHeader(group: group, device: device)
                    .padding(.horizontal, 4)
                    .padding(.top, groupIndex == 0 ? Self.firstGroupTop : Self.groupSpacing)
                    .padding(.bottom, 10)
                    .listRowInsets(Self.rowInsets)
                    .listRowSeparator(.hidden)

                ForEach(Array(group.items.enumerated()), id: \.element.id) { index, notification in
                    NotificationRow(notification: notification, device: device,
                                    isReplying: Binding($replyingTo, is: notification.id),
                                    onFilter: { filteringLike = notification })
                        .listRowInsets(Self.rowInsets)
                        .listRowSeparator(.hidden)
                        // The card is part of the row, not the row's
                        // background, so a swipe moves the whole card.
                        .background(GroupCardBackground(isFirst: index == 0, isLast: index == group.items.count - 1,
                                                        maxWidth: .infinity, margin: 0))
                        .listRowBackground(Color.clear)
                        .overlay(alignment: .top) {
                            if index > 0 {
                                Divider()
                                    .padding(.horizontal, NotificationRow.inset)
                            }
                        }
                        // To the right, as the menu's cards.
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            if notification.isDismissable {
                                Button("Dismiss", systemImage: "xmark", role: .destructive) {
                                    device.dismiss(notification)
                                }
                            }
                        }
                }
            }

            // Texts were listed here once; this says where they went.
            if listed.count < device.notifications.count {
                TextsElsewhereNote { onSelectSection(.messages) }
                    .padding(.horizontal, 4)
                    .padding(.top, Self.groupSpacing)
                    .padding(.bottom, 24)
                    .listRowInsets(Self.rowInsets)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .pageScrollEdge()
        // The list keeps its rows in a little from its edges: as wide as the
        // overview's column once it has.
        .readableCardList(maxWidth: OverviewMetrics.columnWidth + 32)
        // Animates on which notifications there are, without comparing
        // every notification's text and picture on each redraw.
        .animation(.default, value: listed.map(\.id))
        .sheet(item: $filteringLike) { notification in
            NotificationFilterEditor(like: notification, deviceName: device.name,
                                     notifications: device.notifications) { rule in
                device.addNotificationFilter(rule)
            }
        }
        // It clears the phone's notification shade too, so it asks first.
        .confirmationDialog("Dismiss all notifications on \(device.name)?", isPresented: $isConfirmingDismissAll) {
            Button("Dismiss All", role: .destructive) {
                // The ones listed here: texts are read and cleared in Messages.
                for notification in listed where notification.isDismissable {
                    device.dismiss(notification)
                }
            }
        } message: {
            Text("They're dismissed on the phone as well.")
        }
        .toolbar {
            if listed.contains(where: \.isDismissable) {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isConfirmingDismissAll = true
                    } label: {
                        Label("Dismiss All", systemImage: "xmark.circle")
                            .labelStyle(.titleAndIcon)
                            .padding(.horizontal, 4)
                    }
                    .help("Dismiss every notification on \(device.name)")
                }
            }
        }
    }
}

/// An app's name over its card: its icon, its name, and how many it has.
private struct GroupHeader: View {
    let group: WindowNotifications.AppGroup
    let device: DeviceViewModel

    var body: some View {
        HStack(spacing: 10) {
            let icon = group.items.first.map(device.icon(for:))
            // The heading stands for the app, so a chat's photo (WhatsApp
            // sends one instead of its glyph) isn't used; an icon is.
            let appPicture = icon?.picture.flatMap { NotificationImages.isIconOnClearBackground($0) ? $0 : nil }
            // The menu's app icon: WhatsApp, Gmail and Photos in their own
            // logos, the rest as the phone draws them.
            AppGlyphIcon(appName: group.app, glyph: icon?.glyph, picture: appPicture, size: 28, cornerRadius: 8)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(group.app)
                    .font(.title2.weight(.bold))
                Text(group.items.count, format: .number)
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
            if let first = group.items.first, device.isMuted(first) {
                Image(systemName: "bell.slash.fill")
                    .foregroundStyle(.secondary)
                    .help("Muted on this Mac")
                    .accessibilityLabel("Muted")
            }
            Spacer()
        }
        // "WhatsApp, 3", a heading to jump between apps by.
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .contentShape(.rect)
        .contextMenu {
            if let first = group.items.first {
                MuteAppButton(notification: first, device: device)
            }
        }
    }
}

/// Says that texts are on the Messages page, with the way there.
private struct TextsElsewhereNote: View {
    let openMessages: () -> Void

    var body: some View {
        // A link inside the sentence, as Settings words such notes.
        Text("Texts from Messages and other texting apps are in [Messages](pairfoil-section:messages), so they aren't repeated here.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.openURL, OpenURLAction { _ in
                openMessages()
                return .handled
            })
    }
}

private struct NotificationRow: View {
    let notification: PhoneNotification
    let device: DeviceViewModel
    /// Whether this row's reply field is the open one. The pane keeps which
    /// one that is, so only one is ever open.
    @Binding var isReplying: Bool
    /// Opens the sheet that makes a filter from this notification.
    let onFilter: () -> Void

    @State private var reply = ""

    /// The card's side margin, which the dividers between rows keep too.
    static let inset: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // The app's own glyph and name are on the group, not here.
            NotificationHeaderLine(notification: notification)
            // Said, not hidden: a filter that catches more than meant
            // should be easy to notice.
            if device.isFiltered(notification) {
                FilteredBadge()
            }
            NotificationContent(notification: notification, lineLimit: 4, isExpandable: true)

            if isReplying {
                InlineReplyField(placeholder: "Reply to \(notification.displayTitle)", text: $reply) { text in
                    device.reply(to: notification, text: text)
                    reply = ""
                    isReplying = false
                } onCancel: {
                    isReplying = false
                }
                .padding(.top, 6)
            } else {
                NotificationQuickActions(notification: notification, device: device, onReply: { isReplying = true })
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, Self.inset)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        // One group per notification, its buttons inside it.
        .accessibilityElement(children: .contain)
        .contextMenu {
            if let code = notification.code {
                Button("Copy Code \(code)") { NotificationPlugin.copyToPasteboard(code) }
            }
            if notification.replyId != nil {
                Button("Reply") { isReplying = true }
            }
            if notification.isDismissable {
                Button("Dismiss on Phone") { device.dismiss(notification) }
            }
            Button("Copy Text") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(notification.text, forType: .string)
            }
            Divider()
            MuteAppButton(notification: notification, device: device)
            Button("Filter Notifications Like This…", systemImage: "line.3.horizontal.decrease.circle", action: onFilter)
        }
    }
}

/// Mutes or unmutes the notification's app on this Mac. Its notifications
/// stay listed; only the banners and sounds stop.
private struct MuteAppButton: View {
    let notification: PhoneNotification
    let device: DeviceViewModel

    var body: some View {
        if device.isMuted(notification) {
            Button("Unmute \(notification.appName)", systemImage: "bell") {
                device.setMuted(false, appOf: notification)
            }
        } else {
            Button("Mute \(notification.appName) on This Mac", systemImage: "bell.slash") {
                device.setMuted(true, appOf: notification)
            }
        }
    }
}

#if DEBUG
#Preview {
    NotificationsPane(device: .mockConnectedPhone())
        .frame(width: 640, height: 520)
}
#endif
