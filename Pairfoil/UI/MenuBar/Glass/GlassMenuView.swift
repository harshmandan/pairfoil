//
//  GlassMenuView.swift
//  Pairfoil
//
//  The menu bar menu as a stack of Liquid Glass cards over a light,
//  widely spread blur, as Notification Center: the phone's name and ⋯ More on the backdrop,
//  its status card, then Messages, Notifications, Transfers, Now Playing
//  and Recent Photos, each a title on the backdrop over its own cards,
//  and Open Pairfoil and Settings as pills at the bottom. The same data
//  and actions as the popover (MenuBarView); only the look differs.
//

import AppKit
import SwiftUI

/// What the menu's window tells the stack, and the other way round.
@MainActor @Observable
final class GlassMenuState {
    /// The classic menu fits on screen without scrolling, and a count of
    /// its resizes, so its scroll view can go back to the top.
    var classicFits = true
    var classicResizes = 0
    /// Goes up each time the menu opens, so the stack reads the clipboard
    /// and looks for new photos then, as the popover did.
    var openings = 0
    /// The tallest the stack may be: the screen under the menu bar.
    var maxHeight: CGFloat = 800
    /// How tall the stack wants to be, halo included.
    var contentHeight: CGFloat = 0
    /// Where the bottom bar ends, from the window's top: the blur stops
    /// a little past it, not at the window's bottom.
    var contentBottom: CGFloat = 0
    /// While the end of a scrolling stack is out of sight, a pinned copy
    /// of the bottom bar stands in; the stack's own shows once it's in view.
    var footerInContent = true
    /// The stack is being scrolled: hover is ignored, as Notification
    /// Center does, so cards passing under a still pointer don't light up.
    var isScrolling = false
    /// Debug builds: goes up to scroll to the end, for checking the sticky
    /// buttons on screen from a script.
    var scrollToEndRequests = 0
}

/// What only the menu's window can do.
struct GlassMenuActions {
    var close: () -> Void = {}
    var openMainWindow: () -> Void = {}
    var openSettings: () -> Void = {}
}

/// The window's content: the halo, and the stack over it, scrolling when
/// it's taller than the screen.
struct GlassMenuRoot: View {
    /// Back to the top each time the menu opens, as Notification Center.
    @State private var scrollPosition = ScrollPosition(edge: .top)
    /// The end of a scrolling stack is in view: its own buttons show.
    @State private var reachedEnd = false
    @State private var scrolledDown = false
    /// The blur's bottom edge, held while the stack scrolls.
    @State private var pendingBottom: CGFloat?
    let appModel: PairfoilAppModel
    let state: GlassMenuState
    var actions = GlassMenuActions()
    var initialTab: PopoverTab = .all
    var blending: NSVisualEffectView.BlendingMode = .behindWindow
    /// Off for captures, which show the whole stack at its own height.
    var scrolls = true

    /// Room around the stack for a card's × to stick out past its corner,
    /// and for the cards' shadows.
    static let haloMargin: CGFloat = 44
    /// From the menu bar to the stack's top, as Notification Center.
    static let topInset: CGFloat = 8
    static var width: CGFloat { GlassMetrics.width + haloMargin * 2 }
    /// The window's coordinate space, where cards report their frames.
    static let space = "glassMenu"
    /// How far the cards fade at the top and bottom once the stack scrolls.
    static let topFade: CGFloat = 20
    static let bottomFade: CGFloat = 100
    /// The pinned buttons' gap to the window's bottom.
    static let pinnedFooterInset: CGFloat = 18
    /// How far from the content's end the stack's own buttons reach the
    /// pinned ones' place: the room under them (the stack's bottom margin
    /// and the fade's padding) less the pinned inset.
    static var footerHandover: CGFloat { haloMargin + bottomFade - pinnedFooterInset }

    var body: some View {
        Group {
            if scrolls {
                let overflows = state.contentHeight > state.maxHeight
                ScrollView(.vertical) {
                    stack
                        // Room for the last cards to scroll clear of the fade.
                        .padding(.bottom, overflows ? Self.bottomFade : 0)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            state.contentHeight = height
                        }
                }
                .scrollPosition($scrollPosition)
                // Sticky, as Notification Center's: the buttons stay at the
                // bottom while cards pass under them, and once the stack's
                // end is in view they're the stack's own, moving with it.
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.visibleRect.maxY >= geometry.contentSize.height - Self.footerHandover
                } action: { _, atEnd in
                    reachedEnd = atEnd
                    let inContent = !overflows || atEnd
                    if state.footerInContent != inContent { state.footerInContent = inContent }
                }
                .onScrollPhaseChange { _, phase in
                    let scrolling = phase != .idle
                    if state.isScrolling != scrolling { state.isScrolling = scrolling }
                    // The blur's bottom edge, held while scrolling, catches up.
                    if !scrolling, let bottom = pendingBottom { applyContentBottom(bottom) }
                }
                .onScrollGeometryChange(for: Bool.self) { $0.visibleRect.minY > 1 } action: { _, down in
                    scrolledDown = down
                }
                .onChange(of: state.openings) { scrollPosition.scrollTo(edge: .top) }
                .onChange(of: state.scrollToEndRequests) { scrollPosition.scrollTo(edge: .bottom) }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: state.contentHeight > 0 ? min(state.contentHeight, state.maxHeight) : state.maxHeight)
                // As Notification Center when it's taller than the screen:
                // the cards fade out under the menu bar and at the bottom
                // instead of being cut off.
                .modifier(ScrollFade(isOn: overflows, scrolledDown: scrolledDown))
                // Pinned over the fade while the cards scroll under them.
                .overlay(alignment: .bottom) {
                    if overflows && !reachedEnd {
                        GlassMenuFooter(appModel: appModel, actions: actions)
                            .reportsContentBottom()
                            .padding(.bottom, Self.pinnedFooterInset)
                    }
                }
            } else {
                stack
            }
        }
        .frame(width: Self.width)
        // Pinned to the window's top: the blur under the cards is drawn
        // from there, and a stack centred in a taller window (on the first
        // open, before its height is known) put the blur above the cards.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .coordinateSpace(.named(Self.space))
        .onPreferenceChange(GlassContentBottomKey.self) { bottom in
            MainActor.assumeIsolated {
                // Every frame at the end of a scroll, the bar moves: held
                // until the scroll stops, so the blur's edge doesn't chase it.
                if state.isScrolling { pendingBottom = bottom } else { applyContentBottom(bottom) }
            }
        }
        // The menu only shows while its panel is key, but the panel doesn't
        // make Pairfoil the active app, and in an inactive app glass
        // buttons draw grey and the red badge loses its colour.
        .environment(\.glassMenuOpenings, state.openings)
        .environment(\.controlActiveState, .key)
        .environment(\.appearsActive, true)
        // No ring round whichever button takes focus when the menu opens
        // (the title, then ⋯): Notification Center draws none either.
        .focusEffectDisabled()
        .background {
            // The blur is the panel's own AppKit content view (see
            // GlassMenuController): from inside SwiftUI's layers a
            // behind-window blur draws no blur at all.
            // A click on the halo, outside every card, closes the menu.
            Color.clear
                .contentShape(.rect)
                .onTapGesture(perform: actions.close)
        }
    }

    private func applyContentBottom(_ bottom: CGFloat) {
        pendingBottom = nil
        if abs(state.contentBottom - bottom) > 1 { state.contentBottom = bottom }
    }

    /// Equatable, so the scroll state changing up here (the fade, the
    /// pinned bar) doesn't run every section's body again.
    private var stack: some View {
        GlassMenuStack(appModel: appModel, state: state, actions: actions, initialTab: initialTab)
            .equatable()
            .environment(\.glassIsScrolling, state.isScrolling)
            .frame(width: GlassMetrics.width)
            .padding(.horizontal, Self.haloMargin)
            .padding(.top, Self.topInset)
            .padding(.bottom, Self.haloMargin)
    }
}

/// The cards, top to bottom.
struct GlassMenuStack: View, Equatable {
    /// Its inputs are the same objects each time; what changes inside them
    /// is observed by the views that read it.
    nonisolated static func == (lhs: GlassMenuStack, rhs: GlassMenuStack) -> Bool {
        lhs.appModel === rhs.appModel && lhs.state === rhs.state
    }

    @Bindable var appModel: PairfoilAppModel
    let state: GlassMenuState
    let actions: GlassMenuActions
    @State private var tab: PopoverTab
    @State private var isDropTargeted = false
    /// What Send Clipboard would send, read when the menu opens.
    @State private var clipboardPreview: String?
    @State private var clipboardChangeCount: Int?

    init(appModel: PairfoilAppModel, state: GlassMenuState, actions: GlassMenuActions, initialTab: PopoverTab = .all) {
        self.appModel = appModel
        self.state = state
        self.actions = actions
        _tab = State(initialValue: initialTab)
    }

    private var showsTabs: Bool { appModel.connectedDevices.count > 1 }

    private var shownDevice: DeviceViewModel? {
        guard showsTabs else { return appModel.primaryDevice }
        if case .phone(let id) = tab { return appModel.connectedDevices.first { $0.id == id } }
        return nil
    }

    private var dropDevice: DeviceViewModel? { shownDevice ?? appModel.primaryDevice }

    private var tints: [String: Int] {
        MenuBarFeed.colorIndices(for: appModel.pairedDevices.map { (id: $0.id, pairedDate: $0.pairedDate) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: GlassMetrics.spacing) {
            if isDropTargeted, let device = dropDevice {
                dropBanner(device)
            }
            if showsTabs {
                tabbed
            } else if let device = appModel.primaryDevice {
                onePhone(device)
            } else if let problem = appModel.identityProblem {
                identityCard(problem)
            } else if let away = appModel.offlineDevices.first {
                GlassStatusCard(device: away, tint: tint(for: away), clipboardPreview: nil,
                                open: { open(.overview, on: away) }, closeMenu: actions.close)
            } else {
                noPhoneCard
            }
            // Always laid out, so the stack's height doesn't jump; hidden
            // while a pinned copy stands in at the bottom of the window.
            StackFooter(appModel: appModel, state: state, actions: actions)
                .padding(.top, 6)
        }
        // The More menu's key equivalents only work while it's open; these
        // keep ⌘, and ⌘Q working whenever the menu has focus.
        .background {
            Group {
                Button("Pairfoil Settings…", action: actions.openSettings).keyboardShortcut(",", modifiers: .command)
                Button("Quit Pairfoil") { NSApp.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
            }
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onExitCommand(perform: actions.close)
        .dropDestination(for: URL.self) { urls, _ in
            guard let device = dropDevice else { return false }
            let files = urls.filter(\.isFileURL)
            device.sendFiles(files)
            return !files.isEmpty
        } isTargeted: { isDropTargeted = $0 }
        .onAppear(perform: opened)
        .onChange(of: state.openings) { opened() }
    }

    // MARK: - Layouts

    @ViewBuilder
    private func onePhone(_ device: DeviceViewModel) -> some View {
        GlassStatusCard(device: device, tint: tint(for: device), clipboardPreview: clipboardPreview,
                        open: { open(.overview, on: device) }, closeMenu: actions.close)
        sections(PopoverScope(devices: [device], tints: tints, showsChips: false), photosOf: device)
    }

    @ViewBuilder
    private var tabbed: some View {
        tabPicker
        if let device = shownDevice {
            onePhone(device)
        } else {
            GlassPhoneListCard(devices: appModel.pairedDevices, tint: tint(for:)) { device in
                if device.isConnected { tab = .phone(device.id) } else { open(.overview, on: device) }
            }
            sections(PopoverScope(devices: appModel.connectedDevices, tints: tints, showsChips: true),
                     photosOf: appModel.primaryDevice)
        }
    }

    /// All, then a tab per connected phone, as the system's segmented
    /// control, which is glass on macOS 26.
    private var tabPicker: some View {
        let phones = appModel.connectedDevices
        let compact = phones.count >= 4
        return Picker("Phone", selection: $tab) {
            Text("All").tag(PopoverTab.all)
            ForEach(phones) { device in
                Group {
                    if compact && tab != .phone(device.id) {
                        Image(systemName: device.deviceType.systemImageName)
                    } else {
                        Label(device.name, systemImage: device.deviceType.systemImageName)
                    }
                }
                .help(device.name)
                .accessibilityLabel(device.name)
                .tag(PopoverTab.phone(device.id))
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.large)
        .frame(maxWidth: .infinity)
        .onChange(of: phones.map(\.id)) { _, ids in
            if case .phone(let id) = tab, !ids.contains(id) { tab = .all }
        }
    }

    @ViewBuilder
    private func sections(_ scope: PopoverScope, photosOf photosDevice: DeviceViewModel?) -> some View {
        GlassMessagesSection(scope: scope, appModel: appModel, open: { open($1, on: $0) }, close: actions.close)
        GlassNotificationsSection(scope: scope) { open($1, on: $0) }
        let transferring = scope.devices.filter { $0.activeTransfer != nil }
        if !transferring.isEmpty {
            GlassMenuSection {
            GlassSectionHeader(String(localized: "Transfers"),
                               action: String(localized: "Show All"),
                               actionHelp: String(localized: "Open transfers in the Pairfoil window"),
                               perform: { if let device = transferring.first { open(.files, on: device) } })
            ForEach(transferring) { device in
                GlassTransferCard(device: device, chip: scope.chip(for: device.id)) { open(.files, on: device) }
            }
            }
        }
        if let playing = scope.devices.first(where: \.hasNowPlaying) {
            GlassSectionHeader(String(localized: "Now Playing"))
            GlassNowPlayingCard(device: playing, chip: scope.chip(for: playing.id)) { open(.overview, on: playing) }
        }
        if let photosDevice {
            // In a section, so Show All shows on hover, as the others.
            GlassMenuSection {
                PopoverRecentPhotos(device: photosDevice, showAll: { open(.photos, on: photosDevice) }, isGlass: true)
            }
        }
    }

    // MARK: - Pieces

    private var noPhoneCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "iphone.slash")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
                    .background(.primary.opacity(0.1), in: .rect(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("No Phone Paired")
                        .font(.system(size: 15, weight: .bold))
                    Text(PairingHelp.howTo)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Button(action: pairPhone) {
                Text("Pair a Phone…")
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .contentShape(.capsule)
            }
            .glassMenuButton(prominent: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassMenuCard(radius: GlassMetrics.panelRadius)
    }

    private func identityCard(_ problem: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(.orange, in: .rect(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Can't Connect")
                        .font(.system(size: 15, weight: .bold))
                    Text(problem)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                // The identity is read once at launch, so trying again
                // means relaunching; macOS asks for the keychain again.
                Button {
                    Relauncher.relaunchAfterExit(Bundle.main.bundleURL)
                    NSApp.terminate(nil)
                } label: {
                    Text("Try Again")
                        .padding(.horizontal, 12)
                        .frame(minHeight: 24)
                        .contentShape(.capsule)
                }
                .glassMenuButton(prominent: true)
                .help("Relaunches Pairfoil; macOS asks for the keychain again")
                Button("Open Keychain Access") {
                    if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.keychainaccess") {
                        NSWorkspace.shared.openApplication(at: app, configuration: .init())
                    }
                }
                .glassMenuButton()
            }
            .buttonBorderShape(.capsule)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassMenuCard(radius: GlassMetrics.panelRadius)
    }

    /// Where a drop goes, at the top of the stack while files are over it.
    private func dropBanner(_ device: DeviceViewModel) -> some View {
        Label("Drop to send to \(device.name)", systemImage: "square.and.arrow.up")
            .font(.system(size: 14, weight: .semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .overlay {
                RoundedRectangle(cornerRadius: GlassMetrics.cardRadius, style: .continuous)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
            }
            .glassMenuCard()
            .allowsHitTesting(false)
    }

    private func tint(for device: DeviceViewModel) -> Color {
        MenuBarFeed.palette[tints[device.id] ?? 0]
    }

    // MARK: - Actions

    /// Each opening is a look at the phone: what's copied, new photos, and
    /// with no phone connected, a search for one.
    private func opened() {
        readClipboard()
        if let device = dropDevice { RecentPhotos.shared.refreshIfStale(device) }
        if appModel.primaryDevice == nil, appModel.identityProblem == nil { appModel.lookForPhones() }
    }

    /// Reads what's copied, unless nothing was copied since the last read.
    private func readClipboard() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != clipboardChangeCount else { return }
        clipboardChangeCount = pasteboard.changeCount
        let preview = pasteboard.string(forType: .string).map { $0.firstLine(limit: 120) }
        if preview != clipboardPreview { clipboardPreview = preview }
    }

    private func open(_ section: DeviceSection, on device: DeviceViewModel) {
        appModel.show(section, of: device.id)
        actions.openMainWindow()
    }

    /// Pairing starts in the window's Add Phone.
    private func pairPhone() {
        appModel.isShowingAddPhone = true
        actions.openMainWindow()
    }
}

// MARK: - Messages and notifications

/// Texts, newest first, each a card; the count of unread ones on a red
/// badge, and Open Messages.
extension EnvironmentValues {
    /// Counts the menu's openings, so its parts can start fresh each time.
    @Entry var glassMenuOpenings = 0
}

struct GlassMessagesSection: View {
    let scope: PopoverScope
    let appModel: PairfoilAppModel
    let open: (DeviceViewModel, DeviceSection) -> Void
    let close: () -> Void
    @AppStorage(MenuBarMessages.settingKey) private var showsMessages = true
    @AppStorage(MenuBarMessages.hidePreviewsKey) private var hidesPreviews = false
    @Environment(\.glassMenuOpenings) private var openings
    /// Texts put away with ×, by conversation and time: a newer text in
    /// the same conversation shows again.
    @State private var hidden = Set<String>()
    @State private var expanded: String?

    var body: some View {
        // Each opening starts with every card closed; what was typed stays.
        content.onChange(of: openings) { expanded = nil }
    }

    @ViewBuilder private var content: some View {
        let devices = scope.devices.filter { $0.isPluginEnabled(.sms) || $0.isPluginEnabled(.notifications) }
        let items = (showsMessages ? MenuBarFeed.messages(on: devices, hidesPreviews: hidesPreviews) : [])
            .filter { !hidden.contains(Self.hiddenKey($0)) }
        let unread = MenuBarFeed.unreadMessages(on: devices)
        if !items.isEmpty || unread > 0 {
            GlassMenuSection {
            GlassSectionHeader(String(localized: "Messages"), count: unread,
                               countLabel: String(localized: "\(unread) unread"),
                               countDot: true,
                               openTitle: {
                                   close()
                                   appModel.openMessages(deviceId: devices.first?.id)
                               },
                               openHelp: String(localized: "Open Messages in the Pairfoil window"))
            ForEach(items) { item in
                card(item)
            }
            }
        }
    }

    static func hiddenKey(_ item: MenuBarFeed.MessageItem) -> String {
        "\(item.id)@\(item.date.timeIntervalSinceReferenceDate)"
    }

    private func card(_ item: MenuBarFeed.MessageItem) -> some View {
        let device = scope.device(item.deviceId)
        let threadId = item.threadId
        // The text's notifications on the phone: what × clears.
        let notes = device.map { GlassMenuFeed.textNotifications(for: item, on: $0) } ?? []
        var actions: [GlassCardAction] = []
        if let code = item.code { actions.append(.copy(code)) }
        // A business's sender ID takes no replies.
        let canReply = threadId != nil && !item.isSenderID
        if canReply { actions.append(.reply()) }
        // Any unread text can be marked read, a code's too.
        if item.isUnread, let threadId, let device {
            actions.append(GlassCardAction(title: String(localized: "Mark as Read"),
                                           kind: .perform { device.markThreadRead(threadId) }))
        }
        let reply = (canReply ? threadId : nil).map { threadId in
            GlassCardReply(
                placeholder: "Text Message",
                draft: Binding(get: { appModel.quickReplyDraft(deviceId: item.deviceId, threadId: threadId) },
                               set: { appModel.setQuickReplyDraft($0, deviceId: item.deviceId, threadId: threadId) }),
                send: { _ in
                    // The model sends its own copy of the draft.
                    if appModel.sendQuickReply(deviceId: item.deviceId, threadId: threadId) {
                        withAnimation(GlassNotificationCard.animation) { expanded = nil }
                    }
                })
        }
        return GlassNotificationCard(
            id: "message-\(item.id)",
            title: item.title, text: item.snippet, date: item.date,
            chip: scope.chip(for: item.deviceId),
            avatar: .contact(name: item.title, photo: item.photo, isSenderID: item.isSenderID),
            badge: .messages,
            actions: actions, reply: reply,
            // Every text card has ×: it marks the text read, clears it on
            // the phone, and takes it off the menu until another comes.
            dismiss: {
                for note in notes { device?.dismiss(note) }
                if item.isUnread, let threadId { device?.markThreadRead(threadId) }
                withAnimation(GlassNotificationCard.animation) { hidden.insert(Self.hiddenKey(item)) }
            },
            open: {
                close()
                appModel.openMessages(deviceId: item.deviceId, threadId: threadId)
            },
            isExpanded: Binding($expanded, is: "message-\(item.id)"))
    }
}

/// Everything but texts, each a card, with Clear All.
struct GlassNotificationsSection: View {
    let scope: PopoverScope
    let open: (DeviceViewModel, DeviceSection) -> Void
    @Environment(\.glassMenuOpenings) private var openings
    /// Every notification, not just the first few, until the menu closes.
    @State private var showsAll = false
    @State private var expanded: String?
    @State private var drafts: [String: String] = [:]

    var body: some View {
        // Each opening starts with every card closed; what was typed stays.
        content.onChange(of: openings) {
            expanded = nil
            showsAll = false
        }
    }

    @ViewBuilder private var content: some View {
        let devices = scope.devices.filter { $0.isPluginEnabled(.notifications) }
        let all = MenuBarFeed.notifications(on: devices)
        GlassMenuSection {
        GlassSectionHeader(String(localized: "Notifications"), count: all.count,
                           countLabel: String(localized: "\(all.count) new"),
                           action: all.contains(where: \.item.isDismissable) ? String(localized: "Clear All") : nil,
                           actionHelp: String(localized: "Dismiss these notifications on the phone"),
                           perform: { for (device, item) in all where item.isDismissable { device.dismiss(item) } },
                           isClear: true,
                           openTitle: { if let device = devices.first { open(device, .notifications) } },
                           openHelp: String(localized: "Open notifications in the Pairfoil window"))
        // Paused heads the section it holds back.
        GlassPauseBanner()
        let state = NotificationListState.of(count: all.count,
                                             isLoading: devices.contains(where: \.isLoadingNotifications),
                                             isPaused: PairfoilPause.shared.isPaused)
        if state == .loading {
            // Asked for, not all in yet: the protocol sends no "that's all".
            GlassStateCard(title: String(localized: "Loading notifications…"),
                           detail: devices.count == 1
                               ? String(localized: "Getting what's on \(devices[0].name).")
                               : String(localized: "Getting what's on your phones.")) {
                ProgressView().controlSize(.small)
            }
        } else if state == .empty {
            // Shown even when empty, so it's clear nothing is waiting rather
            // than that notifications aren't coming through.
            GlassStateCard(title: String(localized: "No new notifications"),
                           detail: devices.count == 1
                               ? String(localized: "Notifications from \(devices[0].name) show up here.")
                               : String(localized: "Notifications from your phones show up here.")) {
                GlassEmptyStackIcon()
            }
        }
        let shown = showsAll ? all : Array(all.prefix(MenuBarFeed.rowsShown))
        ForEach(shown, id: \.item.id) { device, item in
            card(item, on: device)
        }
        if all.count > shown.count {
            // As Notification Center's: the rest, a click away.
            Button {
                withAnimation(GlassNotificationCard.animation) { showsAll = true }
            } label: {
                let more = all.count - shown.count
                Text(more == 1 ? String(localized: "1 more notification") : String(localized: "\(more) more notifications"))
                    .glassBarItem()
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
        }
        }
    }

    private func card(_ item: PhoneNotification, on device: DeviceViewModel) -> some View {
        let icon = device.icon(for: item)
        let id = "notification-\(item.id)"
        return GlassNotificationCard(
            id: id,
            title: item.displayTitle,
            subject: item.groupName,
            text: item.text,
            date: item.date,
            chip: scope.chip(for: device.id),
            avatar: GlassMenuFeed.avatar(for: item, glyph: icon.glyph, picture: icon.picture),
            badge: .app(name: item.appName, glyph: icon.glyph),
            actions: GlassMenuFeed.actions(for: item) { device.perform($0, on: item) },
            reply: item.replyId == nil ? nil : GlassCardReply(
                placeholder: "Reply to \(item.displayTitle)",
                draft: Binding(get: { drafts[item.id, default: ""] }, set: { drafts[item.id] = $0 }),
                send: { text in
                    device.reply(to: item, text: text)
                    drafts[item.id] = nil
                    withAnimation(GlassNotificationCard.animation) { expanded = nil }
                }),
            dismiss: item.isDismissable ? { device.dismiss(item) } : nil,
            open: { open(device, .notifications) },
            isExpanded: Binding($expanded, is: id))
    }
}

/// What the cards show, worked out apart from the views so tests can
/// reach it.
enum GlassMenuFeed {
    /// A notification's hover actions, in order: Copy for a code, Reply
    /// where the phone takes one, then the notification's own buttons.
    static func actions(for item: PhoneNotification, perform: @escaping (String) -> Void) -> [GlassCardAction] {
        var actions: [GlassCardAction] = []
        if let code = item.code { actions.append(.copy(code)) }
        if item.replyId != nil { actions.append(.reply()) }
        for action in item.actions {
            actions.append(GlassCardAction(title: action, kind: .perform { perform(action) }))
        }
        return actions
    }

    /// A contact's or group's photo, round with the app's badge; initials
    /// for a chat without one; otherwise the app's own icon.
    static func avatar(for item: PhoneNotification, glyph: Data?, picture: Data?) -> GlassCardAvatar {
        if let picture, !NotificationImages.isIconOnClearBackground(picture) {
            return .picture(picture)
        }
        if item.replyId != nil || item.groupName != nil || !item.conversation.isEmpty {
            return .contact(name: item.displayTitle, photo: nil, isSenderID: false)
        }
        return .app(name: item.appName, glyph: glyph, picture: picture)
    }

    /// The phone's notifications for a text: the item's own, or for a
    /// conversation, those the phone shows for it.
    static func textNotifications(for item: MenuBarFeed.MessageItem, on device: DeviceViewModel) -> [PhoneNotification] {
        switch item.source {
        case .notification(let note):
            return note.isDismissable ? [note] : []
        case .thread(let threadId):
            let matches = device.textThreadMatches(smsEnabled: device.isPluginEnabled(.sms))
            return device.notifications.filter { note in
                note.isDismissable && MenuBarFeed.isText(note) && matches[note.id] == threadId
            }
        }
    }
}

/// Open Pairfoil, Settings and ⋯ More, as Notification Center's Edit
/// Widgets: the menu's one bar of buttons, at the bottom.
struct GlassMenuFooter: View {
    let appModel: PairfoilAppModel
    let actions: GlassMenuActions

    var body: some View {
        HStack(spacing: 10) {
            Button(action: actions.openMainWindow) { Text("Open Pairfoil").glassBarItem() }
                .buttonStyle(.plain)
            Button(action: actions.openSettings) { Text("Settings").glassBarItem() }
                .buttonStyle(.plain)
            PopoverMoreMenu(canPause: appModel.canPause,
                            actions: PopoverMoreActions(pairPhone: {
                                // Pairing starts in the window's Add Phone.
                                appModel.isShowingAddPhone = true
                                actions.openMainWindow()
                            }, openPairfoil: actions.openMainWindow, openSettings: actions.openSettings),
                            isGlass: true)
        }
        .frame(maxWidth: .infinity)
    }
}

extension View {
    /// One item of the bottom bar, drawn alike whether it's a button or
    /// ⋯'s menu, which the glass button style draws differently: a native
    /// glass capsule, or a circle of the same height.
    func glassBarItem(circle: Bool = false) -> some View {
        font(.system(size: 13, weight: .medium))
            .padding(.horizontal, circle ? 0 : 14)
            .frame(width: circle ? 30 : nil, height: 30)
            .contentShape(circle ? AnyShape(.circle) : AnyShape(.capsule))
            .modifier(GlassBarEffect(circle: circle))
    }
}

private struct GlassBarEffect: ViewModifier {
    let circle: Bool
    @State private var isHovering = false

    func body(content: Content) -> some View {
        // Brighter under the pointer, as the glass buttons in the headers.
        let shape = circle ? AnyShape(.circle) : AnyShape(.capsule)
        glass(content.background(.primary.opacity(isHovering ? 0.2 : 0), in: shape))
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovering)
    }

    @ViewBuilder private func glass(_ content: some View) -> some View {
        if #available(macOS 26.0, *) {
            if circle {
                content.glassEffect(.regular.interactive(), in: .circle)
            } else {
                content.glassEffect(.regular.interactive(), in: .capsule)
            }
        } else if circle {
            content.background(.regularMaterial, in: .circle)
        } else {
            content.background(.regularMaterial, in: .capsule)
        }
    }
}

/// The bottom bar's lower edge, whichever copy shows.
struct GlassContentBottomKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

extension View {
    func reportsContentBottom(_ isShown: Bool = true) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: GlassContentBottomKey.self,
                                       value: isShown ? proxy.frame(in: .named(GlassMenuRoot.space)).maxY : 0)
            }
        }
    }
}

/// The stack's own bottom bar, shown once the stack's end is in view. Its
/// own view, so only it follows the scroll.
private struct StackFooter: View {
    let appModel: PairfoilAppModel
    let state: GlassMenuState
    let actions: GlassMenuActions

    var body: some View {
        let shows = state.footerInContent
        GlassMenuFooter(appModel: appModel, actions: actions)
            .reportsContentBottom(shows)
            .opacity(shows ? 1 : 0)
            .allowsHitTesting(shows)
    }
}

/// The cards fading out under the menu bar and at the bottom, as
/// Notification Center's when taller than the screen. Only while the stack
/// overflows: a mask draws everything under it offscreen first.
private struct ScrollFade: ViewModifier {
    let isOn: Bool
    let scrolledDown: Bool

    func body(content: Content) -> some View {
        if isOn {
            content.mask {
                VStack(spacing: 0) {
                    // Only once scrolled: at the top it dimmed the status
                    // card's first line.
                    LinearGradient(colors: [scrolledDown ? .clear : .black, .black],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: GlassMenuRoot.topFade)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: GlassMenuRoot.bottomFade)
                }
            }
        } else {
            content
        }
    }
}

extension EnvironmentValues {
    /// The glass menu is scrolling: hover is ignored meanwhile.
    @Entry var glassIsScrolling = false
}
