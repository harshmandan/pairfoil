//
//  PopoverPairing.swift
//  Pairfoil
//
//  A pairing request, nearby phones to pair with, and what the popover
//  shows when no phone is connected, all as menu rows.
//

import SwiftUI

/// A phone asking to pair: who, the code to compare, then Pair and Decline
/// as plain rows.
struct PopoverPairRequest: View {
    let request: PairRequestViewModel
    let appModel: PairfoilAppModel

    var body: some View {
        PopoverSectionLabel(title: String(localized: "Pairing Request"))
        // Not a control: the rows under it answer the request.
        HStack(spacing: 9) {
            RoundIcon(systemImage: request.deviceType.systemImageName, isOn: true)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(request.deviceName) wants to pair")
                    .font(PopoverMetrics.titleFont)
                    .lineLimit(1)
                // The same key KDE Connect shows on the phone; comparing the
                // two is what makes pairing safe on a shared network.
                if let key = request.verificationKey {
                    Text("Code \(Text(key).monospaced()) – check \(request.deviceName) shows it too")
                        .font(PopoverMetrics.detailFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PopoverMetrics.textInset)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        MenuRow(title: String(localized: "Pair with \(request.deviceName)"), focusID: "pair-accept") {
            appModel.acceptIncomingPairRequest(request)
        }
        MenuRow(title: String(localized: "Decline"), focusID: "pair-decline") {
            appModel.rejectIncomingPairRequest()
        }
    }
}

/// No phone connected: the header says whether none is paired or the
/// paired ones are away. The nearby list under it is the way to find one.
struct PopoverEmpty: View {
    let appModel: PairfoilAppModel
    /// Opens the window, on the phone that's away.
    let open: () -> Void

    var body: some View {
        if let away = appModel.offlineDevices.first {
            PopoverDeviceHeader(device: away, appModel: appModel, open: open)
        } else {
            // Read as a title, not a row to click.
            HStack(alignment: .top, spacing: 9) {
                RoundIcon(systemImage: "iphone.slash")
                VStack(alignment: .leading, spacing: 0) {
                    Text("No Phone Paired")
                        .font(PopoverMetrics.titleFont.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(PairingHelp.howTo)
                        .font(PopoverMetrics.detailFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, PopoverMetrics.textInset)
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
        }
    }
}

/// Phones nearby that aren't paired, as the Wi-Fi menu lists other
/// networks: one label with a spinner at its end while searching, then a
/// row per phone; choosing one asks it to pair. While it waits, the row
/// says so and shows the code to compare; the wait ends by itself
/// (DeviceViewModel.pairingTimeout). Opening the popover searches again.
struct PopoverNearby: View {
    let appModel: PairfoilAppModel

    var body: some View {
        PopoverSectionLabel(title: String(localized: "Nearby Phones"), isBusy: appModel.isLooking)
        if appModel.availableDevices.isEmpty, !appModel.isLooking {
            MenuRow(title: String(localized: "No Phones Found"), focusID: "nearby-none") {}
                .disabled(true)
        }
        ForEach(appModel.availableDevices) { device in
            MenuRow(title: device.name,
                    subtitle: subtitle(for: device),
                    icon: .round(device.deviceType.systemImageName),
                    focusID: "nearby-\(device.id)",
                    accessibilityValue: device.isAwaitingPairing ? String(localized: "Pairing") : nil) {
                // Asking again while it waits would start a second request.
                if !device.isAwaitingPairing { device.pair() }
            } trailing: {
                if device.isAwaitingPairing {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                }
            }
            .help(device.isAwaitingPairing ? "" : String(localized: "Pair with \(device.name)"))
        }
    }

    private func subtitle(for device: DeviceViewModel) -> String? {
        guard device.isAwaitingPairing else { return nil }
        guard let key = device.pairingVerificationKey else {
            return String(localized: "Pairing… Accept on \(device.name)")
        }
        return String(localized: "Pairing… Check \(device.name) shows \(key)")
    }
}
