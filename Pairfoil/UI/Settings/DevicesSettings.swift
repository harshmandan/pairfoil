//
//  DevicesSettings.swift
//  Pairfoil
//
//  Settings › Devices: the paired phones, and a page for each with every
//  plugin's switch and that plugin's options right under it, as KDE
//  Connect's per-device plugin list (app/qml/PluginSettings.qml) puts a
//  plugin's settings beside its switch.
//

import AppKit
import SwiftUI

struct DevicesSettings: View {
    @Bindable var viewModel: SettingsViewModel
    /// The phone whose page is open; nil for the list.
    @Binding var page: String?
    /// Nearby phones and pairing, for Pair a Phone. The live model unless
    /// demo data is given.
    var appModel: PairfoilAppModel = .shared
    /// Which half of a phone's page opens, for screenshots.
    var initialSide: DeviceSettingsSide = .fromPhone

    var body: some View {
        // Read each time, not kept: the page must see the stored device as
        // it is after the last switch, and go when it's unpaired.
        if let page, let device = viewModel.pairedDevices.first(where: { $0.deviceId == page }) {
            DeviceSettingsPage(viewModel: viewModel, device: device, initialSide: initialSide) { self.page = nil }
        } else {
            list
        }
    }

    private var list: some View {
        Form {
            Section {
                if viewModel.pairedDevices.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("No phones paired yet")
                        Text(PairingHelp.howTo)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(viewModel.pairedDevices) { device in
                    Button { page = device.deviceId } label: {
                        HStack(spacing: 10) {
                            DeviceSymbol(type: device.deviceType)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.deviceName)
                                Text(Self.pluginSummary(for: device))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            DeviceStatusLine(viewModel.statusItems(for: device))
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Settings for \(device.deviceName)")
                }
                // Pairing from here too, not only from the menu bar and the
                // window: Settings is where people look for it.
                HStack {
                    Spacer()
                    Button(viewModel.pairedDevices.isEmpty ? "Pair a Phone…" : "Pair Another Phone…") {
                        // Pairing happens in the main window's Add Phone sheet.
                        appModel.isShowingAddPhone = true
                        appModel.openMainWindowAction?()
                    }
                }
            } footer: {
                Text("Each phone has its own switches: what it shows on this Mac, and what it may do here.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// "None", or how many filters and muted apps the phone has.
    static func filtersSummary(filters: Int, muted: Int) -> String {
        if filters == 0, muted == 0 { return String(localized: "None") }
        var parts: [String] = []
        if filters > 0 { parts.append(String(AttributedString(localized: "^[\(filters) filter](inflect: true)").characters)) }
        if muted > 0 { parts.append(String(AttributedString(localized: "^[\(muted) muted app](inflect: true)").characters)) }
        return parts.formatted(.list(type: .and))
    }

    /// "All features on", or which are off.
    static func pluginSummary(for device: PairedDevice) -> String {
        let off = PluginCatalog.all.filter { !device.isPluginEnabled($0.id) }
        guard !off.isEmpty else { return String(localized: "All features on") }
        let names = off.map { String(localized: $0.name) }.formatted(.list(type: .and))
        return String(localized: "Off: \(names)")
    }
}

// MARK: - A phone's page

/// The two halves of a phone's page: what the phone brings to this Mac,
/// and what it may do here.
enum DeviceSettingsSide: Hashable, CaseIterable {
    case fromPhone
    case onThisMac
}

/// A headed group of plugins on a phone's page.
struct DeviceSettingsGroup: Identifiable {
    let title: LocalizedStringResource
    let plugins: [PluginID]
    var id: String { plugins.map(\.rawValue).joined(separator: ",") }

    /// Each half's groups, in page order. Every plugin is in exactly one
    /// group of one half; a test checks it.
    static func groups(_ side: DeviceSettingsSide) -> [DeviceSettingsGroup] {
        switch side {
        case .fromPhone:
            [DeviceSettingsGroup(title: "Status", plugins: [.battery, .connectivityReport, .ping]),
             DeviceSettingsGroup(title: "Communication", plugins: [.notifications, .sms, .telephony, .contacts, .dnd]),
             DeviceSettingsGroup(title: "Sharing", plugins: [.clipboard, .share, .sftp]),
             DeviceSettingsGroup(title: "Media and Control", plugins: [.mprisremote, .findmyphone, .remotekeyboard, .remotecontrol])]
        case .onThisMac:
            [DeviceSettingsGroup(title: "Media and Sound", plugins: [.mpriscontrol, .systemvolume, .findthisdevice]),
             DeviceSettingsGroup(title: "Pointer and Keyboard", plugins: [.mousepad, .presenter]),
             DeviceSettingsGroup(title: "Commands", plugins: [.runcommand, .lockdevice])]
        }
    }
}

struct DeviceSettingsPage: View {
    @Bindable var viewModel: SettingsViewModel
    let device: PairedDevice
    let back: () -> Void
    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?
    @State private var side: DeviceSettingsSide

    init(viewModel: SettingsViewModel, device: PairedDevice, initialSide: DeviceSettingsSide = .fromPhone, back: @escaping () -> Void) {
        self.viewModel = viewModel
        self.device = device
        self.back = back
        _side = State(initialValue: initialSide)
    }
    @State private var deviceToUnpair: PairedDevice?
    @State private var choosingPhotoFolders = false
    /// Counts Restore Defaults, for options that keep copies of saved values.
    @State private var restores = 0

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Form {
                ForEach(DeviceSettingsGroup.groups(side)) { group in
                    Section {
                        ForEach(group.plugins) { row($0.info) }
                    } header: {
                        // The phone's header rides on the first group's, so
                        // the form doesn't put an empty card's gap under it.
                        if group.id == DeviceSettingsGroup.groups(side).first?.id {
                            VStack(alignment: .leading, spacing: 20) {
                                header
                                Text(group.title)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                            }
                        } else {
                            Text(group.title)
                        }
                    } footer: {
                        if group.id == DeviceSettingsGroup.groups(side).last?.id {
                            Text("Switches apply right away. Turning a feature off here stops it on this Mac only.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                RestoreDefaultsSection("Restore the defaults for \(device.deviceName)?",
                                       message: "Every feature is turned back on and its options go back to how they came. \(device.deviceName) stays paired, and its own commands, filters, muted apps and chats stay.") {
                    SettingsReset.restore(deviceId: device.deviceId)
                    restores += 1
                    viewModel.refresh()
                } leading: {
                    Button("Unpair \(device.deviceName)…", role: .destructive) { deviceToUnpair = device }
                }
            }
            .formStyle(.grouped)
        }
        .unpairConfirmation(for: $deviceToUnpair, name: \.deviceName) {
            viewModel.unpair(deviceId: $0.deviceId)
            back()
        }
        .sheet(isPresented: $choosingPhotoFolders) {
            PhotoFoldersSheet(deviceId: device.deviceId, deviceName: device.deviceName)
        }
    }

    // MARK: Top

    /// Back and the phone's name. The Settings toolbar holds the pane tabs,
    /// so they sit in a bar of their own just under it.
    private var titleBar: some View {
        HStack(spacing: 10) {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .fontWeight(.semibold)
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .keyboardShortcut("[", modifiers: .command)
            .help("Back to Devices")
            .accessibilityLabel("Back to Devices")
            Text(device.deviceName)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(height: 52)
        // The soft edge, not a rule: the form scrolled under the bare
        // header and showed through it, cut in half.
        .background {
            EdgeBlurBar(edge: .top) { Color.clear }
        }
    }

    /// The phone's tile, name and status, then the switch between halves.
    private var header: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                SettingIcon(systemImage: device.deviceType.systemImageName, color: .accentColor, size: 44, radius: 11)
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.deviceName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                    HStack(spacing: 0) {
                        Text("Paired \(device.pairedDate.formatted(date: .abbreviated, time: .omitted)) · ")
                        // Said as the sidebar and the menu bar say it.
                        DeviceStatusLine(viewModel.statusItems(for: device))
                        if let version = viewModel.tlsVersion(for: device) {
                            // The TLS version the connection settled on.
                            Text(verbatim: " · \(version)")
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 2)

            Picker("Show", selection: $side) {
                Text("From \(device.deviceName)").tag(DeviceSettingsSide.fromPhone)
                Text("Allowed on This Mac").tag(DeviceSettingsSide.onThisMac)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .textCase(nil)
    }

    // MARK: Rows

    @ViewBuilder
    private func row(_ plugin: PluginInfo) -> some View {
        let info = infoText(for: plugin)
        SettingSwitchRow(icon: plugin.id.settingsIcon, color: plugin.id.settingsColor,
                         text: SettingRowText(title: Text(plugin.name),
                                              description: plugin.summary.map { Text($0) },
                                              info: info.text, infoAction: info.action),
                         isOn: viewModel.binding(\.[plugin: plugin.id], for: device))
            .disabled(plugin.isCore)

        // Sub-options show only while their parent is on.
        if device.isPluginEnabled(plugin.id) {
            options(for: plugin.id)
        }
    }

    /// The ⓘ text: the plugin's longer story, and where its settings for
    /// all phones live, with a way there.
    private func infoText(for plugin: PluginInfo) -> (text: Text?, action: (title: LocalizedStringKey, action: () -> Void)?) {
        let elsewhere: LocalizedStringKey? = switch plugin.id {
        case .battery: "Low-battery and charge alerts, and the battery in the menu bar, are for all your phones, in General."
        case .telephony: "The call card and pausing media for calls are for all your phones, in General."
        case .mprisremote: "Showing your phone's media in Now Playing is for all your phones, in General."
        case .findthisdevice: "The ringtone is for all your phones, in General."
        default: nil
        }
        let detail = plugin.detail.map { Text($0) }
        guard let elsewhere else { return (detail, nil) }
        let text = detail.map { Text("\($0) \(Text(elsewhere))") } ?? Text(elsewhere)
        return (text, ("Open General", { navigation?.show(.general) }))
    }

    /// A plugin's own options, shown while it's on.
    @ViewBuilder
    private func options(for plugin: PluginID) -> some View {
        switch plugin {
        case .clipboard:
            ClipboardOptions(viewModel: viewModel, device: device)
        case .notifications:
            NotificationOptions(device: device)
        case .sms:
            RCSChatsOption(device: device)
        case .share:
            ShareOptions(viewModel: viewModel, device: device)
        case .sftp:
            PhoneFilesOptions(device: device, restores: restores) { choosingPhotoFolders = true }
        case .presenter:
            LabeledContent("Laser Pointer") {
                Button("Show Test Pointer") {
                    PresenterOverlayWindowController.shared.update(xPos: 0.5, yPos: 0.5)
                }
            }
            .settingSubRow()
        case .runcommand:
            RunCommandOptions(device: device)
        default:
            EmptyView()
        }
    }
}

extension PluginID {
    /// The symbol on the plugin's icon tile in Settings.
    var settingsIcon: String {
        switch self {
        case .ping: "dot.radiowaves.left.and.right"
        case .battery: "battery.75percent"
        case .connectivityReport: "antenna.radiowaves.left.and.right"
        case .notifications: "bell.badge.fill"
        case .sms: "message.fill"
        case .telephony: "phone.fill"
        case .contacts: "person.crop.circle.fill"
        case .dnd: "moon.fill"
        case .clipboard: "doc.on.clipboard.fill"
        case .share: "square.and.arrow.up.fill"
        case .sftp: "folder.fill"
        case .mprisremote: "play.fill"
        case .findmyphone: "iphone.radiowaves.left.and.right"
        case .remotekeyboard: "keyboard.fill"
        case .remotecontrol: "cursorarrow"
        case .mpriscontrol: "play.rectangle.fill"
        case .systemvolume: "speaker.wave.2.fill"
        case .findthisdevice: "bell.and.waves.left.and.right.fill"
        case .mousepad: "cursorarrow.motionlines"
        case .presenter: "rectangle.inset.filled.and.person.filled"
        case .runcommand: "terminal.fill"
        case .lockdevice: "lock.fill"
        }
    }

    /// The tile's colour, by kind as System Settings colours its panes:
    /// green for the phone itself, red for alerts, blue for sharing, pink
    /// for media, grey for plumbing and control.
    var settingsColor: Color {
        switch self {
        case .battery, .connectivityReport, .sms, .telephony, .findmyphone: .green
        case .notifications: .red
        case .dnd: .indigo
        case .clipboard, .share, .sftp: .blue
        case .mprisremote, .mpriscontrol, .systemvolume: .pink
        case .findthisdevice, .presenter: .orange
        case .ping, .contacts, .remotekeyboard, .remotecontrol, .mousepad, .runcommand, .lockdevice: .gray
        }
    }
}

// MARK: - Clipboard

private struct ClipboardOptions: View {
    @Bindable var viewModel: SettingsViewModel
    let device: PairedDevice
    @ObservedObject private var clipboard = PairfoilService.shared.clipboardPlugin

    var body: some View {
        SettingSubSwitch(text: SettingRowText(
            title: Text("Send Copies Automatically"),
            info: Text("When off, use Send Clipboard to send what you copied to \(device.deviceName). What your phone sends always arrives.")),
                         isOn: viewModel.binding(\.sendsClipboardAutomatically, for: device))
        if device.sendsClipboardAutomatically {
            SettingSubSwitch(text: SettingRowText(
                title: Text("Include Passwords"),
                description: device.sendsPasswordManagerCopies
                    ? Text("Other apps on \(device.deviceName) can read them")
                    : Text("From 1Password and other managers"),
                info: device.sendsPasswordManagerCopies
                    ? Text("Passwords you copy reach \(device.deviceName)'s clipboard, where its other apps can read them.")
                    : Text("What 1Password and other password managers copy stays on this Mac.")),
                             isOn: viewModel.binding(\.sendsPasswordManagerCopies, for: device))
        }
        LabeledContent {
            if !(clipboard.received[device.deviceId]?.isEmpty ?? true) {
                Button("Clear") { clipboard.clearHistory(of: device.deviceId) }
                    .accessibilityLabel("Clear recent copies from \(device.deviceName)")
            }
            Toggle("Keep Recent Copies", isOn: viewModel.binding(\.keepsClipboardHistory, for: device))
                .toggleStyle(.switch)
                .labelsHidden()
        } label: {
            SettingRowLabel(text: SettingRowText(
                title: Text("Keep Recent Copies"),
                info: Text("The last three things \(device.deviceName) copied or shared, to copy again from its Overview. Off forgets them.")))
        }
        .settingSubRow()
    }
}

// MARK: - Notifications

private struct NotificationOptions: View {
    let device: PairedDevice

    /// As the phone last said, or as its notifications last showed.
    private static func hiddenTextStatus(_ isAllowed: Bool?) -> Text {
        switch isAllowed {
        case true?: Text("Shown")
        case false?: Text("Hidden by Android")
        case nil: Text("Not checked")
        }
    }

    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?
    private let preferences = NotificationPreferences.shared

    var body: some View {
        let filters = preferences.filters[device.deviceId]?.count ?? 0
        let muted = preferences.muted[device.deviceId]?.count ?? 0
        SettingLinkRow(title: "Filters and Muted Apps",
                       value: Text(verbatim: DevicesSettings.filtersSummary(filters: filters, muted: muted))) {
            navigation?.show(.notifications)
        }
        SettingLinkRow(title: "Sign-in Codes and Sensitive Text",
                       value: Self.hiddenTextStatus(preferences.hiddenText[device.deviceId]?.isAllowed)) {
            HiddenTextWindow.shared.show(deviceId: device.deviceId)
        }
        SettingSubSwitch("Warn When Android Hides Text",
                         isOn: Binding(get: { preferences.warnsOfHiddenText(device.deviceId) },
                                       set: { preferences.setWarnsOfHiddenText($0, deviceId: device.deviceId) }))
    }
}

// MARK: - Messages

/// RCS chats come from the phone's notifications, but show in Messages,
/// so the switch sits under Messages and needs Notifications on.
private struct RCSChatsOption: View {
    let device: PairedDevice
    /// The store isn't observable, so the switch keeps its own copy.
    @State private var showsRCSChats = false

    var body: some View {
        SettingSubSwitch(text: SettingRowText(
            title: Text("Include RCS Chats"),
            description: Text("Only chats that arrive while connected"),
            info: Text("Adds Google Messages and Samsung Messages RCS chats, including groups, to Messages from their notifications. Only messages that arrive while \(device.deviceName) is connected show, with no earlier history. Turning this off deletes the chats kept on this Mac."),
            disabledReason: device.isPluginEnabled(.notifications) ? nil : String(localized: "Needs Notifications on")),
                         isOn: Binding(
                            get: { showsRCSChats },
                            set: { enabled in
                                PairfoilService.shared.smsPlugin.rcsChats.setEnabled(enabled, deviceId: device.deviceId)
                                showsRCSChats = enabled
                            }))
            .onAppear { showsRCSChats = PairfoilService.shared.smsPlugin.rcsChats.isEnabled(device.deviceId) }
    }
}

// MARK: - Share

private struct ShareOptions: View {
    @Bindable var viewModel: SettingsViewModel
    let device: PairedDevice
    private let folders = DownloadFolder.shared

    var body: some View {
        SettingSubSwitch(text: SettingRowText(
            title: Text("Open Links Automatically"),
            info: Text("Web and email links from \(device.deviceName) open as they arrive. Off, they only show in a notification.")),
                         isOn: viewModel.binding(\.opensLinksAutomatically, for: device))
        // Read through `changes`, so a new choice redraws the row.
        let chosen = folders.changes >= 0 ? folders.chosen(for: device.deviceId) : nil
        LabeledContent {
            Menu {
                Button("Choose…") { folders.chooseWithPanel(for: device.deviceId, deviceName: device.deviceName) }
                    .accessibilityLabel("Choose a folder for files from \(device.deviceName)…")
                if chosen != nil {
                    Button("Use \(folders.displayName), the Folder for All Phones") {
                        folders.useSharedFolder(for: device.deviceId)
                    }
                }
            } label: {
                if let chosen {
                    Text(verbatim: FileManager.default.displayName(atPath: chosen.path))
                } else {
                    Text(verbatim: folders.displayName)
                }
            }
            .fixedSize()
        } label: {
            SettingRowLabel(text: SettingRowText(
                title: Text("Save Received Files To"),
                description: chosen == nil ? Text("The folder for all phones") : nil))
        }
        .settingSubRow()
        SettingSubSwitch(text: SettingRowText(
            title: Text("Put Them in a Folder Named “\(SafeFilename.sanitize(device.deviceName, fallback: "Phone"))”"),
            info: Text("Inside the folder above, made when the first file arrives.")),
                         isOn: viewModel.binding(\.savesInDeviceFolder, for: device))
    }
}

// MARK: - Phone Files

private struct PhoneFilesOptions: View {
    let device: PairedDevice
    let restores: Int
    let choosePhotoFolders: () -> Void
    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?
    @Bindable private var files = PhoneFilesController.shared
    @AppStorage(RecentPhotos.settingKey) private var showsPhotos = false

    var body: some View {
        if files.isEnabled {
            // Its own switch: a phone can share photos without a drive.
            SettingSubSwitch(text: SettingRowText(
                title: Text("Show in Finder"),
                info: Text("Mounts \(device.deviceName) as a drive while it's connected.")),
                             isOn: Binding(get: { files.showsInFinder(device.deviceId) },
                                           set: { files.setShowsInFinder($0, for: device.deviceId) }))
            if files.showsInFinder(device.deviceId) {
                PhoneDriveOptions(deviceId: device.deviceId, name: device.deviceName, restores: restores)
                    .settingSubRow()
            }
        } else {
            SettingLinkRow(title: "Show in Finder", value: Text("Off for All Phones")) { navigation?.show(.files) }
        }
        if showsPhotos {
            // Per phone: each maker files photos in its own folders.
            SettingLinkRow(title: "Photo Folders",
                           value: Text(verbatim: RecentPhotos.shared.folders(for: device.deviceId).folders
                               .map(PhotoFolderChoice.displayName).formatted(.list(type: .and))),
                           action: choosePhotoFolders)
                .accessibilityLabel("Choose photo folders for \(device.deviceName)…")
        }
    }
}

// MARK: - Run Commands

private struct RunCommandOptions: View {
    let device: PairedDevice
    @ObservedObject private var commands = PairfoilService.shared.runCommandPlugin

    var body: some View {
        let own = commands.commands(for: device.deviceId).count
        let builtIns = BuiltInCommand.allCases.filter { commands.isAvailable($0, for: device.deviceId) }.count
        SettingLinkRow(title: "Commands",
                       value: Text("^[\(own) command](inflect: true) of your own, ^[\(builtIns) built-in](inflect: true)")) {
            // The list is edited in the main window, beside the log of what ran.
            PairfoilAppModel.shared.show(.commands, of: device.deviceId)
            PairfoilAppModel.shared.openMainWindowAction?()
        }
    }
}

#if DEBUG
#Preview {
    DevicesSettings(viewModel: .mock(), page: .constant("mock_phone"))
        .frame(width: 600, height: 540)
}
#endif
