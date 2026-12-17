//
//  PairingViews.swift
//  Pairfoil
//
//  The pieces pairing is built from: the nearby phones list, the search
//  button that turns into a spinner only while a search runs, and the
//  one-line how-to for pairing from the phone. Add Phone (UI/AddPhone)
//  and Settings › Devices share them, so pairing looks and works the same
//  wherever it starts.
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
                    if appModel.pairablePhones.isEmpty {
                        Text("No phones found yet. Open KDE Connect on your phone, on the same Wi-Fi as this Mac.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: NearbyPhoneRow.height, alignment: .leading)
                            .padding(.horizontal, 6)
                    }
                    ForEach(Array(appModel.pairablePhones.enumerated()), id: \.element.id) { index, device in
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
                // While waiting, the line under the name says so: one
                // spinner, the header's, is enough.
                if !device.isAwaitingPairing {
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
    var size: ControlSize = .small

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
            Button { appModel.lookForPhones() } label: {
                // Full strength: the glass style greyed it whenever the
                // window wasn't in front, so it read as disabled.
                Text(title)
                    .foregroundStyle(.primary)
                    .frame(minWidth: size == .large ? 160 : nil)
            }
            .controlSize(size)
            .glassButton()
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
