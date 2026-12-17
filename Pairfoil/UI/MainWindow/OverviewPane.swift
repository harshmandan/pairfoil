//
//  OverviewPane.swift
//  Pairfoil
//
//  A connected device's home. The toolbar says who it is and how it's
//  doing, with the things you do to it. The page shows what it's playing,
//  unread texts, its other notifications and its newest photos: texts and
//  notifications apart, as in the menu bar.
//

import SwiftUI

struct OverviewPane: View {
    @Bindable var device: DeviceViewModel
    let onSelectSection: (DeviceSection) -> Void
    /// The notification whose reply field is open, one at a time.
    @State private var replyingTo: PhoneNotification.ID?
    @AppStorage(RecentPhotos.settingKey) private var showsPhotos = false

    /// How many texts and notifications the page lists; their pages have
    /// the rest.
    static let previewLimit = 3

    private var showsMessages: Bool {
        device.shows(.messages) && device.unreadMessageCount > 0
    }

    private var showsRecentPhotos: Bool {
        RecentPhotos.isShown(for: device, isOn: showsPhotos)
    }

    var body: some View {
        let notifications = device.windowNotifications
        ScrollView {
            VStack(alignment: .leading, spacing: OverviewMetrics.sectionSpacing) {
                if device.hasNowPlaying {
                    NowPlayingPanel(device: device)
                }
                if showsMessages {
                    UnreadMessagesPanel(device: device, onSelectSection: onSelectSection)
                }
                if !notifications.isEmpty {
                    notificationsPanel(notifications)
                }
                if showsRecentPhotos {
                    RecentPhotosPanel(device: device) { onSelectSection(.photos) }
                }
                // Only asks for Accessibility when the phone may use it.
                if device.isPluginEnabled(.mousepad) || device.isPluginEnabled(.presenter) {
                    RemoteInputRow()
                }
                if !device.hasNowPlaying, !showsMessages, notifications.isEmpty, !showsRecentPhotos {
                    ContentUnavailableView("Nothing New", systemImage: "checkmark.circle",
                                           description: Text("New texts, notifications and what \(device.name) is playing show up here."))
                        .padding(.top, 60)
                }
            }
            // One column, so every card and the photo strip share a leading edge.
            .frame(maxWidth: OverviewMetrics.columnWidth, alignment: .leading)
            .padding(.horizontal, OverviewMetrics.pageMargin)
            .padding(.top, 12)
            .padding(.bottom, OverviewMetrics.pageMargin)
            .frame(maxWidth: .infinity)
        }
        .pageScrollEdge()
        .toolbar { OverviewToolbar(device: device) }
    }

    private func notificationsPanel(_ notifications: [PhoneNotification]) -> some View {
        let latest = Array(notifications.prefix(Self.previewLimit))
        return VStack(alignment: .leading, spacing: OverviewMetrics.headerSpacing) {
            OverviewSectionHeader("Notifications", detail: String(localized: "\(notifications.count) new")) {
                onSelectSection(.notifications)
            }
            OverviewCard(latest) { item in
                NotificationPreviewRow(item: item, device: device, isReplying: Binding($replyingTo, is: item.id))
            }
        }
    }
}

/// The page's spacing, from the design kit.
enum OverviewMetrics {
    static let pageMargin: CGFloat = 24
    static let sectionSpacing: CGFloat = 22
    /// Between a section's name and its card.
    static let headerSpacing: CGFloat = 8
    static let cardInset: CGFloat = 18
    static let rowPadding: CGFloat = 14
    /// A sender's picture, roomy, and the room beside it.
    static let iconSize: CGFloat = 40
    static let iconGap: CGFloat = 14
    /// A readable width in a wide window, as the other pages keep.
    static let columnWidth: CGFloat = 760
}

/// A section's name, with a count and Show All at the other end.
private struct OverviewSectionHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    var detail: Text?
    var showAll: (() -> Void)?
    @ViewBuilder var trailing: Trailing

    init(_ title: LocalizedStringKey, detail: Text? = nil, showAll: (() -> Void)? = nil,
         @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.detail = detail
        self.showAll = showAll
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            // The count beside the name, where the eye already is.
            if let detail {
                detail
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.accentColor, in: .capsule)
            }
            Spacer()
            trailing
                .foregroundStyle(.secondary)
            if let showAll {
                Button(action: showAll) {
                    HStack(spacing: 3) {
                        Text("Show All")
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.tint)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .fontWeight(.medium)
            }
        }
        .font(.callout)
        .padding(.horizontal, 4)
    }
}

extension OverviewSectionHeader where Trailing == EmptyView {
    init(_ title: LocalizedStringKey, detail: String, showAll: @escaping () -> Void) {
        self.init(title, detail: Text(detail), showAll: showAll)
    }
}

/// Rows in one card, with a hairline between them kept to the card's inset.
private struct OverviewCard<Item: Identifiable, Row: View>: View {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row

    init(_ items: [Item], @ViewBuilder row: @escaping (Item) -> Row) {
        self.items = items
        self.row = row
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Divider() }
                row(item)
                    .padding(.vertical, OverviewMetrics.rowPadding)
            }
        }
        .padding(.horizontal, OverviewMetrics.cardInset)
        .contentCard()
    }
}

// MARK: - Toolbar

/// The phone and how it's doing at the leading edge, then what can be done
/// to it as one group, and the rest under More.
private struct OverviewToolbar: ToolbarContent {
    let device: DeviceViewModel

    var body: some ToolbarContent {
        PageHeader(systemImage: device.deviceType.systemImageName,
                   imageStyle: device.isConnected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary),
                   title: device.name) {
            ToolbarStatusLine(items: device.statusItems)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            if device.isPluginEnabled(.findmyphone) {
                RingPhoneButton(device: device)
            }
            if device.isPluginEnabled(.share) {
                Button(DeviceAction.sendFiles.title, systemImage: DeviceAction.sendFiles.systemImage) {
                    DeviceAction.sendFiles.perform(on: device)
                }
                .help(DeviceAction.sendFiles.help(for: device))
            }
            if device.isPluginEnabled(.clipboard) {
                Button(DeviceAction.sendClipboard.title, systemImage: DeviceAction.sendClipboard.systemImage) {
                    DeviceAction.sendClipboard.perform(on: device)
                }
                .help(DeviceAction.sendClipboard.help(for: device))
            }
            if device.isPluginEnabled(.remotekeyboard) {
                TypeOnPhoneButton(device: device)
            }
            if device.isPluginEnabled(.remotecontrol) {
                PhonePointerButton(device: device)
            }
        }

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }

        ToolbarItem(placement: .primaryAction) {
            MoreMenu(device: device)
        }
    }
}

/// "Wi-Fi  82%, charging  5G  Connected", each fact with its symbol.
struct ToolbarStatusLine: View {
    let items: [DeviceStatusItem]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(items, id: \.self) { item in
                if let symbol = item.systemImage {
                    HStack(spacing: 4) {
                        Image(systemName: symbol)
                            .foregroundStyle(Self.tint(for: item))
                            .accessibilityHidden(true)
                        Text(Self.words(for: item))
                    }
                } else {
                    Text(Self.words(for: item))
                }
            }
            Text("Connected")
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    /// The words for a fact. The battery says it's charging, which its
    /// small symbol alone doesn't make plain.
    static func words(for item: DeviceStatusItem) -> String {
        if case .battery(let percent, true) = item {
            return String(localized: "\(percent.formatted(.percent)), charging")
        }
        return item.text
    }

    /// Quiet, except where colour says something: charging or a low
    /// battery, and Do Not Disturb.
    static func tint(for item: DeviceStatusItem) -> Color {
        switch item {
        case .battery, .doNotDisturb: item.tint
        default: .secondary
        }
    }
}

/// Rings the phone. It can't be told to stop and doesn't say when it has,
/// so it shows as ringing for a while, until someone has likely tapped it.
private struct RingPhoneButton: View {
    let device: DeviceViewModel
    @State private var isRinging = false

    var body: some View {
        Button(isRinging ? String(localized: "Ringing…") : String(localized: "Ring Phone"),
               systemImage: DeviceAction.findPhone.systemImage) {
            let refusal = device.findMyPhone()
            RefusalNotice.post(refusal)
            isRinging = refusal == nil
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
}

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

/// What's used less: the phone's Do Not Disturb, what it put on this Mac's
/// clipboard, and Ping.
private struct MoreMenu: View {
    let device: DeviceViewModel

    var body: some View {
        Menu {
            if let state = device.shownDoNotDisturb {
                // No local "pending" state: the phone reports the change once
                // it has made it, and that's what the tick shows.
                Toggle("Do Not Disturb", isOn: Binding(get: { state.isEnabled },
                                                       set: { device.setPhoneDoNotDisturb($0) }))
                    .disabled(!state.canControl)
                    .help(device.doNotDisturbHelp(state))
                Divider()
            }
            if device.isPluginEnabled(.clipboard) {
                Section("Sent by \(device.name)") {
                    if device.receivedClipboard.isEmpty {
                        // Android only lets an app read the clipboard when
                        // asked to; Settings › Devices says how.
                        Text("Nothing Yet")
                    } else {
                        ForEach(Array(device.receivedClipboard.enumerated()), id: \.offset) { _, text in
                            Button(text.firstLine(limit: 48), systemImage: "doc.on.doc") {
                                device.copyReceivedClipboard(text)
                            }
                        }
                    }
                }
                Divider()
            }
            if device.isPluginEnabled(.ping) {
                Button(DeviceAction.ping.menuTitle(for: device), systemImage: DeviceAction.ping.systemImage) {
                    device.ping()
                }
            }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
        .menuIndicator(.hidden)
        .help("More for \(device.name)")
    }
}

// MARK: - Messages

/// Unread texts, newest first, as the menu bar lists them. A sign-in code
/// in one can be copied without opening it.
private struct UnreadMessagesPanel: View {
    let device: DeviceViewModel
    let onSelectSection: (DeviceSection) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: OverviewMetrics.headerSpacing) {
            OverviewSectionHeader("Messages", detail: String(localized: "\(device.unreadMessageCount) unread")) {
                onSelectSection(.messages)
            }
            OverviewCard(device.recentUnreadThreads(limit: OverviewPane.previewLimit)) { thread in
                UnreadMessageRow(thread: thread, device: device) {
                    device.requestedThreadId = thread.threadId
                    onSelectSection(.messages)
                }
            }
        }
    }
}

private struct UnreadMessageRow: View {
    let thread: SMSConversation
    let device: DeviceViewModel
    /// Opens the conversation in Messages.
    let open: () -> Void

    var body: some View {
        let title = device.title(for: thread)
        let isSenderID = device.isSenderID(thread)
        HStack(alignment: .top, spacing: OverviewMetrics.iconGap) {
            // As the menu shows a text: the sender, with the Messages badge.
            GlassAvatarView(avatar: .contact(name: title, photo: device.photo(for: thread), isSenderID: isSenderID),
                            badge: .messages, size: OverviewMetrics.iconSize)
                .overlay(alignment: .leading) {
                    Circle()
                        .fill(.tint)
                        .frame(width: 8, height: 8)
                        .offset(x: -14)
                        .accessibilityLabel("Unread")
                }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    RelativeTimeText(thread.lastDate)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(thread.snippet.joinedLines)
                    .lineLimit(2)
                // As the notifications' buttons.
                HStack(spacing: 8) {
                    if let code = OneTimeCode.find(in: thread.snippet) {
                        CopyCodeButton(code: code)
                    }
                    // A business's sender ID can't be answered.
                    if !isSenderID {
                        ActionButton(String(localized: "Reply"), action: open)
                            .help("Open the conversation to reply")
                    }
                    ActionButton(String(localized: "Mark as Read")) { device.markThreadRead(thread.threadId) }
                }
                .padding(.top, 4)
            }
        }
        .contentShape(.rect)
        .onTapGesture(perform: open)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Open Conversation", open)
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
        HStack(alignment: .top, spacing: OverviewMetrics.iconGap) {
            let icon = device.icon(for: item)
            // The menu's icon: the sender's picture with the app's badge, or
            // the app's own icon when no one in particular sent it.
            GlassAvatarView(avatar: GlassMenuFeed.avatar(for: item, glyph: icon.glyph, picture: icon.picture),
                            badge: .app(name: item.appName, glyph: icon.glyph), size: OverviewMetrics.iconSize)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.displayTitle)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                    if !item.title.isEmpty {
                        Text(item.appName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    RelativeTimeText(item.date)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if item.isRedacted {
                    RedactedText()
                } else if !item.text.isEmpty {
                    Text(item.text.joinedLines)
                        .lineLimit(2)
                }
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
                    NotificationQuickActions(notification: item, device: device, onReply: { isReplying = true })
                        .padding(.top, 4)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Recent photos

/// The phone's newest photos in a strip. A click opens the Photos page; a
/// photo can be dragged out as it is.
private struct RecentPhotosPanel: View {
    let device: DeviceViewModel
    let showAll: () -> Void
    var photos = RecentPhotos.shared

    static let shown = 10
    static let size: CGFloat = 96

    var body: some View {
        let feed = photos.feed(for: device.id)
        VStack(alignment: .leading, spacing: OverviewMetrics.headerSpacing) {
            OverviewSectionHeader("Recent Photos", showAll: showAll) {
                if let date = feed.lastRefresh {
                    RelativeTimeText(date) { String(localized: "Updated \($0)") }
                        .foregroundStyle(.secondary)
                }
            }
            if photos.waitsForLocalNetwork(device) {
                HStack {
                    Text("Photos load when \(device.name) is on the same network.")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Load Anyway") { photos.loadRemotely(device) }
                        .help("Load photos over Tailscale, which may use your phone's mobile data")
                }
                .padding(.horizontal, 10)
            } else if feed.photos.isEmpty {
                Text(feed.isRefreshing ? "Looking for photos…" : (feed.problem ?? String(localized: "No photos or screenshots found.")))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(.horizontal, 10)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(feed.photos.prefix(Self.shown)) { photo in
                            thumbnail(photo, url: feed.thumbnails[photo.id])
                        }
                    }
                }
                .frame(height: Self.size)
                // One leading and trailing edge with the cards, as the
                // design has it; the strip fades where it's cut.
                .mask {
                    LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.9),
                                           .init(color: .clear, location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
                }
            }
        }
        .task(id: device.id) { photos.refreshIfStale(device) }
    }

    private func thumbnail(_ photo: PhonePhoto, url: URL?) -> some View {
        Button(action: showAll) {
            PhotoImage(url: url, isVideo: photo.isVideo)
                .frame(width: Self.size, height: Self.size)
                .clipShape(.rect(cornerRadius: Metrics.Radius.tile, style: .continuous))
                .overlay {
                    if photo.isVideo { VideoDurationBadge(url: url) }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onDrag { photos.itemProvider(for: photo, on: device.id) }
        .help(Text("\(photo.name), \(photo.modified.formatted(date: .abbreviated, time: .shortened))"))
        .accessibilityLabel(PhotoLabels.accessibility(photo, thumbnail: url))
    }
}

// MARK: - Now playing

private struct NowPlayingPanel: View {
    @Bindable var device: DeviceViewModel
    @State private var draftVolume: Float = 0.5
    @State private var isEditingVolume = false
    @State private var lastVolumeSent = Date.distantPast

    var body: some View {
        VStack(alignment: .leading, spacing: OverviewMetrics.headerSpacing) {
            OverviewSectionHeader("Now Playing", trailing: {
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
            })
            HStack(spacing: 16) {
                artwork
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.nowPlayingTitle ?? "")
                            .font(.title3.weight(.semibold))
                            .lineLimit(1)
                        if let subtitle {
                            Text(subtitle)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .accessibilityElement(children: .combine)

                    if let track = device.nowPlayingTrack, track.length > 0 {
                        MediaProgress(track: track) { device.seekMedia(toMilliseconds: $0) }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 12) {
                        controls
                        Spacer(minLength: 8)
                        volume
                    }
                }
            }
            .padding(.horizontal, OverviewMetrics.cardInset)
            .padding(.vertical, 16)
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

    private var controls: some View {
        HStack(spacing: 14) {
            // Shuffle and repeat only for a player that reports them, as on
            // the phone; KDE Connect for Android's own players don't, a KDE
            // desktop's do.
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

    private var volume: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Slider(value: $draftVolume, in: 0...1) { Text("Volume") } onEditingChanged: { editing in
                isEditingVolume = editing
                // Where the drag ended, whatever was sent on the way.
                if !editing { sendVolume() }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 120)
            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .disabled(!device.canSetVolume)
        .help(device.canSetVolume ? "Media volume on \(device.name)" : "Start playing something on \(device.name) to change its volume")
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

    static let artworkSize: CGFloat = 96

    @ViewBuilder
    private var artwork: some View {
        if let image = device.albumArt {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: Self.artworkSize, height: Self.artworkSize)
                .clipShape(.rect(cornerRadius: Metrics.Radius.card, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "music.note")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .frame(width: Self.artworkSize, height: Self.artworkSize)
                .background(.quaternary, in: .rect(cornerRadius: Metrics.Radius.card, style: .continuous))
                .accessibilityHidden(true)
        }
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
            .padding(.horizontal, OverviewMetrics.cardInset)
            .padding(.vertical, 16)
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
