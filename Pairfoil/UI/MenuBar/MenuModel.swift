//
//  MenuModel.swift
//  Pairfoil
//
//  What both menu styles share: which phones they show, the chosen tab, the
//  clipboard, and what happens as the menu opens and closes. The classic
//  (MenuBarView) and glass (GlassMenuRoot) menus only draw it.
//

import AppKit
import Observation
import SwiftUI

/// Which phones the menu shows: all of them, or one.
enum PopoverTab: Hashable {
    case all
    case phone(String)
}

/// What only the menu's window can do.
struct MenuActions {
    var close: () -> Void = {}
    var openMainWindow: () -> Void = {}
    var openSettings: () -> Void = {}
}

@MainActor @Observable
final class MenuModel {
    @ObservationIgnored let appModel: PairfoilAppModel
    @ObservationIgnored let actions: MenuActions

    /// The chosen tab, while several phones are connected. Kept between
    /// openings.
    var tab: PopoverTab = .all
    /// The menu is on screen. It's kept built while it isn't, and then
    /// nothing in it ticks, animates or looks for anything.
    private(set) var isOpen = false
    /// Goes up each time the menu opens, so it starts at the top.
    private(set) var openings = 0
    /// What Send Clipboard would send, read when the menu opens.
    private(set) var clipboardPreview: String?
    let messages: MenuMessages
    let notifications = MenuNotifications()
    /// The photo shown large in place of the strip, if any.
    var enlargedPhoto: PhonePhoto?
    /// Files are being dragged over the menu.
    var isDropTargeted = false
    /// When each phone was last rung from here, while that shows. A phone
    /// rings until someone taps it, which it doesn't report, so the button
    /// stays on for a while after.
    private var rung: [String: Date] = [:]
    /// The pasteboard's change count when it was last read.
    @ObservationIgnored private var clipboardChangeCount: Int?
    @ObservationIgnored private let pasteboard: NSPasteboard

    init(appModel: PairfoilAppModel, actions: MenuActions = MenuActions(), pasteboard: NSPasteboard = .general) {
        self.appModel = appModel
        self.actions = actions
        messages = MenuMessages(appModel: appModel)
        self.pasteboard = pasteboard
    }

    #if DEBUG
    /// A menu as it is once opened, for screenshots and previews.
    static func shown(_ appModel: PairfoilAppModel, tab: PopoverTab = .all) -> MenuModel {
        let menu = MenuModel(appModel: appModel)
        menu.tab = tab
        menu.opened()
        return menu
    }
    #endif

    // MARK: - Phones

    /// Tabs only make sense with a choice to make.
    var showsTabs: Bool { appModel.connectedDevices.count > 1 }

    /// The phone the menu shows: the chosen tab's, or with no tabs the one
    /// connected phone. Nil on the All tab.
    var shownDevice: DeviceViewModel? {
        guard showsTabs else { return appModel.primaryDevice }
        if case .phone(let id) = tab { return appModel.connectedDevices.first { $0.id == id } }
        return nil
    }

    /// Where a file dropped on the menu goes: the shown phone, or on the All
    /// tab the phone the window is on. Nil when it can't take files.
    var dropDevice: DeviceViewModel? { MenuBarDrop.target(shownDevice ?? appModel.primaryDevice) }

    /// Each paired phone's place in `MenuBarFeed.palette`.
    private var tints: [String: Int] {
        MenuBarFeed.colorIndices(for: appModel.pairedDevices.map { (id: $0.id, pairedDate: $0.pairedDate) })
    }

    func tint(for device: DeviceViewModel) -> Color { PopoverScope.tint(for: device, in: tints) }

    /// What the sections draw from: one phone, or every connected one, where
    /// each row carries its phone's chip.
    func scope(for device: DeviceViewModel) -> PopoverScope {
        PopoverScope(devices: [device], tints: tints, showsChips: false)
    }

    var allPhones: PopoverScope {
        PopoverScope(devices: appModel.connectedDevices, tints: tints, showsChips: true)
    }

    /// A chosen phone that has gone leaves All showing, not a blank.
    func leaveGoneTab() {
        if case .phone(let id) = tab, !appModel.connectedDevices.contains(where: { $0.id == id }) { tab = .all }
    }

    // MARK: - Ringing

    static let ringingShows = Duration.seconds(10)

    func isRinging(_ device: DeviceViewModel) -> Bool { rung[device.id] != nil }

    func ring(_ device: DeviceViewModel, showsFor duration: Duration = ringingShows) {
        DeviceAction.findPhone.perform(on: device)
        let now = Date.now
        rung[device.id] = now
        Task { [weak self, id = device.id] in
            try? await Task.sleep(for: duration)
            // Rung again meanwhile: that one takes it off.
            if self?.rung[id] == now { self?.rung[id] = nil }
        }
    }

    // MARK: - Opening and closing

    /// Each opening is a look at the phone: what's copied, and with no phone
    /// connected, a search for one. The photo strip looks for new photos.
    func opened() {
        startFresh()
        isOpen = true
        openings += 1
        readClipboard()
        if appModel.primaryDevice == nil, appModel.identityProblem == nil { appModel.lookForPhones() }
    }

    /// Off screen again. It's put back as it opens, so it's already the
    /// right height then.
    func closed() {
        isOpen = false
        startFresh()
    }

    /// Each opening starts with everything folded; what was typed stays.
    private func startFresh() {
        messages.startFresh()
        notifications.startFresh()
        if enlargedPhoto != nil { enlargedPhoto = nil }
        if isDropTargeted { isDropTargeted = false }
    }

    /// Reads what's copied, unless nothing was copied since the last read:
    /// the change count says so without reading the pasteboard's contents.
    private func readClipboard() {
        guard pasteboard.changeCount != clipboardChangeCount else { return }
        clipboardChangeCount = pasteboard.changeCount
        let preview = pasteboard.string(forType: .string).map { $0.firstLine(limit: 120) }
        if preview != clipboardPreview { clipboardPreview = preview }
    }

    // MARK: - The window

    func open(_ section: DeviceSection, on device: DeviceViewModel) {
        appModel.show(section, of: device.id)
        actions.openMainWindow()
    }

    /// A phone on the All tab: its own tab, or the window for one that's away.
    func choose(_ device: DeviceViewModel) {
        if device.isConnected { tab = .phone(device.id) } else { open(.overview, on: device) }
    }

    func openMessages(deviceId: String?, threadId: Int64? = nil) {
        actions.close()
        appModel.openMessages(deviceId: deviceId, threadId: threadId)
    }

    /// Pairing starts in the window's Add Phone.
    func pairPhone() {
        appModel.isShowingAddPhone = true
        actions.openMainWindow()
    }
}

/// The phones a section draws from: one on a phone's tab, every connected
/// one on the All tab, where each row carries its phone's chip.
struct PopoverScope {
    let devices: [DeviceViewModel]
    /// Each paired phone's place in `MenuBarFeed.palette`.
    let tints: [String: Int]
    let showsChips: Bool

    static func tint(for device: DeviceViewModel, in tints: [String: Int]) -> Color {
        MenuBarFeed.palette[tints[device.id] ?? 0]
    }

    func chip(for deviceId: String) -> PhoneChip.Info? {
        guard showsChips, let device = device(deviceId) else { return nil }
        return PhoneChip.Info(name: MenuBarFeed.shortName(device.name), systemImage: device.deviceType.systemImageName,
                              tint: Self.tint(for: device, in: tints))
    }

    func device(_ id: String) -> DeviceViewModel? {
        devices.first { $0.id == id }
    }
}

// MARK: - Shared pieces

/// All, then a tab per connected phone, as the system's segmented control.
/// From four phones on, the tabs not chosen show only the phone's symbol,
/// so they fit.
struct MenuTabPicker: View {
    @Bindable var menu: MenuModel

    var body: some View {
        let phones = menu.appModel.connectedDevices
        let compact = phones.count >= 4
        Picker("Phone", selection: $menu.tab) {
            Text("All").tag(PopoverTab.all)
            ForEach(phones) { device in
                Group {
                    if compact && menu.tab != .phone(device.id) {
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
        .onChange(of: phones.map(\.id)) { menu.leaveGoneTab() }
    }
}

/// Keeps ⌘, and ⌘Q working whenever the menu has focus: More's own key
/// equivalents only work while it's open.
struct MenuKeyEquivalents: View {
    let menu: MenuModel

    var body: some View {
        Group {
            Button("Pairfoil Settings…", action: menu.actions.openSettings).keyboardShortcut(",", modifiers: .command)
            Button("Quit Pairfoil") { NSApp.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
