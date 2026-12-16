//
//  PopoverRows.swift
//  Pairfoil
//
//  The popover's message and notification rows: who it's from with the
//  time beside it, what it says under it, and a sign-in code's Copy
//  button under that. A row is a code's only place: there's no card of
//  its own for it.
//

import SwiftUI

/// The first line of a row: the name in bold, then the phone's chip when
/// several phones share the list, then the time.
private struct RowTitleLine: View {
    let title: String
    let date: Date
    var chip: PhoneChip.Info?

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(PopoverMetrics.titleFont)
                .lineLimit(1)
                .layoutPriority(1)
            if let chip {
                PhoneChip(info: chip)
            }
            // The time at the trailing edge, as the design has it.
            Spacer(minLength: 6)
            ShortTimeText(date: date)
                .font(PopoverMetrics.detailFont)
                .foregroundStyle(.secondary)
                .layoutPriority(2)
        }
    }
}

/// One row under Messages: who and what, a dot while unread, a code to
/// copy, and a reply field that opens under it.
struct PopoverMessageRow: View {
    let item: MenuBarFeed.MessageItem
    var chip: PhoneChip.Info?
    /// Nil when the row can't be answered from here (a text known only by
    /// its notification).
    var isReplying: Binding<Bool>?
    var draft: Binding<String>?
    let open: () -> Void
    var send: () -> Void = {}

    @State private var isHovering = false
    @Environment(\.forcedHighlight) private var inheritedHighlight
    /// Short, as macOS opens a banner's reply. Reduce Motion turns it off.
    static let replyAnimation = Animation.smooth(duration: 0.25)

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            PopoverRow(focusID: "message-\(item.id)",
                       accessibilityLabel: ThreadSummary.spokenLabel(title: item.title,
                                                                     unreadCount: item.isUnread ? 1 : 0,
                                                                     snippet: item.snippet),
                       accessibilityValue: item.date.formatted(date: .omitted, time: .shortened),
                       alignment: .top,
                       action: open) {
                HStack(alignment: .top, spacing: 10) {
                    InitialsAvatar(name: item.title, size: PopoverMetrics.iconSize, photo: item.photo,
                                   isSenderID: item.isSenderID)
                    VStack(alignment: .leading, spacing: 1) {
                        RowTitleLine(title: item.title, date: item.date, chip: chip)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            // Two lines, as a macOS banner shows a message.
                            Text(item.snippet)
                                .font(PopoverMetrics.bodyFont)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            if item.isUnread {
                                Circle()
                                    .fill(.blue)
                                    .frame(width: 7, height: 7)
                                    .accessibilityHidden(true)
                            }
                        }
                        if let code = item.code {
                            PopoverCopyCodeButton(code: code)
                                .padding(.top, 5)
                        }
                    }
                }
            }
            // Over the row, not beside it: no width is kept for a button
            // that's hidden, so the preview runs the full width.
            .overlay(alignment: .bottomTrailing) {
                replyButton
                    .padding(.trailing, PopoverMetrics.contentInset)
                    .padding(.bottom, 4)
            }
            .onHover { isHovering = $0 }
            // The capsule sits over the row, not in its button: the row stays
            // highlighted while the pointer is on the capsule.
            .environment(\.forcedHighlight, isHovering ? "message-\(item.id)" : inheritedHighlight)
            // The button shows on hover only; VoiceOver can always reply.
            .accessibilityAction(named: Text("Reply")) {
                withAnimation(Self.replyAnimation) { isReplying?.wrappedValue = true }
            }

            if let isReplying, isReplying.wrappedValue, let draft {
                // As a macOS banner opens a reply: a line, the field across
                // the row, and Send under it. Escape clears, then closes.
                VStack(spacing: 8) {
                    Divider()
                    // The model sends its own copy of the draft, so the text
                    // passed back isn't needed.
                    InlineReplyField(placeholder: "Text Message", text: draft, isCompact: true) { _ in
                        send()
                    } onCancel: {
                        withAnimation(Self.replyAnimation) { isReplying.wrappedValue = false }
                    }
                }
                .padding(.horizontal, PopoverMetrics.textInset)
                .padding(.top, 4)
                .padding(.bottom, 6)
                // Shown at once, never faded: the field is an AppKit control,
                // and drawn part-transparent it flashes black. The rows under
                // it slide down to make room, which is what reads as smooth.
                .transition(.identity)
            }
        }
    }

    /// "Reply" on hover, as a macOS banner shows it; gone while the reply
    /// is open, as the banner's is.
    @ViewBuilder private var replyButton: some View {
        if let isReplying, !isReplying.wrappedValue, isHovering {
            PopoverHoverButton(title: String(localized: "Reply")) {
                withAnimation(Self.replyAnimation) { isReplying.wrappedValue = true }
            }
                // Several rows each have one; the name says which.
                .accessibilityLabel("Reply to \(item.title)")
        }
    }
}

/// One notification: the app's glyph, who it's from or what it's about,
/// and the app with what it says. A code in it can be copied from here.
struct PopoverNotificationRow: View {
    let item: PhoneNotification
    /// The app's glyph, as the window shows beside the app's name.
    var glyph: Data?
    /// The picture the notification came with, for an app whose glyph
    /// hasn't been seen: better than its initial.
    var picture: Data?
    var chip: PhoneChip.Info?
    /// Nil when the phone can't take a reply to it.
    var isReplying: Binding<Bool>?
    var draft: Binding<String>?
    let open: () -> Void
    var send: (String) -> Void = { _ in }
    /// One of the buttons the notification has on the phone.
    var perform: (String) -> Void = { _ in }
    var dismiss: () -> Void = {}

    @State private var isHovering = false
    @Environment(\.forcedHighlight) private var inheritedHighlight

    private var subtitle: String {
        [item.title.isEmpty ? nil : item.appName, item.text.isEmpty ? nil : item.text]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            PopoverRow(focusID: "notification-\(item.id)",
                       accessibilityLabel: [item.displayTitle, subtitle].filter { !$0.isEmpty }.joined(separator: ", "),
                       accessibilityValue: item.date.formatted(date: .omitted, time: .shortened),
                       alignment: item.code == nil ? .center : .top,
                       action: open) {
                // Centred beside two lines; at the top once a code button
                // makes the row taller.
                HStack(alignment: item.code == nil ? .center : .top, spacing: 10) {
                    AppGlyphIcon(appName: item.appName, glyph: glyph, picture: picture)
                    VStack(alignment: .leading, spacing: 1) {
                        RowTitleLine(title: item.displayTitle, date: item.date, chip: chip)
                        Text(subtitle)
                            .font(PopoverMetrics.bodyFont)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        if let code = item.code {
                            PopoverCopyCodeButton(code: code)
                                .padding(.top, 5)
                        }
                    }
                }
            }
            // As a message row: the actions over the row on hover, so no
            // width is kept for them.
            .overlay(alignment: .bottomTrailing) {
                if isHovering, !(isReplying?.wrappedValue ?? false) {
                    hoverAction
                        .padding(.trailing, PopoverMetrics.contentInset)
                        .padding(.bottom, 4)
                }
            }
            // Dismiss as a macOS banner's ×, in the top trailing corner.
            .overlay(alignment: .topTrailing) {
                if isHovering, item.isDismissable {
                    PopoverDismissButton(action: dismiss)
                        .padding(.trailing, PopoverMetrics.contentInset - 2)
                        .padding(.top, 2)
                }
            }
            .onHover { isHovering = $0 }
            // As the message row: still highlighted with the pointer on a capsule.
            .environment(\.forcedHighlight, isHovering ? "notification-\(item.id)" : inheritedHighlight)
            .contextMenu { allActions }
            .accessibilityActions { allActions }

            if let isReplying, isReplying.wrappedValue, let draft {
                VStack(spacing: 8) {
                    Divider()
                    InlineReplyField(placeholder: "Reply to \(item.displayTitle)", text: draft, isCompact: true) { text in
                        send(text)
                    } onCancel: {
                        withAnimation(PopoverMessageRow.replyAnimation) { isReplying.wrappedValue = false }
                    }
                }
                .padding(.horizontal, PopoverMetrics.textInset)
                .padding(.top, 4)
                .padding(.bottom, 6)
                // As the message row's: never faded (see there).
                .transition(.identity)
            }
        }
    }

    /// Every action, on hover: Reply where the phone takes one, the
    /// notification's own buttons from the phone, and Dismiss.
    private var hoverAction: some View {
        HStack(spacing: 6) {
            if let isReplying {
                PopoverHoverButton(title: String(localized: "Reply")) {
                    withAnimation(PopoverMessageRow.replyAnimation) { isReplying.wrappedValue = true }
                }
                .accessibilityLabel("Reply to \(item.displayTitle)")
            }
            ForEach(item.actions, id: \.self) { action in
                PopoverHoverButton(title: action) { perform(action) }
            }
        }
    }

    /// Everything that can be done with it, for the right-click menu.
    @ViewBuilder private var allActions: some View {
        if let isReplying {
            Button("Reply") {
                withAnimation(PopoverMessageRow.replyAnimation) { isReplying.wrappedValue = true }
            }
        }
        ForEach(item.actions, id: \.self) { action in
            Button(action) { perform(action) }
        }
        if item.isDismissable {
            Divider()
            Button("Dismiss on Phone", action: dismiss)
        }
    }
}

/// An action a row shows while the pointer is on it, as a macOS banner
/// shows its button: a small capsule over the row, in Liquid Glass.
struct PopoverHoverButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        if #available(macOS 26.0, *) {
            Button(title, action: action)
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
        } else {
            Button(title, action: action)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                // Solid under it, so the text it covers doesn't show through.
                .background(.regularMaterial, in: .capsule)
        }
    }
}

/// Dismiss on the phone, as the × a macOS banner shows on hover.
struct PopoverDismissButton: View {
    let action: () -> Void

    var body: some View {
        Group {
            if #available(macOS 26.0, *) {
                Button("Dismiss", systemImage: "xmark", action: action)
                    .buttonStyle(.glass)
            } else {
                Button("Dismiss", systemImage: "xmark", action: action)
                    .buttonStyle(.bordered)
                    .background(.regularMaterial, in: .circle)
            }
        }
        .labelStyle(.iconOnly)
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .help("Dismiss on the phone")
        .accessibilityLabel("Dismiss on the phone")
    }
}

/// An app's one-colour glyph, as Android sends it, in a rounded square.
/// Android sends no app colours, so the square is the system's grey.
struct AppGlyphIcon: View {
    let appName: String
    let glyph: Data?
    var picture: Data?

    var body: some View {
        Group {
            if let image = glyph.flatMap(NotificationAppIcon.image) {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .padding(PopoverMetrics.iconSize * 0.22)
            } else if let picture, let image = NSImage(data: picture) {
                if NotificationImages.isIconOnClearBackground(picture) {
                    // An app's icon on a clear background: inset like a glyph,
                    // in its own colours.
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(PopoverMetrics.iconSize * 0.18)
                } else {
                    // A photo, square or round, such as a contact's or a
                    // group's: it fills the square.
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: PopoverMetrics.iconSize, height: PopoverMetrics.iconSize)
                        .clipShape(.rect(cornerRadius: 7, style: .continuous))
                }
            } else if let initial = appName.first(where: \.isLetter) {
                // Until the phone sends the app's glyph.
                Text(String(initial).uppercased())
                    .font(.system(size: 14, weight: .bold))
            } else {
                Image(systemName: "app.badge")
                    .font(.system(size: 13, weight: .medium))
            }
        }
        .foregroundStyle(.primary)
        .frame(width: PopoverMetrics.iconSize, height: PopoverMetrics.iconSize)
        .background(.primary.opacity(0.1), in: .rect(cornerRadius: 7, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// "Copy 739104": copies a one-time code without opening anything, and
/// says so for a moment.
struct PopoverCopyCodeButton: View {
    let code: String
    @State private var copied = false

    var body: some View {
        Button {
            NotificationPlugin.copyToPasteboard(code)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            Label(copied ? String(localized: "Copied") : String(localized: "Copy \(code)"),
                  systemImage: copied ? "checkmark" : "doc.on.doc")
                .monospacedDigit()
                .foregroundStyle(.tint)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(copied ? "Copied" : "Copy code \(code.map(String.init).joined(separator: " "))")
        .help("Copy the code \(code)")
    }
}

/// Which phone a row came from, on the All tab: the phone's symbol and the
/// first word of its name, in its colour.
struct PhoneChip: View {
    struct Info: Equatable {
        let name: String
        let systemImage: String
        let tint: Color
    }

    let info: Info

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: info.systemImage)
                .font(.system(size: 9, weight: .semibold))
            Text(info.name)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(info.tint)
        .padding(.leading, 4)
        .padding(.trailing, 6)
        .padding(.vertical, 1)
        .background(info.tint.opacity(0.1), in: .rect(cornerRadius: 6, style: .continuous))
        .lineLimit(1)
        .fixedSize()
        .accessibilityLabel(Text("From \(info.name)"))
    }
}

/// "now", "2m", "6:58 PM": kept up to date as the row ages.
struct ShortTimeText: View {
    let date: Date

    var body: some View {
        TimelineView(RelativeTimeSchedule(date: date, cadence: .relative)) { context in
            Text(MenuBarFeed.shortTime(date, now: context.date))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
        }
    }
}
