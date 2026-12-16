//
//  PopoverPairing.swift
//  Pairfoil
//
//  What the popover shows with no phone paired: a header that says so and
//  how, and Pair a Phone…, which opens Add Phone in the window. Nearby
//  phones are listed there, not here.
//

import SwiftUI

struct PopoverNoPhoneHeader<Trailing: View>: View {
    let trailing: Trailing

    init(@ViewBuilder trailing: () -> Trailing) {
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            // Read as a title, not a row to click.
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "iphone.slash")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .background(.primary.opacity(0.1), in: .rect(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("No Phone Paired")
                        .font(.system(size: 14, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(PairingHelp.howTo)
                        .font(PopoverMetrics.statusFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            trailing
        }
        .padding(.horizontal, PopoverMetrics.textInset)
        .padding(.top, 2)
    }
}
