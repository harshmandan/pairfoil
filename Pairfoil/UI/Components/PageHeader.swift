//
//  PageHeader.swift
//  Pairfoil
//
//  Every page's title, in one place and one look: at the toolbar's leading
//  edge, an optional symbol, the title, and a line under it. The window's
//  own title is removed on every page, so none looks different.
//

import SwiftUI

struct PageHeader<Subtitle: View>: ToolbarContent {
    var systemImage: String?
    /// The symbol's colour: the accent for a phone that's connected.
    var imageStyle: AnyShapeStyle = AnyShapeStyle(.secondary)
    let title: String
    @ViewBuilder let subtitle: Subtitle

    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .navigation) { label }
                // A title, not a control: no glass behind it.
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) { label }
        }
    }

    private var label: some View {
        PageTitle(systemImage: systemImage, imageStyle: imageStyle, title: title) { subtitle }
    }
}

extension PageHeader where Subtitle == Text {
    /// A title with a plain line of text under it.
    init(_ title: String, subtitle: String, systemImage: String? = nil) {
        self.init(systemImage: systemImage, title: title) { Text(subtitle) }
    }
}

/// The title itself, for the toolbar.
struct PageTitle<Subtitle: View>: View {
    var systemImage: String?
    var imageStyle: AnyShapeStyle = AnyShapeStyle(.secondary)
    let title: String
    @ViewBuilder let subtitle: Subtitle

    var body: some View {
        HStack(spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(imageStyle)
                    .frame(width: 28, height: 32)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                subtitle
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.leading, 10)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
