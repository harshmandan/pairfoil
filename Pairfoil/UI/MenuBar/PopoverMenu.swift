//
//  PopoverMenu.swift
//  Pairfoil
//
//  The popover's pieces, after macOS's own menu bar menus (Wi-Fi,
//  Bluetooth, Control Center): rows that take the accent-coloured highlight
//  with white text on hover or keyboard focus, as menu items do, section titles with a count and a text link at
//  their trailing edge, and one thin separator under the phone and its
//  quick actions. In a menu the row is the control, so rows are plain
//  buttons, not bordered ones.
//

import AppKit
import SwiftUI

/// Sizes shared by every row, so the popover reads as one surface.
enum PopoverMetrics {
    /// The popover's own inset, all round.
    static let padding: CGFloat = 12
    /// Room between the phone, its actions, the separator and each section.
    static let sectionSpacing: CGFloat = 12
    /// From the popover's padding to a row's highlight, and from the
    /// highlight to the row's content: rows and titles start 2 pt in from
    /// the padding, as the design has them, and the highlight reaches out
    /// past the content to the padding's edge less 4 pt.
    static let highlightInset: CGFloat = -4
    static let contentInset: CGFloat = 6
    static var textInset: CGFloat { highlightInset + contentInset }
    /// An avatar or app icon on a row.
    static let iconSize: CGFloat = 28
    static let textRowHeight: CGFloat = 22
    static let titleFont = Font.system(size: 13, weight: .semibold)
    static let bodyFont = Font.system(size: 12)
    static let detailFont = Font.system(size: 11)
    static let statusFont = Font.system(size: 11.5)
    static let sectionTitleFont = Font.system(size: 13, weight: .bold)
    static let linkFont = Font.system(size: 11.5, weight: .medium)
    /// The hover and focus fill: the accent colour, as NSMenu highlights
    /// an item (the owner asked for this over a grey fill).
    static let highlight = Color(nsColor: .controlAccentColor)
}

/// A section's title ("Messages") with, at the trailing edge, a grey count
/// ("2 unread"). As the glass menu's: the title opens the section's page,
/// with a small chevron, and the section's link ("Clear") takes the count's
/// place while the pointer is on the section.
struct PopoverSectionHeader<Accessory: View>: View {
    let title: String
    var detail: String?
    /// A blue dot before the count, for unread texts.
    var detailDot = false
    var link: String?
    var linkHelp: String?
    var action: (() -> Void)?
    var openTitle: (() -> Void)?
    var openHelp: String?
    let accessory: Accessory
    @Environment(\.popoverSectionHovered) private var sectionHovered
    private var showsLink: Bool { sectionHovered && link != nil && action != nil }

    init(_ title: String, detail: String? = nil, detailDot: Bool = false, link: String? = nil,
         linkHelp: String? = nil, action: (() -> Void)? = nil, openTitle: (() -> Void)? = nil,
         openHelp: String? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.detail = detail
        self.detailDot = detailDot
        self.link = link
        self.linkHelp = linkHelp
        self.action = action
        self.openTitle = openTitle
        self.openHelp = openHelp
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            titleView
            Spacer(minLength: 8)
            ZStack(alignment: .trailing) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    accessory
                    if let detail {
                        HStack(spacing: 5) {
                            if detailDot {
                                Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 0.5 }
                            }
                            Text(detail)
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .opacity(showsLink ? 0 : 1)
                if let link, let action {
                    // Only while the pointer is on the section; VoiceOver
                    // still finds it.
                    Button(link, action: action)
                        .buttonStyle(.link)
                        .font(PopoverMetrics.linkFont)
                        .help(linkHelp ?? link)
                        .opacity(showsLink ? 1 : 0)
                        .allowsHitTesting(showsLink)
                }
            }
            .animation(.easeOut(duration: 0.15), value: showsLink)
        }
        .lineLimit(1)
        .padding(.horizontal, PopoverMetrics.textInset)
        // Room between the title and a hovered first row's highlight.
        .padding(.bottom, 6)
    }

    @ViewBuilder private var titleView: some View {
        let text = Text(title)
            .font(PopoverMetrics.sectionTitleFont)
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
        if let openTitle {
            Button(action: openTitle) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    text
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(openHelp ?? title)
        } else {
            text
        }
    }
}

extension PopoverSectionHeader where Accessory == EmptyView {
    init(_ title: String, detail: String? = nil, detailDot: Bool = false, link: String? = nil,
         linkHelp: String? = nil, action: (() -> Void)? = nil, openTitle: (() -> Void)? = nil,
         openHelp: String? = nil) {
        self.init(title, detail: detail, detailDot: detailDot, link: link, linkHelp: linkHelp, action: action,
                  openTitle: openTitle, openHelp: openHelp) { EmptyView() }
    }
}

extension EnvironmentValues {
    /// The row is a menu item: it highlights in the accent colour.
    @Entry var popoverRowIsMenuItem = false
    @Entry var popoverRowInHighlightedCard = false
    /// The pointer is on a section: its header shows its link.
    @Entry var popoverSectionHovered = false
}

/// A section whose header shows its link while the pointer is on it. The
/// design catalogue draws a hovered row's section as hovered.
struct PopoverSectionHover: ViewModifier {
    @State private var isHovering = false
    @Environment(\.forcedHighlight) private var forcedHighlight

    func body(content: Content) -> some View {
        content
            .onHover { isHovering = $0 }
            .environment(\.popoverSectionHovered, isHovering || forcedHighlight != nil)
    }
}

/// The one thin line in the popover, under the phone and its actions.
/// It reaches 1 pt past the content on each side, as the design draws it.
struct PopoverSeparator: View {
    var body: some View {
        Divider()
            .padding(.horizontal, -1)
    }
}

/// The part every row shares: the whole row highlights on hover or
/// keyboard focus and chooses on click or Return; controls of its own
/// (`trailing`) sit outside the row's button so they take their own clicks.
struct PopoverRow<Content: View, Trailing: View>: View {
    /// What the arrow keys know the row by.
    let focusID: String
    /// Read out for the row's button; content drawn for the eye is hidden.
    let accessibilityLabel: String
    var accessibilityValue: String?
    var shortcut: Character?
    var alignment: VerticalAlignment = .center
    var verticalPadding: CGFloat = 5
    var minHeight: CGFloat = 0
    let action: () -> Void
    let content: Content
    let trailing: Trailing
    /// Controls on a line under the content, inside the highlight but not
    /// the row's button, so they take their own clicks. See `footer(_:)`.
    private var footerView: AnyView?

    init(focusID: String, accessibilityLabel: String, accessibilityValue: String? = nil, shortcut: Character? = nil,
         alignment: VerticalAlignment = .center, verticalPadding: CGFloat = 5, minHeight: CGFloat = 0,
         action: @escaping () -> Void, @ViewBuilder content: () -> Content, @ViewBuilder trailing: () -> Trailing) {
        self.focusID = focusID
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityValue = accessibilityValue
        self.shortcut = shortcut
        self.alignment = alignment
        self.verticalPadding = verticalPadding
        self.minHeight = minHeight
        self.action = action
        self.content = content()
        self.trailing = trailing()
    }

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    /// The popover's focus, which the arrow keys move from row to row.
    @Environment(\.popoverFocus) private var popoverFocus
    /// Focus outside a popover, where nothing moves it but Tab.
    @FocusState private var hasOwnFocus: Bool
    @Environment(\.forcedHighlight) private var forcedHighlight
    /// A menu item (Open, Settings, Quit) highlights in the accent colour,
    /// as a menu's; the rest of the content a light grey, so the menu isn't
    /// blue all over.
    @Environment(\.popoverRowIsMenuItem) private var isMenuItem
    /// The row is in a card that's highlighted as a whole (a reply open
    /// under it), so it doesn't highlight again on its own.
    @Environment(\.popoverRowInHighlightedCard) private var inCard

    private var isFocused: Bool {
        popoverFocus.map { $0.wrappedValue == .row(focusID) } ?? hasOwnFocus
    }

    private var textStyle: AnyShapeStyle {
        isHighlighted && isMenuItem ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)
    }

    @Environment(\.colorScheme) private var colorScheme

    /// One colour that only fades in and out. Switching between styles of
    /// different kinds (clear, then a tint of primary) can't be animated,
    /// and drew full white for a frame when the row's hover animated.
    private var fill: Color {
        if isMenuItem { return PopoverMetrics.highlight }
        return colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.07)
    }

    /// Focus is drawn as hover is, so keyboard users see where they are.
    private var isHighlighted: Bool { isEnabled && (isHovering || isFocused || forcedHighlight == focusID) }

    /// The row with `view` on a line under its content; nil for none.
    func footer(_ view: AnyView?) -> Self {
        var row = self
        row.footerView = view
        return row
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            mainLine
            if let footerView {
                footerView
                    .foregroundStyle(textStyle)
            }
        }
        .padding(.horizontal, PopoverMetrics.contentInset)
        .padding(.vertical, verticalPadding)
        .frame(minHeight: minHeight)
        .background {
            RoundedRectangle(cornerRadius: Metrics.Radius.menuItem, style: .continuous)
                .fill(fill)
                .opacity(isHighlighted && !inCard ? 1 : 0)
        }
        .padding(.horizontal, PopoverMetrics.highlightInset)
        .contentShape(.rect)
        // The whole row takes focus, as a menu item does, so the arrow
        // keys can move to it.
        .focusable(isEnabled)
        .modifier(MenuRowFocus(popoverFocus: popoverFocus, ownFocus: $hasOwnFocus, title: focusID))
        .focusEffectDisabled()
        // Return chooses the focused row, as in a menu.
        .onKeyPress(.return) {
            guard isEnabled else { return .ignored }
            action()
            return .handled
        }
        .onHover { isHovering = $0 }
        // In order down the popover, for the arrow keys to follow.
        .preference(key: MenuRowOrder.self, value: isEnabled ? [focusID] : [])
        .accessibilityElement(children: .contain)
    }

    private var mainLine: some View {
        HStack(alignment: alignment, spacing: 8) {
            Button(action: action) {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                    // White on the accent fill; secondary text follows as a
                    // lighter white, as in a menu.
                    .foregroundStyle(textStyle)
            }
            .buttonStyle(.plain)
            // On the button, which is what the key equivalent presses.
            .modifier(OptionalShortcut(key: shortcut))
            .accessibilityLabel(Text(verbatim: accessibilityLabel))
            .accessibilityValue(Text(verbatim: accessibilityValue ?? ""))
            trailing
        }
    }
}

extension PopoverRow where Trailing == EmptyView {
    init(focusID: String, accessibilityLabel: String, accessibilityValue: String? = nil, shortcut: Character? = nil,
         alignment: VerticalAlignment = .center, verticalPadding: CGFloat = 5, minHeight: CGFloat = 0,
         action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.init(focusID: focusID, accessibilityLabel: accessibilityLabel, accessibilityValue: accessibilityValue,
                  shortcut: shortcut, alignment: alignment, verticalPadding: verticalPadding, minHeight: minHeight,
                  action: action, content: content) { EmptyView() }
    }
}

/// A plain menu item: a title, an optional grey line under it, and at the
/// trailing edge a detail or the key equivalent.
struct MenuRow<Trailing: View>: View {
    let title: String
    var subtitle: String?
    /// A symbol before the title, in a small round well.
    var systemImage: String?
    /// A count or state at the trailing edge.
    var detail: String?
    /// The key pressed with Command, shown as a menu shows it.
    var shortcut: Character?
    /// What the arrow keys know the row by; the title unless titles repeat.
    var focusID: String?
    let action: () -> Void
    let trailing: Trailing

    init(title: String, subtitle: String? = nil, systemImage: String? = nil, detail: String? = nil,
         shortcut: Character? = nil, focusID: String? = nil, action: @escaping () -> Void,
         @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.detail = detail
        self.shortcut = shortcut
        self.focusID = focusID
        self.action = action
        self.trailing = trailing()
    }

    @Environment(\.isEnabled) private var isEnabled

    private var trailingText: String? {
        detail ?? shortcut.map { "⌘\(String($0).uppercased())" }
    }

    var body: some View {
        row.environment(\.popoverRowIsMenuItem, true)
    }

    private var row: some View {
        PopoverRow(focusID: focusID ?? title,
                   // The title and its line, not the "⌘Q" drawn for the
                   // eye: VoiceOver announces the shortcut itself.
                   accessibilityLabel: [title, subtitle].compactMap { $0 }.joined(separator: ", "),
                   accessibilityValue: detail,
                   shortcut: shortcut,
                   verticalPadding: 3,
                   minHeight: PopoverMetrics.textRowHeight,
                   action: action) {
            HStack(spacing: 10) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: PopoverMetrics.iconSize, height: PopoverMetrics.iconSize)
                        .background(Circle().fill(.primary.opacity(0.1)))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13))
                        .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(PopoverMetrics.detailFont)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if let trailingText {
                    Text(trailingText)
                        .font(detail != nil ? PopoverMetrics.detailFont : .system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } trailing: {
            trailing
        }
    }
}

extension MenuRow where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, systemImage: String? = nil, detail: String? = nil,
         shortcut: Character? = nil, focusID: String? = nil, action: @escaping () -> Void) {
        self.init(title: title, subtitle: subtitle, systemImage: systemImage, detail: detail, shortcut: shortcut,
                  focusID: focusID, action: action) { EmptyView() }
    }
}

/// Where keyboard focus is in the popover: on the popover itself, which
/// shows nothing, or on a row, named by its focus ID.
enum PopoverFocus: Hashable {
    case popover
    case row(String)
}

extension EnvironmentValues {
    /// The row or item drawn as if the pointer were on it, by its title or
    /// focus ID, so design captures can show hover without a mouse.
    @Entry var forcedHighlight: String? = nil

    /// Set by the popover, so its rows share one focus that the arrow keys
    /// can move.
    @Entry var popoverFocus: FocusState<PopoverFocus?>.Binding? = nil
}

/// The focus IDs of the rows on show, top to bottom. Preferences are
/// gathered in the order the views are laid out, so the arrow keys follow
/// whichever rows the popover has at the moment.
struct MenuRowOrder: PreferenceKey {
    static var defaultValue: [String] { [] }

    static func reduce(value: inout [String], nextValue: () -> [String]) {
        value += nextValue()
    }
}

private struct MenuRowFocus: ViewModifier {
    let popoverFocus: FocusState<PopoverFocus?>.Binding?
    let ownFocus: FocusState<Bool>.Binding
    let title: String

    func body(content: Content) -> some View {
        if let popoverFocus {
            content.focused(popoverFocus, equals: .row(title))
        } else {
            content.focused(ownFocus)
        }
    }
}

struct OptionalShortcut: ViewModifier {
    let key: Character?

    func body(content: Content) -> some View {
        if let key {
            content.keyboardShortcut(KeyEquivalent(key), modifiers: .command)
        } else {
            content
        }
    }
}

/// A row with its reply open: the row, the field and its buttons as one
/// highlighted card, in the hover's grey.
struct PopoverReplyCard: ViewModifier {
    let isOn: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .environment(\.popoverRowInHighlightedCard, isOn)
            .background {
                RoundedRectangle(cornerRadius: Metrics.Radius.menuItem, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.07))
                    .opacity(isOn ? 1 : 0)
                    .padding(.horizontal, PopoverMetrics.highlightInset)
            }
    }
}
