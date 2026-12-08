//
//  MainWindowView.swift
//  Pairfoil
//
//  The main window: each device's sections in a sidebar, as Mail lists an
//  account's mailboxes, and the selected section on the right.
//

import SwiftUI
import AppKit

enum DeviceSection: String, CaseIterable, Identifiable {
    case overview, messages, notifications, files, photos, commands

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: String(localized: "Overview")
        case .messages: String(localized: "Messages")
        case .notifications: String(localized: "Notifications")
        case .files: String(localized: "Files")
        case .photos: String(localized: "Photos")
        case .commands: String(localized: "Commands")
        }
    }

    var systemImage: String {
        switch self {
        case .overview: "iphone.gen3"
        case .messages: "message"
        case .notifications: "bell"
        case .files: "folder"
        case .photos: "photo.on.rectangle"
        case .commands: "terminal"
        }
    }
}

/// What the sidebar can select: a section of a connected device, or a device
/// that has no sections to show (offline, or nearby and unpaired).
enum SidebarItem: Hashable {
    case device(String)
    case section(String, DeviceSection)

    var deviceId: String {
        switch self {
        case .device(let id), .section(let id, _): id
        }
    }

    var section: DeviceSection {
        switch self {
        case .device: .overview
        case .section(_, let section): section
        }
    }

    init(deviceId: String, section: DeviceSection) {
        self = section == .overview ? .device(deviceId) : .section(deviceId, section)
    }

    /// "messages:<device ID>", for keeping between launches. The section
    /// comes first since a device ID is the phone's to choose.
    var storedValue: String { "\(section.rawValue):\(deviceId)" }

    /// The item `storedValue` came from; nil for anything else, such as a
    /// section a later version no longer has.
    init?(storedValue: String) {
        guard let colon = storedValue.firstIndex(of: ":"),
              let section = DeviceSection(rawValue: String(storedValue[..<colon])) else { return nil }
        let deviceId = String(storedValue[storedValue.index(after: colon)...])
        guard !deviceId.isEmpty else { return nil }
        self.init(deviceId: deviceId, section: section)
    }
}

extension EnvironmentValues {
    /// True while the window's sidebar is hidden, when its toolbar buttons
    /// sit over the detail area's top-leading corner.
    @Entry var isSidebarCollapsed = false
}

struct MainWindowView: View {
    @Bindable var appModel: PairfoilAppModel
    /// Opens the window on this section of the selected device, for demo
    /// data and screenshots. Otherwise it opens where it was left.
    var initialSection: DeviceSection?
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    @State private var connectAfterDiagnostics = false

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            // Bound straight to the model's route, the one place that says
            // where the window points.
            DeviceSidebar(appModel: appModel, selection: $appModel.route) {
                appModel.isShowingConnectByIP = true
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        } detail: {
            detail
                .environment(\.isSidebarCollapsed, columnVisibility == .detailOnly)
                .toolbar {
                    // Page actions sit at the trailing edge whether or not
                    // anything else is in the toolbar.
                    if #available(macOS 26.0, *) {
                        ToolbarSpacer(.flexible, placement: .primaryAction)
                    }
                }
        }
        .frame(minWidth: 760, minHeight: 520)
        .sheet(isPresented: $appModel.isShowingConnectByIP) {
            ConnectByIPSheet { await appModel.addManualPeer(address: $0) }
        }
        // One sheet at a time: Connect by Address opens once this one has gone.
        .sheet(isPresented: $appModel.isShowingDiagnostics, onDismiss: {
            if connectAfterDiagnostics {
                connectAfterDiagnostics = false
                appModel.isShowingConnectByIP = true
            }
        }) {
            DiagnosticsView {
                connectAfterDiagnostics = true
                appModel.isShowingDiagnostics = false
            }
        }
        .sheet(item: pairRequestBinding) { request in
            PairRequestSheet(
                request: request,
                onAccept: { appModel.acceptIncomingPairRequest(request) },
                onDecline: { appModel.rejectIncomingPairRequest() }
            )
        }
        .onAppear {
            if let initialSection, let id = appModel.selectedDeviceId {
                appModel.show(initialSection, of: id)
            }
            DockPresence.windowOpened()
        }
        .onDisappear { DockPresence.windowClosed() }
    }

    private var detail: some View {
        VStack(spacing: 0) {
            // Without it no phone can be found or reached. The first-run page
            // says so itself.
            if Permissions.shared.localNetwork == .off, !appModel.allDevices.isEmpty {
                PermissionBanner(
                    systemImage: "network.slash",
                    message: "Local Network access is off for Pairfoil, so it can't find or reach your phone on Wi-Fi.",
                    action: Permissions.shared.openLocalNetworkSettings
                )
            }
            detailContent
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        if let route = appModel.route, let device = appModel.allDevices.first(where: { $0.id == route.deviceId }) {
            DeviceDetailView(
                device: device,
                appModel: appModel,
                section: device.isConnected ? route.section : .overview,
                onSelectSection: { appModel.show($0, of: device.id) },
                onConnectByIP: { appModel.isShowingConnectByIP = true }
            )
        } else if !appModel.hasPairedPhone {
            // Also with phones nearby: the page lists them to pair, and
            // it's where the window goes back to once the last is unpaired.
            OnboardingView(appModel: appModel) {
                appModel.isShowingConnectByIP = true
            }
        } else {
            ContentUnavailableView("No Device Selected", systemImage: "iphone.gen3", description: Text("Choose a device in the sidebar."))
        }
    }

    /// The sheet can only be closed by answering it, which clears the request in the model.
    private var pairRequestBinding: Binding<PairRequestViewModel?> {
        Binding(get: { appModel.incomingPairRequest }, set: { _ in })
    }
}

// MARK: - Sidebar

/// An outline, as Mail lists accounts and Finder lists disks: each device is
/// a row that shows its overview, with its sections folded under it. A device
/// that isn't in use can be folded away, and still shows what's waiting.
struct DeviceSidebar: View {
    let appModel: PairfoilAppModel
    @Binding var selection: SidebarItem?
    let onConnectByIP: () -> Void

    @State private var deviceToUnpair: DeviceViewModel?
    /// IDs of the devices the user has folded, comma-separated.
    @AppStorage(PairfoilService.foldedDevicesKey) private var foldedDevices = ""

    var body: some View {
        List(selection: $selection) {
            if !appModel.pairedDevices.isEmpty {
                Section("My Devices") {
                    // A row per device, each its own view: a transfer's
                    // progress or a new notification redraws that row, not
                    // every device's.
                    ForEach(appModel.pairedDevices) { device in
                        DeviceSidebarRow(device: device, isExpanded: isExpanded(device.id)) {
                            deviceToUnpair = device
                        }
                    }
                }
            }

            // Discovery runs in the background; the section appears once
            // an unpaired device has been found.
            if !appModel.availableDevices.isEmpty {
                Section("Nearby") {
                    ForEach(appModel.availableDevices) { device in
                        NearbySidebarRow(device: device)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            // An empty sidebar read as still loading; the page beside it
            // says how to pair.
            if appModel.allDevices.isEmpty {
                Text("No Phones")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .toolbar {
            ToolbarItem {
                Button("Connect by Address…", systemImage: "plus", action: onConnectByIP)
                    .help("Connect to a device by its address")
            }
        }
        .onChange(of: selection) {
            // Going to a section (Show All on the overview, say) opens its
            // device, so the selected row is never hidden.
            if case .section(let id, _) = selection, isFolded(id) { setFolded(false, id) }
        }
        .unpairConfirmation(for: $deviceToUnpair, name: \.name) { $0.unpair() }
    }

    // MARK: Folding

    private var foldedIds: Set<String> {
        Set(foldedDevices.split(separator: ",").map(String.init))
    }

    private func isFolded(_ id: String) -> Bool { foldedIds.contains(id) }

    private func setFolded(_ folded: Bool, _ id: String) {
        var ids = foldedIds
        if folded { ids.insert(id) } else { ids.remove(id) }
        foldedDevices = ids.sorted().joined(separator: ",")
    }

    private func isExpanded(_ id: String) -> Binding<Bool> {
        Binding(get: { !isFolded(id) }, set: { setFolded(!$0, id) })
    }
}

/// One paired device in the sidebar: its row, and while it's connected its
/// sections under it with what's waiting in each.
private struct DeviceSidebarRow: View {
    let device: DeviceViewModel
    @Binding var isExpanded: Bool
    let onUnpair: () -> Void
    /// Read here so the Photos row comes and goes with the setting, which
    /// `shows` reads from the defaults.
    @AppStorage(RecentPhotos.settingKey) private var showsPhotos = false

    /// The sections under a device. Its own row is the overview.
    private static let childSections = DeviceSection.allCases.filter { $0 != .overview }

    var body: some View {
        if device.isConnected {
            DisclosureGroup(isExpanded: $isExpanded) {
                // A page whose plugin is turned off for the device isn't listed.
                ForEach(Self.childSections.filter { device.shows($0) && ($0 != .photos || showsPhotos) }) { section in
                    Label(section.title, systemImage: section.systemImage)
                        .badge(badgeCount(for: section))
                        // The badge is a bare number; said with what it counts.
                        .accessibilityValue(spokenBadge(for: section))
                        .tag(SidebarItem.section(device.id, section))
                }
            } label: {
                DeviceLabel(device: device, pending: isExpanded ? 0 : pendingCount)
            }
            .tag(SidebarItem.device(device.id))
            .contextMenu { contextMenu }
        } else {
            DeviceLabel(device: device, pending: 0)
                .tag(SidebarItem.device(device.id))
                .contextMenu { contextMenu }
        }
    }

    /// What's waiting in a section: unread texts, notifications, files on the move.
    private func badgeCount(for section: DeviceSection) -> Int {
        switch section {
        case .notifications: device.notifications.count
        case .messages: device.unreadMessageCount
        case .files: device.activeTransferCount
        case .overview, .photos, .commands: 0
        }
    }

    /// What a section's badge counts, in words.
    private func spokenBadge(for section: DeviceSection) -> Text {
        let count = badgeCount(for: section)
        guard count > 0 else { return Text(verbatim: "") }
        return switch section {
        case .messages: Text("\(count) unread")
        case .notifications: Text("^[\(count) notification](inflect: true)")
        case .files: Text("^[\(count) transfer](inflect: true) in progress")
        case .overview, .photos, .commands: Text(verbatim: "")
        }
    }

    /// Everything waiting on the device, for its row while it's folded.
    private var pendingCount: Int {
        Self.childSections.reduce(0) { $0 + badgeCount(for: $1) }
    }

    @ViewBuilder
    private var contextMenu: some View {
        if device.isConnected {
            ForEach([DeviceAction.findPhone, .sendFiles].filter { $0.isAvailable(on: device) }, id: \.self) { action in
                Button(action.menuTitle(for: device), systemImage: action.systemImage) { action.perform(on: device) }
            }
            Divider()
        }
        Button("Unpair…", systemImage: "link.badge.minus", role: .destructive, action: onUnpair)
    }
}

/// A nearby, unpaired device in the sidebar.
private struct NearbySidebarRow: View {
    let device: DeviceViewModel

    var body: some View {
        Label(device.name, systemImage: device.deviceType.systemImageName)
            // No badge at all unless waiting: an empty one was still a badge.
            .badge(device.isAwaitingPairing ? Text("Waiting…") : nil)
            .tag(SidebarItem.device(device.id))
    }
}

/// A device's row: its name, then how it's doing in a quieter voice on the
/// same line. One line keeps the disclosure arrow and the icon level with
/// the text, and a Label lets the sidebar colour the icon, white on a
/// selected row included. At the trailing edge, what's waiting while folded.
private struct DeviceLabel: View {
    let device: DeviceViewModel
    let pending: Int

    var body: some View {
        Label {
            // Centred, not on a shared baseline: the smaller text would sit
            // below the middle of the row.
            HStack(alignment: .center, spacing: 6) {
                Text(device.name)
                    .lineLimit(1)
                    .layoutPriority(1)
                // Pushed to the row's trailing edge, where a sidebar keeps
                // its counts, so names line up and status reads as a column.
                Spacer(minLength: 4)
                DeviceStatusLine(device: device)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } icon: {
            if device.isConnected {
                Image(systemName: device.deviceType.systemImageName)
            } else {
                Image(systemName: device.deviceType.systemImageName)
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(device.isConnected ? .primary : .secondary)
        .badge(pending)
        .help(detail)
        .accessibilityLabel("\(device.name), \(DeviceStatusItem.spokenSummary(device.statusItems))")
        // The badge isn't read under a label of its own, so the count is
        // said here: a folded device still tells what's waiting.
        .accessibilityValue(pending > 0 ? Text("\(pending) waiting") : Text(verbatim: ""))
    }

    /// "Wi-Fi · 27% · LTE", or when it was last seen.
    private var detail: String {
        DeviceStatusItem.summary(device.statusItems)
    }
}

// MARK: - Menu commands

