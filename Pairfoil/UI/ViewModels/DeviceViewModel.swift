//
//  DeviceViewModel.swift
//  Pairfoil
//
//  Observable view state for one device. Instances are cached by device ID in
//  PairfoilAppModel and updated in place, so view state survives model refreshes.
//

import SwiftUI
import AppKit
import Observation

enum DeviceStatus: String, CaseIterable, Sendable {
    case connected = "Connected"
    case available = "Nearby"
    case offline = "Offline"
}

@Observable
@MainActor
final class DeviceViewModel: Identifiable, Hashable {
    let id: String
    var name: String
    var deviceType: DeviceType
    var status: DeviceStatus
    var lastSeen: Date?
    /// When it was paired; orders the phones' colours, so each keeps its own.
    var pairedDate: Date?

    var batteryPercent: Int?
    var isCharging = false
    var networkType: String?
    /// The carrier's bars, 0...4, as the phone reports them.
    var signalStrength: Int?
    /// The phone's SIMs, when it has reported them.
    var sims: [PhoneSIM] = []
    /// The phone's Do Not Disturb; nil until a phone with KDE Connect's
    /// proposed Do Not Disturb plugin reports it, so none is shown before.
    var phoneDoNotDisturb: PhoneDoNotDisturb?

    var volume: Float = 0.5
    var nowPlayingTitle: String?
    var nowPlayingArtist: String?
    var nowPlayingAlbum: String?
    var nowPlayingIsPlaying = false
    /// The shown track's position, speed, repeat and shuffle. Apart from the
    /// fields above so only the progress bar and its buttons redraw when
    /// the phone reports a new position.
    var nowPlayingTrack: NowPlaying?
    /// The phone's media apps, and the one shown.
    var mediaPlayers: [String] = []
    var currentMediaPlayer: String?
    /// Decoded once when the bytes change, never in a view body.
    private(set) var albumArt: NSImage?
    @ObservationIgnored private var albumArtData: Data?

    /// Replaced on every progress tick of a transfer, about 20 times a
    /// second. Only the views that draw transfers read it; the counts and the
    /// running transfer below are kept apart and change far less often.
    var transfers: [TransferItem] = [] {
        didSet {
            let active = transfers.filter { $0.status == .transferring }
            if activeTransferCount != active.count { activeTransferCount = active.count }
            if activeTransfer != active.first { activeTransfer = active.first }
        }
    }
    /// Several files the phone is sending as one share, while they arrive.
    var incomingBatch: IncomingBatch?
    /// Files on the move, for the sidebar's badge.
    private(set) var activeTransferCount = 0
    /// The first file on the move, for the menu bar's progress row.
    private(set) var activeTransfer: TransferItem?
    var smsThreads: [SMSConversation] {
        didSet {
            summaryInputsRevision &+= 1
            if hasThreads == smsThreads.isEmpty { hasThreads = !smsThreads.isEmpty }
        }
    }
    /// Whether there are any threads. Kept apart so the Messages page, which
    /// only needs this, isn't redrawn by every change to the threads.
    private(set) var hasThreads = false
    /// Unread texts across threads, counted once when threads change.
    var unreadMessageCount = 0
    /// How far each thread was read on this Mac, by thread ID.
    var readWatermarks: [Int64: ThreadReadWatermark] = [:] {
        didSet { summaryInputsRevision &+= 1 }
    }
    /// The phone's contacts, for names and photos instead of numbers.
    var contacts = ContactBook() {
        didSet { summaryInputsRevision &+= 1 }
    }
    /// What the thread list shows, built once when threads, contacts or what
    /// was read change, rather than per row on every redraw and per thread on
    /// every keystroke of a search.
    var threadSummaries: [ThreadSummary] {
        // Read so a view showing the summaries redraws when they change.
        _ = smsThreads; _ = contacts; _ = readWatermarks
        if let cached = summaryCache, cached.revision == summaryInputsRevision { return cached.summaries }
        let summaries = smsThreads.map { ThreadSummary(thread: $0, device: self) }
        summaryCache = (summaryInputsRevision, summaries)
        return summaries
    }
    @ObservationIgnored private var summaryInputsRevision = 0
    @ObservationIgnored private var summaryCache: (revision: Int, summaries: [ThreadSummary])?
    var commands: [RemoteCommand] = []
    /// Just asked the phone for its notifications; they may still be coming.
    var isLoadingNotifications = false
    var notifications: [PhoneNotification] = [] {
        didSet { textMatchRevision &+= 1 }
    }
    /// Which conversation each text notification belongs to, by
    /// notification ID; a text with none isn't in the map. Matched once
    /// when notifications, threads or contacts change: the menu asked for
    /// it several times a render, each match walking every thread.
    func textThreadMatches(smsEnabled: Bool) -> [String: Int64] {
        // Read so a view using the matches redraws when they change.
        _ = notifications; _ = smsThreads; _ = contacts
        let key = TextMatchKey(notes: textMatchRevision, threads: summaryInputsRevision, smsEnabled: smsEnabled)
        if let cached = textMatchCache, cached.key == key { return cached.matches }
        let threads = smsEnabled ? smsThreads : []
        var matches: [String: Int64] = [:]
        for note in notifications where MenuBarFeed.isText(note) {
            if let threadId = SMSNotificationMatcher.threadId(title: note.title, text: note.text,
                                                              threads: threads, contacts: contacts) {
                matches[note.id] = threadId
            }
        }
        textMatchCache = (key, matches)
        return matches
    }
    private struct TextMatchKey: Equatable {
        let notes: Int
        let threads: Int
        let smsEnabled: Bool
    }
    @ObservationIgnored private var textMatchRevision = 0
    @ObservationIgnored private var textMatchCache: (key: TextMatchKey, matches: [String: Int64])?
    /// The last few things the device sent to this Mac's clipboard, newest first.
    var receivedClipboard: [String] = []
    /// Each app's status-bar glyph from the phone, by package (or app name
    /// for glyphs saved before packages were used).
    var appGlyphs: [String: Data] = [:]
    /// Bumped by the toolbar's New Message button; the Messages pane starts a draft.
    var composeRequests = 0
    /// A conversation to show, as when a text's notification is clicked;
    /// the Messages pane selects it and clears it.
    var requestedThreadId: Int64?
    /// The Messages page's selection and search, which outlive the page.
    @ObservationIgnored let messages = MessagesState()

    /// True between asking a nearby device to pair and it answering, or
    /// giving up after `pairingTimeout`.
    var isAwaitingPairing = false {
        didSet { if !isAwaitingPairing { pairingTimeoutTask?.cancel() } }
    }
    /// How long to wait for the phone to answer. KDE Connect gives up on a
    /// request after 30 seconds too.
    @ObservationIgnored var pairingTimeout: Duration = .seconds(30)
    /// Ends the wait however pairing was started. It was a task on the
    /// Nearby page, so pairing from the menu bar or the sidebar, or leaving
    /// the page, left "Waiting…" up for good when the phone didn't answer.
    @ObservationIgnored private var pairingTimeoutTask: Task<Void, Never>?
    /// While this Mac's pairing request waits for an answer: the code the
    /// device shows for it, which the user should compare.
    var pairingVerificationKey: String?

    /// The service shows a key for as long as the request is open, so the
    /// key going means the device declined, or the request ran out: the wait
    /// is over then, not when `pairingTimeout` says so.
    func pairingKeyChanged(to key: String?) {
        guard pairingVerificationKey != key else { return }
        pairingVerificationKey = key
        if key == nil { isAwaitingPairing = false }
    }
    /// Whether the device accepts lock requests. KDE Connect for Android has no
    /// lock feature, so this is only true for desktops running KDE Connect.
    /// Whether there's anything to set the volume of: on Android, a media app
    /// with an active session.
    var canSetVolume = false
    /// Connected through Tailscale rather than the local network.
    var isViaTailscale = false
    /// Whether the phone's KDE Connect keyboard is up, so typing reaches it.
    var phoneKeyboardActive = false
    /// What the phone says it typed lately, from its echoes.
    var phoneKeyboardEcho = ""
    /// The plugins turned off for this device in Settings › Devices, whose
    /// pages and buttons are hidden.
    var disabledPlugins: Set<PluginID> = []

    func isPluginEnabled(_ id: PluginID) -> Bool { !disabledPlugins.contains(id) }

    /// Whether a page of the device has anything to show: Files covers both
    /// sending files and browsing the phone.
    func shows(_ section: DeviceSection) -> Bool {
        switch section {
        case .overview: true
        case .messages: isPluginEnabled(.sms)
        case .notifications: isPluginEnabled(.notifications)
        case .files: isPluginEnabled(.share) || isPluginEnabled(.sftp)
        // Photos come over the Filesystem plugin's SFTP server, and only
        // once the user has turned them on.
        case .photos: isPluginEnabled(.sftp) && RecentPhotos.isEnabled(in: .standard)
        case .commands: isPluginEnabled(.runcommand)
        }
    }

    /// Carries out what the views ask for; nil in previews and demo data.
    @ObservationIgnored var actions: (any DeviceActions)?

    init(
        id: String,
        name: String,
        deviceType: DeviceType = .phone,
        status: DeviceStatus = .connected,
        smsThreads: [SMSConversation] = []
    ) {
        self.id = id
        self.name = name
        self.deviceType = deviceType
        self.status = status
        self.smsThreads = smsThreads
        self.hasThreads = !smsThreads.isEmpty
        self.unreadMessageCount = smsThreads.reduce(0) { $0 + $1.unreadCount }
    }

    nonisolated static func == (lhs: DeviceViewModel, rhs: DeviceViewModel) -> Bool {
        lhs.id == rhs.id
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    var isConnected: Bool { status == .connected }

    func setAlbumArt(_ data: Data?) {
        guard data != albumArtData else { return }
        albumArtData = data
        // Drawn at most about 60 pt; decoded once at that size.
        albumArt = data.flatMap { ImageCache.image($0, maxPixels: 256) }
    }

    var hasNowPlaying: Bool {
        !(nowPlayingTitle ?? "").isBlank
    }


    // Actions. The ones that send something return why it wasn't sent, or nil
    // when it was: show it, with RefusalNotice where there's no window.
    func ping() { actions?.sendPing(to: id) }
    @discardableResult func sendClipboard() -> ShareRefusal? { actions?.sendClipboard(to: id) ?? nil }
    func copyReceivedClipboard(_ text: String) { actions?.copyReceivedClipboard(text) }
    func cancelTransfer(_ transferId: UUID) { actions?.cancelTransfer(transferId) }
    @discardableResult func sendFiles(_ urls: [URL]) -> ShareRefusal? { actions?.sendFiles(urls, to: id) ?? nil }
    @discardableResult func findMyPhone() -> ShareRefusal? { actions?.ringPhone(id) ?? nil }
    func typeOnPhone(_ key: RemoteKey) { actions?.typeOnPhone([key], deviceId: id) }
    func pasteOnPhone() { actions?.pasteOnPhone(id) }
    func sendPointer(_ command: PointerCommand) { actions?.sendPointer(command, deviceId: id) }
    func pair() {
        pairingTimeoutTask?.cancel()
        isAwaitingPairing = true
        let timeout = pairingTimeout
        pairingTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.isAwaitingPairing = false
        }
        actions?.pair(with: id)
    }
    func unpair() { actions?.unpair(deviceId: id) }
    func executeCommand(id commandId: String) { actions?.executeCommand(commandId, on: id) }
    func saveCommand(_ command: RemoteCommand) { actions?.saveCommand(command, on: id) }
    func deleteCommand(id commandId: String) { actions?.deleteCommand(commandId, on: id) }
    @discardableResult
    func sendSMS(to addresses: [String], message: String, threadId: Int64?, subId: Int64? = nil,
                 attachments: [OutgoingAttachment] = []) -> ShareRefusal? {
        actions?.sendSMS(message, to: addresses, threadId: threadId, subId: subId, attachments: attachments, from: id) ?? nil
    }
    /// Sends a failed text again, in place of the failed copy.
    func retrySMS(_ message: SMSMessage) { actions?.retrySMS(message.id, threadId: message.threadId, on: id) }
    /// Whether a failed text can be sent again: one with files only while
    /// Pairfoil still holds them. Demo data, with no actions, goes by the
    /// words alone.
    func canRetrySMS(_ message: SMSMessage) -> Bool {
        actions?.canRetrySMS(message, on: id) ?? SMSPlugin.canRetry(message)
    }

    /// The SIM to offer for a conversation: the one it last used, else the one
    /// the latest sent message went out on, else the first.
    func defaultSIM(for thread: SMSConversation?) -> Int64? {
        let ids = Set(sims.map(\.id))
        if let used = thread?.messages.last(where: { $0.subId.map(ids.contains) ?? false })?.subId {
            return used
        }
        // Threads are newest first, so the search stops once no later
        // thread can hold a newer sent message than the one found.
        var lastSent: SMSMessage?
        for thread in smsThreads {
            if let found = lastSent, thread.lastDate < found.date { break }
            if let sent = thread.messages.last(where: { $0.isOutgoing && ($0.subId.map(ids.contains) ?? false) }),
               sent.date > (lastSent?.date ?? .distantPast) {
                lastSent = sent
            }
        }
        return lastSent?.subId ?? sims.first?.id
    }
    /// The thread's people by name where the phone's contacts know them. A
    /// business chat is named for the business, as the phone shows it.
    func title(for thread: SMSConversation) -> String {
        // An RCS chat's addresses are names; the chat has its own.
        if let rcsTitle = thread.rcsTitle { return rcsTitle }
        guard !thread.addresses.isEmpty else { return thread.title }
        if let business = thread.addresses.lazy.compactMap(Self.businessName).first { return business }
        return Self.unique(thread.addresses).map(name(for:)).joined(separator: ", ")
    }

    /// A contact's name for the number, or the number when no contact has it.
    func name(for address: String) -> String {
        contacts.contact(for: address)?.name ?? address
    }

    /// A thread's addresses once each, in order. The phone can list one twice.
    static func unique(_ addresses: [String]) -> [String] {
        var seen = Set<String>()
        return addresses.filter { seen.insert($0).inserted }
    }

    /// The name in an RCS business address: "bluedart_yftwsowo_agent@rbm.goog"
    /// is Bluedart. Nil for anything else.
    static func businessName(_ address: String) -> String? {
        guard address.hasSuffix("@rbm.goog"), let local = address.split(separator: "@").first else { return nil }
        var parts = local.split(separator: "_").map(String.init)
        if parts.last == "agent" { parts.removeLast() }
        // What's left ends in a random token; the words before it are the name.
        if parts.count > 1 { parts.removeLast() }
        let name = parts.joined(separator: " ")
        return name.isEmpty ? nil : name.capitalized
    }

    /// Whether a name reads as an Indian SMS sender ID, as "AX-BSELTD-S" or
    /// "VM-HDFCBK": a two-letter route, a dash, the sender, and maybe a
    /// letter for its kind. These take no replies.
    nonisolated static func looksLikeSenderID(_ name: String) -> Bool {
        // By hand, not a regular expression: it runs for every row of every
        // render, and a pattern string is compiled again each time.
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        func isCode(_ part: Substring) -> Bool {
            part.allSatisfy { ($0.isASCII && $0.isUppercase) || ($0.isASCII && $0.isNumber) }
        }
        guard parts.count == 2 || parts.count == 3,
              parts[0].count == 2, isCode(parts[0]),
              parts[1].count >= 3, isCode(parts[1]) else { return false }
        if parts.count == 3 {
            return parts[2].count == 1 && parts[2].allSatisfy { $0.isASCII && $0.isUppercase }
        }
        return true
    }

    /// Whether a thread is from a business's sender ID rather than a person:
    /// one address that isn't in the contacts and isn't a phone number.
    func isSenderID(_ thread: SMSConversation) -> Bool {
        guard !thread.isRCSOnly else { return false }
        if thread.addresses.contains(where: { Self.businessName($0) != nil }) { return true }
        guard thread.addresses.count == 1, let address = thread.addresses.first,
              contacts.contact(for: address) == nil else { return false }
        // "AD-HDFCBK-S", "AX-INDANE-S": letters, all capitals, no spaces. A
        // name the phone sent in place of a number ("Mom") is still a person.
        return address.contains(where: \.isLetter)
            && !address.contains(where: { $0.isLowercase || $0.isWhitespace })
    }

    /// The contact photo for a one-to-one thread.
    func photo(for thread: SMSConversation) -> Data? {
        guard thread.addresses.count == 1, let address = thread.addresses.first else { return nil }
        return contacts.contact(for: address)?.photo
    }

    func refreshMessages() { actions?.refreshMessages(on: id) }
    /// The phone has nothing to send for an RCS-only thread: it isn't in
    /// its SMS store.
    func openThread(_ threadId: Int64) {
        guard !RCSThreads.isRCSOnly(threadId: threadId) else { return }
        actions?.openThread(threadId, on: id)
    }
    func openAttachment(_ attachment: SMSAttachment) { actions?.openAttachment(attachment, on: id) }
    func loadEarlierMessages(_ threadId: Int64) {
        guard !RCSThreads.isRCSOnly(threadId: threadId) else { return }
        actions?.loadEarlierMessages(threadId, on: id)
    }

    /// Threads with an RCS chat where the person chose to send an SMS
    /// anyway, for this session.
    var smsChosenForRCS: Set<Int64> = []

    /// How the message field under `thread` sends (see RCSThreads.replyMode).
    func replyMode(for thread: SMSConversation) -> RCSThreads.ReplyMode {
        RCSThreads.replyMode(for: thread, notifications: notifications,
                             choseSMS: smsChosenForRCS.contains(thread.threadId))
    }

    /// Replies in an RCS chat through the phone's notification.
    @discardableResult
    func replyInRCSChat(_ text: String, thread: SMSConversation, through notification: PhoneNotification) -> Bool {
        guard let key = thread.rcsChatKey else { return false }
        return actions?.replyInRCSChat(text, chatKey: key, through: notification) ?? false
    }

    /// Texts in the thread still unread: the phone says so, and they weren't
    /// read on this Mac.
    func unreadCount(for thread: SMSConversation) -> Int {
        thread.unreadCount(readUpTo: readWatermarks[thread.threadId])
    }

    /// The newest conversations with unread texts, newest first.
    func recentUnreadThreads(limit: Int) -> [SMSConversation] {
        // Threads are kept newest first.
        Array(smsThreads.lazy.filter { self.unreadCount(for: $0) > 0 }.prefix(max(0, limit)))
    }

    /// Unread texts across these threads, counting what was read on this Mac.
    func unreadCount(in threads: [SMSConversation]) -> Int {
        threads.reduce(0) { $0 + unreadCount(for: $1) }
    }

    /// Marks a thread read on this Mac. The phone keeps its own state.
    /// Shown at once; the plugin's copy, which is kept, arrives a moment later
    /// with the same marks.
    func markThreadRead(_ threadId: Int64) {
        if let thread = smsThreads.first(where: { $0.threadId == threadId }),
           let newest = ThreadReadWatermark(newestOf: thread.messages) {
            readWatermarks[threadId] = readWatermarks[threadId].map { $0.merged(with: newest) } ?? newest
            unreadMessageCount = unreadCount(in: smsThreads)
        }
        actions?.markThreadRead(threadId, on: id)
        if let key = smsThreads.first(where: { $0.threadId == threadId })?.rcsChatKey {
            actions?.markRCSChatRead(key, on: id)
        }
    }
    func setVolume(_ val: Float) { actions?.setPhoneVolume(Int((val * 100).rounded()), deviceId: id) }
    func playPauseMedia() { actions?.mediaAction("PlayPause", deviceId: id) }
    func chooseMediaPlayer(_ player: String) { actions?.chooseMediaPlayer(player, on: id) }
    func nextMedia() { actions?.mediaAction("Next", deviceId: id) }
    func previousMedia() { actions?.mediaAction("Previous", deviceId: id) }
    /// Moves repeat on a step: off, one, all, off.
    func cycleMediaLoopStatus() {
        actions?.setMediaLoopStatus(NowPlaying.loopStatus(after: nowPlayingTrack?.loopStatus), deviceId: id)
    }
    func toggleMediaShuffle() { actions?.setMediaShuffle(!(nowPlayingTrack?.shuffle ?? false), deviceId: id) }
    func seekMedia(toMilliseconds position: Int) { actions?.seekMedia(toMilliseconds: position, deviceId: id) }
    func reply(to notification: PhoneNotification, text: String) { actions?.reply(to: notification, text: text) }
    func dismiss(_ notification: PhoneNotification) { actions?.dismiss(notification) }
    /// The app's glyph for a notification: by package, else by the app
    /// name it was saved under before.
    /// What to draw for a notification's app: its glyph when there is one
    /// (Android's own for system notifications), otherwise the picture the
    /// notification came with, so an app not yet seen isn't just an initial.
    func icon(for notification: PhoneNotification) -> (glyph: Data?, picture: Data?) {
        let own = notification.imageIsGlyph ? notification.imageData : nil
        let glyph = notification.isFromSystem ? own : (glyph(for: notification) ?? own)
        return (glyph, glyph == nil && !notification.imageIsGlyph ? notification.imageData : nil)
    }

    func glyph(for notification: PhoneNotification) -> Data? {
        // Android's own icons differ per notification; there's no app icon.
        guard !notification.isFromSystem else { return nil }
        return appGlyphs[notification.glyphKey] ?? appGlyphs[notification.appName]
    }

    func perform(_ action: String, on notification: PhoneNotification) { actions?.perform(action, on: notification) }
    /// Read from the shared preferences, which views observe, so a mute
    /// made from a banner shows here at once.
    func isMuted(_ notification: PhoneNotification) -> Bool { NotificationPreferences.shared.isMuted(notification) }
    func setMuted(_ muted: Bool, appOf notification: PhoneNotification) {
        if muted { actions?.muteApp(of: notification) } else { actions?.unmuteApp(of: notification) }
    }
    /// Read from the shared preferences, as `isMuted` is, so a filter added
    /// anywhere marks the list at once.
    func isFiltered(_ notification: PhoneNotification) -> Bool { NotificationPreferences.shared.isFiltered(notification) }
    func addNotificationFilter(_ rule: NotificationFilterRule) { actions?.addNotificationFilter(rule, deviceId: id) }
    func setPhoneDoNotDisturb(_ enabled: Bool) { actions?.setPhoneDoNotDisturb(enabled, deviceId: id) }
}

#if DEBUG
// MARK: - Mocks for Previews

extension DeviceViewModel {
    /// A white symbol on a clear background, as a phone's app glyph is.
    static func mockGlyph(_ symbol: String) -> Data? {
        guard let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 64, weight: .regular)) else { return nil }
        let side = 96
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let fit = base.size.width > base.size.height
            ? NSSize(width: 80, height: 80 * base.size.height / base.size.width)
            : NSSize(width: 80 * base.size.width / base.size.height, height: 80)
        let rect = NSRect(x: (96 - fit.width) / 2, y: (96 - fit.height) / 2, width: fit.width, height: fit.height)
        base.draw(in: rect)
        NSColor.white.set()
        rect.fill(using: .sourceAtop)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    static func mockConnectedPhone() -> DeviceViewModel {
        let now = Date()
        let earlier = (0..<12).map { index in
            SMSMessage(body: ["Morning!", "Did you see the agenda?", "Yes, looks fine", "Room 4 or 6?", "6, the one with the screen",
                              "Got it", "Bringing the adapter", "Thanks", "Lunch after?", "Sure", "The usual place", "Perfect"][index],
                       addresses: ["Alex Rivera"], date: now.addingTimeInterval(-3600 * 30 + Double(index) * 120),
                       type: index % 2 == 0 ? 1 : 2, threadId: 101, read: true)
        }
        let alex = SMSConversation(threadId: 101, addresses: ["Alex Rivera"], messages: earlier + [
            SMSMessage(body: "Did the slides come through?", addresses: ["Alex Rivera"], date: now.addingTimeInterval(-3600 * 26), type: 1, threadId: 101, read: true),
            SMSMessage(body: "Yep, opening them now", addresses: ["Alex Rivera"], date: now.addingTimeInterval(-3600 * 25), type: 2, threadId: 101, read: true),
            SMSMessage(body: "Are we still on for 4?", addresses: ["Alex Rivera"], date: now.addingTimeInterval(-240), type: 1, threadId: 101, read: false),
            SMSMessage(body: "Running ten minutes late, save me a seat", addresses: ["Alex Rivera"], date: now.addingTimeInterval(-60), type: 2, threadId: 101, read: true)
        ])
        let mom = SMSConversation(threadId: 102, addresses: ["Mom"], messages: [
            SMSMessage(body: "Call me when you land ✈️", addresses: ["Mom"], date: now.addingTimeInterval(-7200), type: 1, threadId: 102, read: true)
        ])
        let sam = SMSConversation(threadId: 103, addresses: ["Sam Chen"], messages: [
            SMSMessage(body: "Sending you the photos from Saturday", addresses: ["Sam Chen"], date: now.addingTimeInterval(-3600 * 30), type: 1, threadId: 103, read: true)
        ])

        let phone = DeviceViewModel(id: "mock_phone", name: "Pixel 9 Pro", smsThreads: [alex, mom, sam])
        phone.batteryPercent = 82
        phone.isCharging = true
        phone.networkType = "5G"
        phone.signalStrength = 3
        phone.volume = 0.6
        phone.nowPlayingTitle = "Midnight City"
        phone.nowPlayingArtist = "M83"
        phone.nowPlayingAlbum = "Hurry Up, We're Dreaming"
        phone.nowPlayingIsPlaying = true
        var track = NowPlaying(player: "Spotify", title: "Midnight City", artist: "M83", length: 243_000, position: 81_000,
                               isPlaying: true, canSeek: true)
        track.loopStatus = "None"
        track.shuffle = false
        phone.nowPlayingTrack = track
        phone.transfers = [
            TransferItem(deviceId: "mock_phone", deviceName: "Pixel 9 Pro", filename: "IMG_2041.HEIC", totalBytes: 3_420_000, transferredBytes: 2_100_000, direction: .incoming, status: .transferring, progress: 0.61),
            TransferItem(deviceId: "mock_phone", deviceName: "Pixel 9 Pro", filename: "Quarterly Report.pdf", totalBytes: 15_420_000, transferredBytes: 15_420_000, direction: .outgoing, status: .completed, progress: 1, timestamp: now.addingTimeInterval(-900)),
            TransferItem(deviceId: "mock_phone", deviceName: "Pixel 9 Pro", filename: "Boarding Pass.pdf", totalBytes: 820_000, transferredBytes: 820_000, direction: .incoming, status: .completed, progress: 1, timestamp: now.addingTimeInterval(-4000))
        ]
        phone.commands = RemoteCommand.defaultCommands
        phone.notifications = [
            PhoneNotification(id: "n0", deviceId: "mock_phone", appName: "Messages", title: "Northwind", text: "739104 is your Northwind sign-in code. It expires in 10 minutes.", date: now.addingTimeInterval(-30), replyId: nil, isDismissable: true, code: "739104"),
            PhoneNotification(id: "n1", deviceId: "mock_phone", appName: "WhatsApp", title: "Alex Smith", text: "Are we meeting at 4 PM today?", date: now.addingTimeInterval(-120), replyId: "r1", isDismissable: true, actions: ["Mark as read", "Mute"]),
            PhoneNotification(id: "n2", deviceId: "mock_phone", appName: "Gmail", title: "Your order has shipped", text: "Arriving Thursday. Track your package for live updates.", date: now.addingTimeInterval(-1800), replyId: nil, isDismissable: true)
        ]
        // WhatsApp's glyph, as Android sends one: white on clear. Gmail has
        // none yet, so it shows its initial.
        phone.appGlyphs["WhatsApp"] = mockGlyph("message.fill")
        phone.canSetVolume = true
        phone.sims = [PhoneSIM(id: 1, number: 1, networkType: "5G"), PhoneSIM(id: 2, number: 2, networkType: "4G")]
        phone.receivedClipboard = ["Gate B14, boarding 18:40", "https://maps.example.com/trailhead"]
        // A sign-in code by text: the Messages notification above, as a thread.
        let northwind = SMSConversation(threadId: 104, addresses: ["NORTHWIND"], messages: [
            SMSMessage(body: "739104 is your Northwind sign-in code. It expires in 10 minutes.", addresses: ["NORTHWIND"],
                       date: now.addingTimeInterval(-30), type: 1, threadId: 104, read: false)
        ])
        phone.smsThreads.insert(northwind, at: 0)
        phone.unreadMessageCount = phone.unreadCount(in: phone.smsThreads)
        return phone
    }

    static func mockConnectedTablet() -> DeviceViewModel {
        let tablet = DeviceViewModel(id: "mock_tablet", name: "Galaxy Tab S9", deviceType: .tablet)
        tablet.batteryPercent = 47
        tablet.networkType = "Wi-Fi"
        return tablet
    }

    static func mockAvailablePhone() -> DeviceViewModel {
        DeviceViewModel(id: "mock_available", name: "Nothing Phone (2)", deviceType: .phone, status: .available)
    }

    static func mockOfflinePhone() -> DeviceViewModel {
        let phone = DeviceViewModel(id: "mock_offline", name: "OnePlus 12", status: .offline)
        phone.lastSeen = Date().addingTimeInterval(-3600 * 5)
        return phone
    }
}
#endif
