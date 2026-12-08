//
//  PopoverRows.swift
//  Pairfoil
//
//  The popover's building blocks: sections, action tiles, notification and
//  message rows, and menu-style rows.
//

import SwiftUI

/// A section of the popover. The popover is already a panel, so a section is
/// only padding; dividers set the sections apart.
struct PopoverCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A small action button for a row of them: the symbol over its name.
struct ActionTile: View {
    let title: String
    let systemImage: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.body)
                    .frame(height: 18)
                Text(title)
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
            // Full strength when it can be used, dimmed when it can't:
            // forcing .primary hid the disabled look.
            .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
        }
        .glassButton()
        .buttonBorderShape(.roundedRectangle(radius: Metrics.Radius.tile))
    }
}

/// One notification in the popover: who it's from and what it says, on two
/// lines. A sign-in code can be copied without leaving the popover.
struct PopoverNotificationRow: View {
    let item: PhoneNotification
    let open: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.displayTitle)
                            .fontWeight(.medium)
                            .lineLimit(1)
                        Text(item.title.isEmpty ? "" : item.appName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .layoutPriority(-1)
                    }
                    if !item.text.isEmpty {
                        Text(item.text)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if let code = item.code {
                CopyCodeButton(code: code, isCompact: true)
                    .controlSize(.small)
                    .fixedSize()
            } else {
                Text(item.date, format: .dateTime.hour().minute())
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        // Indented to the row titles above, past their icons.
        .padding(.leading, Metrics.popoverRowIndent)
        .padding(.trailing, 8)
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
    }
}

/// An unread conversation in the popover: who and what, as a notification
/// row is, with a reply field that opens under it.
struct PopoverMessageRow: View {
    let preview: MenuBarMessages.Preview
    let date: Date
    @Binding var isReplying: Bool
    @Binding var draft: String
    let open: () -> Void
    let send: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(preview.title)
                            .fontWeight(.medium)
                            .lineLimit(1)
                        Text(preview.snippet)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)

                if isReplying {
                    Button("Cancel", systemImage: "xmark") { isReplying = false }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Cancel reply")
                        .accessibilityLabel("Cancel reply")
                } else {
                    Text(date, format: .dateTime.hour().minute())
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Button("Reply", systemImage: "arrowshape.turn.up.left") { isReplying = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Reply")
                        // Several rows each have one; the name says which.
                        .accessibilityLabel("Reply to \(preview.title)")
                }
            }

            if isReplying {
                // The model sends its own copy of the draft, so the text
                // passed back isn't needed.
                InlineReplyField(placeholder: "Text Message", text: $draft, isCompact: true) { _ in
                    send()
                } onCancel: {
                    isReplying = false
                }
            }
        }
        // Indented to the row titles above, past their icons.
        .padding(.leading, Metrics.popoverRowIndent)
        .padding(.trailing, 8)
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
    }
}

/// A full-width row that highlights on hover or keyboard focus, like an
/// NSMenu item, with a detail or its key equivalent at the trailing edge.
struct MenuRow: View {
    let title: LocalizedStringResource
    let systemImage: String
    /// A count or state shown at the trailing edge ("3", "2 unread").
    var detail: LocalizedStringResource?
    /// The key pressed with Command, if the row has an equivalent.
    var shortcut: Character?
    let action: () -> Void
    @State private var isHovering = false
    /// The popover's focus, which the arrow keys move from row to row.
    @Environment(\.popoverFocus) private var popoverFocus
    /// Focus outside a popover, where nothing moves it but Tab.
    @FocusState private var hasOwnFocus: Bool

    private var trailing: String? {
        detail.map { String(localized: $0) } ?? shortcut.map { "⌘\(String($0).uppercased())" }
    }

    /// The row's name in the popover's focus and its order of rows.
    private var id: String { String(localized: title) }

    private var isFocused: Bool {
        popoverFocus.map { $0.wrappedValue == .row(id) } ?? hasOwnFocus
    }

    /// Focus is drawn as a menu draws it, the row highlighted: the hover
    /// highlight alone left keyboard users with no sign of where they were.
    private var isHighlighted: Bool { isHovering || isFocused }

    private static let highlightedText = Color(nsColor: .selectedMenuItemTextColor)

    var body: some View {
        Button(action: action) {
            HStack {
                // One icon column, so titles line up whatever the symbol's width.
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: systemImage)
                        .frame(width: 20)
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                if let trailing {
                    Text(trailing)
                        .monospacedDigit()
                        .foregroundStyle(isHighlighted ? AnyShapeStyle(Self.highlightedText.opacity(0.8)) : AnyShapeStyle(.secondary))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .foregroundStyle(isHighlighted ? AnyShapeStyle(Self.highlightedText) : AnyShapeStyle(.primary))
            .background(isHighlighted ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), in: .rect(cornerRadius: Metrics.Radius.menuItem, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // The whole row takes focus, as a menu item does, so the arrow
        // keys can move to it.
        .focusable()
        .modifier(MenuRowFocus(popoverFocus: popoverFocus, ownFocus: $hasOwnFocus, title: id))
        .focusEffectDisabled()
        // Return chooses the focused row, as in a menu. Space is left to
        // the button, which takes it when Keyboard Navigation is on.
        .onKeyPress(.return) {
            action()
            return .handled
        }
        .onHover { isHovering = $0 }
        // In order down the popover, for the arrow keys to follow.
        .preference(key: MenuRowOrder.self, value: [id])
        // The title and its detail, not the "⌘Q" drawn for the eye:
        // VoiceOver read the glyphs, and announces the shortcut itself.
        .accessibilityLabel(Text(title))
        .accessibilityValue(detail.map { Text($0) } ?? Text(verbatim: ""))
        .modifier(OptionalShortcut(key: shortcut))
    }
}

/// Where keyboard focus is in the popover: on the popover itself, which
/// shows nothing, or on a menu row, named by its title.
enum PopoverFocus: Hashable {
    case popover
    case row(String)
}

extension EnvironmentValues {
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
