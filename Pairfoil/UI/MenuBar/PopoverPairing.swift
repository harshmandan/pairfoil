//
//  PopoverPairing.swift
//  Pairfoil
//
//  A pairing request, nearby phones to pair with, and what the popover
//  shows when no phone is connected.
//

import SwiftUI

struct PopoverPairRequest: View {
    let request: PairRequestViewModel
    let appModel: PairfoilAppModel

    var body: some View {
        PopoverCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    DeviceSymbol(type: request.deviceType)
                        .font(.title2)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Pairing Request")
                            .font(.subheadline.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text("\(request.deviceName) wants to pair")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                // The same key KDE Connect shows on the phone; comparing the
                // two is what makes pairing safe on a shared network.
                if let key = request.verificationKey {
                    VerificationKeyView(key: key, deviceName: request.deviceName, compact: true)
                }
                HStack {
                    Button {
                        appModel.rejectIncomingPairRequest()
                    } label: {
                        Text("Decline").frame(maxWidth: .infinity)
                    }
                    .glassButton()
                    Button {
                        appModel.acceptIncomingPairRequest(request)
                    } label: {
                        Text("Pair").frame(maxWidth: .infinity)
                    }
                    .glassProminentButton()
                }
            }
        }
    }
}

/// No phone connected: none paired yet, or the paired ones are away. Says
/// which, how to fix it, and offers the search and Connect by Address. A
/// spinner shows only while a search runs, never for good.
struct PopoverEmpty: View {
    let appModel: PairfoilAppModel
    let connectByAddress: () -> Void

    private var isAway: Bool { appModel.hasPairedPhone }

    var body: some View {
        PopoverCard {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isAway ? "Not Connected" : "No Phone Paired")
                        .font(.subheadline.weight(.medium))
                        .accessibilityAddTraits(.isHeader)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    PhoneSearchButton(appModel: appModel, title: isAway ? "Look Again" : "Look for Phones")
                    Button("Connect by Address…", action: connectByAddress)
                        .controlSize(.small)
                        .glassButton()
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var detail: String {
        if isAway {
            let names = appModel.offlineDevices.map(\.name).formatted(.list(type: .or))
            return String(localized: "Open KDE Connect on \(names) and check it's on the same Wi-Fi as this Mac.")
        }
        // Once a search has run and found nothing, say so, so the empty
        // list below doesn't read as still loading.
        if !appModel.isLooking, appModel.availableDevices.isEmpty {
            return String(localized: "No phones found nearby. \(PairingHelp.howTo)")
        }
        return PairingHelp.howTo
    }
}

/// Phones nearby that aren't paired, each with a Pair button.
struct PopoverNearby: View {
    let appModel: PairfoilAppModel

    var body: some View {
        PopoverCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("Nearby")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                ForEach(appModel.availableDevices) { NearbyPhoneRow(device: $0) }
            }
        }
    }
}
