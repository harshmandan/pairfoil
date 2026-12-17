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

/// Which phones the popover shows: all of them, or one.
enum PopoverTab: Hashable {
    case all
    case phone(String)
}

struct MenuBarView: View {
    @Bindable var appModel: PairfoilAppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettingsAction
    @Environment(\.dismiss) private var dismiss
    @State private var isDropTargeted = false
    /// What Send Clipboard would send, read when the popover opens.
    @State private var clipboardPreview: String?
    /// The popover's own window, to tell its showing from another window's.
    @State private var popoverWindow = WindowReference()
    /// The pasteboard's change count when it was last read. Not observed:
    /// it only decides whether to read again.
    @State private var clipboardRead = ClipboardRead()
    /// Keyboard focus: on the popover itself when it opens, so no row is
    /// highlighted until an arrow key is pressed, as in a menu.
    @FocusState private var focus: PopoverFocus?
    /// The rows on show, top to bottom.
    @State private var rowOrder: [String] = []
    /// The chosen tab, while several phones are connected. Kept between
    /// openings, as the popover is.
    @State private var tab: PopoverTab = .all

    /// `initialTab` is for screenshots; the popover itself starts on All.
    init(appModel: PairfoilAppModel, initialTab: PopoverTab = .all) {
        self.appModel = appModel
        _tab = State(initialValue: initialTab)
    }

    /// Tabs only make sense with a choice to make.
    private var showsTabs: Bool { appModel.connectedDevices.count > 1 }

    /// The phone the popover acts on: the chosen tab's, or with no tabs the
    /// one connected phone. Nil on the All tab.
    private var shownDevice: DeviceViewModel? {
        guard showsTabs else { return appModel.primaryDevice }
        if case .phone(let id) = tab { return appModel.connectedDevices.first { $0.id == id } }
        return nil
    }

    /// Where a file dropped on the popover goes: the shown phone, or on the
    /// All tab the phone the window is on.
    private var dropDevice: DeviceViewModel? { shownDevice ?? appModel.primaryDevice }

    private var tints: [String: Int] {
        MenuBarFeed.colorIndices(for: appModel.pairedDevices.map { (id: $0.id, pairedDate: $0.pairedDate) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PopoverMetrics.sectionSpacing) {
            // Each section is a view of its own that reads only what it
            // shows, so a transfer's progress or a new notification redraws
            // that section and not the whole popover, which is kept, and so
            // kept redrawing, while it's closed. A pairing request opens its
            // own window (PairRequestWindow), never a row here.
            if showsTabs {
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
                    PopoverPhoneHeader(device: away, tint: tint(for: away)) { open(.overview, on: away) } trailing: { EmptyView() }
                    PopoverPauseBanner()
                }
                .staggeredEntrance(1)
            } else {
                Group {
                    // No ⋯ menu here: with no phone it held only these,
                    // and one of them twice.
                    PopoverNoPhoneHeader { EmptyView() }
                    VStack(alignment: .leading, spacing: 0) {
                        MenuRow(title: String(localized: "Pair a Phone…"), systemImage: "plus", action: pairPhone)
                        PopoverSeparator().padding(.vertical, 5)
                        MenuRow(title: String(localized: "Open Pairfoil"), action: openMainWindow)
                        MenuRow(title: String(localized: "Pairfoil Settings…"), detail: "⌘,", action: openSettings)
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
        // The More menu's key equivalents only work while it's open; these
        // keep ⌘, and ⌘Q working whenever the popover has focus, as they
        // did when they were rows.
        .background {
            Group {
                Button("Pairfoil Settings…", action: openSettings).keyboardShortcut(",", modifiers: .command)
                Button("Quit Pairfoil") { NSApp.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
            }
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .environment(\.popoverFocus, $focus)
        .environment(\.menuIsClassic, true)
        .onPreferenceChange(MenuRowOrder.self) { order in
            MainActor.assumeIsolated { rowOrder = order }
        }
        .onKeyPress(.downArrow) { moveFocus(by: 1) }
        .onKeyPress(.upArrow) { moveFocus(by: -1) }
        .dropDestination(for: URL.self) { urls, _ in
            guard let device = dropDevice else { return false }
            let files = urls.filter(\.isFileURL)
            device.sendFiles(files)
            return !files.isEmpty
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted, let device = dropDevice {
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
        .onAppear {
            readClipboard()
            searchIfNoneConnected()
            // A second chance, in case the label's search came too early.
            _ = MenuBarDropView.install(appModel: appModel)
        }
        .readingWindow(into: popoverWindow)
        // The popover is kept between openings, so onAppear runs only once;
        // the clipboard is read again each time it's shown. Only when the
        // popover is: it was read whenever any window became key, the main
        // window, Settings and open panels included.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard popoverWindow.isSender(of: note) else { return }
            readClipboard()
            // Each opening is a look at the phone; it throttles itself.
            if let device = dropDevice { RecentPhotos.shared.refreshIfStale(device) }
            searchIfNoneConnected()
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
            PopoverPhoneHeader(device: device, tint: tint(for: device)) { open(.overview, on: device) } trailing: {
                EmptyView()
            }
            PopoverPauseBanner()
            PopoverActions(device: device, clipboardPreview: clipboardPreview, closePopover: closePopover)
        }
        .staggeredEntrance(1)
        Group {
            PopoverSeparator()
            sections(PopoverScope(devices: [device], tints: tints, showsChips: false), photosOf: device)
        }
        .staggeredEntrance(2)
    }

    /// Several phones: tabs and More on top, then All's phone list and
    /// merged sections, or one phone's panel.
    @ViewBuilder
    private var tabbed: some View {
        tabPicker
            .staggeredEntrance(1)
        if let device = shownDevice {
            onePhone(device)
        } else {
            Group {
                PopoverPauseBanner()
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(appModel.pairedDevices) { device in
                        PopoverPhoneListRow(device: device, tint: tint(for: device)) {
                            if device.isConnected { tab = .phone(device.id) } else { open(.overview, on: device) }
                        }
                    }
                }
            }
            .staggeredEntrance(1)
            Group {
                PopoverSeparator()
                sections(PopoverScope(devices: appModel.connectedDevices, tints: tints, showsChips: true),
                         photosOf: appModel.primaryDevice)
            }
            .staggeredEntrance(2)
        }
    }

    /// All, then a tab per connected phone. From four phones on, the tabs
    /// not chosen show only the phone's symbol, so they fit.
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
        // Fills the row beside More rather than growing past the popover:
        // long names shorten instead.
        .frame(maxWidth: .infinity, alignment: .leading)
        // A chosen phone that has gone leaves All showing, not a blank.
        .onChange(of: phones.map(\.id)) { _, ids in
            if case .phone(let id) = tab, !ids.contains(id) { tab = .all }
        }
    }

    /// The sections under the separator, each only when it has something.
    @ViewBuilder
    private func sections(_ scope: PopoverScope, photosOf photosDevice: DeviceViewModel?) -> some View {
        PopoverMessagesSection(scope: scope, appModel: appModel, open: { open($1, on: $0) }, closePopover: closePopover)
        PopoverNotificationsSection(scope: scope) { open($1, on: $0) }
        ForEach(scope.devices) { device in
            PopoverTransferSection(device: device) { open($0, on: device) }
        }
        if let playing = scope.devices.first(where: \.hasNowPlaying) {
            PopoverNowPlaying(device: playing, chip: scope.chip(for: playing.id)) { open(.overview, on: playing) }
        }
        if let photosDevice {
            PopoverRecentPhotos(device: photosDevice) { open(.photos, on: photosDevice) }
        }
    }

    /// Everything but the no-phone screen, which has its own list.
    private var hasPhoneOrProblem: Bool {
        showsTabs || appModel.primaryDevice != nil || appModel.identityProblem != nil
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
            MenuRow(title: String(localized: "Open Pairfoil"), shortcut: "o", action: openMainWindow)
            // ⌘, and ⌘Q are the popover's own keys (below); drawn here only.
            MenuRow(title: String(localized: "Settings…"), detail: "⌘,", action: openSettings)
            MenuRow(title: String(localized: "Quit Pairfoil"), detail: "⌘Q") { NSApp.terminate(nil) }
        }
    }

    private func tint(for device: DeviceViewModel) -> Color {
        MenuBarFeed.palette[tints[device.id] ?? 0]
    }

    // MARK: - Actions

    /// With no phone connected, opening the popover announces this Mac, so
    /// a paired phone that's nearby comes back.
    private func searchIfNoneConnected() {
        if appModel.primaryDevice == nil, appModel.identityProblem == nil { appModel.lookForPhones() }
    }

    /// Moves the highlight to the next or previous row, from the top or
    /// bottom if none is highlighted, wrapping around as a menu does.
    /// Arrow keys meant for a reply field, or anything else that has
    /// focus, are left alone.
    private func moveFocus(by step: Int) -> KeyPress.Result {
        guard let focus, !rowOrder.isEmpty else { return .ignored }
        var current: Int?
        if case .row(let title) = focus { current = rowOrder.firstIndex(of: title) }
        let next = current.map { ($0 + step + rowOrder.count) % rowOrder.count } ?? (step > 0 ? 0 : rowOrder.count - 1)
        self.focus = .row(rowOrder[next])
        return .handled
    }

    /// Reads what's copied, unless nothing was copied since the last read:
    /// the change count says so without reading the pasteboard's contents.
    private func readClipboard() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != clipboardRead.changeCount else { return }
        clipboardRead.changeCount = pasteboard.changeCount
        let preview = pasteboard.string(forType: .string).map { $0.firstLine(limit: 120) }
        if preview != clipboardPreview { clipboardPreview = preview }
    }

    private func open(_ section: DeviceSection, on device: DeviceViewModel) {
        appModel.show(section, of: device.id)
        openMainWindow()
    }

    /// Pairing starts in the window's Add Phone.
    private func pairPhone() {
        appModel.isShowingAddPhone = true
        openMainWindow()
    }

    // The app's own openers first: shown from the status item's panel,
    // outside a SwiftUI scene, the environment's actions open nothing.
    private func openSettings() {
        closePopover()
        if let open = appModel.openSettingsAction { open() } else { openSettingsAction() }
        NSApp.activate()
    }

    private func openMainWindow() {
        closePopover()
        if let open = appModel.openMainWindowAction { open() } else { openWindow(id: "main") }
        NSApp.activate()
    }

    /// A menu closes when you choose from it. The dismiss action doesn't
    /// always close a MenuBarExtra, so the popover's own window is closed if
    /// it's still up. Not the key window: by then that can be another one,
    /// such as the main window the click just opened.
    func closePopover() {
        let popover = popoverWindow.window
        dismiss()
        DispatchQueue.main.async {
            if popover?.isVisible == true { popover?.close() }
        }
    }
}

private final class ClipboardRead {
    var changeCount: Int?
}

#if DEBUG
#Preview("Several phones") {
    MenuBarView(appModel: .mock())
}

#Preview("Empty") {
    MenuBarView(appModel: .mockEmpty())
}
#endif
