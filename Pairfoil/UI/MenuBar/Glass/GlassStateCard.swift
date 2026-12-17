//
//  GlassStateCard.swift
//  Pairfoil
//
//  The glass menu's empty, off and waiting states, one look for all: an
//  icon on the left, a title and a line under it, and a button on the
//  right when there's something to do.
//

import SwiftUI

struct GlassStateCard<Icon: View>: View {
    let title: String
    let detail: String
    var button: String?
    var buttonHelp: String?
    var perform: (() -> Void)?
    /// A fixed height, to stand in the place of a strip of the same height
    /// (Recent Photos): the detail then keeps to two lines, all of it in
    /// the tooltip.
    var height: CGFloat?
    /// No background in the classic menu: a passing state, not a card.
    var isPlainInClassic = false
    @ViewBuilder let icon: Icon
    /// The classic menu draws the same card without glass: a quiet grey
    /// rounded square, as its rows' hover, and a plain button.
    @Environment(\.menuIsClassic) private var isClassic

    var body: some View {
        HStack(spacing: 12) {
            icon
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(GlassMetrics.titleFont)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(height == nil ? nil : 2)
                    .fixedSize(horizontal: false, vertical: height == nil)
                    .help(height == nil ? "" : detail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let button, let perform {
                if isClassic {
                    Button(button, action: perform)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .help(buttonHelp ?? button)
                } else {
                    Button(button, action: perform)
                        .glassMenuButton()
                        .buttonBorderShape(.capsule)
                        .help(buttonHelp ?? button)
                }
            }
        }
        .padding(isClassic ? EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10) : GlassMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height)
        .accessibilityElement(children: .combine)
        .modifier(StateCardBackground(isClassic: isClassic, isPlain: isClassic && isPlainInClassic))
    }
}

private struct StateCardBackground: ViewModifier {
    let isClassic: Bool
    var isPlain = false

    func body(content: Content) -> some View {
        if isPlain {
            content
        } else if isClassic {
            content.background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 10, style: .continuous))
        } else {
            content.glassMenuCard()
        }
    }
}

extension EnvironmentValues {
    /// Set by the classic menu, whose shared pieces then draw without glass.
    @Entry var menuIsClassic = false
}

/// A rounded square with a symbol, quiet, for "nothing here yet".
struct GlassStateTile: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 44, height: 44)
            .background(Color.primary.opacity(0.08), in: .rect(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            }
    }
}

/// Photos, for "turn this on" and "none found": the photos pinwheel on
/// the quiet tile, faded when there's nothing.
struct GlassPhotosIcon: View {
    var isFaded = false

    var body: some View {
        Image("PhotosPinwheel")
            .resizable()
            .scaledToFit()
            .frame(width: 28, height: 28)
            .saturation(isFaded ? 0 : 1)
            .opacity(isFaded ? 0.5 : 1)
            .frame(width: 44, height: 44)
            // White, as the app's icon is; the faded one keeps the quiet tile.
            .background(isFaded ? AnyShapeStyle(Color.primary.opacity(0.08)) : AnyShapeStyle(Color.white),
                        in: .rect(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            }
    }
}

/// A small stack of empty notification cards, for "no notifications".
struct GlassEmptyStackIcon: View {
    var body: some View {
        VStack(spacing: 3) {
            row(width: 40, opacity: 0.3)
            row(width: 36, opacity: 0.2).padding(.top, -1)
            row(width: 32, opacity: 0.12).padding(.top, -1)
        }
        .frame(width: 44, height: 44)
    }

    private func row(width: CGFloat, opacity: Double) -> some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(opacity * 1.6))
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                Capsule().fill(Color.primary.opacity(opacity * 1.6)).frame(width: width * 0.45, height: 2)
                Capsule().fill(Color.primary.opacity(opacity * 1.6)).frame(width: width * 0.6, height: 2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 3)
        .frame(width: width, height: 12)
        .background(Color.primary.opacity(opacity), in: .rect(cornerRadius: 4, style: .continuous))
    }
}

/// While photos are being looked for: grey squares where the thumbnails
/// will be, with a light sweeping across them.
struct GlassPhotoSkeleton: View {
    let size: CGFloat
    let spacing: CGFloat
    @State private var phase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isOffScreen) private var isOffScreen

    var body: some View {
        // On a clear base, so the row's width comes from the card, not
        // from the squares: the ones past the edge are cut off.
        Color.clear
            .frame(height: size)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                squares(Color.primary.opacity(0.08))
                    .overlay(alignment: .leading) {
                        GeometryReader { proxy in
                            LinearGradient(colors: [.clear, Color.primary.opacity(0.12), .clear],
                                           startPoint: .leading, endPoint: .trailing)
                                .frame(width: proxy.size.width * 0.35)
                                .offset(x: phase * proxy.size.width)
                        }
                        .mask { squares(.black) }
                    }
            }
            .clipped()
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.82),
                                       .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .onAppear(perform: sweep)
            .onChange(of: isOffScreen, sweep)
            .accessibilityHidden(true)
    }

    /// Starts the light moving, or while off screen puts it back and stops.
    private func sweep() {
        guard !reduceMotion, !isOffScreen else {
            withTransaction(\.disablesAnimations, true) { phase = -1 }
            return
        }
        withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { phase = 1.2 }
    }

    private func squares(_ fill: some ShapeStyle) -> some View {
        HStack(spacing: spacing) {
            ForEach(0..<6, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(fill)
                    .frame(width: size, height: size)
            }
        }
        .fixedSize()
    }
}
