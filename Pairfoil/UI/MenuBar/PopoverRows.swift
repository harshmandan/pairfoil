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
    /// Hidden while the row's × sits over where the time is.
    var hidesDate = false
    /// Unread: a blue dot after the name.
    var isUnread = false

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(PopoverMetrics.titleFont)
                .lineLimit(1)
                .layoutPriority(1)
            if isUnread {
                Circle()
                    .fill(.tint)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
            if let chip {
                PhoneChip(info: chip)
            }
            // The time at the trailing edge, as the design has it.
            Spacer(minLength: 6)
            ShortTimeText(date: date)
                .font(PopoverMetrics.detailFont)
                .foregroundStyle(.secondary)
                .layoutPriority(2)
                .opacity(hidesDate ? 0 : 1)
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
    /// Marks an unread text read, as the glass card's pill.
    var markRead: (() -> Void)?
    /// The ×: marks it read, clears it on the phone, and takes it off the
    /// menu until another text comes.
    var dismiss: (() -> Void)?

    @State private var isHovering = false
    @Environment(\.forcedHighlight) private var inheritedHighlight
    /// Hovered, or drawn as hovered (the design catalogue).
    private var showsHover: Bool { isHovering || inheritedHighlight == "message-\(item.id)" }
    private var showsDismiss: Bool { showsHover && dismiss != nil && !(isReplying?.wrappedValue ?? false) }
    /// Short, as macOS opens a banner's reply. Reduce Motion turns it off.
    static let replyAnimation = Animation.smooth(duration: 0.25)

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            PopoverRow(focusID: "message-\(item.id)",
                       accessibilityLabel: ThreadSummary.spokenLabel(title: item.title,
                                                                     unreadCount: item.isUnread ? 1 : 0,
                                                                     snippet: item.snippet),
                       accessibilityValue: item.date.formatted(date: .omitted, time: .shortened),
                       // Room for the hover pills under two lines of text.
                       verticalPadding: 8,
                       action: open) {
                // As the glass cards: the sender with the Messages badge,
                // centred beside the text.
                HStack(alignment: .center, spacing: 10) {
                    GlassAvatarView(avatar: .contact(name: item.title, photo: item.photo, isSenderID: item.isSenderID),
                                    badge: .messages, size: PopoverMetrics.iconSize)
                    VStack(alignment: .leading, spacing: 1) {
                        RowTitleLine(title: item.title, date: item.date, chip: chip, hidesDate: showsDismiss,
                                     isUnread: item.isUnread)
                        // Two lines, as a macOS banner shows a message;
                        // three when the second is blank.
                        Text(GlassNotificationCard.trimmed(item.snippet))
                            .font(PopoverMetrics.bodyFont)
                            .foregroundStyle(.secondary)
                            .lineLimit(GlassNotificationCard.previewLines(item.snippet))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // As the glass cards: the text fades out where the
                    // actions sit over it.
                    .modifier(ActionsCutout(isOn: showsActions, width: actionsWidth, keepsMask: true, height: 26, offset: 0))
                }
            }
            // The actions over the row's bottom right on hover, as the glass
            // cards show them: the text keeps its width, nothing rewraps.
            .overlay(alignment: .bottomTrailing) { hoverPills }
            .overlay(alignment: .topTrailing) {
                if showsDismiss, let dismiss {
                    PopoverDismissButton(action: dismiss)
                        .offset(x: PopoverDismissButton.size / 2, y: -PopoverDismissButton.size / 2 + 3)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: showsActions)
            .animation(.easeOut(duration: 0.15), value: showsDismiss)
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
        .modifier(PopoverReplyCard(isOn: isReplying?.wrappedValue ?? false))
    }

    @State private var actionsWidth: CGFloat = 0

    /// Copy for a code and Reply, on hover; gone while the reply is open.
    private var actions: [HoverPillAction] {
        var actions: [HoverPillAction] = []
        if let code = item.code {
            actions.append(HoverPillAction(String(localized: "Copy \(code)"), systemImage: "doc.on.doc") {
                NotificationPlugin.copyToPasteboard(code)
            })
        }
        if let isReplying {
            actions.append(HoverPillAction(String(localized: "Reply")) {
                withAnimation(Self.replyAnimation) { isReplying.wrappedValue = true }
            })
        }
        if item.isUnread, let markRead {
            actions.append(HoverPillAction(String(localized: "Mark as Read"), run: markRead))
        }
        return actions
    }

    private var showsActions: Bool {
        showsHover && !(isReplying?.wrappedValue ?? false) && !actions.isEmpty
    }

    @ViewBuilder private var hoverPills: some View {
        if showsActions {
            HoverPills(actions: actions)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { actionsWidth = $0 }
                // On the last line of text, near the highlight's end.
                .padding(.trailing, PopoverMetrics.contentInset - 4)
                .padding(.bottom, 7)
                .transition(.opacity)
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
    /// Hovered, or drawn as hovered (the design catalogue).
    private var showsHover: Bool { isHovering || inheritedHighlight == "notification-\(item.id)" }
    private var showsDismiss: Bool { showsHover && item.isDismissable && !(isReplying?.wrappedValue ?? false) }

    private var subtitle: String {
        [item.title.isEmpty ? nil : item.appName, item.text.isEmpty ? nil : item.text]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            PopoverRow(focusID: "notification-\(item.id)",
                       accessibilityLabel: [item.displayTitle, subtitle].filter { !$0.isEmpty }.joined(separator: ", "),
                       accessibilityValue: item.date.formatted(date: .omitted, time: .shortened),
                       verticalPadding: 8,
                       action: open) {
                // As the glass cards: the sender's picture with the app's
                // badge, or the app's own icon when no one sent it.
                HStack(alignment: .center, spacing: 10) {
                    GlassAvatarView(avatar: GlassMenuFeed.avatar(for: item, glyph: glyph, picture: picture),
                                    badge: .app(name: item.appName, glyph: glyph), size: PopoverMetrics.iconSize)
                    VStack(alignment: .leading, spacing: 1) {
                        // The × takes the time's place on hover, at the top right.
                        RowTitleLine(title: item.displayTitle, date: item.date, chip: chip, hidesDate: showsDismiss)
                        // Three lines when the second is blank, as the cards.
                        Text(GlassNotificationCard.trimmed(subtitle))
                            .font(PopoverMetrics.bodyFont)
                            .foregroundStyle(.secondary)
                            .lineLimit(GlassNotificationCard.previewLines(subtitle))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .modifier(ActionsCutout(isOn: showsActions, width: actionsWidth, keepsMask: true, height: 26, offset: 0))
                }
            }
            // As the message row: the actions over the bottom right on hover.
            .overlay(alignment: .bottomTrailing) { hoverPills }
            // Dismiss as a macOS banner's ×: on the highlight's top trailing
            // corner, partly outside it. A little more in than centred, so it
            // stays clear of the section header's Clear above the first row.
            .overlay(alignment: .topTrailing) {
                if showsDismiss {
                    PopoverDismissButton(action: dismiss)
                        .offset(x: PopoverDismissButton.size / 2, y: -PopoverDismissButton.size / 2 + 3)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: showsActions)
            .animation(.easeOut(duration: 0.15), value: showsDismiss)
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
        .modifier(PopoverReplyCard(isOn: isReplying?.wrappedValue ?? false))
    }

    @State private var actionsWidth: CGFloat = 0

    /// Every action, on hover: Copy for a code, Reply where the phone takes
    /// one, and the notification's own buttons. Dismiss is the ×.
    private var actions: [HoverPillAction] {
        var actions: [HoverPillAction] = []
        if let code = item.code {
            actions.append(HoverPillAction(String(localized: "Copy \(code)"), systemImage: "doc.on.doc") {
                NotificationPlugin.copyToPasteboard(code)
            })
        }
        if let isReplying {
            actions.append(HoverPillAction(String(localized: "Reply")) {
                withAnimation(PopoverMessageRow.replyAnimation) { isReplying.wrappedValue = true }
            })
        }
        for action in item.actions {
            actions.append(HoverPillAction(action) { perform(action) })
        }
        return actions
    }

    private var showsActions: Bool {
        showsHover && !(isReplying?.wrappedValue ?? false) && !actions.isEmpty
    }

    @ViewBuilder private var hoverPills: some View {
        if showsActions {
            HoverPills(actions: actions)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { actionsWidth = $0 }
                // On the last line of text, near the highlight's end.
                .padding(.trailing, PopoverMetrics.contentInset - 4)
                .padding(.bottom, 7)
                .transition(.opacity)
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
/// shows its button: a small capsule in Liquid Glass. It only shows on a
/// highlighted row, so its label is white, as the row's text is; a glass
/// button would otherwise draw it in the accent colour, blue on blue.
struct PopoverHoverButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        let label = Text(title).foregroundStyle(.white)
        if #available(macOS 26.0, *) {
            Button(action: action) { label }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
        } else {
            Button(action: action) { label }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
        }
    }
}

/// Dismiss on the phone, as the × a macOS banner shows on hover: a round
/// glass button with a grey ×, sitting on the card's corner.
struct PopoverDismissButton: View {
    static let size: CGFloat = 20
    let action: () -> Void
    /// The classic menu's × is a plain blurred circle, not glass.
    @Environment(\.menuIsClassic) private var isClassic
    @State private var isHovering = false

    var body: some View {
        let label = Image(systemName: "xmark")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(isClassic ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .frame(width: Self.size, height: Self.size)
            .contentShape(.circle)
        Group {
            if #available(macOS 26.0, *), !isClassic {
                Button(action: action) { label }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
            } else {
                // As the hover pills' grey, darker on hover, over a blur so
                // the text under it doesn't show through.
                Button(action: action) { label }
                    .buttonStyle(.plain)
                    .background(Color.primary.opacity(isHovering ? 0.2 : 0.13), in: .circle)
                    .background(.ultraThinMaterial, in: .circle)
                    .onHover { isHovering = $0 }
                    .animation(.easeOut(duration: 0.12), value: isHovering)
            }
        }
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
    /// The glass menu draws it larger, as Notification Center's app icons.
    var size: CGFloat = PopoverMetrics.iconSize
    var cornerRadius: CGFloat = 7

    /// Apps whose glyph from the phone draws badly, with their own logo
    /// bundled instead.
    static func brandLogo(for appName: String) -> String? {
        switch appName.lowercased() {
        case "whatsapp", "whatsapp business": "WhatsAppLogo"
        case "gmail": "GmailLogo"
        case "photos", "google photos": "PhotosPinwheel"
        default: nil
        }
    }

    /// The tile under a bundled logo: WhatsApp's own green, under its white
    /// bubble; white for the rest, as their icons are.
    static func brandTile(for logo: String) -> Color {
        logo == "WhatsAppLogo" ? Color(red: 0x25 / 255, green: 0xD3 / 255, blue: 0x66 / 255) : .white
    }

    var body: some View {
        if let logo = Self.brandLogo(for: appName) {
            // In its own colours on its tile, as the app's icon is.
            Image(logo)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .padding(size * 0.18)
                .frame(width: size, height: size)
                .background(Self.brandTile(for: logo), in: .rect(cornerRadius: cornerRadius, style: .continuous))
                .accessibilityHidden(true)
        } else {
            glyphIcon
        }
    }

    private var glyphIcon: some View {
        Group {
            if let image = glyph.flatMap(NotificationAppIcon.image) {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .padding(size * 0.22)
            } else if let picture, let image = ImageCache.image(picture, maxPixels: Int(size * 2)) {
                if NotificationImages.isIconOnClearBackground(picture) {
                    // An app's icon on a clear background: inset like a glyph,
                    // in its own colours.
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(size * 0.18)
                } else {
                    // A photo, square or round, such as a contact's or a
                    // group's: it fills the square.
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size, height: size)
                        .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
                }
            } else if let initial = appName.first(where: \.isLetter) {
                // Until the phone sends the app's glyph.
                Text(String(initial).uppercased())
                    .font(.system(size: size * 0.5, weight: .bold))
            } else {
                Image(systemName: "app.badge")
                    .font(.system(size: size * 0.46, weight: .medium))
            }
        }
        .foregroundStyle(.primary)
        .frame(width: size, height: size)
        .background(.primary.opacity(0.1), in: .rect(cornerRadius: cornerRadius, style: .continuous))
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
