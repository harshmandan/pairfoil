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
                    Toggle(isOn: viewModel.binding(\.isClipboardSyncEnabled, for: device)) {
                        Text("Send copies to \(device.deviceName) automatically")
                        Text("When off, use Send Clipboard to send what you copied. What the phone sends always arrives.")
                    }
                    Toggle("Show phone notifications", isOn: viewModel.binding(\.isNotificationSyncEnabled, for: device))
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
    }
}
