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
                    Button {
                        appModel.acceptIncomingPairRequest(request)
                    } label: {
                        Text("Pair").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

/// No phone connected: none paired yet, or the paired ones are away.
struct PopoverEmpty: View {
    let appModel: PairfoilAppModel

    var body: some View {
        PopoverCard {
            HStack(spacing: 10) {
                // The text beside it says it's looking.
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(appModel.offlineDevices.isEmpty ? "No Devices" : "Not Connected")
                        .font(.subheadline.weight(.medium))
                    Text(appModel.offlineDevices.isEmpty
                         ? "Open KDE Connect on your phone to pair."
                         : "Looking for \(appModel.offlineDevices.map(\.name).formatted(.list(type: .or)))…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
        }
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
                ForEach(appModel.availableDevices) { device in
                    HStack(spacing: 10) {
                        DeviceSymbol(type: device.deviceType, isActive: false)
                            .frame(width: 20)
                        Text(device.name)
                            .lineLimit(1)
                        Spacer()
                        if device.isAwaitingPairing {
                            ProgressView().controlSize(.small)
                                .accessibilityLabel("Waiting for \(device.name)")
                        } else {
                            Button("Pair") { device.pair() }
                                .controlSize(.small)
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
    }
}
