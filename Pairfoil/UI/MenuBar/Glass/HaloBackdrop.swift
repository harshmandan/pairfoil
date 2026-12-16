//
//  HaloBackdrop.swift
//  Pairfoil
//
//  The blur behind the glass stack: the desktop blurred only around the
//  cards, fading out on every side, so the stack reads as something that
//  dropped from the menu bar rather than a pane. In light mode a faint
//  grey goes over it, or white cards vanish over white windows.
//

import AppKit
import SwiftUI

struct HaloBackdrop: View {
    /// How far the blur fades out at the sides and the bottom.
    var feather: CGFloat
    /// The fade under the menu bar: short, so the top of the stack isn't
    /// over a sharp desktop.
    var topFeather: CGFloat
    /// `.behindWindow` blurs the desktop. Captures use `.withinWindow`,
    /// over a picture drawn in the same window, since a capture of one
    /// window has no desktop behind it.
    var blending: NSVisualEffectView.BlendingMode = .behindWindow
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            HaloBlur(feather: feather, topFeather: topFeather, blending: blending)
            // The tint is a SwiftUI fill, faded by the same shape as the blur.
            Rectangle()
                .fill(.black.opacity(colorScheme == .dark ? 0.16 : 0.07))
                .mask(FeatherMask(feather: feather, topFeather: topFeather))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// White inside, fading to clear over `feather` at the sides and bottom and
/// `topFeather` at the top.
private struct FeatherMask: View {
    let feather: CGFloat
    let topFeather: CGFloat

    var body: some View {
        Canvas { context, size in
            if let image = HaloMaskImage.cgImage(size: size, feather: feather, topFeather: topFeather) {
                context.draw(Image(decorative: image, scale: 1), in: CGRect(origin: .zero, size: size))
            }
        }
    }
}

private struct HaloBlur: NSViewRepresentable {
    let feather: CGFloat
    let topFeather: CGFloat
    let blending: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> FeatheredEffectView {
        let view = FeatheredEffectView()
        // The lightest blur: the tint over it does the rest.
        view.material = .fullScreenUI
        view.state = .active
        view.blendingMode = blending
        view.feather = feather
        view.topFeather = topFeather
        return view
    }

    func updateNSView(_ view: FeatheredEffectView, context: Context) {
        view.blendingMode = blending
        view.feather = feather
        view.topFeather = topFeather
    }
}

/// An effect view masked by an image with soft edges. `maskImage` is the
/// way AppKit fades a behind-window blur; a layer mask stops the blur.
final class FeatheredEffectView: NSVisualEffectView {
    var feather: CGFloat = 40 { didSet { updateMask() } }
    var topFeather: CGFloat = 8 { didSet { updateMask() } }
    private var maskedSize: CGSize = .zero

    override func layout() {
        super.layout()
        if bounds.size != maskedSize { updateMask() }
    }

    private func updateMask() {
        maskedSize = bounds.size
        guard bounds.width > 0, bounds.height > 0 else { return }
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

/// The soft-edged shape both layers use: opaque in the middle, clear at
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
                pixels[(row * width + x) * 4 + 3] = UInt8((vertical * columns[x] * 255).rounded())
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
