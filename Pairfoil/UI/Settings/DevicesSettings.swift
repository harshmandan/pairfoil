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
                    if let lastSeen = device.lastSeenDate {
                        LabeledContent("Last connected", value: lastSeen.formatted(.relative(presentation: .named)))
                    }
                } header: {
                    HStack(spacing: 8) {
                        DeviceSymbol(type: device.deviceType)
                        Text(device.deviceName)
                        Spacer()
                        Button("Unpair…", role: .destructive) { deviceToUnpair = device }
                            .controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .unpairConfirmation(for: $deviceToUnpair, name: \.deviceName) { viewModel.unpair(deviceId: $0.deviceId) }
    }
}
