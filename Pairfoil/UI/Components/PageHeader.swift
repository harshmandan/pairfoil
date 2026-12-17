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

extension View {
    /// On a page's scroll view: once it's scrolled, a soft blur under the
    /// toolbar, fading out downward, so what passes beneath the page's
    /// header doesn't read through it. Nothing at the top, as native apps.
    /// The system's own scroll edge effect didn't show on these pages.
    func pageScrollEdge() -> some View {
        modifier(PageScrollEdge())
    }
}

private struct PageScrollEdge: ViewModifier {
    @State private var isScrolled = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 1 } action: { _, scrolled in
                isScrolled = scrolled
            }
            .overlay(alignment: .top) { ToolbarBlurBand(isOn: isScrolled) }
    }
}

/// A soft blur under the toolbar, fading out downward: what passes under
/// the page's header reads through it softly rather than sharp.
struct ToolbarBlurBand: View {
    let isOn: Bool
    /// How far below the toolbar the blur fades out.
    var fade: CGFloat = 24

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                Rectangle()
                    .fill(.bar)
                    .mask {
                        LinearGradient(stops: [.init(color: .black, location: 0),
                                               .init(color: .black, location: 0.55),
                                               .init(color: .clear, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .frame(height: proxy.safeAreaInsets.top + fade)
                Spacer(minLength: 0)
            }
            .ignoresSafeArea(edges: .top)
        }
        .opacity(isOn ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: isOn)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension Color {
    /// The window's pages: a neutral grey, not the wallpaper-tinted window
    /// colour, which read as blue behind the cards.
    static let pageBackground = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.12, alpha: 1)
            : NSColor(white: 0.965, alpha: 1)
    })
}
