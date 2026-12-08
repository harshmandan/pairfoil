//
//  DevicesSettings.swift
//  Pairfoil
//
//  Settings › Devices: paired phones and what each may do.
//

import SwiftUI

struct DevicesSettings: View {
    @Bindable var viewModel: SettingsViewModel
    @State private var deviceToUnpair: PairedDevice?
    /// The device whose plugins are being chosen.
    @State private var pluginsDevice: PairedDevice?
    /// The device whose photo folders are being chosen.
    @State private var photoFoldersDevice: PairedDevice?
    @AppStorage(RecentPhotos.settingKey) private var showsPhotos = false

    var body: some View {
        Form {
            if viewModel.pairedDevices.isEmpty {
                Section {
                    Text("No paired devices. Pair from KDE Connect on your phone, or from the Pairfoil window.")
                        .foregroundStyle(.secondary)
                }
            }

            ForEach(viewModel.pairedDevices) { device in
                Section {
                    // The clipboard and notification switches that were
                    // here are in this list now, as the Clipboard plugin's
                    // option and the Notifications plugin's switch.
                    LabeledContent {
                        Button("Choose…") { pluginsDevice = device }
                            .accessibilityLabel("Choose plugins for \(device.deviceName)…")
                    } label: {
                        Text("Plugins")
                        Text(Self.pluginSummary(for: device))
                    }
                    // Per phone, not in General beside the switch: each
                    // maker files photos in its own folders.
                    if showsPhotos {
                        LabeledContent {
                            Button("Choose…") { photoFoldersDevice = device }
                                .accessibilityLabel("Choose photo folders for \(device.deviceName)…")
                        } label: {
                            Text("Photo Folders")
                            Text(RecentPhotos.shared.folders(for: device.deviceId).folders
                                .map(PhotoFolderChoice.displayName).formatted(.list(type: .and)))
                        }
                    }
                    LabeledContent("Paired", value: device.pairedDate.formatted(date: .abbreviated, time: .omitted))
                    // Said as the sidebar and the menu bar say it.
                    LabeledContent("Status") { DeviceStatusLine(viewModel.statusItems(for: device)) }
                    if let version = viewModel.tlsVersion(for: device) {
                        // The TLS version the connection settled on.
                        LabeledContent("Encryption") { Text(verbatim: version) }
                    }
                } header: {
                    HStack(spacing: 8) {
                        DeviceSymbol(type: device.deviceType)
                        Text(device.deviceName)
                        Spacer()
                        Button("Unpair…", role: .destructive) { deviceToUnpair = device }
                            .controlSize(.small)
                            .accessibilityLabel("Unpair \(device.deviceName)…")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .unpairConfirmation(for: $deviceToUnpair, name: \.deviceName) { viewModel.unpair(deviceId: $0.deviceId) }
        .sheet(item: $pluginsDevice) { DevicePluginsSettings(viewModel: viewModel, deviceId: $0.deviceId) }
        .sheet(item: $photoFoldersDevice) { PhotoFoldersSheet(deviceId: $0.deviceId, deviceName: $0.deviceName) }
    }

    /// "All on", or which are off.
    private static func pluginSummary(for device: PairedDevice) -> String {
        let off = PluginCatalog.all.filter { !device.isPluginEnabled($0.id) }
        guard !off.isEmpty else { return String(localized: "All on") }
        let names = off.map { String(localized: $0.name) }.formatted(.list(type: .and))
        return String(localized: "Off: \(names)")
    }
}
