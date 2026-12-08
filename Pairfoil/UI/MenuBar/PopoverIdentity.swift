//
//  PopoverIdentity.swift
//  Pairfoil
//
//  Shown in place of the device when Pairfoil has no identity, so it can't
//  connect to anything. Better than quitting at launch with no word.
//

import SwiftUI

struct PopoverIdentityProblem: View {
    let message: String

    var body: some View {
        // Laid out as a header row, but not one: there's nothing to choose.
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: PopoverMetrics.iconSize, height: PopoverMetrics.iconSize)
                .background(Circle().fill(.orange))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("Can't Connect")
                    .font(PopoverMetrics.titleFont.weight(.semibold))
                Text(message)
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
