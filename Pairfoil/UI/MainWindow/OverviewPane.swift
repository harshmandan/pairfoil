//
//  OverviewPane.swift
//  Pairfoil
//
//  A connected device's home: who it is and how it's doing, the things you do
//  to it, then what it's playing, what it has told you lately, and the files
//  that went back and forth.
//

import SwiftUI

struct OverviewPane: View {
    @Bindable var device: DeviceViewModel
    let onSelectSection: (DeviceSection) -> Void
    /// Set for a while after asking the phone to ring. The phone can't be
    /// told to stop, and doesn't say when it has; someone taps it.
    @State private var isRinging = false
    /// The notification whose reply field is open, one at a time.
    @State private var replyingTo: PhoneNotification.ID?

    var body: some View {
        // A list, so the notifications here swipe away as they do on their
        // own page. Everything else is a plain row with no separator.
        List {
            header
                .overviewRow(top: 20)

            if device.hasNowPlaying {
                NowPlayingPanel(device: device)
                    .overviewRow()
            }

            if !device.notifications.isEmpty {
                PanelHeader("Notifications") {
                    Button("Show All") { onSelectSection(.notifications) }
                        .buttonStyle(.link)
                }
                .overviewRow(bottom: 2)

                let latest = Array(device.notifications.prefix(3))
                ForEach(Array(latest.enumerated()), id: \.element.id) { index, item in
                    // No insets: the inset list style keeps the row in from the
                    // sides, so the row is exactly the card and a swipe
                    // uncovers Dismiss right at the card's edge.
                    NotificationPreviewRow(item: item, device: device, isReplying: Binding($replyingTo, is: item.id))
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        // Part of the row, not its background, so a swipe
                        // moves the whole card.
                        .background(GroupCardBackground(isFirst: index == 0, isLast: index == latest.count - 1,
                                                        maxWidth: .infinity, margin: 0))
                        .listRowBackground(Color.clear)
                        .overlay(alignment: .top) {
                            if index > 0 {
                                Divider()
                                    .padding(.horizontal, 16)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            if item.isDismissable {
                                Button("Dismiss", systemImage: "xmark", role: .destructive) { device.dismiss(item) }
                            }
                        }
                }
            }

            if device.isPluginEnabled(.share) {
                FilesPanel(device: device) { onSelectSection(.files) }
                    .overviewRow(top: 18)
            }

            // Only asks for Accessibility when the phone may use it.
            if device.isPluginEnabled(.mousepad) || device.isPluginEnabled(.presenter) {
                RemoteInputRow()
                    .overviewRow()
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .noTopScrollEdge()
        .readableCardList()
    }

    // MARK: Header and actions

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Image(systemName: device.deviceType.systemImageName)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.light)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
                    .frame(width: 40, height: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(device.name)
                        .font(.largeTitle.weight(.bold))
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                    DeviceStatusLine(device: device, style: .pills)
                }
            }

            GlassGroup(spacing: 10) {
                HStack(spacing: 10) {
                    if device.isPluginEnabled(.findmyphone) {
                        Button(isRinging ? String(localized: "Ringing…") : DeviceAction.findPhone.title, systemImage: DeviceAction.findPhone.systemImage) {
                            device.findMyPhone()
                            isRinging = true
                        }
                        .symbolEffect(.variableColor.iterative, isActive: isRinging)
                        .disabled(isRinging)
                        .help(isRinging ? String(localized: "\(device.name) rings until someone taps it") : DeviceAction.findPhone.help(for: device))
                        .task(id: isRinging) {
                            guard isRinging else { return }
                            try? await Task.sleep(for: .seconds(10))
                            isRinging = false
                        }
                    }
                    if device.isPluginEnabled(.clipboard) {
                        ClipboardMenu(device: device)
                    }
                    if device.isPluginEnabled(.remotekeyboard) {
                        TypeOnPhoneButton(device: device)
                    }
                    if device.isPluginEnabled(.remotecontrol) {
                        PhonePointerButton(device: device)
                    }
                    DoNotDisturbButton(device: device)
                }
                .glassButton()
                .buttonBorderShape(.capsule)
                .controlSize(.large)
            }
        }
    }

}

private extension View {
    /// A row of the overview's list that isn't a notification: kept to the
    /// page's column, with no separator and nothing behind it. No side inset
    /// of its own, so every card has the same edges as the notification cards.
    func overviewRow(top: CGFloat = 12, bottom: CGFloat = 12) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets(top: top, leading: 0, bottom: bottom, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

// MARK: - Files

/// The latest transfers. A view of its own because only it reads the
/// transfers, which change many times a second while one runs: in the
/// overview's body, every tick redrew the header and the notifications too.
private struct FilesPanel: View {
    let device: DeviceViewModel
    let onShowAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader("Files") {
                if device.transfers.count > 3 {
                    Button("Show All", action: onShowAll)
                        .buttonStyle(.link)
                }
            }
            TransfersCard(device: device, limit: 3)

            Text("Files from \(device.name) are saved in Downloads.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }
}

// MARK: - Type on phone

/// Opens the Type on Phone panel. Always offered, since the phone's keyboard
/// can be switched on while the panel is open; the panel says how.
private struct TypeOnPhoneButton: View {
    let device: DeviceViewModel
    @State private var isShowing = false

    var body: some View {
        Button("Type on Phone", systemImage: "keyboard") { isShowing.toggle() }
            .popover(isPresented: $isShowing, arrowEdge: .bottom) {
                TypeOnPhonePanel(device: device)
            }
            .help("Type on \(device.name) with this Mac's keyboard")
    }
}

/// Opens the Phone Pointer panel, a trackpad for the phone.
private struct PhonePointerButton: View {
    let device: DeviceViewModel
    @State private var isShowing = false

    var body: some View {
        Button("Pointer", systemImage: "cursorarrow.motionlines") { isShowing.toggle() }
            .popover(isPresented: $isShowing, arrowEdge: .bottom) {
                PhonePointerPanel(device: device)
            }
            .help("Move the pointer on \(device.name) from this Mac")
    }
}

// MARK: - Clipboard

/// Sends this Mac's clipboard with a click. The arrow lists what the device
/// sent lately, to put back on the clipboard.
private struct ClipboardMenu: View {
    let device: DeviceViewModel
    @State private var isShowingReceived = false

    var body: some View {
        // Two real glass buttons rather than one split menu button: a split
        // menu draws its own bezel and ignores the glass button style.
        Button(DeviceAction.sendClipboard.title, systemImage: DeviceAction.sendClipboard.systemImage) {
            DeviceAction.sendClipboard.perform(on: device)
        }
        .help("Send this Mac's clipboard to \(device.name)")

        // A glass button with a popover, not a menu: a menu in content
        // draws its own bezel and doesn't take the glass style.
        Button {
            isShowingReceived.toggle()
        } label: {
            Label("Clipboard from \(device.name)", systemImage: "chevron.down")
                .labelStyle(.iconOnly)
                // Square, and as tall as the text buttons' labels, so the
                // circle is as tall as they are.
                .frame(width: 16, height: 16)
        }
        .buttonBorderShape(.circle)
        .popover(isPresented: $isShowingReceived, arrowEdge: .bottom) {
            ReceivedClipboardList(device: device) { isShowingReceived = false }
        }
        .help("What \(device.name) sent to this Mac's clipboard")
    }

}

/// What the device last put on this Mac's clipboard; a click copies one again.
private struct ReceivedClipboardList: View {
    let device: DeviceViewModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sent by \(device.name)")
                .font(.headline)
            if device.receivedClipboard.isEmpty {
                // Android only lets an app read the clipboard when asked to.
                Text("Nothing yet. Android only lets KDE Connect send what you copy when you ask it to: add the Send clipboard tile to Quick Settings on \(device.name) and tap it after copying.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(Array(device.receivedClipboard.enumerated()), id: \.offset) { _, text in
                    Button {
                        device.copyReceivedClipboard(text)
                        close()
                    } label: {
                        Label(text.firstLine(limit: 48), systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .help("Copy to this Mac's clipboard")
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
    }
}

// MARK: - Now playing

private struct NowPlayingPanel: View {
    @Bindable var device: DeviceViewModel
    @State private var draftVolume: Float = 0.5
    @State private var isEditingVolume = false
    @State private var lastVolumeSent = Date.distantPast

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader("Now Playing") {
                // With more than one media app open on the phone, which one
                // is shown and controlled.
                if device.mediaPlayers.count > 1 {
                    Picker("Player", selection: Binding(
                        get: { device.currentMediaPlayer ?? "" },
                        set: { device.chooseMediaPlayer($0) }
                    )) {
                        ForEach(device.mediaPlayers, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
            }
            VStack(spacing: 14) {
                HStack(spacing: 14) {
                    artwork
                    VStack(alignment: .leading, spacing: 3) {
                        Text(device.nowPlayingTitle ?? "")
                            .font(.headline)
                            .lineLimit(1)
                        if let subtitle {
                            Text(subtitle)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 8)
                    HStack(spacing: 18) {
                        // Shuffle and repeat only for a player that reports
                        // them, as on the phone; KDE Connect for Android's
                        // own players don't, a KDE desktop's do.
                        if let shuffle = device.nowPlayingTrack?.shuffle {
                            Button(shuffle ? "Shuffle On" : "Shuffle Off", systemImage: "shuffle") {
                                device.toggleMediaShuffle()
                            }
                            .foregroundStyle(shuffle ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            .font(.body)
                        }
                        Button("Previous", systemImage: "backward.fill") { device.previousMedia() }
                        Button(device.nowPlayingIsPlaying ? "Pause" : "Play",
                               systemImage: device.nowPlayingIsPlaying ? "pause.fill" : "play.fill") {
                            device.playPauseMedia()
                        }
                        .font(.title2)
                        .contentTransition(.symbolEffect(.replace))
                        Button("Next", systemImage: "forward.fill") { device.nextMedia() }
                        if let loop = device.nowPlayingTrack?.loopStatus {
                            Button(Self.repeatLabel(loop), systemImage: loop == "Track" ? "repeat.1" : "repeat") {
                                device.cycleMediaLoopStatus()
                            }
                            .foregroundStyle(loop == "None" ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                            .font(.body)
                            .contentTransition(.symbolEffect(.replace))
                        }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.title3)
                }

                if let track = device.nowPlayingTrack, track.length > 0 {
                    MediaProgress(track: track) { device.seekMedia(toMilliseconds: $0) }
                }

                HStack(spacing: 10) {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Slider(value: $draftVolume, in: 0...1) { Text("Volume") } onEditingChanged: { editing in
                        isEditingVolume = editing
                        // Where the drag ended, whatever was sent on the way.
                        if !editing { sendVolume() }
                    }
                    .labelsHidden()
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .disabled(!device.canSetVolume)
                .help(device.canSetVolume ? "Media volume on \(device.name)" : "Start playing something on \(device.name) to change its volume")
            }
            .padding(16)
            .contentCard()
        }
        .onAppear { draftVolume = device.volume }
        .onChange(of: device.volume) {
            if !isEditingVolume { draftVolume = device.volume }
        }
        // Arrow keys and VoiceOver move the slider without a drag, so
        // nothing was sent and the phone's next update moved it back. A
        // drag is sent as it goes, at most every so often.
        .onChange(of: draftVolume) {
            if !isEditingVolume || Date.now.timeIntervalSince(lastVolumeSent) >= 0.15 {
                sendVolume()
            }
        }
    }

    /// Sends the slider's volume unless it's what the phone already has,
    /// as it is when the phone's own update moved the slider.
    private func sendVolume() {
        guard (draftVolume * 100).rounded() != (device.volume * 100).rounded() else { return }
        lastVolumeSent = .now
        device.setVolume(draftVolume)
    }

    /// Says what repeat is set to, which the icon alone shows only by colour.
    private static func repeatLabel(_ loopStatus: String) -> LocalizedStringKey {
        switch loopStatus {
        case "Track": "Repeat One"
        case "Playlist": "Repeat All"
        default: "Repeat Off"
        }
    }

    private var subtitle: String? {
        let parts = [device.nowPlayingArtist, device.nowPlayingAlbum].compactMap { $0?.isEmpty == false ? $0 : nil }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var artwork: some View {
        if let image = device.albumArt {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 56, height: 56)
                .clipShape(.rect(cornerRadius: Metrics.Radius.tile, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "music.note")
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 56, height: 56)
                .background(.quaternary, in: .rect(cornerRadius: Metrics.Radius.tile, style: .continuous))
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Notifications

private struct NotificationPreviewRow: View {
    let item: PhoneNotification
    let device: DeviceViewModel
    /// Whether this row's reply field is the open one; the pane keeps
    /// which, so only one is ever open.
    @Binding var isReplying: Bool
    @State private var reply = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            NotificationHeaderLine(
                notification: item,
                leading: .app(glyph: item.isFromSystem && item.imageIsGlyph ? item.imageData : device.glyph(for: item)))
            NotificationContent(notification: item, showsTitle: true, lineLimit: 2)
            // Replying here as on the Notifications page, rather than
            // making the reply the one thing that needs another page.
            if isReplying {
                InlineReplyField(placeholder: "Reply to \(item.displayTitle)", text: $reply) { text in
                    device.reply(to: item, text: text)
                    reply = ""
                    isReplying = false
                } onCancel: {
                    isReplying = false
                }
                .padding(.top, 4)
            } else {
                NotificationQuickActions(notification: item, device: device) { isReplying = true }
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Remote input

/// Shown only while Accessibility access is missing; once granted there's nothing to say.
private struct RemoteInputRow: View {
    var body: some View {
        if Permissions.shared.accessibility == .off {
            HStack(spacing: 14) {
                Image(systemName: "cursorarrow.motionlines")
                    .font(.title2)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
                    .frame(width: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Use your phone as a trackpad")
                        .fontWeight(.semibold)
                    Text("Pairfoil needs Accessibility access to move the pointer and type for your phone.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("Allow…") { Permissions.shared.turnOnAccessibility() }
            }
            .padding(16)
            .contentCard()
        }
    }
}

#if DEBUG
#Preview {
    OverviewPane(device: .mockConnectedPhone()) { _ in }
        .frame(width: 900, height: 760)
}
#endif
