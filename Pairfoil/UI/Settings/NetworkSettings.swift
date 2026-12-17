//
//  NetworkSettings.swift
//  Pairfoil
//
//  Settings › Network: how phones find this Mac. Its name and identity,
//  Tailscale, and the addresses saved with Connect by Address.
//

import SwiftUI

struct NetworkSettings: View {
    @Bindable var viewModel: SettingsViewModel
    /// The name as typed; saved when the field loses focus, on Return, and
    /// when the tab or Settings closes, as a Mac settings field is.
    @State private var name: String
    @FocusState private var isNameFocused: Bool

    init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
        // Seeded once: seeding on appear wrote over an edit in progress
        // whenever the row was made again.
        _name = State(initialValue: viewModel.deviceName)
    }

    @State private var selectedAddress: String?
    @State private var isAddingAddress = false

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                    .focused($isNameFocused)
                    .onSubmit(saveName)
                    .onChange(of: isNameFocused) { if !isNameFocused { saveName() } }
            } header: {
                Text("This Mac")
            } footer: {
                Text("Shown on your phone in KDE Connect.")
                    .foregroundStyle(.secondary)
            }

            TailscaleSection(viewModel: viewModel)
            savedAddressesSection

            Section {
                LabeledContent("Device ID") {
                    Text(viewModel.deviceId)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                }
                LabeledContent("Certificate") {
                    VStack(alignment: .trailing, spacing: 1) {
                        ForEach(FingerprintFormat.rows(viewModel.certificateFingerprint), id: \.self) { Text($0) }
                    }
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                }
                // A port is a number to type, not an amount: no thousands separator.
                LabeledContent("Listening on", value: String(localized: "Port \(String(viewModel.listeningPort))"))
            } header: {
                Text("Identity")
            } footer: {
                Text("Your phone shows the same certificate fingerprint under this Mac in KDE Connect, so you can check you paired with the right computer.")
                    .foregroundStyle(.secondary)
            }

            RestoreDefaultsSection(message: "Tailscale is turned back on and the saved addresses are removed. This Mac's name and identity stay as they are.") {
                SettingsReset.restore(.network)
                viewModel.reloadSavedAddresses()
            }
        }
        .formStyle(.grouped)
        // Switching tab or closing Settings doesn't take focus from the
        // field first, so the name is saved here too.
        .onDisappear(perform: saveName)
        .onAppear { viewModel.reloadSavedAddresses() }
    }

    /// Shows the name as saved, cleaned or put back when nothing was left.
    private func saveName() {
        let saved = viewModel.saveDeviceName(name)
        if name != saved { name = saved }
    }

    private var savedAddressesSection: some View {
        Section {
            // A list with + and − under it, as System Settings keeps lists
            // you add to: one place to add, one to remove what's selected.
            List(selection: $selectedAddress) {
                ForEach(viewModel.savedAddresses, id: \.self) { address in
                    Text(verbatim: address)
                        .font(.system(.body, design: .monospaced))
                }
            }
            .frame(minHeight: 88)
            .overlay {
                if viewModel.savedAddresses.isEmpty {
                    Text("No Saved Addresses").foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 0) {
                Button("Add Address…", systemImage: "plus") { isAddingAddress = true }
                Divider().frame(height: 16)
                Button("Remove Address", systemImage: "minus") {
                    if let selectedAddress { viewModel.removeSavedAddress(selectedAddress) }
                    selectedAddress = nil
                }
                .disabled(selectedAddress == nil)
                Spacer()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        } header: {
            Text("Saved Addresses")
        } footer: {
            Text("Pairfoil calls each of these whenever it looks for your phones.")
                .foregroundStyle(.secondary)
        }
        .sheet(isPresented: $isAddingAddress) {
            ConnectByIPSheet { await viewModel.addSavedAddress($0) }
        }
    }
}

// MARK: - Tailscale

private struct TailscaleSection: View {
    @Bindable var viewModel: SettingsViewModel

    var body: some View {
        Section {
            // Changeable while Tailscale is off, so it can be set ahead of time.
            Toggle(isOn: $viewModel.isTailscaleDiscoveryEnabled) {
                Text("Find your phones over Tailscale")
                if viewModel.isTailscaleDiscoveryEnabled, !isRunning {
                    Text("Takes effect when Tailscale is running on this Mac.")
                }
            }
            LabeledContent("Status") {
                Text(statusText)
                    .multilineTextAlignment(.trailing)
            }
        } header: {
            Text("Tailscale")
        } footer: {
            Text("Connects to your phone from anywhere when both devices are on your Tailscale network. Pairfoil only contacts Android and iOS devices signed in to your own Tailscale account.")
                .foregroundStyle(.secondary)
        }
    }

    private var isRunning: Bool {
        if case .running = viewModel.tailscaleStatus { return true }
        return false
    }

    private var statusText: String {
        // Tailscale isn't asked while this is off, so there's nothing to tell.
        guard viewModel.isTailscaleDiscoveryEnabled else { return String(localized: "Off") }
        switch viewModel.tailscaleStatus {
        case .notInstalled:
            return String(localized: "Not installed")
        case .notRunning:
            return String(localized: "Not connected")
        case .running(let selfIP, let phones):
            if phones.isEmpty { return String(localized: "Connected as \(selfIP), no phones online") }
            return String(localized: "Connected as \(selfIP) · \(phones.map(\.name).formatted(.list(type: .and)))")
        }
    }
}
