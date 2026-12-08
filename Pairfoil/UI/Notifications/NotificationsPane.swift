//
//  NotificationsPane.swift
//  Pairfoil
//

import SwiftUI

struct NotificationsPane: View {
    let device: DeviceViewModel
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

    /// Notifications grouped by app, the app with the newest one first.
    private var groups: [(app: String, items: [PhoneNotification])] {
        let byApp = Dictionary(grouping: device.notifications, by: \.appName)
        return byApp
            .map { (app: $0.key, items: $0.value.sorted { $0.date > $1.date }) }
            .sorted { ($0.items.first?.date ?? .distantPast) > ($1.items.first?.date ?? .distantPast) }
    }

    var body: some View {
        if device.notifications.isEmpty {
            ContentUnavailableView(
                "No Notifications",
                systemImage: "bell.slash",
                description: Text("Notifications on \(device.name) show up here and in Notification Center. Turn on notification sync in KDE Connect on your phone if they don't.")
            )
        } else {
            // A list, so a row can be swiped away with two fingers as on the
            // phone. Each app is one card: its icon and name on top, then its
            // notifications, so it's plain which app a row belongs to and
            // where that app's rows end.
            List {
                ForEach(groups, id: \.app) { group in
                    HStack(spacing: 8) {
                        NotificationAppIcon(appName: group.app, glyph: group.items.first.flatMap(device.glyph(for:)), size: 24)
                        Text(group.app)
                            .font(.title2.weight(.semibold))
                        Text(group.items.count, format: .number)
                            .font(.title3)
                            .foregroundStyle(.secondary)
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
                    .padding(.horizontal, 4)
                    .padding(.top, 20)
                    .padding(.bottom, 6)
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
                                        .padding(.horizontal, 16)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                if notification.isDismissable {
                                    Button("Dismiss", systemImage: "xmark", role: .destructive) {
                                        device.dismiss(notification)
                                    }
                                }
                            }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .noTopScrollEdge()
            .readableCardList()
            // Animates on which notifications there are, without comparing
            // every notification's text and picture on each redraw.
            .animation(.default, value: device.notifications.map(\.id))
            // It clears the phone's notification shade too, so it asks first.
            .sheet(item: $filteringLike) { notification in
                NotificationFilterEditor(like: notification, deviceName: device.name,
                                         notifications: device.notifications) { rule in
                    device.addNotificationFilter(rule)
                }
            }
            .confirmationDialog("Dismiss all notifications on \(device.name)?", isPresented: $isConfirmingDismissAll) {
                Button("Dismiss All", role: .destructive) {
                    for notification in device.notifications where notification.isDismissable {
                        device.dismiss(notification)
                    }
                }
            } message: {
                Text("They're dismissed on the phone as well.")
            }
            .toolbar {
                if device.notifications.contains(where: \.isDismissable) {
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

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // The app's own glyph and name are on the group, not here.
            NotificationHeaderLine(notification: notification, leading: .sender)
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
                NotificationQuickActions(notification: notification, device: device) { isReplying = true }
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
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
