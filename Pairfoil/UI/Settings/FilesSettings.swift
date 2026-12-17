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
            } header: {
                Text("Phone Drive")
            } footer: {
                Text("While a paired phone is connected, it appears in Finder as a drive named after it. Files are read from the phone as you open them, so videos play right away. Only phones with Phone Files on get a drive; how each one is reached is under Phone Files in Settings › Devices.")
                    .foregroundStyle(.secondary)
            }

            RestoreDefaultsSection(message: "Received files go to Downloads again, and phones stop showing in Finder. Folders chosen for one phone stay.") {
                SettingsReset.restore(.files)
            }
        }
        .formStyle(.grouped)
    }
}

/// Where files phones send are saved, unless a phone has its own folder.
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
            Text("Files from your phones are saved here, unless a phone has its own folder in Settings › Devices.")
                .foregroundStyle(.secondary)
        }
        .onAppear { folder.refresh() }
    }
}

/// How one phone's drive reaches it: KDE Connect's SFTP or ADB. Shown
/// under Phone Files on the phone's page in Settings › Devices.
struct PhoneDriveOptions: View {
    let deviceId: String
    let name: String
    /// Moves when Restore Defaults changed the saved values under the copies
    /// below, which are then read again.
    var restores = 0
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
        Group {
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
        }
        .onAppear(perform: readSaved)
        // Left as they were, the old address would be saved back as its
        // field went.
        .onChange(of: restores, readSaved)
    }

    private func readSaved() {
        method = files.method(for: deviceId)
        address = files.adbAddress(for: deviceId)
    }

    /// Saves the address if it differs from the saved one, so finishing an
    /// untouched field doesn't reconnect.
    private func saveAddress() {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        guard trimmed != files.adbAddress(for: deviceId) else { return }
        files.setADBAddress(trimmed, for: deviceId)
    }
}
