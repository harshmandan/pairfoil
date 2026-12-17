//
//  GlassMenuCards.swift
//  Pairfoil
//
//  The pieces of the glass menu, after Notification Center: each item is
//  its own Liquid Glass card, section titles sit on the blurred desktop
//  with a red count and a glass capsule, and buttons are the system's
//  glass buttons. On macOS 15 the same shapes use the regular material.
//

import AppKit
import SwiftUI

enum GlassMetrics {
    /// The stack's width, as Notification Center's column.
    static let width: CGFloat = 344
    /// Room between cards, as in Notification Center.
    static let spacing: CGFloat = 8
    static let cardRadius: CGFloat = 20
    /// The status and phone list cards, a little rounder than the rest.
    static let panelRadius: CGFloat = 22
    static let cardPadding = EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
    /// Notification Center's icon size.
    static let avatarSize: CGFloat = 32
    static let badgeSize: CGFloat = 16
    static let titleFont = Font.system(size: 13, weight: .semibold)
    static let bodyFont = Font.system(size: 13)
    static let timeFont = Font.system(size: 12)
    /// Room a card's text leaves on its right, as Notification Center's.
    static let textTrailingInset: CGFloat = 14
    static let sectionFont = Font.system(size: 13, weight: .bold)
}

extension EnvironmentValues {
    /// The card drawn expanded, by its ID, so captures can show a reply
    /// field without clicking.
    @Entry var forcedExpansion: String? = nil
}

extension View {
    /// Text that sits on the backdrop, not on a card: the blur behind it is
    /// light whatever the appearance, so a soft shadow keeps light text
    /// readable there, as Notification Center's heading is.
    func onBackdrop() -> some View {
        shadow(color: .black.opacity(0.35), radius: 3, y: 1)
    }

    /// One card of the stack: Liquid Glass, or the regular material with a
    /// hairline edge before macOS 26.
    @ViewBuilder
    func glassMenuCard(radius: CGFloat = GlassMetrics.cardRadius) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: .rect(cornerRadius: radius, style: .continuous))
        } else {
            self
                .background(.regularMaterial, in: .rect(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
        }
    }

    /// A button in glass: Open Messages, Clear All, Show All. `prominent`
    /// is for the one action a card is for (Pair a Phone, a control
    /// that's on): white on blue under clear glass. The system's prominent
    /// glass draws grey in an app that isn't active, and the menu never
    /// makes Pairfoil active.
    @ViewBuilder
    func glassMenuButton(prominent: Bool = false, in shape: some Shape = .capsule) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .background(Color(nsColor: .systemBlue), in: shape)
                    .glassEffect(.clear.interactive(), in: shape)
            } else {
                self.buttonStyle(.glass)
            }
        } else if prominent {
            self.buttonStyle(.borderedProminent)
        } else {
            self.buttonStyle(.bordered)
        }
    }
}

// MARK: - Headers

extension EnvironmentValues {
    /// The pointer is on this section, its header or its cards: the
    /// header's button shows. True outside a GlassMenuSection, so nothing hides.
    @Entry var glassSectionHovered = true
}

/// A section's header and cards together, so hovering any of them shows
/// the header's button.
struct GlassMenuSection<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var isHovering = false
    @Environment(\.forcedHighlight) private var forcedHighlight
    @Environment(\.glassIsScrolling) private var isScrolling

    var body: some View {
        VStack(alignment: .leading, spacing: GlassMetrics.spacing) {
            content
        }
        // Not while scrolling, as the cards.
        .onHover { isHovering = $0 && !isScrolling }
        .onChange(of: isScrolling) { if isScrolling { isHovering = false } }
        .environment(\.glassSectionHovered, isHovering || forcedHighlight != nil)
    }
}

/// A section's title on the backdrop, with its count as a red glass badge
/// and its action as a glass capsule at the trailing edge.
struct GlassSectionHeader<Accessory: View>: View {
    @Environment(\.glassSectionHovered) private var sectionHovered
    private var showsAction: Bool { sectionHovered && action != nil && perform != nil }
    let title: String
    var count: Int?
    var countLabel: String?
    var action: String?
    var actionHelp: String?
    var perform: (() -> Void)?
    /// The action is a clear: a small × that grows into its words under
    /// the pointer, as Notification Center's.
    var isClear = false
    /// A blue dot before the count, for unread texts.
    var countDot = false
    /// Opens the section's page from its title.
    var openTitle: (() -> Void)?
    var openHelp: String?
    let accessory: Accessory

    init(_ title: String, count: Int? = nil, countLabel: String? = nil, action: String? = nil,
         actionHelp: String? = nil, perform: (() -> Void)? = nil, isClear: Bool = false, countDot: Bool = false,
         openTitle: (() -> Void)? = nil, openHelp: String? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.isClear = isClear
        self.countDot = countDot
        self.openTitle = openTitle
        self.openHelp = openHelp
        self.title = title
        self.count = count
        self.countLabel = countLabel
        self.action = action
        self.actionHelp = actionHelp
        self.perform = perform
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: 8) {
            titleView
            Spacer(minLength: 8)
            // The accessory (such as "Updated now") and the button share one
            // place: the button replaces it under the pointer, so nothing
            // sits off to the side while the button is hidden.
            ZStack(alignment: .trailing) {
                // The count, quietly at the end, as Notification Center's;
                // the header's action takes its place under the pointer.
                HStack(spacing: 6) {
                    accessory
                    if let count, count > 0 {
                        HStack(spacing: 5) {
                            if countDot {
                                Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                            }
                            Text(countLabel ?? count.formatted())
                                .monospacedDigit()
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .onBackdrop()
                    }
                }
                .opacity(showsAction ? 0 : 1)
                if let action, let perform {
                    // Only while the pointer is on the section, as Notification
                    // Center's Clear All; VoiceOver still finds it.
                    Group {
                        if isClear {
                            GlassClearButton(title: action, perform: perform)
                        } else {
                            Button(action, action: perform)
                                .glassMenuButton()
                                .buttonBorderShape(.capsule)
                        }
                    }
                    .help(actionHelp ?? action)
                    .opacity(showsAction ? 1 : 0)
                    .allowsHitTesting(showsAction)
                }
            }
            .animation(.easeOut(duration: 0.15), value: showsAction)
        }
        .lineLimit(1)
        .frame(minHeight: 28)
        .padding(.leading, 6)
        .padding(.trailing, 2)
    }

    @ViewBuilder private var titleView: some View {
        let text = Text(title)
            .font(GlassMetrics.sectionFont)
            .onBackdrop()
            .accessibilityAddTraits(.isHeader)
        if let openTitle {
            // The title opens its page, as a widget's title does; a small
            // chevron says so.
            Button(action: openTitle) {
                HStack(spacing: 4) {
                    text
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .onBackdrop()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(openHelp ?? title)
        } else {
            text
        }
    }
}

extension GlassSectionHeader where Accessory == EmptyView {
    init(_ title: String, count: Int? = nil, countLabel: String? = nil, action: String? = nil,
         actionHelp: String? = nil, perform: (() -> Void)? = nil, isClear: Bool = false, countDot: Bool = false,
         openTitle: (() -> Void)? = nil, openHelp: String? = nil) {
        self.init(title, count: count, countLabel: countLabel, action: action, actionHelp: actionHelp,
                  perform: perform, isClear: isClear, countDot: countDot, openTitle: openTitle,
                  openHelp: openHelp) { EmptyView() }
    }
}

/// Notification Center's clear: a small round glass × that widens into
/// "Clear All" under the pointer, and clears on a click.
struct GlassClearButton: View {
    let title: String
    let perform: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: perform) {
            ZStack {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .opacity(isHovering ? 0 : 1)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize()
                    .opacity(isHovering ? 1 : 0)
            }
            .padding(.horizontal, isHovering ? 12 : 0)
            .frame(width: isHovering ? nil : 24, height: 24)
            .contentShape(.capsule)
            .modifier(GlassClearShape())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(.spring(duration: 0.25, bounce: 0.1), value: isHovering)
        .accessibilityLabel(Text(title))
    }
}

private struct GlassClearShape: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content.background(.regularMaterial, in: .capsule)
        }
    }
}

/// The count beside a section's title: white on red glass, as an app's
/// badge.
struct GlassCountBadge: View {
    let count: Int
    var label: String?

    var body: some View {
        let text = Text(count > 99 ? "99+" : "\(count)")
            .font(.system(size: 12, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .frame(minWidth: 20, minHeight: 20)
        // Flat, as macOS's own count badges: glass over it looked like a
        // sweet, not a count.
        text
            .background(Color(nsColor: .systemRed), in: .capsule)
            .accessibilityLabel(Text(label ?? "\(count)"))
    }
}

/// The top of the stack: the phone's name, large, and ⋯ More.
struct GlassTitleRow<Trailing: View>: View {
    let title: String
    var open: (() -> Void)?
    let trailing: Trailing

    init(_ title: String, open: (() -> Void)? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.open = open
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let open {
                    Button(action: open) { label }
                        .buttonStyle(.plain)
                        // Not where focus lands when the menu opens: it drew a
                        // focus ring round the phone's name.
                        .focusable(false)
                        .help(String(localized: "Open \(title) in Pairfoil"))
                } else {
                    label
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
    }

    private var label: some View {
        Text(title)
            .font(.system(size: 20, weight: .bold))
            .lineLimit(1)
            .onBackdrop()
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Phone

/// The phone's symbol on a tile of its colour, grey while it's away.
struct GlassPhoneTile: View {
    let type: DeviceType
    let tint: Color
    var isConnected = true
    var size: CGFloat = 40

    var body: some View {
        Image(systemName: type.systemImageName)
            .font(.system(size: size * 0.5, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(isConnected ? tint : Color(nsColor: .systemGray),
                        in: .rect(cornerRadius: size * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The phone's state: its tile, Connected or when it was last seen, how
/// it's connected, its battery; then, while it's connected, the four
/// quick actions. The paused banner sits at its top.
struct GlassStatusCard: View {
    let device: DeviceViewModel
    let tint: Color
    let clipboardPreview: String?
    let open: () -> Void
    let closeMenu: () -> Void

    var body: some View {
        // One compact row: the phone, its name and stats, and its quick
        // actions as round buttons at the right.
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 10) {
                    if statusStyle == .ring, device.isConnected {
                        GlassStatusRing(battery: device.batteryPercent, isCharging: device.isCharging,
                                        signal: device.signalStrength, size: 40)
                    } else {
                        GlassPhoneTile(type: device.deviceType, tint: tint, isConnected: device.isConnected, size: 40)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name)
                            .font(GlassMetrics.titleFont)
                            .foregroundStyle(.primary)
                        statusLine
                    }
                    .lineLimit(1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(String(localized: "Open \(device.name) in Pairfoil"))
            .accessibilityLabel(Text(device.name))
            .accessibilityValue(Text(DeviceStatusItem.spokenSummary(device.statusItems)))
            Spacer(minLength: 6)
            if device.isConnected {
                GlassQuickActions(device: device, clipboardPreview: clipboardPreview, closeMenu: closeMenu,
                                  isCompact: true)
            }
        }
        .padding(GlassMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassMenuCard(radius: GlassMetrics.panelRadius)
    }

    /// Under the name: the stats as small symbols, the battery with its
    /// percentage; "Connected" beside the ring, which shows them; or when
    /// it was last seen.
    @ViewBuilder private var statusLine: some View {
        if device.isConnected, statusStyle == .details {
            indicators
        } else {
            statusTitle
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    @AppStorage(GlassStatusStyle.settingKey) private var statusStyle = GlassStatusStyle.details

    @ViewBuilder private var statusTitle: some View {
        if device.isConnected {
            Text("Connected")
        } else if case .lastSeen(let date)? = device.statusItems.first {
            RelativeTimeText(date) { String(localized: "Last seen \($0)") }
        } else {
            Text(device.popoverStatus)
        }
    }

    /// Wi-Fi, the mobile network and the battery, each a symbol with its
    /// word or percentage, small, as the menu bar shows them.
    @ViewBuilder private var indicators: some View {
        // Wi-Fi, signal, then battery, as a phone's status bar reads.
        let order: (DeviceStatusItem) -> Int? = {
            switch $0 {
            case .connection: 0
            case .network: 1
            case .battery: 2
            case .doNotDisturb: 3
            default: nil
            }
        }
        let items = device.statusItems.filter { order($0) != nil }.sorted { order($0)! < order($1)! }
        HStack(spacing: 7) {
            ForEach(items, id: \.self) { item in
                if let symbol = item.systemImage {
                    HStack(spacing: 3) {
                        Image(systemName: symbol)
                            .foregroundStyle(item.tint == .secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(item.tint))
                        // Only the battery says its number; the rest read
                        // from their symbols, with their words for VoiceOver.
                        if case .battery = item {
                            Text(item.text).monospacedDigit()
                        }
                    }
                    .help(item.text)
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(DeviceStatusItem.spokenSummary(items)))
    }
}

/// Ring, Send Files, Clipboard and Pointer as round glass buttons with
/// their names under them, as Control Center's modules. A button that's
/// on (ringing, pointer open) turns prominent.
struct GlassQuickActions: View {
    let device: DeviceViewModel
    let clipboardPreview: String?
    let closeMenu: () -> Void
    /// Round buttons in a row without their names, for the compact card.
    var isCompact = false
    @State private var isShowingPointer = false
    /// The phone rings until someone taps it, which it doesn't report,
    /// so "on" shows for a while after Ring is pressed.
    @State private var rangAt: Date?

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)

    var body: some View {
        if isCompact {
            HStack(spacing: 6) { buttons }
                .environment(\.glassRoundActionCompact, true)
        } else {
            LazyVGrid(columns: Self.columns, spacing: 4) { buttons }
        }
    }

    @ViewBuilder private var buttons: some View {
            if DeviceAction.findPhone.isAvailable(on: device) {
                TimelineView(.periodic(from: rangAt ?? .now, by: 10)) { context in
                    let isRinging = rangAt.map { context.date.timeIntervalSince($0) < 10 } ?? false
                    GlassRoundAction(title: String(localized: "Ring"), systemImage: DeviceAction.findPhone.systemImage,
                                     isOn: isRinging) {
                        rangAt = .now
                        DeviceAction.findPhone.perform(on: device)
                    }
                    .help(DeviceAction.findPhone.help(for: device))
                }
            }
            if DeviceAction.sendFiles.isAvailable(on: device) {
                GlassRoundAction(title: DeviceAction.sendFiles.title, systemImage: DeviceAction.sendFiles.systemImage) {
                    closeMenu()
                    DeviceAction.sendFiles.perform(on: device)
                }
                .help(DeviceAction.sendFiles.help(for: device))
            }
            if DeviceAction.sendClipboard.isAvailable(on: device) {
                let hasText = !(clipboardPreview?.isEmpty ?? true)
                GlassRoundAction(title: String(localized: "Clipboard"), systemImage: DeviceAction.sendClipboard.systemImage) {
                    closeMenu()
                    DeviceAction.sendClipboard.perform(on: device)
                }
                .disabled(!hasText)
                // Says what it would send, so there's no guessing which way it goes.
                .help(clipboardPreview.flatMap { $0.isEmpty ? nil : String(localized: "Send “\($0)” to \(device.name)") }
                      ?? String(localized: "Nothing copied on this Mac"))
            }
            if device.isPluginEnabled(.remotecontrol) {
                GlassRoundAction(title: String(localized: "Pointer"), systemImage: "cursorarrow.motionlines",
                                 isOn: isShowingPointer) {
                    isShowingPointer.toggle()
                }
                .popover(isPresented: $isShowingPointer, arrowEdge: .bottom) {
                    PhonePointerPanel(device: device)
                }
                .help(String(localized: "Move the pointer on \(device.name) from this Mac"))
            }
    }
}

extension EnvironmentValues {
    /// Round actions drawn as circles alone, their names left to tooltips.
    @Entry var glassRoundActionCompact = false
}

/// A round button with its name under it.
struct GlassRoundAction: View {
    let title: String
    let systemImage: String
    var isOn = false
    let action: () -> Void

    @Environment(\.glassRoundActionCompact) private var isCompact

    var body: some View {
        if isCompact {
            Button(action: action) { EmptyView() }
                .buttonStyle(CompactRoundStyle(systemImage: systemImage, isOn: isOn))
                .accessibilityLabel(Text(title))
        } else {
            labelled
        }
    }

    private var labelled: some View {
        // The popover's flat round controls, as Control Center's: these
        // are content, not glass.
        Button(action: action) { Text(title) }
            .buttonStyle(RoundControlStyle(systemImage: systemImage, isOn: isOn))
            .frame(maxWidth: .infinity)
            .accessibilityLabel(Text(title))
    }
}

/// Inside the status card while notifications are paused: until when,
/// A round button alone: grey, brighter under the pointer, darker while
/// pressed, and filled with the accent colour when on.
private struct CompactRoundStyle: ButtonStyle {
    let systemImage: String
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        CompactRoundCircle(systemImage: systemImage, isOn: isOn || configuration.isPressed,
                           isPressed: configuration.isPressed)
    }
}

private struct CompactRoundCircle: View {
    let systemImage: String
    let isOn: Bool
    let isPressed: Bool
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(width: 34, height: 34)
            .background {
                Circle().fill(isOn ? AnyShapeStyle(.tint)
                                   : AnyShapeStyle(Color.primary.opacity(isHovering && isEnabled ? 0.16 : 0.1)))
            }
            .overlay { Circle().fill(.black.opacity(isPressed ? 0.15 : 0)) }
            .overlay { Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5) }
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(.circle)
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: isOn)
    }
}

/// how long is left, and Resume.
struct GlassPauseBanner: View {
    var pause = PairfoilPause.shared

    var body: some View {
        if let until = pause.until {
            HStack(spacing: 12) {
                Image(systemName: "moon.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color(red: 0.42, green: 0.36, blue: 0.9)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Notifications paused")
                        .font(GlassMetrics.titleFont)
                    // The timeline's first date is the start of the minute,
                    // which would count one minute too many.
                    TimelineView(.everyMinute) { context in
                        Text(MenuBarFeed.pauseDetail(until: until, now: max(context.date, .now)))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                Button("Resume") { pause.resume() }
                    .glassMenuButton()
                    .buttonBorderShape(.capsule)
                    .help("Show notifications again")
            }
            .padding(GlassMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .glassMenuCard()
        }
    }
}

/// All phones: one row per paired phone, which opens its tab, or the
/// window for one that's away.
struct GlassPhoneListCard: View {
    let devices: [DeviceViewModel]
    let tint: (DeviceViewModel) -> Color
    let choose: (DeviceViewModel) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(devices) { device in
                Button { choose(device) } label: { row(device) }
                    .buttonStyle(.plain)
                    .help(device.isConnected ? String(localized: "Show \(device.name)")
                          : String(localized: "Open \(device.name) in Pairfoil"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassMenuCard(radius: GlassMetrics.panelRadius)
    }

    private func row(_ device: DeviceViewModel) -> some View {
        HStack(spacing: 10) {
            GlassPhoneTile(type: device.deviceType, tint: tint(device), isConnected: device.isConnected, size: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text(device.name)
                    .font(.system(size: 13.5, weight: .semibold))
                Group {
                    if !device.isConnected, case .lastSeen(let date)? = device.statusItems.first {
                        RelativeTimeText(date) { String(localized: "Last seen \($0)") }
                    } else {
                        Text(device.popoverStatus)
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if device.isConnected, let percent = device.batteryPercent {
                Text(MenuBarIcon.batteryText(percent))
                    .font(.system(size: 12.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 5)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Now Playing and transfers

/// What the phone is playing as a full-width card: artwork, track,
/// transport, and a scrubber under them.
struct GlassNowPlayingCard: View {
    /// The text and progress column's height, which the artwork matches.
    @State private var infoHeight: CGFloat = GlassMetrics.avatarSize
    let device: DeviceViewModel
    var chip: PhoneChip.Info?
    let open: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            // The artwork as tall as the card's content, as Control
            // Center's Now Playing.
            Button(action: open) { art.frame(width: infoHeight, height: infoHeight) }
                .buttonStyle(.plain)
                .accessibilityLabel(Text([device.nowPlayingTitle, device.nowPlayingArtist]
                    .compactMap { $0 }.joined(separator: ", ")))
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Button(action: open) {
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(device.nowPlayingTitle ?? "")
                                    .font(GlassMetrics.titleFont)
                                if let chip { PhoneChip(info: chip) }
                            }
                            if let artist = device.nowPlayingArtist, !artist.isEmpty {
                                Text(artist)
                                    .font(GlassMetrics.bodyFont)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHidden(true)
                    transport
                }
                if let track = device.nowPlayingTrack, track.length > 0 {
                    MediaProgress(track: track, onSeek: track.canSeek ? { device.seekMedia(toMilliseconds: $0) } : nil)
                        .controlSize(.mini)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { infoHeight = $0 }
        }
        .padding(GlassMetrics.cardPadding)
        .glassMenuCard()
    }

    private var transport: some View {
        HStack(spacing: 14) {
            Button("Previous", systemImage: "backward.fill") { device.previousMedia() }
            Button(device.nowPlayingIsPlaying ? "Pause" : "Play",
                   systemImage: device.nowPlayingIsPlaying ? "pause.fill" : "play.fill") {
                device.playPauseMedia()
            }
            .contentTransition(.symbolEffect(.replace))
            .font(.system(size: 17))
            Button("Next", systemImage: "forward.fill") { device.nextMedia() }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .font(.system(size: 14))
        .foregroundStyle(.primary)
    }

    /// On a clear square, so the picture's own size doesn't set the
    /// card's height: the text and progress beside it do.
    private var art: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image = device.albumArt {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.primary.opacity(0.1))
                }
            }
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The file on the move: which way, how far, and its name. The richer
/// batches the design shows come later.
struct GlassTransferCard: View {
    let device: DeviceViewModel
    var chip: PhoneChip.Info?
    let open: () -> Void

    var body: some View {
        if let transfer = device.activeTransfer {
            Button(action: open) {
                HStack(spacing: 12) {
                    ZStack {
                        ProgressView(value: transfer.progress)
                            .progressViewStyle(.circular)
                            .controlSize(.regular)
                        Image(systemName: transfer.direction == .incoming ? "arrow.down" : "arrow.up")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.tint)
                    }
                    .frame(width: 38, height: 38)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(transfer.filename)
                                .font(GlassMetrics.titleFont)
                                .truncationMode(.middle)
                            if let chip { PhoneChip(info: chip) }
                        }
                        Text(detail(transfer))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(GlassMetrics.cardPadding)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .glassMenuCard()
            .accessibilityLabel(Text(transfer.filename))
            .accessibilityValue(Text(transfer.progress.formatted(.percent.precision(.fractionLength(0)))))
        }
    }

    /// "Receiving · 2.1 of 3.4 MB".
    private func detail(_ transfer: TransferItem) -> String {
        let way = transfer.direction == .incoming ? String(localized: "Receiving") : String(localized: "Sending")
        guard transfer.totalBytes > 0 else { return way }
        let done = transfer.transferredBytes.formatted(.byteCount(style: .file))
        let total = transfer.totalBytes.formatted(.byteCount(style: .file))
        return String(localized: "\(way) · \(done) of \(total)")
    }
}
