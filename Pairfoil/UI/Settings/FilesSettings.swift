//
//  FilesSettings.swift
//  Pairfoil
//
//  Settings › Files: phones as drives in Finder, and how each one is reached.
//

import SwiftUI

struct FilesSettings: View {
    @Bindable var viewModel: SettingsViewModel
    @Bindable private var files = PhoneFilesController.shared

    var body: some View {
        Form {
            Section {
                Toggle("Mount phones as drives", isOn: $files.isEnabled)
            } footer: {
                Text("While a paired phone is connected, it appears in Finder as a drive named after it. Files are read from the phone as you open them, so videos play right away.")
                    .foregroundStyle(.secondary)
            }

            if files.isEnabled {
                ForEach(viewModel.pairedDevices) { device in
                    PhoneFilesSection(deviceId: device.deviceId, name: device.deviceName, type: device.deviceType)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct PhoneFilesSection: View {
    let deviceId: String
    let name: String
    let type: DeviceType
    @Bindable private var files = PhoneFilesController.shared
    @State private var method: PhoneFilesMethod = .sftp
    @State private var address = ""

    var body: some View {
        Section {
            Picker("Access files using", selection: $method) {
                ForEach(PhoneFilesMethod.allCases) { Text($0.title).tag($0) }
            }
            .onChange(of: method) { files.setMethod(method, for: deviceId) }

            if method == .adb {
                TextField("Wireless debugging address", text: $address, prompt: Text("192.168.1.20:37123"))
                    .onChange(of: address) { files.setADBAddress(address, for: deviceId) }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Use the IP address and port shown in Developer options › Wireless debugging on the phone. The port changes when wireless debugging restarts; until you update it, Pairfoil uses KDE Connect instead.")
                    Text("ADB gives Pairfoil full access to the phone, and needs adb on this Mac (brew install android-platform-tools).")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                if !files.isADBInstalled {
                    Label("adb isn't installed.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
                if let problem = files.adbProblem[deviceId] {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }

            if let error = files.mountError[deviceId] {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Show in Finder") { files.showInFinder(deviceId) }
                    .disabled(!files.mountedDevices.contains(deviceId))
            }
        } header: {
            HStack(spacing: 8) {
                DeviceSymbol(type: type)
                Text(name)
            }
        }
        .onAppear {
            method = files.method(for: deviceId)
            address = files.adbAddress(for: deviceId)
        }
    }
}
