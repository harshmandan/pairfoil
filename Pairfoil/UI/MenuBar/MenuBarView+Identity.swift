//
//  MenuBarView+Identity.swift
//  Pairfoil
//
//  Shown in place of the device when Pairfoil has no identity, so it can't
//  connect to anything. Better than quitting at launch with no word.
//

import SwiftUI

extension MenuBarView {
    func identityProblemCard(_ message: String) -> some View {
        PopoverCard {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .imageScale(.large)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Can't Connect")
                        .font(.subheadline.weight(.medium))
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
    }
}
