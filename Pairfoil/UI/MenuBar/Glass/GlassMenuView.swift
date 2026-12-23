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
    let menu: MenuModel
    let state: GlassMenuState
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
                .onChange(of: menu.openings) { scrollPosition.scrollTo(edge: .top) }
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
                        GlassMenuFooter(menu: menu)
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
        .environment(\.isOffScreen, !menu.isOpen)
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
                .onTapGesture(perform: menu.actions.close)
        }
    }

    private func applyContentBottom(_ bottom: CGFloat) {
        pendingBottom = nil
        if abs(state.contentBottom - bottom) > 1 { state.contentBottom = bottom }
    }

    /// Equatable, so the scroll state changing up here (the fade, the
    /// pinned bar) doesn't run every section's body again.
    private var stack: some View {
        GlassMenuStack(menu: menu, state: state)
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
        lhs.menu === rhs.menu && lhs.state === rhs.state
    }

    let menu: MenuModel
    let state: GlassMenuState

    private var appModel: PairfoilAppModel { menu.appModel }

    var body: some View {
        VStack(alignment: .leading, spacing: GlassMetrics.spacing) {
            if menu.isDropTargeted, let device = menu.dropDevice {
                dropBanner(device)
            }
            if menu.showsTabs {
                tabbed
            } else if let device = appModel.primaryDevice {
                onePhone(device)
            } else if let problem = appModel.identityProblem {
                identityCard(problem)
            } else if let away = appModel.offlineDevices.first {
                GlassStatusCard(device: away, menu: menu)
            } else {
                noPhoneCard
            }
            // Always laid out, so the stack's height doesn't jump; hidden
            // while a pinned copy stands in at the bottom of the window.
            StackFooter(menu: menu, state: state)
                .padding(.top, 6)
        }
        .background { MenuKeyEquivalents(menu: menu) }
        .onExitCommand(perform: menu.actions.close)
        .takesFileDrops(to: menu.dropDevice, isTargeted: Bindable(menu).isDropTargeted)
    }

    // MARK: - Layouts

    @ViewBuilder
    private func onePhone(_ device: DeviceViewModel) -> some View {
        GlassStatusCard(device: device, menu: menu)
        sections(menu.scope(for: device), photosOf: device)
    }

    @ViewBuilder
    private var tabbed: some View {
        // Glass on macOS 26.
        MenuTabPicker(menu: menu)
            .controlSize(.large)
            .frame(maxWidth: .infinity)
        if let device = menu.shownDevice {
            onePhone(device)
        } else {
            GlassPhoneListCard(devices: appModel.pairedDevices, tint: menu.tint(for:), choose: menu.choose)
            sections(menu.allPhones, photosOf: appModel.primaryDevice)
        }
    }

    @ViewBuilder
    private func sections(_ scope: PopoverScope, photosOf photosDevice: DeviceViewModel?) -> some View {
        HiddenTextMenuWarnings(devices: scope.devices, menu: menu)
        GlassMessagesSection(scope: scope, menu: menu)
        GlassNotificationsSection(scope: scope, menu: menu)
        // The count, not the transfer: that changes many times a second, and
        // would redraw every section.
        let transferring = scope.devices.filter { $0.activeTransferCount > 0 }
        if !transferring.isEmpty {
            GlassMenuSection {
            GlassSectionHeader(String(localized: "Transfers"),
                               action: String(localized: "Show All"),
                               actionHelp: String(localized: "Open transfers in the Pairfoil window"),
                               perform: { if let device = transferring.first { menu.open(.files, on: device) } })
            ForEach(transferring) { device in
                GlassTransferCard(device: device, chip: scope.chip(for: device.id)) { menu.open(.files, on: device) }
            }
            }
        }
        if let playing = scope.devices.first(where: \.hasNowPlaying) {
            GlassSectionHeader(String(localized: "Now Playing"))
            GlassNowPlayingCard(device: playing, chip: scope.chip(for: playing.id)) { menu.open(.overview, on: playing) }
        }
        if let photosDevice {
            // In a section, so Show All shows on hover, as the others.
            GlassMenuSection {
                PopoverRecentPhotos(device: photosDevice, menu: menu, isGlass: true)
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
            Button(action: menu.pairPhone) {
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
}

// MARK: - Messages and notifications

/// Texts, newest first, each a card; the count of unread ones, and the way
/// to Messages.
struct GlassMessagesSection: View {
    let scope: PopoverScope
    let menu: MenuModel
    @AppStorage(MenuBarMessages.settingKey) private var showsMessages = true
    @AppStorage(MenuBarMessages.hidePreviewsKey) private var hidesPreviews = false

    var body: some View {
        let messages = menu.messages
        let content = messages.content(of: scope, showsItems: showsMessages, hidesPreviews: hidesPreviews)
        if !content.isEmpty {
            GlassMenuSection {
                GlassSectionHeader(MenuMessages.title, count: content.unread, countLabel: content.unreadLabel,
                                   countDot: true,
                                   openTitle: { menu.openMessages(deviceId: content.devices.first?.id) },
                                   openHelp: MenuMessages.openHelp)
                ForEach(content.items) { item in
                    card(item, in: messages)
                }
            }
        }
    }

    private func card(_ item: MenuBarFeed.MessageItem, in messages: MenuMessages) -> some View {
        let device = scope.device(item.deviceId)
        return GlassNotificationCard(
            id: "message-\(item.id)",
            title: item.title, text: item.snippet, date: item.date,
            chip: scope.chip(for: item.deviceId),
            avatar: .contact(name: item.title, photo: item.photo, isSenderID: item.isSenderID),
            badge: .messages,
            actions: messages.actions(for: item, on: device),
            // The model sends its own copy of the draft.
            reply: messages.draft(for: item).map { draft in
                GlassCardReply(placeholder: "Text Message", draft: draft, send: { _ in messages.send(to: item) })
            },
            dismiss: { messages.dismiss(item, on: device) },
            open: { menu.openMessages(deviceId: item.deviceId, threadId: item.threadId) },
            isExpanded: Binding(Bindable(messages).openItem, is: item.id))
    }
}

/// Everything but texts, each a card, with Clear All.
struct GlassNotificationsSection: View {
    let scope: PopoverScope
    let menu: MenuModel

    var body: some View {
        let notifications = menu.notifications
        let content = notifications.content(of: scope, isPaused: PairfoilPause.shared.isPaused)
        GlassMenuSection {
            GlassSectionHeader(MenuNotifications.title, count: content.all.count, countLabel: content.countLabel,
                               action: content.clearTitle,
                               actionHelp: MenuNotifications.clearHelp,
                               perform: content.clear,
                               isClear: true,
                               openTitle: { if let device = content.devices.first { menu.open(.notifications, on: device) } },
                               openHelp: MenuNotifications.openHelp)
            // Paused heads the section it holds back.
            GlassPauseBanner()
            MenuNotificationsStateCard(content: content)
            ForEach(content.shown, id: \.item.id) { device, item in
                card(item, on: device, in: notifications)
            }
            if let more = content.moreTitle {
                Button(action: notifications.showAll) {
                    Text(more)
                        .glassBarItem()
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func card(_ item: PhoneNotification, on device: DeviceViewModel,
                      in notifications: MenuNotifications) -> some View {
        let icon = device.icon(for: item)
        return GlassNotificationCard(
            id: "notification-\(item.id)",
            title: item.displayTitle,
            subject: item.groupName,
            text: item.shownText,
            date: item.date,
            chip: scope.chip(for: device.id),
            avatar: GlassMenuFeed.avatar(for: item, glyph: icon.glyph, picture: icon.picture),
            badge: .app(name: item.appName, glyph: icon.glyph),
            actions: GlassMenuFeed.actions(for: item) { device.perform($0, on: item) },
            reply: item.replyId == nil ? nil : GlassCardReply(
                placeholder: "Reply to \(item.displayTitle)",
                draft: notifications.draft(for: item),
                send: { notifications.send($0, to: item, on: device) }),
            dismiss: item.isDismissable ? { device.dismiss(item) } : nil,
            open: { menu.open(.notifications, on: device) },
            isExpanded: Binding(Bindable(notifications).openItem, is: item.id))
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
    let menu: MenuModel

    var body: some View {
        HStack(spacing: 10) {
            Button(action: menu.actions.openMainWindow) { Text("Open Pairfoil").glassBarItem() }
                .buttonStyle(.plain)
            Button(action: menu.actions.openSettings) { Text("Settings").glassBarItem() }
                .buttonStyle(.plain)
            PopoverMoreMenu(menu: menu)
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
    let menu: MenuModel
    let state: GlassMenuState

    var body: some View {
        let shows = state.footerInContent
        GlassMenuFooter(menu: menu)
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
