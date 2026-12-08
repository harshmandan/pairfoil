//
//  PopoverRows.swift
//  Pairfoil
//
//  The popover's notification and message rows: menu items (PopoverMenu)
//  with who it's from on the first line and what it says under it.
//

import SwiftUI

/// One notification: who it's from and what it says. A sign-in code can
/// be copied without leaving the popover.
struct PopoverNotificationRow: View {
    let item: PhoneNotification
    /// The app's glyph, as the window shows beside the app's name.
    var glyph: Data?
    let open: () -> Void

    var body: some View {
        MenuRow(title: item.displayTitle,
                subtitle: [item.title.isEmpty ? nil : item.appName, item.text.isEmpty ? nil : item.text]
                    .compactMap { $0 }.joined(separator: " – "),
                icon: .glyph(glyph.flatMap(NotificationAppIcon.image), placeholder: "app.badge"),
                detail: item.code == nil ? item.date.formatted(.dateTime.hour().minute()) : nil,
                focusID: "notification-\(item.id)",
                action: open) {
            if let code = item.code {
                CopyCodeButton(code: code, isCompact: true)
                    .buttonStyle(.borderless)
                    .font(PopoverMetrics.detailFont)
                    .fixedSize()
            }
        }
    }
}

/// An unread conversation: who and what, with a reply field that opens
/// under it.
struct PopoverMessageRow: View {
    let preview: MenuBarMessages.Preview
    let threadId: Int64
    let date: Date
    @Binding var isReplying: Bool
    @Binding var draft: String
    let open: () -> Void
    let send: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            MenuRow(title: preview.title, subtitle: preview.snippet,
                    detail: isReplying ? nil : date.formatted(.dateTime.hour().minute()),
                    focusID: "thread-\(threadId)", action: open) {
                if isReplying {
                    Button("Cancel", systemImage: "xmark") { isReplying = false }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Cancel reply")
                        .accessibilityLabel("Cancel reply")
                } else {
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
                .padding(.horizontal, PopoverMetrics.textInset)
                .padding(.bottom, 4)
            }
        }
    }
}
