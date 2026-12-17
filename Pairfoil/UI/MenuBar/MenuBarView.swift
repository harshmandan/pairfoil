//
//  MenuBarView.swift
//  Pairfoil
//
//  Menu bar popover: what's new on the phone without opening the window.
//  One layout rule: the phone and its quick actions sit above the single
//  separator; below it every section has a title (Messages, Notifications,
//  Now Playing, Recent Photos) and no separator. With several phones
//  connected, tabs at the top choose All or one phone. Everything else
//  the app does is in the ⋯ More menu, a real menu.
//

import SwiftUI
import AppKit

struct MenuBarView: View {
    let menu: MenuModel
    /// The popover's own window, to tell its showing from another window's.
    @State private var popoverWindow = WindowReference()
    /// Keyboard focus: on the popover itself when it opens, so no row is
    /// highlighted until an arrow key is pressed, as in a menu.
    @FocusState private var focus: PopoverFocus?
    /// The rows on show, top to bottom.
    @State private var rowOrder: [String] = []

    private var appModel: PairfoilAppModel { menu.appModel }

    var body: some View {
        VStack(alignment: .leading, spacing: PopoverMetrics.sectionSpacing) {
            // Each section is a view of its own that reads only what it
            // shows, so a transfer's progress or a new notification redraws
            // that section and not the whole popover, which is kept, and so
            // kept redrawing, while it's closed. A pairing request opens its
            // own window (PairRequestWindow), never a row here.
            if menu.showsTabs {
                tabbed
            } else if let device = appModel.primaryDevice {
                onePhone(device)
            } else if let problem = appModel.identityProblem {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        PopoverIdentityProblem(message: problem)
                    }
                }
                .staggeredEntrance(1)
            } else if let away = appModel.offlineDevices.first {
                Group {
                    PopoverPhoneHeader(device: away, tint: menu.tint(for: away)) { menu.open(.overview, on: away) }
                    PopoverPauseBanner()
                }
                .staggeredEntrance(1)
            } else {
                Group {
                    PopoverNoPhoneHeader()
                    VStack(alignment: .leading, spacing: 0) {
                        MenuRow(title: String(localized: "Pair a Phone…"), systemImage: "plus", action: menu.pairPhone)
                        PopoverSeparator().padding(.vertical, 5)
                        MenuRow(title: String(localized: "Open Pairfoil"), action: menu.actions.openMainWindow)
                        MenuRow(title: String(localized: "Pairfoil Settings…"), detail: "⌘,", action: menu.actions.openSettings)
                        PopoverSeparator().padding(.vertical, 5)
                        MenuRow(title: String(localized: "Quit Pairfoil"), detail: "⌘Q") { NSApp.terminate(nil) }
                    }
                }
                .staggeredEntrance(1)
            }
            if hasPhoneOrProblem {
                appItems
                    .staggeredEntrance(2)
            }
        }
        .padding(PopoverMetrics.padding)
        // Under the last menu item, a menu's small margin, not a card's.
        .padding(.bottom, hasPhoneOrProblem ? 6 - PopoverMetrics.padding : 0)
        .frame(width: Metrics.popoverWidth)
        // Always at its full height. The popover is kept between openings,
        // and its window kept an older, shorter height: rows with two-line
        // notifications were then squeezed and their text ran into the
        // next row.
        .fixedSize(horizontal: false, vertical: true)
        // An empty view behind the popover takes focus each time it opens
        // (see didBecomeKey below), so that no row is highlighted then and
        // the arrow keys have somewhere to start from. Not through
        // defaultFocus: that kept focus pinned here, and the arrows
        // couldn't move it.
        .background {
            Color.clear
                .focusable()
                .focusEffectDisabled()
                .focused($focus, equals: .popover)
                .accessibilityHidden(true)
        }
        .background { MenuKeyEquivalents(menu: menu) }
        .environment(\.popoverFocus, $focus)
        .environment(\.menuIsClassic, true)
        .environment(\.isOffScreen, !menu.isOpen)
        .environment(\.glassMenuOpenings, menu.openings)
        .onPreferenceChange(MenuRowOrder.self) { order in
            MainActor.assumeIsolated { rowOrder = order }
        }
        .onKeyPress(.downArrow) { moveFocus(by: 1) }
        .onKeyPress(.upArrow) { moveFocus(by: -1) }
        .takesFileDrops(to: menu.dropDevice, isTargeted: Bindable(menu).isDropTargeted)
        .overlay {
            if menu.isDropTargeted, let device = menu.dropDevice {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .overlay {
                        Label("Send to \(device.name)", systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.regularMaterial, in: .capsule)
                    }
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        // No announcement from here: the service makes one whenever one of
        // Pairfoil's windows becomes key, the popover's included, so each
        // opening counts as the user looking.
        .readingWindow(into: popoverWindow)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard popoverWindow.isSender(of: note) else { return }
            // The popover is kept between openings, and would open with
            // the row last chosen still highlighted.
            focus = .popover
        }
    }

    // MARK: - Layouts

    /// One phone: its header, the pause banner, its quick actions, the
    /// separator, and its sections.
    @ViewBuilder
    private func onePhone(_ device: DeviceViewModel) -> some View {
        Group {
            PopoverPhoneHeader(device: device, tint: menu.tint(for: device)) { menu.open(.overview, on: device) }
            PopoverPauseBanner()
            PopoverActions(device: device, clipboardPreview: menu.clipboardPreview, closePopover: menu.actions.close)
        }
        .staggeredEntrance(1)
        Group {
            PopoverSeparator()
            sections(menu.scope(for: device), photosOf: device)
        }
        .staggeredEntrance(2)
    }

    /// Several phones: tabs and More on top, then All's phone list and
    /// merged sections, or one phone's panel.
    @ViewBuilder
    private var tabbed: some View {
        MenuTabPicker(menu: menu)
            // Fills the popover's width rather than growing past it: long
            // names shorten instead.
            .frame(maxWidth: .infinity, alignment: .leading)
            .staggeredEntrance(1)
        if let device = menu.shownDevice {
            onePhone(device)
        } else {
            Group {
                PopoverPauseBanner()
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(appModel.pairedDevices) { device in
                        PopoverPhoneListRow(device: device, tint: menu.tint(for: device)) { menu.choose(device) }
                    }
                }
            }
            .staggeredEntrance(1)
            Group {
                PopoverSeparator()
                sections(menu.allPhones, photosOf: appModel.primaryDevice)
            }
            .staggeredEntrance(2)
        }
    }

    /// The sections under the separator, each only when it has something.
    @ViewBuilder
    private func sections(_ scope: PopoverScope, photosOf photosDevice: DeviceViewModel?) -> some View {
        PopoverMessagesSection(scope: scope, menu: menu)
        PopoverNotificationsSection(scope: scope) { menu.open($1, on: $0) }
        ForEach(scope.devices) { device in
            PopoverTransferSection(device: device) { menu.open($0, on: device) }
        }
        if let playing = scope.devices.first(where: \.hasNowPlaying) {
            PopoverNowPlaying(device: playing, chip: scope.chip(for: playing.id)) { menu.open(.overview, on: playing) }
        }
        if let photosDevice {
            PopoverRecentPhotos(device: photosDevice, menu: menu)
        }
    }

    /// Everything but the no-phone screen, which has its own list.
    private var hasPhoneOrProblem: Bool {
        menu.showsTabs || appModel.primaryDevice != nil || appModel.identityProblem != nil
            || !appModel.offlineDevices.isEmpty
    }

    /// The app's own items at the end, as a menu's: what the ⋯ button
    /// held, now that the content above is grey on hover and these blue.
    private var appItems: some View {
        VStack(alignment: .leading, spacing: 0) {
            PopoverSeparator().padding(.bottom, 5)
            if let release = UpdateController.shared.availableRelease {
                MenuRow(title: String(localized: "Update to Pairfoil \(release.version.description)…")) {
                    UpdateController.shared.showWindow()
                }
            }
            if KeepAwake.shared.isOn {
                MenuRow(title: String(localized: "Let This Mac Sleep")) { KeepAwake.shared.turnOff() }
            }
            MenuRow(title: String(localized: "Open Pairfoil"), shortcut: "o", action: menu.actions.openMainWindow)
            // ⌘, and ⌘Q are the popover's own keys (below); drawn here only.
            MenuRow(title: String(localized: "Settings…"), detail: "⌘,", action: menu.actions.openSettings)
            MenuRow(title: String(localized: "Quit Pairfoil"), detail: "⌘Q") { NSApp.terminate(nil) }
        }
    }

    // MARK: - Actions

    /// Moves the highlight. Arrow keys meant for a reply field, or anything
    /// else that has focus, are left alone.
    private func moveFocus(by step: Int) -> KeyPress.Result {
        guard let next = focus?.moved(by: step, in: rowOrder) else { return .ignored }
        focus = next
        return .handled
    }
}

#if DEBUG
#Preview("Several phones") {
    MenuBarView(menu: .shown(.mock()))
}

#Preview("Empty") {
    MenuBarView(menu: .shown(.mockEmpty()))
}
#endif
