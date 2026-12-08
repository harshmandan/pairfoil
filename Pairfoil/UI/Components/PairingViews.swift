//
//  PairingViews.swift
//  Pairfoil
//
//  The pieces every "no phone yet" state is built from: the nearby phones
//  list, the search button that turns into a spinner only while a search
//  runs, and the one-line how-to for pairing from the phone. The menu bar, the first-run page and Settings › Devices share
//  them, so pairing looks and works the same wherever it starts.
//

import SwiftUI

enum PairingHelp {
    /// This Mac's name as phones see it.
    static var macName: String {
        DeviceIdentity.current?.deviceName ?? String(localized: "this Mac")
    }

    /// How to pair from the phone, the way most people will.
    static var howTo: String {
        String(localized: "On your phone, open KDE Connect, tap “\(macName)” and tap Request Pairing.")
    }
}

/// Nearby phones as System Settings › Bluetooth lists nearby devices: a
/// bold header with a spinner at its end while searching, then a grouped
/// list, one row per phone, whose Pair button shows on hover. It searches
/// for as long as it's on screen, as Bluetooth does, so there's no search
/// button to find.
struct NearbyPhonesSection: View {
    let appModel: PairfoilAppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Nearby Phones")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if appModel.isLooking {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Looking for phones")
                }
            }
            .padding(.horizontal, 4)

            GroupBox {
                VStack(spacing: 0) {
                    if appModel.availableDevices.isEmpty {
                        Text("No phones found yet. Open KDE Connect on your phone, on the same Wi-Fi as this Mac.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: NearbyPhoneRow.height, alignment: .leading)
                            .padding(.horizontal, 6)
                    }
                    ForEach(Array(appModel.availableDevices.enumerated()), id: \.element.id) { index, device in
                        if index > 0 { Divider() }
                        NearbyPhoneRow(device: device)
                    }
                }
            }
        }
        .task {
            // Bluetooth's list searches while it's on screen; the spinner
            // stays for as long, and stops when the page goes.
            while !Task.isCancelled {
                appModel.lookForPhones()
                try? await Task.sleep(for: appModel.lookingDuration)
            }
        }
    }
}

/// One nearby, unpaired phone: its name, and a Pair button that shows on
/// hover or keyboard focus. While this Mac's request waits for an answer,
/// a spinner and the code to compare. The wait ends by itself
/// (DeviceViewModel.pairingTimeout).
struct NearbyPhoneRow: View {
    let device: DeviceViewModel
    static let height: CGFloat = 40

    @State private var isHovering = false
    @FocusState private var isButtonFocused: Bool
    @Environment(\.forcedHighlight) private var forcedHighlight

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                // The tinted square System Settings gives each device.
                Image(systemName: device.deviceType.systemImageName)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(.tint, in: .rect(cornerRadius: 6, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(device.name)
                        .lineLimit(1)
                    if device.isAwaitingPairing {
                        Text("Accept on \(device.name) to finish")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if device.isAwaitingPairing {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Waiting for \(device.name)")
                } else {
                    Button("Pair") { device.pair() }
                        .focused($isButtonFocused)
                        // Hidden, not removed, so VoiceOver still finds it.
                        .opacity(isHovering || isButtonFocused || forcedHighlight == device.name ? 1 : 0)
                        .accessibilityLabel("Pair with \(device.name)")
                }
            }
            .frame(minHeight: Self.height)
            if device.isAwaitingPairing, let key = device.pairingVerificationKey {
                VerificationKeyView(key: key, deviceName: device.name, compact: true)
                    .padding(.leading, 36)
                    .padding(.bottom, 8)
            }
        }
        .padding(.horizontal, 6)
        .contentShape(.rect)
        .onHover { isHovering = $0 }
    }
}

/// "Look for Phones", which becomes a spinner while the search it started
/// runs, and a button again when it ends (PairfoilAppModel.lookingDuration).
struct PhoneSearchButton: View {
    let appModel: PairfoilAppModel
    var title: LocalizedStringKey = "Look for Phones"

    var body: some View {
        if appModel.isLooking {
            HStack(spacing: 6) {
                // The text beside it says what's happening.
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
                Text("Looking…")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .accessibilityElement(children: .combine)
        } else {
            Button(title) { appModel.lookForPhones() }
                .controlSize(.small)
                .glassButton()
        }
    }
}

/// Settings › Devices › Pair a Phone…: nearby phones to pair with, a
/// pairing request from a phone, Connect by Address, and how to start from
/// the phone. Made of the same pieces as the menu bar's.
struct PairPhoneSheet: View {
    let appModel: PairfoilAppModel
    @Environment(\.dismiss) private var dismiss
    /// The phones paired when the sheet opened, to tell which pair while
    /// it's open.
    @State private var pairedBefore: Set<String>?
    @State private var isConnectingByAddress = false

    private var newlyPaired: [DeviceViewModel] {
        guard let pairedBefore else { return [] }
        return appModel.pairedDevices.filter { !pairedBefore.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Pair a Phone")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(PairingHelp.howTo)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let request = appModel.incomingPairRequest {
                PairRequestPanel(request: request, appModel: appModel)
            }

            ForEach(newlyPaired) { device in
                Label("Paired with \(device.name)", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }

            NearbyPhonesSection(appModel: appModel)

            HStack {
                Button("Connect by Address…") { isConnectingByAddress = true }
                Spacer()
                Button(newlyPaired.isEmpty ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(newlyPaired.isEmpty ? .cancelAction : .defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
        .onAppear { pairedBefore = Set(appModel.pairedDevices.map(\.id)) }
        .sheet(isPresented: $isConnectingByAddress) {
            ConnectByIPSheet { await appModel.addManualPeer(address: $0) }
        }
    }
}

/// A phone asking to pair, in a window: who, the code to compare, and
/// Decline and Pair. The menu bar shows the same request as menu rows.
struct PairRequestPanel: View {
    let request: PairRequestViewModel
    let appModel: PairfoilAppModel

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    DeviceSymbol(type: request.deviceType)
                        .font(.title2)
                        .frame(width: 28)
                    Text("\(request.deviceName) wants to pair")
                        .font(.headline)
                }
                // The same key KDE Connect shows on the phone; comparing the
                // two is what makes pairing safe on a shared network.
                if let key = request.verificationKey {
                    VerificationKeyView(key: key, deviceName: request.deviceName, compact: true)
                }
                HStack {
                    Spacer()
                    Button("Decline") { appModel.rejectIncomingPairRequest() }
                    Button("Pair") { appModel.acceptIncomingPairRequest(request) }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(6)
        }
    }
}
