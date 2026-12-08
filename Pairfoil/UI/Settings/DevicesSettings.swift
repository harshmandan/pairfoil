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
    @State private var isPairing = false

    var body: some View {
        // Read each time, not kept: the page must see the stored device as
        // it is after the last switch, and go when it's unpaired.
        if let page, let device = viewModel.pairedDevices.first(where: { $0.deviceId == page }) {
            DeviceSettingsPage(viewModel: viewModel, device: device) { self.page = nil }
        } else {
            list
                .sheet(isPresented: $isPairing) { PairPhoneSheet(appModel: appModel) }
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
                    Button(viewModel.pairedDevices.isEmpty ? "Pair a Phone…" : "Pair Another Phone…") { isPairing = true }
                }
            } footer: {
                Text("Each phone has its own switches: what it shows on this Mac, and what it may do here.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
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

struct DeviceSettingsPage: View {
    @Bindable var viewModel: SettingsViewModel
    let device: PairedDevice
    let back: () -> Void
    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?
    @State private var deviceToUnpair: PairedDevice?
    @State private var choosingPhotoFolders = false

    /// What the device brings to this Mac, then what it may do here, which
    /// is where turning something off matters most.
    private static let features = PluginCatalog.all.filter { !$0.isPhoneActingOnMac }
    private static let permissions = PluginCatalog.all.filter(\.isPhoneActingOnMac)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: back) {
                    Label("Devices", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                .keyboardShortcut("[", modifiers: .command)
                .accessibilityLabel("Back to all devices")
                Spacer()
                DeviceSymbol(type: device.deviceType)
                Text(device.deviceName)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                // Balances the back button, so the name sits in the middle.
                Label("Devices", systemImage: "chevron.left").hidden()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            // The soft edge, not a rule: the form scrolled under the bare
            // header and showed through it, cut in half.
            .background {
                EdgeBlurBar(edge: .top) { Color.clear }
            }

            Form {
                Section {
                    LabeledContent("Paired", value: device.pairedDate.formatted(date: .abbreviated, time: .omitted))
                    // Said as the sidebar and the menu bar say it.
                    LabeledContent("Status") { DeviceStatusLine(viewModel.statusItems(for: device)) }
                    if let version = viewModel.tlsVersion(for: device) {
                        // The TLS version the connection settled on.
                        LabeledContent("Encryption") { Text(verbatim: version) }
                    }
                    HStack {
                        Spacer()
                        Button("Unpair…", role: .destructive) { deviceToUnpair = device }
                            .accessibilityLabel("Unpair \(device.deviceName)…")
                    }
                }

                Section {
                    ForEach(Self.features) { plugin in
                        row(plugin)
                    }
                } header: {
                    Text("Features")
                }

                Section {
                    ForEach(Self.permissions) { plugin in
                        row(plugin)
                    }
                } header: {
                    Text("Allow \(device.deviceName) to")
                } footer: {
                    Text("Switches apply at once. \(device.deviceName) may keep offering a feature that's off until it next connects; this Mac ignores it.")
                        .foregroundStyle(.secondary)
                }

                RestoreDefaultsSection("Restore the defaults for \(device.deviceName)?",
                                       message: "Every feature is turned back on and its options go back to how they came. \(device.deviceName) stays paired, and its own commands, filters, muted apps and chats stay.") {
                    SettingsReset.restore(deviceId: device.deviceId)
                    viewModel.refresh()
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

    // MARK: Rows

    @ViewBuilder
    private func row(_ plugin: PluginInfo) -> some View {
        Toggle(isOn: viewModel.binding(\.[plugin: plugin.id], for: device)) {
            Text(plugin.name)
            if plugin.isCore {
                Text("\(Text(plugin.summary)) Always on.")
            } else {
                Text(plugin.summary)
            }
        }
        .disabled(plugin.isCore)

        if device.isPluginEnabled(plugin.id) {
            options(for: plugin.id)
                .padding(.leading, 20)
        }
    }

    /// A plugin's own options, shown while it's on.
    @ViewBuilder
    private func options(for plugin: PluginID) -> some View {
        switch plugin {
        case .battery:
            ElsewhereRow("Low-battery and charge alerts, and the battery in the menu bar, are for all your phones.",
                         button: "General…") { navigation?.show(.general) }
        case .clipboard:
            ClipboardOptions(viewModel: viewModel, device: device)
        case .notifications:
            NotificationOptions(device: device)
        case .telephony:
            ElsewhereRow("The call card and pausing media for calls are for all your phones.",
                         button: "General…") { navigation?.show(.general) }
        case .share:
            ShareOptions(viewModel: viewModel, device: device)
        case .sftp:
            PhoneFilesOptions(device: device) { choosingPhotoFolders = true }
        case .mprisremote:
            ElsewhereRow("Showing your phone's media in Now Playing is for all your phones.",
                         button: "General…") { navigation?.show(.general) }
        case .findthisdevice:
            ElsewhereRow("The ringtone is for all your phones.", button: "General…") { navigation?.show(.general) }
        case .presenter:
            HStack {
                Text("Laser pointer")
                Spacer()
                Button("Show Test Pointer") {
                    PresenterOverlayWindowController.shared.update(xPos: 0.5, yPos: 0.5)
                }
            }
        case .runcommand:
            RunCommandOptions(device: device)
        case .lockdevice:
            Text("Locks at once, as Control-Command-Q does. Unlocking still needs your password. Lock Mac in Run Command follows this switch.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .systemvolume:
            Text("The volume and mute commands in Run Command follow this switch.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .mpriscontrol:
            Text("Play/pause in Run Command follows this switch.")
                .font(.callout)
                .foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }
}

/// An option kept for all phones, shown where it belongs with a way there.
private struct ElsewhereRow: View {
    let text: LocalizedStringKey
    let button: LocalizedStringKey
    let action: () -> Void

    init(_ text: LocalizedStringKey, button: LocalizedStringKey, action: @escaping () -> Void) {
        self.text = text
        self.button = button
        self.action = action
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(button, action: action)
        }
    }
}

// MARK: - Clipboard

private struct ClipboardOptions: View {
    @Bindable var viewModel: SettingsViewModel
    let device: PairedDevice
    @ObservedObject private var clipboard = PairfoilService.shared.clipboardPlugin

    var body: some View {
        Toggle(isOn: viewModel.binding(\.sendsClipboardAutomatically, for: device)) {
            Text("Send copies to \(device.deviceName) automatically")
            Text("When off, use Send Clipboard to send what you copied. What your phone sends always arrives.")
        }
        Toggle(isOn: viewModel.binding(\.sendsPasswordManagerCopies, for: device)) {
            Text("Include passwords from password managers")
            if device.sendsPasswordManagerCopies {
                Label("Passwords you copy reach \(device.deviceName)'s clipboard, where its other apps can read them.",
                      systemImage: "exclamationmark.triangle")
            } else {
                Text("What 1Password and other password managers copy stays on this Mac.")
            }
        }
        .disabled(!device.sendsClipboardAutomatically)
        Toggle(isOn: viewModel.binding(\.keepsClipboardHistory, for: device)) {
            Text("Keep recent copies from \(device.deviceName)")
            Text("The last three things it copied or shared, to copy again from its Overview. Off forgets them.")
        }
        if !(clipboard.received[device.deviceId]?.isEmpty ?? true) {
            HStack {
                Spacer()
                Button("Clear Recent Copies") { clipboard.clearHistory(of: device.deviceId) }
                    .accessibilityLabel("Clear recent copies from \(device.deviceName)")
            }
        }
    }
}

// MARK: - Notifications

private struct NotificationOptions: View {
    let device: PairedDevice
    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?
    private let preferences = NotificationPreferences.shared
    /// The store isn't observable, so the switch keeps its own copy.
    @State private var showsRCSChats = false

    var body: some View {
        let filters = preferences.filters[device.deviceId]?.count ?? 0
        let muted = preferences.muted[device.deviceId]?.count ?? 0
        LabeledContent {
            Button("Notifications…") { navigation?.show(.notifications) }
        } label: {
            Text("Filters and muted apps")
            Text("^[\(filters) filter](inflect: true), ^[\(muted) muted app](inflect: true)")
        }
        Toggle(isOn: Binding(
            get: { showsRCSChats },
            set: { enabled in
                PairfoilService.shared.smsPlugin.rcsChats.setEnabled(enabled, deviceId: device.deviceId)
                showsRCSChats = enabled
            }
        )) {
            Text("Show RCS chats from notifications")
            Text("Adds Google Messages and Samsung Messages RCS chats, including groups, to Messages from their notifications. Only messages that arrive while \(device.deviceName) is connected show, with no earlier history. Turning this off deletes the chats kept on this Mac.")
        }
        .onAppear { showsRCSChats = PairfoilService.shared.smsPlugin.rcsChats.isEnabled(device.deviceId) }
    }
}

// MARK: - Share

private struct ShareOptions: View {
    @Bindable var viewModel: SettingsViewModel
    let device: PairedDevice
    private let folders = DownloadFolder.shared

    var body: some View {
        Toggle(isOn: viewModel.binding(\.opensLinksAutomatically, for: device)) {
            Text("Open links from \(device.deviceName) automatically")
            Text("Web and email links open as they arrive. Off, they only show in a notification.")
        }
        // Read through `changes`, so a new choice redraws the row.
        let chosen = folders.changes >= 0 ? folders.chosen(for: device.deviceId) : nil
        LabeledContent {
            HStack(spacing: 6) {
                if chosen != nil {
                    Button("Use Folder for All Phones") { folders.useSharedFolder(for: device.deviceId) }
                }
                Button("Choose…") { folders.chooseWithPanel(for: device.deviceId, deviceName: device.deviceName) }
                    .accessibilityLabel("Choose a folder for files from \(device.deviceName)…")
            }
        } label: {
            Text("Save received files to")
            if let chosen {
                Text(verbatim: FileManager.default.displayName(atPath: chosen.path))
            } else {
                Text("\(folders.displayName), the folder for all phones")
            }
        }
        Toggle(isOn: viewModel.binding(\.savesInDeviceFolder, for: device)) {
            Text("Put them in a folder named “\(SafeFilename.sanitize(device.deviceName, fallback: "Phone"))”")
            Text("Inside the folder above, made when the first file arrives.")
        }
    }
}

// MARK: - Phone Files

private struct PhoneFilesOptions: View {
    let device: PairedDevice
    let choosePhotoFolders: () -> Void
    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?
    @Bindable private var files = PhoneFilesController.shared
    @AppStorage(RecentPhotos.settingKey) private var showsPhotos = false

    var body: some View {
        if files.isEnabled {
            // Its own switch: a phone can share photos without a drive.
            Toggle(isOn: Binding(get: { files.showsInFinder(device.deviceId) },
                                 set: { files.setShowsInFinder($0, for: device.deviceId) })) {
                Text("Show in Finder")
                Text("Mounts \(device.deviceName) as a drive while it's connected.")
            }
            if files.showsInFinder(device.deviceId) {
                PhoneDriveOptions(deviceId: device.deviceId, name: device.deviceName)
            }
        } else {
            ElsewhereRow("Show phones in Finder is off for all your phones.", button: "Files…") { navigation?.show(.files) }
        }
        if showsPhotos {
            // Per phone: each maker files photos in its own folders.
            LabeledContent {
                Button("Choose…", action: choosePhotoFolders)
                    .accessibilityLabel("Choose photo folders for \(device.deviceName)…")
            } label: {
                Text("Photo folders")
                Text(RecentPhotos.shared.folders(for: device.deviceId).folders
                    .map(PhotoFolderChoice.displayName).formatted(.list(type: .and)))
            }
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
        LabeledContent {
            Button("Edit Commands…") {
                // The list is edited in the main window, beside the log of what ran.
                PairfoilAppModel.shared.show(.commands, of: device.deviceId)
                PairfoilAppModel.shared.openMainWindowAction?()
            }
        } label: {
            Text("Commands")
            Text("^[\(own) command](inflect: true) of your own, ^[\(builtIns) built-in](inflect: true)")
        }
    }
}

private extension PluginInfo {
    /// The phone acts on this Mac: it moves the pointer, runs commands,
    /// rings it, sets its volume or controls its media.
    var isPhoneActingOnMac: Bool {
        [.mpriscontrol, .systemvolume, .findthisdevice, .mousepad, .presenter, .runcommand, .lockdevice].contains(id)
    }
}

#if DEBUG
#Preview {
    DevicesSettings(viewModel: .mock(), page: .constant("mock_phone"))
        .frame(width: 600, height: 540)
}
#endif
