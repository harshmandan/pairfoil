//
//  DevicePluginsSettings.swift
//  Pairfoil
//
//  Settings › Devices › a device › Plugins: a switch for each plugin, as
//  KDE Connect's per-device plugin list (app/qml/PluginSettings.qml).
//

import SwiftUI

struct DevicePluginsSettings: View {
    @Bindable var viewModel: SettingsViewModel
    let deviceId: String
    @Environment(\.dismiss) private var dismiss

    /// What the device brings to this Mac, then what it may do here, which
    /// is where turning something off matters most.
    private static let features = PluginCatalog.all.filter { !$0.isPhoneActingOnMac }
    private static let permissions = PluginCatalog.all.filter(\.isPhoneActingOnMac)

    var body: some View {
        VStack(spacing: 0) {
            // Read each time, not kept: the binding must see the stored
            // device as it is after the last switch.
            if let device = viewModel.pairedDevices.first(where: { $0.deviceId == deviceId }) {
                Form {
                    Section("Features") {
                        ForEach(Self.features) { row($0, device: device) }
                    }
                    Section("Allow \(device.deviceName) to") {
                        ForEach(Self.permissions) { row($0, device: device) }
                    }
                }
                .formStyle(.grouped)

                Divider()
                HStack(alignment: .firstTextBaseline) {
                    Text("Switches apply at once. \(device.deviceName) may keep offering a feature that's off until it next connects; this Mac ignores it.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
                .padding()
            } else {
                // Unpaired while the sheet was open.
                ContentUnavailableView("Not Paired", systemImage: "iphone.slash")
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .padding()
            }
        }
        .frame(width: 500, height: 560)
    }

    @ViewBuilder
    private func row(_ plugin: PluginInfo, device: PairedDevice) -> some View {
        Toggle(isOn: viewModel.binding(\.[plugin: plugin.id], for: device)) {
            Text(plugin.name)
            if plugin.isCore {
                Text("\(String(localized: plugin.summary)) Always on.")
            } else {
                Text(plugin.summary)
            }
        }
        .disabled(plugin.isCore)

        // The clipboard's own option, which was the device's clipboard
        // switch before there were plugin switches, and means what it did.
        if plugin.id == .clipboard, device.isPluginEnabled(.clipboard) {
            Toggle(isOn: viewModel.binding(\.sendsClipboardAutomatically, for: device)) {
                Text("Send copies to \(device.deviceName) automatically")
                Text("When off, use Send Clipboard to send what you copied. What the phone sends always arrives.")
            }
            .padding(.leading, 20)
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
    DevicePluginsSettings(viewModel: .mock(), deviceId: "mock_phone")
}
#endif
