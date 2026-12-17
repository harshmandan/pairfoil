//
//  MessageComposer.swift
//  Pairfoil
//
//  The field a text is written in, with its attachments, SIM and send
//  button, and the half-typed messages kept when it goes away.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Half-typed messages, so switching conversation or section doesn't lose
/// one. Kept for the session only, and not observed: only the composer that
/// owns a draft reads it, when it appears.
@MainActor
enum MessageDrafts {
    private static var texts: [String: String] = [:]
    /// Files attached to a draft, by the same key.
    private static var files: [String: [OutgoingAttachment]] = [:]

    static func key(device: DeviceViewModel, thread: SMSConversation?) -> String {
        key(deviceId: device.id, threadId: thread?.threadId)
    }
    /// A conversation's draft, or the new message's when `threadId` is nil.
    static func key(deviceId: String, threadId: Int64?) -> String {
        "\(deviceId):\(threadId.map(String.init) ?? "new")"
    }
    static func text(for key: String) -> String { texts[key] ?? "" }
    static func set(_ text: String, for key: String) { texts[key] = text.isEmpty ? nil : text }
    static func attachments(for key: String) -> [OutgoingAttachment] { files[key] ?? [] }
    static func setAttachments(_ attachments: [OutgoingAttachment], for key: String) {
        files[key] = attachments.isEmpty ? nil : attachments
    }
    /// The text to show after a composer moves from one draft to another:
    /// the new one's own, or else what was typed, which then moves with it.
    static func switching(_ typed: String, from oldKey: String, to newKey: String) -> String {
        let saved = text(for: newKey)
        guard oldKey != newKey, saved.isEmpty, !typed.isEmpty else { return saved }
        set(typed, for: newKey)
        set("", for: oldKey)
        return typed
    }
    /// The same for attached files: they move along unless the new draft
    /// has files of its own.
    static func switching(_ attached: [OutgoingAttachment], from oldKey: String,
                          to newKey: String) -> [OutgoingAttachment] {
        let saved = attachments(for: newKey)
        guard oldKey != newKey, saved.isEmpty, !attached.isEmpty else { return saved }
        setAttachments(attached, for: newKey)
        setAttachments([], for: oldKey)
        return attached
    }
    /// Drops a draft and its files once they're sent.
    static func clear(_ key: String) {
        texts[key] = nil
        files[key] = nil
    }
    /// Drops an unpaired device's half-typed messages.
    static func forget(deviceId: String) {
        texts = texts.filter { !$0.key.hasPrefix("\(deviceId):") }
        files = files.filter { !$0.key.hasPrefix("\(deviceId):") }
    }
}

/// What a composer hands over to send.
struct ComposedMessage {
    let text: String
    /// The SIM to send from, when the phone has several.
    let sim: Int64?
    /// Already fitted to what an MMS can carry.
    let attachments: [OutgoingAttachment]
}

/// The message field with the attach button, SIM menu and send button,
/// under a conversation or a new message. Files come from the attach
/// button, a drop, or pasting.
struct MessageComposer: View {
    let device: DeviceViewModel
    /// The conversation being replied to, which picks the SIM; nil when new.
    let thread: SMSConversation?
    var isEnabled = true
    /// Replying in an RCS chat through the phone's notification, which
    /// carries words only: no files, and no SIM to pick.
    var isRCSReply = false
    var isFocused: FocusState<Bool>.Binding
    /// Returns whether it went; what was written stays if it didn't.
    let send: (ComposedMessage) -> Bool

    @State private var draft = ""
    @State private var sim: Int64?
    @State private var attachments: [OutgoingAttachment] = []
    @State private var isChoosingFiles = false
    /// While pictures are shrunk to fit before sending.
    @State private var isPreparing = false
    /// Why the files can't go, shown over the field until they change.
    @State private var problem: String?
    @State private var isDropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !attachments.isEmpty {
                AttachmentStrip(attachments: attachments) { removed in
                    attachments.removeAll { $0.id == removed.id }
                }
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.leading, 4)
            }
            HStack(alignment: .bottom, spacing: 8) {
                if !isRCSReply {
                    Button("Attach Files", systemImage: "paperclip") { isChoosingFiles = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .font(.title3)
                        .help("Attach photos or files")
                        .disabled(!isEnabled)
                        .padding(.bottom, 7)
                }

                TextField(isRCSReply ? "RCS Message" : "Text Message", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .focused(isFocused)
                    .onSubmit(submit)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassCapsule()
                    .overlay {
                        if isDropTargeted {
                            Capsule().strokeBorder(.tint, lineWidth: 2)
                        }
                    }

                // Centred on the send button, which stays level with the field's last line.
                HStack(alignment: .center, spacing: 8) {
                    if !isRCSReply { SIMPicker(device: device, selection: $sim) }
                    if isPreparing {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 28, height: 28)
                            .accessibilityLabel("Preparing attachments")
                    } else {
                        Button("Send", systemImage: "arrow.up.circle.fill", action: submit)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .font(.title)
                            .foregroundStyle(.tint)
                            .disabled(!canSend)
                            .keyboardShortcut(.return, modifiers: .command)
                    }
                }
                .padding(.bottom, 3.5)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .fileImporter(isPresented: $isChoosingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { add(urls) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard isEnabled, !isRCSReply else { return false }
            add(urls)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .modifier(PasteAttachments(isActive: { isEnabled && !isRCSReply && isFocused.wrappedValue },
                                   addFiles: add, addImage: addImage))
        .onChange(of: thread?.threadId, initial: true) { oldThreadId, _ in
            sim = device.defaultSIM(for: thread)
            // The conversation changes under a composer only in a new
            // message, when people you already text are picked or removed.
            // What was typed and attached goes along, unless the
            // conversation has a half-typed message of its own.
            let oldKey = MessageDrafts.key(deviceId: device.id, threadId: oldThreadId)
            draft = MessageDrafts.switching(draft, from: oldKey, to: draftKey)
            attachments = MessageDrafts.switching(attachments, from: oldKey, to: draftKey)
        }
        .onChange(of: draft) {
            MessageDrafts.set(draft, for: draftKey)
            // Why the last try failed. A problem with files stays until they change.
            if isRCSReply { problem = nil }
        }
        // An `sms:` link put text in this draft while it was showing.
        .onChange(of: device.messages.prefillRevision) {
            draft = MessageDrafts.text(for: draftKey)
            isFocused.wrappedValue = true
        }
        .onChange(of: attachments) {
            MessageDrafts.setAttachments(attachments, for: draftKey)
            problem = nil
        }
        .onChange(of: device.sims) { if sim == nil { sim = device.defaultSIM(for: thread) } }
    }

    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var draftKey: String { MessageDrafts.key(device: device, thread: thread) }
    private var canSend: Bool {
        isEnabled && !isPreparing && (!draft.isBlank || (!isRCSReply && !attachments.isEmpty))
    }

    private func submit() {
        let text = trimmedDraft
        guard canSend else { return }
        let chosenSIM = device.sims.count > 1 ? sim : nil
        // Files attached before the thread turned to RCS can't go along.
        guard !attachments.isEmpty, !isRCSReply else {
            guard send(ComposedMessage(text: text, sim: chosenSIM, attachments: [])) else {
                if isRCSReply {
                    problem = String(localized: "This reply couldn’t be sent. The phone isn’t connected, or no longer shows this chat’s notification.")
                }
                return
            }
            finishSending()
            return
        }
        // Shrinking a large photo takes a moment, so it's done off the main
        // thread, and the field keeps what was written until it's sent.
        isPreparing = true
        let files = attachments
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { () throws(MMSAttachments.FitError) in try MMSAttachments.fitted(files, text: text) }
            }.value
            isPreparing = false
            switch result {
            case .success(let fitted):
                guard send(ComposedMessage(text: text, sim: chosenSIM, attachments: fitted)) else { return }
                attachments = []
                finishSending()
            case .failure(.tooLarge):
                problem = String(localized: "These files are too large to send in a text. Together they can be at most 1 MB.")
            case .failure(.unreadableImage(let name)):
                problem = String(localized: "“\(name)” couldn’t be prepared to send.")
            }
        }
    }

    /// Empties the field after sending. The kept draft goes directly too:
    /// sending a new message can open its conversation, which takes this
    /// composer away before `onChange` runs, and the sent text then came
    /// back in the conversation's own field.
    private func finishSending() {
        MessageDrafts.clear(draftKey)
        draft = ""
        isFocused.wrappedValue = true
    }

    /// Reads files to attach, off the main thread. Folders are skipped, and
    /// a file other than a picture that alone is over the limit is refused
    /// now rather than at sending: pictures are shrunk, other files can't be.
    private func add(_ urls: [URL]) {
        let fileURLs = urls.filter(\.isFileURL)
        guard !fileURLs.isEmpty else { return }
        Task {
            let read = await Task.detached(priority: .userInitiated) { Self.read(fileURLs) }.value
            attachments += read.attachments
            if let tooLarge = read.tooLarge {
                problem = String(localized: "“\(tooLarge)” is too large to send in a text. Files other than pictures can be at most 1 MB.")
            }
        }
    }

    nonisolated private static func read(_ urls: [URL]) -> (attachments: [OutgoingAttachment], tooLarge: String?) {
        var attachments: [OutgoingAttachment] = []
        var tooLarge: String?
        for url in urls {
            // Files from the open panel need this to be read from a sandbox.
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true,
                  let attachment = try? OutgoingAttachment(contentsOf: url) else { continue }
            if !attachment.isImage && attachment.data.count > MMSAttachments.messageByteLimit {
                tooLarge = attachment.fileName
                continue
            }
            attachments.append(attachment)
        }
        return (attachments, tooLarge)
    }

    private func addImage(_ data: Data, type: UTType) {
        let name = String(localized: "Pasted Image", comment: "File name of a picture pasted into a text")
        attachments.append(OutgoingAttachment(fileName: "\(name).\(type.preferredFilenameExtension ?? "png")",
                                              mimeType: type.preferredMIMEType ?? "image/png", data: data))
    }
}

/// The files attached to a text being written, each with a button to take
/// it off.
private struct AttachmentStrip: View {
    let attachments: [OutgoingAttachment]
    let remove: (OutgoingAttachment) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(attachments) { attachment in
                    preview(attachment)
                        .frame(width: 64, height: 64)
                        .clipShape(.rect(cornerRadius: 10, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            Button("Remove \(attachment.fileName)", systemImage: "xmark.circle.fill") { remove(attachment) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                                .padding(3)
                        }
                        .help(attachment.fileName)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel(attachment.fileName)
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 4)
        }
        .scrollIndicators(.never)
    }

    @ViewBuilder
    private func preview(_ attachment: OutgoingAttachment) -> some View {
        if attachment.isImage, let image = ImageCache.image(attachment.data, key: attachment.id.uuidString, maxPixels: 160) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
        } else {
            VStack(spacing: 4) {
                Image(systemName: "doc")
                    .font(.title2)
                Text(attachment.fileName)
                    .font(.caption2)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
            }
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.08))
        }
    }
}

/// Pasting files or a picture while the message field has focus attaches
/// them. The field takes ⌘V itself and would ignore anything but text, so
/// the key press is looked at before it gets there; text pastes as usual.
private struct PasteAttachments: ViewModifier {
    /// Read on every key press: whether the composer is the one to paste into.
    let isActive: () -> Bool
    let addFiles: ([URL]) -> Void
    let addImage: (Data, UTType) -> Void
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                          event.charactersIgnoringModifiers == "v", isActive() else { return event }
                    return paste() ? nil : event
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }

    /// Attaches what's on the clipboard if it's files or a picture; false
    /// for anything else, which the field pastes.
    private func paste() -> Bool {
        let pasteboard = NSPasteboard.general
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            addFiles(urls)
            return true
        }
        // A copied picture with no text: text with a picture beside it (as
        // a web page copies) pastes as text.
        if pasteboard.string(forType: .string) == nil,
           let type = pasteboard.availableType(from: [.png, .tiff]),
           let data = pasteboard.data(forType: type) {
            addImage(data, type == .png ? .png : .tiff)
            return true
        }
        return false
    }
}
