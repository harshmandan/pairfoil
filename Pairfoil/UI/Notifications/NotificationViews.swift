//
//  NotificationViews.swift
//  Pairfoil
//
//  Pieces of a phone notification shown on several surfaces: its header
//  line, its content, its app's icon, its chat text, hidden text, its
//  actions, and the reply field.
//

import SwiftUI
import AppKit

extension PhoneNotification {
    /// What a notification is called where there's one line for it: its
    /// title, or its app's name when the title is empty.
    var displayTitle: String { title.isEmpty ? appName : title }
}

/// The top line of a notification grouped under its app: who it's from,
/// with how long ago it came at the top right.
struct NotificationHeaderLine: View {
    let notification: PhoneNotification
    /// The time's size, a step under the title's.
    var timeFont: Font = .callout

    /// A picture of who it's from, never the app's glyph: that sits with
    /// the app's name.
    private var photo: NSImage? {
        guard !notification.imageIsGlyph, let data = notification.imageData else { return nil }
        return NotificationAppIcon.image(data)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            HStack(spacing: 8) {
                if let photo {
                    Image(nsImage: photo)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 28, height: 28)
                        .clipShape(.circle)
                        .accessibilityHidden(true)
                } else if notification.isFromSystem, notification.imageIsGlyph {
                    // Android's own icon for this notification: battery, Wi-Fi.
                    NotificationAppIcon(appName: notification.appName, glyph: notification.imageData, size: 28)
                }
                Text(notification.displayTitle)
                    .fontWeight(.semibold)
                    .lineLimit(1)
            }
            Spacer()
            // Keeps itself up to date: a quiet list said "now" for an hour.
            RelativeTimeText(notification.date)
                .font(timeFont)
                .foregroundStyle(.secondary)
        }
    }
}

/// What a notification says: its title where the header line doesn't
/// carry it, then its text, a chat's messages, or the note that Android
/// hid them.
struct NotificationContent: View {
    let notification: PhoneNotification
    /// The title on its own line, under a header line that names the app.
    var showsTitle = false
    /// How many lines the text gets before it's cut.
    var lineLimit: Int
    /// Long text can be opened in full with Show More. Without it, line
    /// breaks become spaces: a short preview of text that breaks early
    /// would stop halfway across the card.
    var isExpandable = false
    @State private var isExpanded = false

    /// A long message is cut to a few lines until asked for, so one
    /// notification can't push the rest of the page out of sight.
    private var isLong: Bool {
        notification.text.count > 280 || notification.text.filter(\.isNewline).count > 3
    }

    private var limit: Int? {
        guard isExpandable else { return lineLimit }
        return isLong && !isExpanded ? lineLimit : nil
    }

    var body: some View {
        if showsTitle {
            Text(notification.title)
                .fontWeight(.semibold)
                .lineLimit(1)
        }
        if notification.isRedacted {
            RedactedText()
        } else if !notification.conversation.isEmpty {
            ConversationText(notification: notification)
                .lineLimit(limit)
        } else if !notification.text.isEmpty {
            // The message is the content, so it isn't greyed out.
            if isExpandable {
                Text(notification.text)
                    .textSelection(.enabled)
                    .lineLimit(limit)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(notification.text.joinedLines)
                    .lineLimit(limit)
            }
        }
        // Long text is never empty, so this follows either kind of message.
        if isExpandable, isLong, !notification.isRedacted {
            Button(isExpanded ? "Show Less" : "Show More") {
                withAnimation { isExpanded.toggle() }
            }
            .buttonStyle(.link)
            .font(.callout)
        }
    }
}

/// A one-line reply under a notification or a text. Return sends and
/// Escape backs out only while this field has focus: each open field used
/// to claim Return and Escape for the whole window, so with two open the
/// keys went to whichever field SwiftUI picked.
struct InlineReplyField: View {
    let placeholder: LocalizedStringKey
    @Binding var text: String
    /// The popover's, as a macOS banner's reply: the field with a wide Send
    /// under it, no Cancel (Escape closes it).
    var isCompact = false
    /// Gets the text without its surrounding spaces; never called with none.
    let onSend: (String) -> Void
    let onCancel: () -> Void
    @FocusState private var isFocused: Bool

    private var canSend: Bool { !text.isBlank }

    var body: some View {
        if isCompact {
            // A macOS banner's reply: the field, and Cancel and Send under it.
            VStack(spacing: 8) {
                compactField
                HStack(spacing: 8) {
                    wideButton("Cancel", action: onCancel)
                    wideButton("Send", action: send)
                        .disabled(!canSend)
                }
            }
            .controlSize(.large)
            // Once it's in the window: set while the card was still
            // animating open, the focus didn't take.
            .task {
                try? await Task.sleep(for: .milliseconds(60))
                isFocused = true
            }
        } else {
            row
        }
    }

    /// Wide, in Liquid Glass where macOS has it.
    @ViewBuilder private func wideButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        let label = Text(title).frame(maxWidth: .infinity)
        if #available(macOS 26.0, *) {
            Button(action: action) { label }.buttonStyle(.glass)
        } else {
            Button(action: action) { label }.buttonStyle(.bordered)
        }
    }

    private var field: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.roundedBorder)
            .focused($isFocused)
            .onSubmit(send)
            .onExitCommand(perform: escape)
    }

    /// A plain field on a soft fill: AppKit's bordered field drew its
    /// bezel black for a moment while the card animated open.
    private var compactField: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .focused($isFocused)
            .onSubmit(send)
            .onExitCommand(perform: escape)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Color.primary.opacity(0.08), in: .rect(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isFocused ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.1),
                                  lineWidth: isFocused ? 1.5 : 1)
            }
    }

    private var row: some View {
        HStack(spacing: 8) {
            field
            Button("Cancel", action: onCancel)
            // Drawn as the default button it was, without claiming
            // Return for the whole window.
            Button("Send", action: send)
                .buttonStyle(.borderedProminent)
                .disabled(!canSend)
        }
        .onAppear { isFocused = true }
    }

    private func send() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSend(trimmed)
    }

    /// Clears what's typed first, then closes the field. Only once no reply
    /// is open does Escape reach the popover or the window: it used to
    /// close the popover over a half-typed reply.
    private func escape() {
        if !text.isEmpty {
            text = ""
        } else {
            isFocused = false
            onCancel()
        }
    }
}

/// A chat's recent messages, each sender's name in bold where it changes,
/// as the phone shows them. The first sender is the row's title.
struct ConversationText: View {
    let notification: PhoneNotification

    var body: some View {
        Text(attributed)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var attributed: AttributedString {
        var result = AttributedString()
        var previous = notification.title
        for (index, line) in notification.conversation.enumerated() {
            if index > 0 { result += AttributedString("\n") }
            if !line.sender.isEmpty, line.sender != previous {
                var sender = AttributedString(line.sender + ": ")
                sender.font = .body.weight(.semibold)
                result += sender
                previous = line.sender
            }
            result += AttributedString(line.content)
        }
        return result
    }
}

/// What Android 15 shows apps like KDE Connect instead of a notification it
/// thinks is sensitive, with what can be done about it.
struct RedactedText: View {
    @State private var isShowingHelp = false

    var body: some View {
        HStack(spacing: 6) {
            Text("Android hid this notification's text")
                .foregroundStyle(.secondary)
            Button("Why?", systemImage: "info.circle") { isShowingHelp.toggle() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .popover(isPresented: $isShowingHelp, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Hidden by Android")
                            .font(.headline)
                        Text("Android 15 hides notifications it thinks are sensitive, like sign-in codes, from apps such as KDE Connect. It can be allowed from a computer with adb:")
                            .fixedSize(horizontal: false, vertical: true)
                        Text("adb shell appops set org.kde.kdeconnect_tp RECEIVE_SENSITIVE_NOTIFICATIONS allow")
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .frame(width: 320, alignment: .leading)
                }
        }
    }
}

/// The app a notification came from: its status-bar glyph from the phone,
/// drawn in the text colour as Android draws it, or its initial until the
/// phone has sent one. The phone never sends an app's coloured icon.
struct NotificationAppIcon: View {
    let appName: String
    let glyph: Data?
    /// The notification's own picture, for an app whose glyph hasn't come.
    var picture: Data? = nil
    var size: CGFloat = 20
    /// The app's initial until its glyph comes, where the icon marks where
    /// an app's rows start and leaving it out would leave a gap.
    var showsInitial = false

    /// Decoded once per picture, not on every redraw.
    static func image(_ data: Data) -> NSImage? { ImageCache.image(data, maxPixels: 96) }

    /// Nothing, or the initial, until the phone has sent the app's glyph:
    /// the name beside it already says which app it is.
    var body: some View {
        if let glyph, let image = Self.image(glyph) {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .padding(size * 0.2)
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(.quaternary, in: .rect(cornerRadius: size * 0.26, style: .continuous))
                .accessibilityHidden(true)
        } else if let picture, let image = Self.image(picture) {
            if NotificationImages.isIconOnClearBackground(picture) {
                // An app's icon on a clear background: inset like a glyph,
                // in its own colours.
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(size * 0.18)
                    .frame(width: size, height: size)
                    .background(.quaternary, in: .rect(cornerRadius: size * 0.26, style: .continuous))
                    .accessibilityHidden(true)
            } else {
                // A photo, square or round: it fills the square.
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(.rect(cornerRadius: size * 0.26, style: .continuous))
                    .accessibilityHidden(true)
            }
        } else if showsInitial {
            Text(appName.first.map { String($0).uppercased() } ?? "")
                .font(.system(size: size * 0.5, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(.quaternary, in: .rect(cornerRadius: size * 0.26, style: .continuous))
                .accessibilityHidden(true)
        }
    }
}

/// What can be done about a notification, as small buttons: copy its code,
/// reply, the buttons the notification has on the phone, and dismiss.
struct NotificationQuickActions: View {
    let notification: PhoneNotification
    let device: DeviceViewModel
    /// Opens the reply field, where the surface has one.
    var onReply: (() -> Void)?
    var spacing: CGFloat = 8

    var body: some View {
        if notification.code != nil || !notification.actions.isEmpty || notification.isDismissable
            || (notification.replyId != nil && onReply != nil) {
            HStack(spacing: spacing) {
                if let code = notification.code {
                    CopyCodeButton(code: code)
                }
                if notification.replyId != nil, let onReply {
                    ActionButton(String(localized: "Reply"), action: onReply)
                }
                ForEach(notification.actions, id: \.self) { action in
                    ActionButton(action) { device.perform(action, on: notification) }
                }
                if notification.isDismissable {
                    ActionButton(String(localized: "Dismiss")) { device.dismiss(notification) }
                }
            }
            // Regular push buttons, as the window's other buttons are: the
            // small ones were hard to hit.
        }
    }
}

/// A notification's action, with a symbol for what it does so a row of
/// them reads at a glance, and in red when it deletes something.
struct ActionButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        let look = ActionLook.of(title)
        Button(action: action) {
            if let symbol = look.symbol {
                // The symbol a size smaller, close to its words, the same in
                // every button. A destructive one is red in its symbol only:
                // a red button stood out from everything around it.
                HStack(spacing: 5) {
                    Image(systemName: symbol)
                        .imageScale(.small)
                        .foregroundStyle(look.isDestructive ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    Text(title)
                }
            } else {
                Text(title)
            }
        }
        .accessibilityLabel(Text(title))
    }
}

/// How an action's button looks, from its words: Android sends actions as
/// plain titles in the phone's language, so English ones get a symbol and
/// the rest stay words alone.
nonisolated enum ActionLook {
    case plain
    case symbol(String, destructive: Bool)

    var symbol: String? {
        if case .symbol(let name, _) = self { return name }
        return nil
    }

    var isDestructive: Bool {
        if case .symbol(_, let destructive) = self { return destructive }
        return false
    }

    static func of(_ title: String) -> ActionLook {
        let words = title.lowercased()
        func has(_ word: String) -> Bool { words.contains(word) }
        if has("delete") || has("remove") || has("block") || has("spam") { return .symbol("trash", destructive: true) }
        if has("mark as read") || has("mark read") || words == "read" { return .symbol("envelope.open", destructive: false) }
        if has("reply") || has("respond") { return .symbol("arrowshape.turn.up.left", destructive: false) }
        if has("dismiss") || has("close") || has("clear") { return .symbol("xmark", destructive: false) }
        if has("archive") { return .symbol("archivebox", destructive: false) }
        if has("mute") || has("silence") { return .symbol("bell.slash", destructive: false) }
        if has("snooze") || has("later") || has("remind") { return .symbol("clock", destructive: false) }
        if has("call") { return .symbol("phone", destructive: false) }
        if has("like") || has("thumbs") { return .symbol("hand.thumbsup", destructive: false) }
        if has("copy") { return .symbol("doc.on.doc", destructive: false) }
        if has("open") || has("view") || has("show") { return .symbol("arrow.up.forward.app", destructive: false) }
        if has("pay") { return .symbol("creditcard", destructive: false) }
        return .plain
    }
}

/// Copies a verification code and says so for a moment.
struct CopyCodeButton: View {
    let code: String
    /// Just the code, where there's no room for "Copy".
    var isCompact = false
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
            // Laid out as the other action buttons: the symbol a size
            // smaller, 5 points from its words.
            HStack(spacing: 5) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .imageScale(.small)
                Text(copied ? String(localized: "Copied") : (isCompact ? code : String(localized: "Copy \(code)")))
            }
                .monospacedDigit()
                // In the accent colour: copying the code is what a row
                // with one is for, so it stands out from the rest.
                .foregroundStyle(.tint)
        }
        .accessibilityLabel(copied ? "Copied" : "Copy code \(code.map(String.init).joined(separator: " "))")
        .help("Copy the code \(code)")
    }
}
