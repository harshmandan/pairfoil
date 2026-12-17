//
//  GlassNotificationCard.swift
//  Pairfoil
//
//  A text or a notification as a Notification Center card. At rest: the
//  contact's photo with the app's badge, the title, a subject line, two
//  lines of text and the time. On hover: an × on the card's top-left
//  corner and the actions stacked on the right where the time was. Click
//  it and it expands: the whole text, a line, the other actions as wide
//  buttons, and a reply field with Send under it.
//

import AppKit
import SwiftUI

/// One thing a card offers on hover.
struct GlassCardAction: Identifiable {
    enum Kind {
        /// Runs at once, such as Mark as Read.
        case perform(() -> Void)
        /// Opens the reply field.
        case reply
        /// Copies a one-time code and says so for a moment.
        case copyCode(String)
    }

    let title: String
    let kind: Kind
    var id: String { title }

    static func reply() -> GlassCardAction { GlassCardAction(title: String(localized: "Reply"), kind: .reply) }

    static func copy(_ code: String) -> GlassCardAction {
        GlassCardAction(title: String(localized: "Copy \(code)"), kind: .copyCode(code))
    }

    var isReply: Bool { if case .reply = kind { true } else { false } }
}

/// A card's reply field: what it says, what's typed, and how it's sent.
struct GlassCardReply {
    let placeholder: LocalizedStringKey
    let draft: Binding<String>
    let send: (String) -> Void
}

/// Who or what a card is from.
enum GlassCardAvatar {
    /// A person or a business: their photo or initials, round.
    case contact(name: String, photo: Data?, isSenderID: Bool)
    /// A picture the notification came with, such as a group's photo.
    case picture(Data)
    /// No one in particular: the app's own icon, large, with no badge.
    case app(name: String, glyph: Data?, picture: Data?)
}

/// The app a card came from, on the avatar's corner.
enum GlassCardBadge {
    /// A text: the Messages app's bubbles.
    case messages
    case app(name: String, glyph: Data?)
}

struct GlassNotificationCard: View {
    /// What hover and expansion know the card by.
    let id: String
    let title: String
    var subject: String?
    let text: String
    let date: Date
    var chip: PhoneChip.Info?
    let avatar: GlassCardAvatar
    var badge: GlassCardBadge?
    var actions: [GlassCardAction] = []
    var reply: GlassCardReply?
    /// Shows the × on hover; nil when there's nothing to dismiss.
    var dismiss: (() -> Void)?
    /// Opens it in Pairfoil's window, from the ⋯ menu of an expanded card.
    let open: () -> Void
    @Binding var isExpanded: Bool

    @State private var isHovering = false
    @Environment(\.glassIsScrolling) private var isScrolling
    /// The hover actions' width: the text fades out under them.
    @State private var actionsWidth: CGFloat = 0
    /// Copy 739104 says Copied for a moment after a click.
    @State private var copied = false
    @Environment(\.forcedHighlight) private var forcedHighlight
    @Environment(\.forcedExpansion) private var forcedExpansion
    @Environment(\.reducesMotion) private var reducesMotion

    static let animation = Animation.smooth(duration: 0.25)

    private var showsHover: Bool { isHovering || forcedHighlight == id }
    /// Lines a closed card shows: two, or three when the second line is
    /// blank, as in "Offers on NOW!", a blank line, then "Shop again…".
    static func previewLines(_ text: String) -> Int {
        let lines = trimmed(text).split(separator: "\n", omittingEmptySubsequences: false)
        return lines.count > 2 && lines[1].allSatisfy(\.isWhitespace) ? 3 : 2
    }

    /// Without blank lines at the end, which only made the card taller.
    static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var expanded: Bool { isExpanded || forcedExpansion == id }
    private var showsActions: Bool { showsHover && !expanded && !actions.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                GlassAvatarView(avatar: avatar, badge: badge)
                VStack(alignment: .leading, spacing: 1) {
                    titleLine
                    // As Notification Center's: the words stop a little short
                    // of the right edge, and read a shade softer than the title.
                    VStack(alignment: .leading, spacing: 1) {
                        if let subject, !subject.isEmpty {
                            Text(subject)
                                .font(GlassMetrics.bodyFont.weight(.semibold))
                                .lineLimit(1)
                        }
                        // Closed: two lines, or three when the second is blank,
                        // so a gap the sender left doesn't use up the preview.
                        Text(Self.trimmed(text))
                            .font(GlassMetrics.bodyFont)
                            .foregroundStyle(Color.primary.opacity(0.88))
                            .lineLimit(expanded ? nil : Self.previewLines(text))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.trailing, GlassMetrics.textTrailingInset)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // As Notification Center: the end of the last line fades out
            // where the actions sit, so they read cleanly over the text,
            // which keeps its width and doesn't rewrap.
            // Only while the actions show: a mask draws the card's text
            // offscreen first, which every card paid while scrolling.
            .modifier(ActionsCutout(isOn: showsActions, width: actionsWidth))
            .overlay(alignment: .bottomTrailing) {
                if showsActions {
                    // Partly in the card's bottom padding, so the pills cover
                    // only the end of the last line, never the title or time.
                    hoverActions
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { actionsWidth = $0 }
                        .offset(y: 4)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: showsActions)
            if expanded {
                expandedPart
                    .transition(.identity)
            }
        }
        .padding(GlassMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect(cornerRadius: GlassMetrics.cardRadius, style: .continuous))
        // A click on the card opens it up, as in Notification Center; its
        // buttons take their own clicks first.
        .onTapGesture { toggle() }
        .glassMenuCard()
        .overlay(alignment: .topLeading) {
            if let dismiss, showsHover || expanded {
                // On the rounded corner itself, as Notification Center's ×:
                // its middle a few points in from both edges.
                GlassDismissButton(action: dismiss)
                    .offset(x: -6, y: -6)
            }
        }
        // Not while scrolling: cards passing under a still pointer would
        // light up one after another, as Notification Center's don't.
        .onHover { isHovering = $0 && !isScrolling }
        .onChange(of: isScrolling) { if isScrolling { isHovering = false } }
        .contextMenu { menuItems }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text([title, subject, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")))
        .accessibilityAction(named: expanded ? Text("Show Less") : Text("Show More")) { toggle() }
        .accessibilityActions { menuItems }
    }

    // MARK: - Lines

    private var titleLine: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(GlassMetrics.titleFont)
                .lineLimit(1)
                .layoutPriority(1)
            if let chip { PhoneChip(info: chip) }
            Spacer(minLength: 4)
            if expanded {
                expandedControls
            } else {
                ShortTimeText(date: date)
                    .font(GlassMetrics.timeFont)
                    .foregroundStyle(.secondary)
                    .layoutPriority(2)
            }
        }
        .frame(minHeight: 20)
    }

    /// ⋯ and Show Less, top right of an expanded card.
    private var expandedControls: some View {
        HStack(spacing: 10) {
            Menu {
                menuItems
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Options")
            Button("Show Less", systemImage: "chevron.up") { toggle() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.secondary)
    }

    // MARK: - Hover

    /// In a row of matching glass pills: up to two actions, or the first
    /// and More with the rest.
    private var hoverActions: some View {
        HStack(spacing: 6) {
            if actions.count <= 2 {
                ForEach(actions) { action in
                    actionButton(action)
                }
            } else {
                actionButton(actions[0])
                Menu {
                    ForEach(actions.dropFirst()) { action in
                        Button(action.title) { run(action) }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("More")
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .glassPill()
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More actions")
            }
        }
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        // No focus rectangle round them when the panel opens or a card
        // is hovered: Notification Center draws none.
        .focusEffectDisabled()
    }

    private func actionButton(_ action: GlassCardAction) -> some View {
        Button { run(action) } label: {
            label(for: action)
                .lineLimit(1)
                .glassPill()
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(action.title)
    }

    @ViewBuilder private func label(for action: GlassCardAction) -> some View {
        if case .copyCode = action.kind {
            // The code, with a copy symbol, as any other pill; it says
            // Copied once it is.
            Group {
                if copied {
                    Label("Copied", systemImage: "checkmark")
                } else {
                    Label(action.title, systemImage: "doc.on.doc").monospacedDigit()
                }
            }
        } else {
            Text(action.title)
        }
    }

    // MARK: - Expanded

    private var expandedPart: some View {
        VStack(spacing: 10) {
            Divider()
                .padding(.top, 12)
            let wide = actions.filter { !$0.isReply }
            ForEach(wide) { action in
                Button { run(action) } label: {
                    label(for: action).frame(maxWidth: .infinity)
                }
                .glassMenuButton()
                .controlSize(.large)
            }
            if let reply {
                // The model's own field: Return sends, Escape clears and
                // then closes, Send under it.
                InlineReplyField(placeholder: reply.placeholder, text: reply.draft, isCompact: true) { text in
                    reply.send(text)
                } onCancel: {
                    collapse()
                }
            }
        }
    }

    // MARK: - Actions

    @ViewBuilder private var menuItems: some View {
        Button("Open in Pairfoil", action: open)
        let others = actions.filter { !$0.isReply }
        if !others.isEmpty || reply != nil {
            Divider()
        }
        if reply != nil {
            Button("Reply") { expand() }
        }
        ForEach(others) { action in
            Button(action.title) { run(action) }
        }
        if let dismiss {
            Divider()
            Button("Dismiss", action: dismiss)
        }
    }

    private func run(_ action: GlassCardAction) {
        switch action.kind {
        case .perform(let perform):
            perform()
        case .reply:
            expand()
        case .copyCode(let code):
            NotificationPlugin.copyToPasteboard(code)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        }
    }

    private func toggle() {
        if expanded { collapse() } else { expand() }
    }

    private func expand() {
        withAnimation(reducesMotion ? nil : Self.animation) { isExpanded = true }
    }

    private func collapse() {
        withAnimation(reducesMotion ? nil : Self.animation) { isExpanded = false }
    }
}

/// The × on a card's top-left corner, as Notification Center's: a small
/// round glass button with a grey ×.
struct GlassDismissButton: View {
    let action: () -> Void

    var body: some View {
        let label = Image(systemName: "xmark")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.secondary)
            .frame(width: 12, height: 12)
        Group {
            if #available(macOS 26.0, *) {
                Button(action: action) { label }
                    .buttonStyle(.glass)
            } else {
                Button(action: action) { label }
                    .buttonStyle(.bordered)
            }
        }
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .help("Dismiss on the phone")
        .accessibilityLabel("Dismiss on the phone")
    }
}

/// The card's picture: a round photo or initials with the app's badge on
/// its corner, or the app's own icon.
struct GlassAvatarView: View {
    let avatar: GlassCardAvatar
    var badge: GlassCardBadge?
    /// The menu's size by default; the window draws it a little larger.
    var size: CGFloat = GlassMetrics.avatarSize

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            switch avatar {
            case .contact(let name, let photo, let isSenderID):
                InitialsAvatar(name: name, size: size, photo: photo, isSenderID: isSenderID)
            case .picture(let data):
                if let image = ImageCache.image(data, maxPixels: Int(size * 2)) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size, height: size)
                        .clipShape(.circle)
                }
            case .app(let name, let glyph, let picture):
                AppGlyphIcon(appName: name, glyph: glyph, picture: picture, size: size, cornerRadius: size * 0.34)
            }
            if let badge, !isApp {
                GlassAppBadge(badge: badge, size: size * 0.5)
                    .offset(x: size / 8, y: size / 8)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var isApp: Bool { if case .app = avatar { true } else { false } }
}

/// The app's icon on the corner of a contact's photo: its glyph on a
/// solid tile, so it reads over any photo.
struct GlassAppBadge: View {
    let badge: GlassCardBadge
    var size = GlassMetrics.badgeSize

    var body: some View {
        switch badge {
        case .messages:
            // The Messages app's bubbles, on the tile the app badges use.
            Image("MessagesBubble")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .padding(size * 0.1)
                .frame(width: size, height: size)
                .background(.white, in: .rect(cornerRadius: size * 0.27, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
        case .app(let name, let glyph):
            AppGlyphIcon(appName: name, glyph: glyph, size: size, cornerRadius: size * 0.27)
                .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: size * 0.27, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
        }
    }
}

extension View {
    /// A hover action's pill, as Notification Center's: a plain soft
    /// fill, brighter under the pointer. Drawn the same for a button and
    /// for More's menu. The text under it is faded out, so it needs no
    /// glass to stand clear.
    func glassPill() -> some View {
        modifier(ActionPill())
    }
}

private struct ActionPill: ViewModifier {
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 14)
            .frame(height: 22)
            .background(Color.primary.opacity(isHovering ? 0.2 : 0.13), in: .capsule)
            .contentShape(.capsule)
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovering)
    }
}

/// The end of the last line fading out where the hover actions sit, as
/// Notification Center's, so they read cleanly over the text. Shared with
/// the classic menu's rows.
struct ActionsCutout: ViewModifier {
    let isOn: Bool
    let width: CGFloat
    /// Keeps the mask on and only shows the cutout under the pointer. In
    /// the classic menu's vibrant material, a mask that came and went
    /// changed how the text drew, which flashed on hover.
    var keepsMask = false
    var height: CGFloat = 22
    var offset: CGFloat = 4

    func body(content: Content) -> some View {
        if isOn || keepsMask {
            content.mask {
                Rectangle()
                    .overlay(alignment: .bottomTrailing) {
                        HStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 28)
                            Rectangle()
                        }
                        .frame(width: width + 28, height: height)
                        .offset(y: offset)
                        .blendMode(.destinationOut)
                        .opacity(isOn ? 1 : 0)
                    }
                    .compositingGroup()
            }
        } else {
            content
        }
    }
}

/// One action shown on hover as a pill, in either menu.
struct HoverPillAction: Identifiable {
    let id: String
    let title: String
    var systemImage: String?
    let run: () -> Void

    init(_ title: String, systemImage: String? = nil, run: @escaping () -> Void) {
        id = title
        self.title = title
        self.systemImage = systemImage
        self.run = run
    }
}

/// The hover actions as the glass cards show them: up to two pills, or
/// the first and More with the rest.
struct HoverPills: View {
    let actions: [HoverPillAction]

    var body: some View {
        HStack(spacing: 6) {
            if actions.count <= 2 {
                ForEach(actions) { pill($0) }
            } else {
                pill(actions[0])
                Menu {
                    ForEach(actions.dropFirst()) { action in
                        Button(action.title, action: action.run)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("More")
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .glassPill()
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More actions")
            }
        }
        .focusEffectDisabled()
    }

    private func pill(_ action: HoverPillAction) -> some View {
        Button(action: action.run) {
            Group {
                if let symbol = action.systemImage {
                    Label(action.title, systemImage: symbol)
                } else {
                    Text(action.title)
                }
            }
            .lineLimit(1)
            .glassPill()
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(action.title)
    }
}
