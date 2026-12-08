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
        .buttonBorderShape(.roundedRectangle(radius: 10))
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
                        Text(item.title.isEmpty ? item.appName : item.title)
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
        .padding(.leading, 36)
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
    @FocusState private var isFieldFocused: Bool

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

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
                } else {
                    Text(date, format: .dateTime.hour().minute())
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Button("Reply", systemImage: "arrowshape.turn.up.left") { isReplying = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Reply")
                }
            }

            if isReplying {
                HStack(spacing: 6) {
                    TextField("Text Message", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .focused($isFieldFocused)
                        .onSubmit { if canSend { send() } }
                    Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .font(.title3)
                        .disabled(!canSend)
                        .help("Send")
                }
                .controlSize(.small)
                .onAppear { isFieldFocused = true }
            }
        }
        // Indented to the row titles above, past their icons.
        .padding(.leading, 36)
        .padding(.trailing, 8)
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
    }
}

/// A full-width row that highlights on hover or keyboard focus, like an
/// NSMenu item, with a detail or its key equivalent at the trailing edge.
struct MenuRow: View {
    let title: String
    let systemImage: String
    /// A count or state shown at the trailing edge ("3", "2 unread").
    var detail: String?
    /// The key pressed with Command, if the row has an equivalent.
    var shortcut: Character?
    let action: () -> Void
    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    private var trailing: String? {
        detail ?? shortcut.map { "⌘\(String($0).uppercased())" }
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
            .background(isHighlighted ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        // The title and its detail, not the "⌘Q" drawn for the eye:
        // VoiceOver read the glyphs, and announces the shortcut itself.
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
        .modifier(OptionalShortcut(key: shortcut))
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
