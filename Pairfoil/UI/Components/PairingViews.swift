//
//  PairingViews.swift
//  Pairfoil
//
//  The pieces every "no phone yet" state is built from: a nearby phone
//  with its Pair button, the search button that turns into a spinner only
//  while a search runs, and the one-line how-to for pairing from the
//  phone. The menu bar, the first-run page and Settings › Devices share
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

/// One nearby, unpaired phone: its name and a Pair button, or while this
/// Mac's request waits for an answer, a spinner and the code to compare.
/// The wait ends by itself (DeviceViewModel.pairingTimeout).
struct NearbyPhoneRow: View {
    let device: DeviceViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                DeviceSymbol(type: device.deviceType, isActive: false)
                    .frame(width: 20)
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
                        .controlSize(.small)
                        .glassProminentButton()
                        .accessibilityLabel("Pair with \(device.name)")
                }
            }
            if device.isAwaitingPairing, let key = device.pairingVerificationKey {
                VerificationKeyView(key: key, deviceName: device.name, compact: true)
                    .padding(.leading, 30)
            }
        }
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

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    if appModel.availableDevices.isEmpty {
                        Text(appModel.isLooking
                             ? "Looking for phones with KDE Connect open…"
                             : "No phones found nearby. Open KDE Connect on your phone, on the same Wi-Fi as this Mac, then look again.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(appModel.availableDevices) { NearbyPhoneRow(device: $0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            } label: {
                Text("Nearby")
            }

            HStack {
                PhoneSearchButton(appModel: appModel)
                Button("Connect by Address…") { isConnectingByAddress = true }
                    .controlSize(.small)
                    .glassButton()
                Spacer()
                Button(newlyPaired.isEmpty ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(newlyPaired.isEmpty ? .cancelAction : .defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
        .onAppear {
            pairedBefore = Set(appModel.pairedDevices.map(\.id))
            appModel.lookForPhones()
        }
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
