//
//  ConversationView.swift
//  Pairfoil
//
//  One conversation: its header, messages, and the field to reply in.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers
import QuickLook

struct ConversationView: View {
    let thread: SMSConversation
    let device: DeviceViewModel
    @FocusState private var isComposerFocused: Bool
    /// The message field's height, which grows with its text, so the last
    /// message always clears it.
    @State private var composerHeight: CGFloat = 56

    var body: some View {
        // The header and the message field float over the conversation with
        // nothing behind them.
        MessageList(thread: thread, device: device, topRoom: 86, bottomRoom: composerHeight)
            .overlay(alignment: .top) {
                HoverBlurBar(edge: .top) {
                    ConversationHeader(thread: thread, device: device)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 60)
                        .padding(.top, 8)
                        .padding(.bottom, 14)
                        // New Message at the conversation's top-leading
                        // corner, where Messages has it.
                        .overlay(alignment: .topLeading) {
                            // Drawn to the toolbar's own measure, a 36 pt glass
                            // circle with its centre 26 pt down, so it reads as
                            // one of the toolbar's buttons. A glass button style
                            // adds padding of its own and comes out larger.
                            Button { device.composeRequests += 1 } label: {
                                Image(systemName: "square.and.pencil")
                                    .font(.system(size: 16, weight: .medium))
                                    .frame(width: 36, height: 36)
                                    .glassCircle()
                                    .contentShape(.circle)
                            }
                            .buttonStyle(.plain)
                            .keyboardShortcut("n", modifiers: .command)
                            .help("New Message")
                            .accessibilityLabel("New Message")
                            .padding(.leading, 12)
                            .padding(.top, 8)
                        }
                }
            }
            .overlay(alignment: .bottom) {
                // Nothing behind the message field, hovered or not: it floats,
                // and only the header takes a band under the pointer.
                replyArea
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
            }
            .ignoresSafeArea(.container, edges: .top)
    }

    /// The message field, or for an RCS chat that can't be answered from
    /// here, why not.
    @ViewBuilder private var replyArea: some View {
        switch device.replyMode(for: thread) {
        case .sms:
            MessageComposer(device: device, thread: thread, isFocused: $isComposerFocused) { message in
                guard !thread.addresses.isEmpty, !thread.isRCSOnly else { return }
                // Every address in the thread, so a group reply reaches everyone.
                device.sendSMS(to: thread.addresses, message: message.text, threadId: thread.threadId,
                               subId: message.sim, attachments: message.attachments)
            }
        case .notification(let notification):
            MessageComposer(device: device, thread: thread, isRCSReply: true, isFocused: $isComposerFocused) { message in
                device.replyInRCSChat(message.text, thread: thread, through: notification)
                device.markThreadRead(thread.threadId)
            }
        case .unavailable(let smsPossible):
            RCSReadOnlyNote(smsPossible: smsPossible) {
                device.smsChosenForRCS.insert(thread.threadId)
            }
        }
    }
}

/// Under an RCS chat that can't be answered from this Mac: RCS goes out
/// only as a reply to the chat's notification, and the phone no longer
/// shows one. A text is sent instead only when the person asks for it.
struct RCSReadOnlyNote: View {
    let smsPossible: Bool
    let sendSMSInstead: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            Text("Reply to this RCS chat on your phone. You can reply here while its notification is showing on the phone.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if smsPossible {
                Button("Send a Text Message Instead", action: sendSMSInstead)
                    .buttonStyle(.link)
                    .font(.callout)
                    .help("Reply by SMS, outside the RCS chat")
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .glassCapsule()
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// Who the conversation is with, as in Messages: the avatar resting on the
/// top of a glass capsule with the name. Clicking it shows the number.
struct ConversationHeader: View {
    let thread: SMSConversation
    let device: DeviceViewModel
    @State private var isShowingDetails = false

    private var title: String { device.title(for: thread) }

    var body: some View {
        Button { isShowingDetails = true } label: {
            // Negative spacing: the avatar just rests on the capsule's top edge.
            VStack(spacing: -7) {
                InitialsAvatar(name: title, size: 40, photo: device.photo(for: thread),
                               isSenderID: device.isSenderID(thread))
                    .zIndex(1)
                HStack(spacing: 5) {
                    Text(title)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .padding(.top, 9)
                .padding(.bottom, 6)
                .frame(maxWidth: 300)
                .fixedSize()
                .glassCapsule(interactive: true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Show details")
        .accessibilityLabel("\(title), details")
        .popover(isPresented: $isShowingDetails, arrowEdge: .bottom) {
            VStack(spacing: 10) {
                InitialsAvatar(name: title, size: 64, photo: device.photo(for: thread),
                               isSenderID: device.isSenderID(thread))
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                ForEach(DeviceViewModel.unique(thread.addresses), id: \.self) { address in
                    HStack(spacing: 8) {
                        Text(address)
                            .textSelection(.enabled)
                            .foregroundStyle(.secondary)
                        Button("Copy", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(address, forType: .string)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Copy \(address)")
                        .accessibilityLabel("Copy \(address)")
                    }
                }
            }
            .padding(20)
            .frame(minWidth: 220)
        }
    }
}

/// A conversation's messages, newest at the bottom. A time stamp opens each
/// stretch of conversation, and a run of messages from one side sits close
/// together.
struct MessageList: View {
    let thread: SMSConversation
    let device: DeviceViewModel
    /// Room left clear at each end for what floats over the conversation.
    var topRoom: CGFloat = 0
    var bottomRoom: CGFloat = 0

    private enum Entry: Identifiable {
        case stamp(Date)
        /// `startsRun` is false for a message that follows one from the same
        /// side. `sender` names who wrote an incoming message in a group, over
        /// the first of a run. `speaker` is who wrote an incoming message,
        /// for VoiceOver, which has no run to see.
        /// `marksRCS` labels the first of a run of RCS messages.
        case message(SMSMessage, startsRun: Bool, sender: String?, speaker: String?, marksRCS: Bool)

        var id: String {
            switch self {
            case .stamp(let date): "stamp-\(date.timeIntervalSince1970)"
            case .message(let message, _, _, _, _): "message-\(message.id)"
            }
        }
    }

    /// A pause this long starts a new stretch, with its own time stamp.
    private static let stampGap: TimeInterval = 15 * 60

    private var entries: [Entry] {
        var result: [Entry] = []
        var previous: SMSMessage?
        let title = device.title(for: thread)
        /// The group sender last named, who the run under them is from.
        var runSender: String?
        // The plugin keeps each thread sorted oldest first.
        for message in thread.messages {
            let isNewDay = previous.map { !Calendar.current.isDate(message.date, inSameDayAs: $0.date) } ?? true
            let isNewStretch = isNewDay || previous.map { message.date.timeIntervalSince($0.date) > Self.stampGap } ?? true
            if isNewStretch { result.append(.stamp(message.date)) }
            // As in Messages, a group names the sender once for a run of their
            // messages, and again at the start of each day.
            let sender = thread.showsSender(of: message, after: isNewDay ? nil : previous)
                ? message.sender.map(device.name(for:)) : nil
            if let sender { runSender = sender }
            // A group message with no name over it is from the run's sender;
            // anything else incoming is from the conversation's one person.
            let speaker: String? = message.isOutgoing ? nil
                : sender ?? (thread.isGroup && message.sender != nil ? runSender : nil) ?? title
            let startsRun = isNewStretch || previous?.isOutgoing != message.isOutgoing
            // Said once per run, as the sender's name is, so a person's
            // thread shows where its texts give way to RCS.
            let marksRCS = message.isRCS && (startsRun || sender != nil || previous?.isRCS != true)
            result.append(.message(message, startsRun: startsRun, sender: sender, speaker: speaker, marksRCS: marksRCS))
            previous = message
        }
        return result
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                // An RCS-only chat has only what arrived while connected.
                if !thread.isRCSOnly {
                    Button("Load Earlier Messages") { device.loadEarlierMessages(thread.threadId) }
                        .buttonStyle(.link)
                        .font(.callout)
                        .padding(.top, 12)
                }
                ForEach(entries) { entry in
                    switch entry {
                    case .stamp(let date):
                        MessageDate.stamp(date)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 16)
                            .padding(.bottom, 6)
                            // A heading per stretch, so VoiceOver can jump
                            // through the conversation by time.
                            .accessibilityAddTraits(.isHeader)
                    case .message(let message, let startsRun, let sender, let speaker, let marksRCS):
                        MessageBubble(message: message, device: device, senderName: sender, speaker: speaker,
                                      marksRCS: marksRCS)
                            .padding(.top, startsRun || sender != nil || marksRCS ? 8 : 2)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .contentMargins(.top, topRoom, for: .scrollContent)
        .contentMargins(.bottom, bottomRoom, for: .scrollContent)
        .defaultScrollAnchor(.bottom)
        // No system edge effect under the toolbar: the header's own
        // blur-on-hover is the only thing that should appear there.
        .noTopScrollEdge()
    }
}

struct MessageBubble: View {
    let message: SMSMessage
    let device: DeviceViewModel
    /// Shown above an incoming message in a group, so you know who wrote it.
    var senderName: String? = nil
    /// Who wrote an incoming message, said by VoiceOver on every bubble.
    var speaker: String? = nil
    /// Labels the first of a run of RCS messages.
    var marksRCS = false

    private var spokenSender: String? { message.isOutgoing ? nil : speaker ?? senderName }

    private var alignment: Alignment { message.isOutgoing ? .trailing : .leading }
    /// Sent (or sending, or failed) texts fill with the accent colour.
    private var isFilled: Bool { message.isOutgoing && !message.isDraft }

    var body: some View {
        VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
            if senderName != nil || marksRCS {
                HStack(spacing: 5) {
                    if let senderName {
                        Text(senderName)
                            .lineLimit(1)
                    }
                    if marksRCS { RCSTag() }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                // Said with the bubble instead.
                .accessibilityHidden(true)
            }
            // Pictures sit above the bubble on their own, as in Messages.
            ForEach(message.attachments) { attachment in
                AttachmentView(attachment: attachment, sender: spokenSender) { device.openAttachment(attachment) }
            }
            if !message.body.isEmpty {
                Text(message.body)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .foregroundStyle(isFilled ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                    .background(
                        isFilled ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.08)),
                        in: .rect(cornerRadius: Metrics.Radius.bubble, style: .continuous)
                    )
                    // A draft is outlined, not filled: nobody has seen it.
                    .overlay {
                        if message.isDraft {
                            RoundedRectangle(cornerRadius: Metrics.Radius.bubble, style: .continuous)
                                .strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        }
                    }
                    // Who and what, then when: the side and the hover tag
                    // that show these aren't seen by VoiceOver.
                    .accessibilityLabel(MessageSpeech.label(body: message.body, from: spokenSender))
                    .accessibilityValue(MessageSpeech.value(date: message.date, isFailed: message.isFailed,
                                                            isDraft: message.isDraft, isRCS: message.isRCS))            }
            // As in Messages: a text that didn't go out says so under it,
            // rather than looking sent.
            // The bubble's value says these when there is a bubble.
            if message.isFailed {
                HStack(spacing: 8) {
                    Label("Not Delivered", systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .accessibilityHidden(!message.body.isEmpty)
                    if device.canRetrySMS(message) {
                        // Sends the same words again, to the same people from
                        // the same SIM; the new attempt takes this one's place.
                        Button("Try Again") { device.retrySMS(message) }
                            .buttonStyle(.link)
                            .disabled(!device.isConnected)
                            .help("Send this message again")
                    }
                }
                .font(.caption)
            } else if message.isDraft {
                Text("Draft")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(!message.body.isEmpty)
            }
        }
        .help(message.date.formatted(date: .abbreviated, time: .shortened))
        // A bubble takes at most about two thirds of the conversation's
        // width, so a long text stays readable and its side stays obvious.
        .containerRelativeFrame(.horizontal, alignment: alignment) { width, _ in width * 0.68 }
        .frame(maxWidth: .infinity, alignment: alignment)
    }
}

/// A text's photo or file: the phone's small preview where there is one,
/// else the file's kind. A click opens it, fetching it from the phone first.
struct AttachmentView: View {
    let attachment: SMSAttachment
    /// Who sent it, for VoiceOver; nil when it was this Mac's user.
    var sender: String? = nil
    let open: () -> Void
    /// The fetched file in the Quick Look panel, if it's open.
    @State private var previewURL: URL?

    /// The phone's preview, decoded once per attachment.
    private var thumbnail: NSImage? {
        guard let encoded = attachment.encodedThumbnail, let data = Data(base64Encoded: encoded) else { return nil }
        return ImageCache.image(data, key: attachment.uniqueIdentifier, maxPixels: 400)
    }

    private var kind: String {
        UTType(mimeType: attachment.mimeType)?.localizedDescription?.capitalized ?? String(localized: "Attachment")
    }

    var body: some View {
        Button(action: open) {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 200, height: 200)
                    .clipShape(.rect(cornerRadius: Metrics.Radius.bubble, style: .continuous))
            } else {
                Label(kind, systemImage: attachment.mimeType.hasPrefix("audio") ? "waveform" : "doc")
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(0.08), in: .rect(cornerRadius: Metrics.Radius.bubble, style: .continuous))
            }
        }
        .buttonStyle(.plain)
        .help(attachment.localURL == nil ? "Get from phone and open" : "Open")
        .accessibilityLabel(MessageSpeech.attachmentLabel(kind: kind, from: sender))
        .accessibilityHint(attachment.localURL == nil ? "Gets it from the phone and opens it" : "Opens it")
        // Only once fetched: before that there's no file to look at.
        .contextMenu {
            if let url = attachment.localURL {
                Button("Open", action: open)
                Button("Quick Look") { previewURL = url }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
        .quickLookPreview($previewURL)
    }
}

/// How VoiceOver says a text: who sent it and what it says, then when.
/// The screen shows who by the bubble's side and the name over a run, and
/// when by a stamp over a stretch, neither of which a bubble alone carries.
enum MessageSpeech {
    /// "You: On my way" or "Alex: See you at 8". `sender` is nil for a
    /// text this Mac's user sent.
    static func label(body: String, from sender: String?) -> String {
        let who = sender ?? String(localized: "You", comment: "VoiceOver: who sent a text, when it was the user")
        return String(localized: "\(who): \(body)", comment: "VoiceOver: a text, as sender: message")
    }

    /// "Photo from Alex", or "Photo you sent".
    static func attachmentLabel(kind: String, from sender: String?) -> String {
        guard let sender else {
            return String(localized: "\(kind) you sent", comment: "VoiceOver: an attachment the user sent, such as Photo")
        }
        return String(localized: "\(kind) from \(sender)", comment: "VoiceOver: an attachment and who sent it")
    }

    /// When it was sent, and whether it didn't go out.
    static func value(date: Date, isFailed: Bool, isDraft: Bool, isRCS: Bool = false) -> String {
        let when = date.formatted(date: .abbreviated, time: .shortened)
        if isRCS { return String(localized: "\(when), RCS", comment: "VoiceOver: a chat message from an RCS notification") }
        if isFailed { return String(localized: "\(when), not delivered", comment: "VoiceOver: a text that failed to send") }
        if isDraft { return String(localized: "\(when), draft", comment: "VoiceOver: a text not sent yet") }
        return when
    }
}

enum MessageDate {
    /// The stamp over a stretch of conversation: the day in bold, then the
    /// time, as in Messages ("Today 3:19 PM").
    static func stamp(_ date: Date) -> Text {
        let day: String = switch Self.day(of: date) {
        case .today: String(localized: "Today")
        case .yesterday: String(localized: "Yesterday")
        case .thisWeek: date.formatted(.dateTime.weekday(.wide))
        case .earlier: date.formatted(date: .abbreviated, time: .omitted)
        }
        return Text(day).fontWeight(.semibold) + Text(" " + date.formatted(date: .omitted, time: .shortened))
    }

    /// Time for today, weekday within a week, short date otherwise (like Messages).
    static func short(_ date: Date, now: Date = .now) -> String {
        switch day(of: date, now: now) {
        case .today: date.formatted(date: .omitted, time: .shortened)
        case .yesterday: String(localized: "Yesterday")
        case .thisWeek: date.formatted(.dateTime.weekday(.wide))
        case .earlier: date.formatted(date: .numeric, time: .omitted)
        }
    }

    enum Day: Equatable {
        case today, yesterday
        /// Two to six days ago, named by its weekday.
        case thisWeek
        /// A week or more ago, or in the future.
        case earlier
    }

    /// Which day `date` falls on, counted in calendar days back from `now`.
    /// Counting elapsed 24-hour periods instead put last Monday 10:00 at
    /// 6 days before Monday 09:00, so it was labelled "Monday", which reads
    /// as today.
    static func day(of date: Date, now: Date = .now, calendar: Calendar = .current) -> Day {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day ?? .min
        return switch days {
        case 0: .today
        case 1: .yesterday
        case 2...6: .thisWeek
        default: .earlier
        }
    }
}

/// The small "RCS" label on chats and messages rebuilt from the phone's
/// notifications rather than read from its SMS store.
struct RCSTag: View {
    var body: some View {
        Text("RCS", comment: "Marks a chat message sent over RCS rather than SMS")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(.secondary, lineWidth: 0.5))
            .foregroundStyle(.secondary)
            .help("Shown from the phone's notifications. Only messages that arrived while it was connected are here.")
    }
}
