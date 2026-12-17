//
//  HaloBackdrop.swift
//  Pairfoil
//
//  The blur behind the glass stack: the desktop blurred only around the
//  cards, fading out on every side, so the stack reads as something that
//  dropped from the menu bar rather than a pane. Light and wide, with
//  no tint, as Notification Center's.
//

import AppKit
import SwiftUI

struct HaloBackdrop: View {
    /// The mask's peak. Keep it at 1: macOS blurs behind a window only
    /// where its mask is fully opaque, and below that draws the tint alone,
    /// with the desktop sharp through it.
    static let strength: CGFloat = 1

    /// How far the blur fades out at the sides and the bottom.
    var feather: CGFloat
    /// The fade under the menu bar: short, so the top of the stack isn't
    /// over a sharp desktop.
    var topFeather: CGFloat
    /// `.behindWindow` blurs the desktop. Captures use `.withinWindow`,
    /// over a picture drawn in the same window, since a capture of one
    /// window has no desktop behind it.
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    var body: some View {
        // The blur alone, as Notification Center: no tint over it, which
        // read as a grey pane.
        HaloBlur(feather: feather, topFeather: topFeather, blending: blending)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct HaloBlur: NSViewRepresentable {
    let feather: CGFloat
    let topFeather: CGFloat
    let blending: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> FeatheredEffectView {
        let view = HaloBackdrop.makeEffectView(feather: feather, topFeather: topFeather)
        view.blendingMode = blending
        return view
    }

    func updateNSView(_ view: FeatheredEffectView, context: Context) {
        view.blendingMode = blending
        view.feather = feather
        view.topFeather = topFeather
    }
}

extension HaloBackdrop {
    /// The blur view itself, for the panel's root.
    @MainActor static func makeEffectView(feather: CGFloat, topFeather: CGFloat) -> FeatheredEffectView {
        let view = FeatheredEffectView()
        // The lightest blur the system has, in the system's appearance, so
        // dark cards stay dark and see-through as Notification Center's: the
        // light variant under the cards' glass made them an opaque pale grey.
        // Never alphaValue: below 1, macOS stops blurring behind the window.
        view.material = .fullScreenUI
        view.state = .active
        view.blendingMode = .behindWindow
        view.feather = feather
        view.topFeather = topFeather
        return view
    }
}

/// An effect view masked by an image with soft edges. `maskImage` is the
/// way AppKit fades a behind-window blur; a layer mask stops the blur.
final class FeatheredEffectView: NSVisualEffectView {
    var feather: CGFloat = 40 { didSet { updateMask() } }
    var topFeather: CGFloat = 8 { didSet { updateMask() } }
    /// When set, the blur is these cards' shapes and nothing else, as under
    /// Notification Center's cards. A soft edge can't be had: macOS blurs
    /// only where the mask is fully opaque, and a fading edge showed as a
    /// grey band over a sharp desktop.
    var cardShapes: [GlassCardShape]? { didSet { if cardShapes != oldValue { updateMask() } } }
    private var maskedSize: CGSize = .zero
    /// How far the column's blur reaches past the cards, its corners, and
    /// where it stops above the window's bottom, under the bottom bar.
    static let columnMargin: CGFloat = 14
    static let columnRadius: CGFloat = 30
    static let columnBottomGap: CGFloat = 8

    override func layout() {
        super.layout()
        if bounds.size != maskedSize { updateMask() }
    }

    private func updateMask() {
        maskedSize = bounds.size
        guard bounds.width > 0, bounds.height > 0 else { return }
        if let cardShapes {
            // One rounded area round all the cards, the headers and gaps
            // between them too, as Notification Center blurs its whole
            // column: blurring only the cards left the headers on a sharp
            // desktop. Flipped: the cards report frames from the top.
            let size = bounds.size
            maskImage = NSImage(size: size, flipped: true) { _ in
                guard let union = cardShapes.map(\.rect).reduce(nil, { $0?.union($1) ?? $1 }) else { return true }
                let margin = Self.columnMargin
                let rect = NSRect(x: union.minX - margin, y: union.minY - margin,
                                  width: union.width + margin * 2,
                                  height: max(size.height - Self.columnBottomGap, union.maxY + margin) - (union.minY - margin))
                NSColor.black.setFill()
                NSBezierPath(roundedRect: rect, xRadius: Self.columnRadius, yRadius: Self.columnRadius).fill()
                return true
            }
            return
        }
        let size = bounds.size
        let (feather, topFeather) = (feather, topFeather)
        maskImage = NSImage(size: size, flipped: false) { rect in
            guard let image = HaloMaskImage.cgImage(size: rect.size, feather: feather, topFeather: topFeather),
                  let context = NSGraphicsContext.current?.cgContext else { return false }
            context.draw(image, in: rect)
            return true
        }
    }
}

/// The blur's soft-edged shape: opaque in the middle, clear at
/// the edges, drawn once per size.
enum HaloMaskImage {
    static func cgImage(size: CGSize, feather: CGFloat, topFeather: CGFloat) -> CGImage? {
        let width = Int(size.width.rounded(.up)), height = Int(size.height.rounded(.up))
        guard width > 0, height > 0 else { return nil }
        // Coverage in the alpha channel, which is what both a mask image
        // and a SwiftUI mask read. Each edge fades on its own, so the top
        // can fade faster than the sides.
        let columns = (0..<width).map { x in ramp(min(CGFloat(x) + 0.5, CGFloat(width - x) - 0.5), feather) }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for row in 0..<height {
            // Rows run from the top of the image down.
            let fromTop = CGFloat(row) + 0.5
            let fromBottom = CGFloat(height - row) - 0.5
            let vertical = min(ramp(fromBottom, feather), ramp(fromTop, topFeather))
            for x in 0..<width {
                pixels[(row * width + x) * 4 + 3] = UInt8((vertical * columns[x] * HaloBackdrop.strength * 255).rounded())
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// 0 at the edge, 1 at `length` in, eased so the fade has no hard line.
    private static func ramp(_ distance: CGFloat, _ length: CGFloat) -> CGFloat {
        guard length > 0 else { return 1 }
        let t = min(max(distance / length, 0), 1)
        return t * t * (3 - 2 * t)
    }
}
