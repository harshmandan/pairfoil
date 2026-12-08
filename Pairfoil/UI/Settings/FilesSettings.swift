//
//  FilesSettings.swift
//  Pairfoil
//
//  Settings › Files: where received files go, phones as drives in Finder,
//  and how each one is reached.
//

import SwiftUI
import AppKit

struct FilesSettings: View {
    @Bindable var viewModel: SettingsViewModel
    @Bindable private var files = PhoneFilesController.shared

    var body: some View {
        Form {
            ReceivedFilesSection()

            Section {
                Toggle("Show phones in Finder", isOn: $files.isEnabled)
            } footer: {
                Text("While a paired phone is connected, it appears in Finder as a drive named after it. Files are read from the phone as you open them, so videos play right away. Only phones with Phone Files on in Settings › Devices get a drive.")
                    .foregroundStyle(.secondary)
            }

            if files.isEnabled {
                ForEach(viewModel.pairedDevices) { device in
                    if device.isPluginEnabled(.sftp) {
                        PhoneFilesSection(deviceId: device.deviceId, name: device.deviceName, type: device.deviceType)
                    } else {
                        Section {
                            Text("Phone Files is off for \(device.deviceName), so it has no drive. Turn it on in Settings › Devices.")
                                .foregroundStyle(.secondary)
                        } header: {
                            PhoneHeader(name: device.deviceName, type: device.deviceType)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Where files phones send are saved. One folder for every phone.
private struct ReceivedFilesSection: View {
    private let folder = DownloadFolder.shared

    var body: some View {
        Section {
            LabeledContent("Save received files to") {
                HStack(spacing: 6) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: folder.folder.path))
                        .resizable()
                        .frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                    Text(folder.displayName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            HStack {
                if folder.chosen != nil {
                    Button("Use Downloads") { folder.useDownloads() }
                }
                Spacer()
                Button("Show in Finder") { folder.showInFinder() }
                Button("Choose…") { folder.chooseWithPanel() }
            }
            if let missing = folder.unavailable {
                // Kept, not forgotten: a folder on a drive that's ejected
                // is used again once the drive is back.
                Label("\(missing.path) can't be found, so files are saved to Downloads until it's back.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Received Files")
        } footer: {
            Text("Files from all your phones are saved here.")
                .foregroundStyle(.secondary)
        }
        .onAppear { folder.refresh() }
    }
}

private struct PhoneFilesSection: View {
    let deviceId: String
    let name: String
    let type: DeviceType
    @Bindable private var files = PhoneFilesController.shared
    // Copies of the saved values, seeded in onAppear. Seeding must not save
    // them back: saving rebuilds the phone's ADB connection on a live drive.
    // So nothing here reacts to these changing; only the person's own
    // choice in the picker, or finishing the address, saves.
    @State private var method: PhoneFilesMethod = .sftp
    @State private var address = ""
    @FocusState private var isEditingAddress: Bool

    private var methodSelection: Binding<PhoneFilesMethod> {
        Binding {
            method
        } set: { chosen in
            guard chosen != method else { return }
            method = chosen
            files.setMethod(chosen, for: deviceId)
        }
    }

    var body: some View {
        Section {
            Picker("Access files using", selection: methodSelection) {
                ForEach(PhoneFilesMethod.allCases) { Text($0.title).tag($0) }
            }

            if method == .adb {
                // Saved when the address is finished (Return, or leaving the
                // field), not per keystroke: each save reconnects ADB, and a
                // half-typed address only fails.
                TextField("Wireless debugging address", text: $address, prompt: Text(verbatim: "192.168.1.20:37123"))
                    .focused($isEditingAddress)
                    .onSubmit(saveAddress)
                    .onChange(of: isEditingAddress) { if !isEditingAddress { saveAddress() } }
                    // Closing Settings or switching tab doesn't always move focus first.
                    .onDisappear(perform: saveAddress)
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
                Button("Open in Finder") { files.showInFinder(deviceId) }
                    .disabled(!files.mountedDevices.contains(deviceId))
                    .accessibilityLabel("Open \(name) in Finder")
            }
        } header: {
            PhoneHeader(name: name, type: type)
        }
        .onAppear {
            method = files.method(for: deviceId)
            address = files.adbAddress(for: deviceId)
        }
    }

    /// Saves the address if it differs from the saved one, so finishing an
    /// untouched field doesn't reconnect.
    private func saveAddress() {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        guard trimmed != files.adbAddress(for: deviceId) else { return }
        files.setADBAddress(trimmed, for: deviceId)
    }
}

/// A phone's name and symbol, heading its section.
struct PhoneHeader: View {
    let name: String
    let type: DeviceType

    var body: some View {
        HStack(spacing: 8) {
            DeviceSymbol(type: type)
            Text(name)
        }
    }
}
