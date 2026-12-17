//
//  VerificationKeyTile.swift
//  Pairfoil
//
//  The pairing code on its tile, the same wherever pairing is confirmed:
//  Add Phone, a nearby phone's page, and a request from a phone.
//

import SwiftUI

struct VerificationKeyTile: View {
    let key: String
    let deviceName: String
    var maxWidth: CGFloat = .infinity

    var body: some View {
        VerificationKeyView(key: key, deviceName: deviceName)
            .padding(12)
            .frame(maxWidth: maxWidth)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: Metrics.Radius.tile, style: .continuous))
    }
}
