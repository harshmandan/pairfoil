//
//  NewMessageView.swift
//  Pairfoil
//
//  A new message: who it's to, and the SIM it goes from.
//

import SwiftUI
import AppKit

/// A new message in the conversation pane, as in Messages: a To field that
/// suggests contacts, then the usual composer. Several people make a group
/// message. Choosing people you already text shows that conversation, so
/// the message lands in it.
struct NewConversationView: View {
    let device: DeviceViewModel
    /// Sent to these numbers; the pane opens their conversation once the phone has it.
    let onSent: ([String]) -> Void
    let onCancel: () -> Void

    private struct Recipient: Equatable {
        let name: String?
        let number: String
    }

    @State private var query = ""
    @State private var recipients: [Recipient] = []
    @State private var highlighted = 0
    /// Sent to people with no conversation yet, shown until it arrives from the phone.
    @State private var sent: [SMSMessage] = []
    @FocusState private var isToFocused: Bool
    @FocusState private var isMessageFocused: Bool

    /// Worked out when the query, the recipients or the contacts change, not
    /// in the body: a search sorts every contact, and the body runs again on
    /// every hover over a suggestion.
    @State private var suggestions: [(name: String, number: String)] = []

    private func updateSuggestions() {
        // Everyone until someone is chosen; after that, only as more is typed.
        guard recipients.isEmpty || !query.isEmpty else {
            suggestions = []
            return
        }
        suggestions = device.contacts.search(query).filter { match in
            !recipients.contains { ContactBook.isSameNumber($0.number, match.number) }
        }
    }

    /// The text in the To field when it's a phone number.
    private var typedNumber: String? {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        return ContactBook.isPhoneNumber(trimmed) ? trimmed : nil
    }

    /// The conversation already held with exactly these people.
    private var existingThread: SMSConversation? {
        SMSConversation.thread(with: recipients.map(\.number), in: device.smsThreads)
    }

    var body: some View {
        // Looked up once: it goes through every thread.
        let existingThread = existingThread
        VStack(spacing: 0) {
            toField
            Divider()
            ZStack(alignment: .topLeading) {
                if let existingThread {
                    MessageList(thread: existingThread, device: device)
                } else if !sent.isEmpty {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(sent) { MessageBubble(message: $0, device: device) }
                        }
                        .padding(16)
                    }
                    .defaultScrollAnchor(.bottom)
                } else {
                    Color.clear
                }
                if !suggestions.isEmpty {
                    suggestionList
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            MessageComposer(device: device, thread: existingThread, isEnabled: !recipients.isEmpty,
                            isFocused: $isMessageFocused) { message in
                let numbers = recipients.map(\.number)
                // The button is off with nobody to send to.
                guard !numbers.isEmpty else { return nil }
                if let refusal = device.sendSMS(to: numbers, message: message.text, threadId: existingThread?.threadId,
                                                subId: message.sim, attachments: message.attachments) {
                    return refusal.explanation
                }
                if existingThread == nil {
                    sent.append(.sending(message.text, to: numbers, threadId: 0, attachments: message.attachments))
                }
                onSent(numbers)
                return nil
            }
        }
        .onAppear {
            // People an `sms:` link named: straight on to the message.
            let linked = device.messages.takeComposeRecipients()
            recipients = linked.map { Recipient(name: device.contacts.contact(for: $0)?.name, number: $0) }
            if recipients.isEmpty { isToFocused = true } else { isMessageFocused = true }
        }
        .onChange(of: existingThread?.threadId) { if let id = existingThread?.threadId { device.openThread(id) } }
        .onChange(of: query, initial: true) {
            highlighted = 0
            updateSuggestions()
        }
        .onChange(of: recipients) { updateSuggestions() }
        .onChange(of: device.contacts) { updateSuggestions() }
    }

    private var toField: some View {
        HStack(spacing: 8) {
            Text("To:")
                .foregroundStyle(.secondary)
            // Scrolls sideways once a group has more people than fit.
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(recipients, id: \.number) { recipient in
                        chip(recipient)
                    }
                    // Once a message went, who it went to is settled.
                    if sent.isEmpty {
                        TextField(recipients.isEmpty ? "Name or phone number" : "Add someone", text: $query)
                            .textFieldStyle(.plain)
                            .frame(minWidth: 160)
                            .focused($isToFocused)
                            .onSubmit(choose)
                            .onKeyPress(.downArrow) {
                                highlighted = min(highlighted + 1, max(suggestions.count - 1, 0))
                                return .handled
                            }
                            .onKeyPress(.upArrow) {
                                highlighted = max(highlighted - 1, 0)
                                return .handled
                            }
                            // Backspace in the empty field takes off the last person, as in Messages.
                            .onKeyPress(.delete) {
                                guard query.isEmpty, !recipients.isEmpty else { return .ignored }
                                recipients.removeLast()
                                return .handled
                            }
                    }
                }
            }
            .scrollIndicators(.never)
        }
        .frame(minHeight: 28)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .onExitCommand(perform: onCancel)
    }

    private func chip(_ recipient: Recipient) -> some View {
        HStack(spacing: 4) {
            Text(recipient.name ?? recipient.number)
                .lineLimit(1)
            Button("Remove \(recipient.name ?? recipient.number)", systemImage: "xmark.circle.fill") {
                recipients.removeAll { $0.number == recipient.number }
                isToFocused = true
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .disabled(!sent.isEmpty)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 3)
        .background(.tint.opacity(0.15), in: .capsule)
        .help(recipient.number)
        .accessibilityElement(children: .combine)
        .accessibilityValue(recipient.name == nil ? "" : recipient.number)
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.offset) { index, match in
                Button {
                    pick(Recipient(name: match.name, number: match.number))
                } label: {
                    HStack(spacing: 10) {
                        InitialsAvatar(name: match.name, size: 28, photo: device.contacts.contact(for: match.number)?.photo)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(match.name)
                                .lineLimit(1)
                            Text(match.number)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(index == highlighted ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.clear),
                                in: .rect(cornerRadius: 8, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { if $0 { highlighted = index } }
                // The arrow keys move this highlight while focus stays in
                // the To field; VoiceOver hears which one Return would pick.
                .accessibilityAddTraits(index == highlighted ? .isSelected : [])
            }
        }
        .padding(6)
        .frame(width: 320)
        .glassPanel(radius: 14)
        .padding(.leading, 46)
        .padding(.top, 4)
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
    }

    /// Return in the To field: the highlighted contact, or the typed number;
    /// with nothing typed, on to the message.
    private func choose() {
        if !query.isEmpty, suggestions.indices.contains(highlighted) {
            let match = suggestions[highlighted]
            pick(Recipient(name: match.name, number: match.number))
        } else if let typedNumber {
            pick(Recipient(name: device.contacts.contact(for: typedNumber)?.name, number: typedNumber))
        } else if query.isEmpty, !recipients.isEmpty {
            isMessageFocused = true
        } else if recipients.isEmpty, suggestions.indices.contains(highlighted) {
            let match = suggestions[highlighted]
            pick(Recipient(name: match.name, number: match.number))
        }
    }

    /// Adds someone and stays in the To field, so more can be added; Return
    /// on the empty field moves on to the message.
    private func pick(_ chosen: Recipient) {
        if !recipients.contains(where: { ContactBook.isSameNumber($0.number, chosen.number) }) {
            recipients.append(chosen)
        }
        query = ""
        isToFocused = true
    }
}

/// Which SIM a message goes out on, for phones with more than one. The phone
/// doesn't say which carrier each SIM is, so they can be named here.
struct SIMPicker: View {
    let device: DeviceViewModel
    @Binding var selection: Int64?
    @AppStorage(SIMNames.key) private var names = "{}"
    @State private var renaming: PhoneSIM?
    @State private var newName = ""

    var body: some View {
        if device.sims.count > 1 {
            Menu {
                Picker("Send From", selection: $selection) {
                    ForEach(device.sims) { sim in
                        Text("\(label(sim)) · \(sim.networkType)").tag(Optional(sim.id))
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Menu("Rename SIM") {
                    ForEach(device.sims) { sim in
                        Button("\(label(sim))…") {
                            newName = SIMNames.name(for: sim, deviceId: device.id, in: names)
                            renaming = sim
                        }
                    }
                }
            } label: {
                Label(selectedLabel, systemImage: "simcard")
            }
            .accessibilityLabel("Send from \(selectedLabel)")
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
            .help("Choose which SIM sends this message")
            .alert("Rename \(renaming.map(label) ?? "SIM")", isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }
            )) {
                TextField("Name", text: $newName)
                Button("Save") {
                    if let renaming {
                        names = SIMNames.setting(newName, for: renaming, deviceId: device.id, in: names)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Name it after its carrier, for example. Leave it empty to go back to its number.")
            }
        }
    }

    private var selectedLabel: String {
        device.sims.first { $0.id == selection }.map(label) ?? "SIM"
    }

    private func label(_ sim: PhoneSIM) -> String {
        SIMNames.label(for: sim, deviceId: device.id, in: names)
    }
}
