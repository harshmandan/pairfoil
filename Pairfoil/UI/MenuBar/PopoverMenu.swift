//
//  PopoverMenu.swift
//  Pairfoil
//
//  The popover's menu pieces, after macOS's own menu bar menus (Control
//  Center's Sound menu): rows that highlight edge to edge on hover, round
//  icons that turn blue when on, small grey section labels, thin
//  separators, and plain text rows at the foot. No bordered buttons: in a
//  menu, the row is the control.
//

import AppKit
import SwiftUI

/// Sizes shared by every row, so the popover reads as one menu.
enum PopoverMetrics {
    /// From the popover's edge to the highlight, and from the highlight to
    /// the row's content: together Control Center's 16 pt inset.
    static let highlightInset: CGFloat = 6
    static let contentInset: CGFloat = 10
    static var textInset: CGFloat { highlightInset + contentInset }
    /// A round icon, as Control Center's device rows have.
    static let iconSize: CGFloat = 26
    static let iconRowHeight: CGFloat = 30
    static let textRowHeight: CGFloat = 22
    static let titleFont = Font.system(size: 13)
    static let detailFont = Font.system(size: 11)
    static let labelFont = Font.system(size: 11, weight: .semibold)
}

/// What sits at a row's leading edge.
enum MenuRowIcon {
    /// A plain text row, as the menu's last items are.
    case none
    /// A round icon: grey, or blue with a white glyph when `isOn`.
    case round(String, isOn: Bool = false)
    /// A picture in a rounded square the size of a round icon (album art).
    case picture(NSImage?, placeholder: String)
    /// An app's one-colour glyph, as Android sends it, in a round icon.
    case glyph(NSImage?, placeholder: String)
}

/// A round icon as Control Center draws them: a grey circle, or a blue one
/// with a white glyph for what's on or active.
struct RoundIcon: View {
    let systemImage: String
    var isOn = false
    var size: CGFloat = PopoverMetrics.iconSize
    /// On a highlighted row: white on the blue, as the row's text is. A
    /// grey circle there turned muddy.
    var isHighlighted = false

    private var fill: AnyShapeStyle {
        if isHighlighted { return AnyShapeStyle(.white.opacity(isOn ? 0.3 : 0.2)) }
        // 10% all but vanished on the dark menu material.
        return isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.16))
    }

    var body: some View {
        Image(systemName: systemImage)
            // Control Center's glyphs fill a little over half the circle.
            .font(.system(size: size * 0.56, weight: .medium))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(isOn || isHighlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(width: size, height: size)
            .background { Circle().fill(fill) }
            .accessibilityHidden(true)
    }
}

/// A small grey label over a group of rows ("Phone", "Nearby"), with an
/// optional detail at the trailing edge ("3 unread").
struct PopoverSectionLabel: View {
    let title: String
    var detail: String?
    /// A spinner at the trailing edge, as the Wi-Fi menu shows while it
    /// scans.
    var isBusy = false

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            if let detail {
                Text(detail).monospacedDigit()
            }
            if isBusy {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityLabel(Text("Searching"))
            }
        }
        .font(PopoverMetrics.labelFont)
        .foregroundStyle(.secondary)
        .padding(.horizontal, PopoverMetrics.textInset)
        .padding(.top, 8)
        .padding(.bottom, 1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The thin line between a menu's groups.
struct PopoverSeparator: View {
    var body: some View {
        Divider()
            .padding(.horizontal, PopoverMetrics.textInset)
            .padding(.vertical, 5)
    }
}

/// A menu item: the whole row highlights on hover or keyboard focus and
/// chooses on click or Return. An icon, a title with an optional grey line
/// under it, and at the trailing edge a detail, the key equivalent, or
/// controls of its own (`trailing`), which sit outside the row's button so
/// they take their own clicks.
struct MenuRow<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var icon: MenuRowIcon = .none
    /// The menu's title row: the name in bold, as Control Center's
    /// module headers are.
    var isHeader = false
    /// A count or state at the trailing edge ("3", "Paused until 14:20").
    var detail: String?
    /// The key pressed with Command, shown as a menu shows it.
    var shortcut: Character?
    /// What the arrow keys know the row by; the title unless titles repeat.
    var focusID: String?
    /// Read out after the title: "On", "Off", a code.
    var accessibilityValue: String?
    let action: () -> Void
    let trailing: Trailing

    init(title: String, subtitle: String? = nil, icon: MenuRowIcon = .none, isHeader: Bool = false,
         detail: String? = nil, shortcut: Character? = nil, focusID: String? = nil,
         accessibilityValue: String? = nil, action: @escaping () -> Void, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.isHeader = isHeader
        self.detail = detail
        self.shortcut = shortcut
        self.focusID = focusID
        self.accessibilityValue = accessibilityValue
        self.action = action
        self.trailing = trailing()
    }

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    /// The popover's focus, which the arrow keys move from row to row.
    @Environment(\.popoverFocus) private var popoverFocus
    /// Focus outside a popover, where nothing moves it but Tab.
    @FocusState private var hasOwnFocus: Bool

    private var id: String { focusID ?? title }

    private var isFocused: Bool {
        popoverFocus.map { $0.wrappedValue == .row(id) } ?? hasOwnFocus
    }

    @Environment(\.forcedHighlight) private var forcedHighlight

    /// Focus is drawn as hover is, so keyboard users see where they are.
    private var isHighlighted: Bool { isEnabled && (isHovering || isFocused || forcedHighlight == id) }

    private var hasIcon: Bool {
        if case .none = icon { return false }
        return true
    }

    private var trailingText: String? {
        detail ?? shortcut.map { "⌘\(String($0).uppercased())" }
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: action) {
                HStack(spacing: 9) {
                    leadingIcon
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title)
                            .font(isHeader ? PopoverMetrics.titleFont.weight(.semibold) : PopoverMetrics.titleFont)
                            .foregroundStyle(!isEnabled ? AnyShapeStyle(.tertiary)
                                             : isHighlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                            .lineLimit(1)
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(PopoverMetrics.detailFont)
                                .foregroundStyle(isHighlighted ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 8)
                    if let trailingText {
                        Text(trailingText)
                            .font(detail != nil ? PopoverMetrics.detailFont : PopoverMetrics.titleFont)
                            .monospacedDigit()
                            .foregroundStyle(isHighlighted ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // On the button, which is what the key equivalent presses.
            .modifier(OptionalShortcut(key: shortcut))
            // The title and its line, not the "⌘Q" drawn for the eye:
            // VoiceOver read the glyphs, and announces the shortcut itself.
            .accessibilityLabel(Text(verbatim: [title, subtitle].compactMap { $0 }.joined(separator: ", ")))
            .accessibilityValue(Text(verbatim: accessibilityValue ?? detail ?? ""))
            trailing
        }
        .padding(.horizontal, PopoverMetrics.contentInset)
        .padding(.vertical, hasIcon ? 2 : 3)
        .frame(minHeight: hasIcon ? PopoverMetrics.iconRowHeight : PopoverMetrics.textRowHeight)
        .background {
            RoundedRectangle(cornerRadius: Metrics.Radius.menuItem, style: .continuous)
                // The accent colour, as NSMenu highlights its items (the user's
                // choice, or graphite), with white text.
                .fill(isHighlighted ? AnyShapeStyle(Color(nsColor: .controlAccentColor)) : AnyShapeStyle(.clear))
        }
        .padding(.horizontal, PopoverMetrics.highlightInset)
        .contentShape(.rect)
        // The whole row takes focus, as a menu item does, so the arrow
        // keys can move to it.
        .focusable(isEnabled)
        .modifier(MenuRowFocus(popoverFocus: popoverFocus, ownFocus: $hasOwnFocus, title: id))
        .focusEffectDisabled()
        // Return chooses the focused row, as in a menu.
        .onKeyPress(.return) {
            guard isEnabled else { return .ignored }
            action()
            return .handled
        }
        .onHover { isHovering = $0 }
        // In order down the popover, for the arrow keys to follow.
        .preference(key: MenuRowOrder.self, value: isEnabled ? [id] : [])
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var leadingIcon: some View {
        switch icon {
        case .none:
            EmptyView()
        case .round(let symbol, let isOn):
            RoundIcon(systemImage: symbol, isOn: isOn, isHighlighted: isHighlighted)
                .opacity(isEnabled ? 1 : 0.5)
        case .glyph(let image, let placeholder):
            Group {
                if let image {
                    Image(nsImage: image)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .padding(PopoverMetrics.iconSize * 0.24)
                } else {
                    Image(systemName: placeholder)
                        .font(.system(size: PopoverMetrics.iconSize * 0.5, weight: .medium))
                }
            }
            .foregroundStyle(isHighlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(width: PopoverMetrics.iconSize, height: PopoverMetrics.iconSize)
            .background(Circle().fill(isHighlighted ? AnyShapeStyle(.white.opacity(0.2)) : AnyShapeStyle(.primary.opacity(0.16))))
            .accessibilityHidden(true)
        case .picture(let image, let placeholder):
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: placeholder)
                        .font(.system(size: PopoverMetrics.iconSize * 0.56, weight: .medium))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.primary.opacity(0.16))
                }
            }
            .frame(width: PopoverMetrics.iconSize, height: PopoverMetrics.iconSize)
            .clipShape(.rect(cornerRadius: 5, style: .continuous))
            .accessibilityHidden(true)
        }
    }
}

extension MenuRow where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, icon: MenuRowIcon = .none, isHeader: Bool = false,
         detail: String? = nil, shortcut: Character? = nil, focusID: String? = nil,
         accessibilityValue: String? = nil, action: @escaping () -> Void) {
        self.init(title: title, subtitle: subtitle, icon: icon, isHeader: isHeader, detail: detail, shortcut: shortcut,
                  focusID: focusID, accessibilityValue: accessibilityValue, action: action) { EmptyView() }
    }
}

/// Where keyboard focus is in the popover: on the popover itself, which
/// shows nothing, or on a menu row, named by its title.
enum PopoverFocus: Hashable {
    case popover
    case row(String)
}

extension EnvironmentValues {
    /// The row or item drawn as if the pointer were on it, by its title or
    /// focus ID, so design captures can show hover without a mouse.
    @Entry var forcedHighlight: String? = nil

    /// Set by the popover, so its menu rows share one focus that the arrow
    /// keys can move.
    @Entry var popoverFocus: FocusState<PopoverFocus?>.Binding? = nil
}

/// The titles of the menu rows on show, top to bottom. Preferences are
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
