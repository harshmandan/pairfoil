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
    /// The mask's peak. A soft mask fades the blur itself, not only its
    /// tint, but only on the window's own content view: on a subview, the
    /// fading edge drew the tint over a sharp desktop.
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

/// The blur behind the glass menu: light, dim, no tint, fading out softly
/// from well inside its middle, as Notification Center's.
///
/// The fade is a mask on the material's own layer, not the view's
/// `maskImage`: that one also faded the cards inside the view. The mask is
/// one small image the GPU stretches; only its frame changes as the bottom
/// bar moves, so scrolling redraws nothing.
final class FeatheredEffectView: NSVisualEffectView {
    var feather: CGFloat = 40
    var topFeather: CGFloat = 8
    /// The bottom bar's lower edge, from the top; the blur ends a little
    /// past it rather than at the window's bottom.
    var contentBottom: CGFloat? {
        didSet { if contentBottom != oldValue { placeMask() } }
    }
    private let softMask: CALayer = {
        let layer = CALayer()
        layer.contents = SoftMask.image
        layer.contentsGravity = .resize
        return layer
    }()

    override func layout() {
        super.layout()
        lighten()
    }

    // AppKit sets the material's layers in its own update: lightened
    // after it, or it puts them back.
    override func updateLayer() {
        super.updateLayer()
        lighten()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        lighten()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Notification Center's backdrop is light: the desktop softly blurred,
    /// its shapes still there, under a faint black. Every public material
    /// blurs at a radius of 30 under a half-grey fill, which reads as a
    /// solid grey box. The material's own layers are named ("backdrop",
    /// "fill", "tone"), not public API: if they change, nothing here
    /// matches and the material draws as it always has.
    static let blurRadius: CGFloat = 2
    /// The material also boosts colour behind it, which turned a blue
    /// desktop bluer; 1 leaves colours as they are.
    static let saturation: CGFloat = 1
    /// Black, faint: a light shade over the desktop, not a grey sheet.
    static let fillOpacity: Float = 0.3
    static let toneOpacity: Float = 0

    private var materialLayer: CALayer? {
        layer?.sublayers?.first(where: { $0.name?.hasPrefix("kCUIVariant") == true })
    }

    private static let black = NSColor.black.cgColor

    /// Runs on every layout pass, so it only sets what AppKit has put back.
    private func lighten() {
        guard let material = materialLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for sublayer in material.sublayers ?? [] {
            switch sublayer.name {
            case "backdrop":
                if (sublayer.value(forKeyPath: "filters.gaussianBlur.inputRadius") as? CGFloat) != Self.blurRadius {
                    sublayer.setValue(Self.blurRadius, forKeyPath: "filters.gaussianBlur.inputRadius")
                }
                if (sublayer.value(forKeyPath: "filters.colorSaturate.inputAmount") as? CGFloat) != Self.saturation {
                    sublayer.setValue(Self.saturation, forKeyPath: "filters.colorSaturate.inputAmount")
                }
            case "fill":
                if sublayer.backgroundColor !== Self.black { sublayer.backgroundColor = Self.black }
                if sublayer.opacity != Self.fillOpacity { sublayer.opacity = Self.fillOpacity }
            case "tone", "Chameleon":
                // No lightening and no colour: Notification Center only dims.
                if sublayer.opacity != Self.toneOpacity { sublayer.opacity = Self.toneOpacity }
            default:
                break
            }
        }
        if material.mask !== softMask { material.mask = softMask }
        placeMask()
    }

    /// Full width, from the top down to a little past the bottom bar.
    private func placeMask() {
        let height = contentBottom.map { min(bounds.height, $0 + feather * 2) } ?? bounds.height
        let frame = CGRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
        guard softMask.frame != frame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        softMask.frame = frame
        CATransaction.commit()
    }
}

/// The fade, drawn once, small: full in the middle, easing out toward the
/// sides from well inside them, and toward the bottom. Stretched to size.
enum SoftMask {
    /// How much of each half, from the middle out, stays at full strength.
    static let solidWidth: CGFloat = 0.35
    /// The bottom part that fades, as a share of the height.
    static let bottomFade: CGFloat = 0.12

    static let image: CGImage? = {
        let size = 128
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        func ease(_ t: CGFloat) -> CGFloat {
            let t = min(max(t, 0), 1)
            return t * t * (3 - 2 * t)
        }
        for row in 0..<size {
            // Rows run from the top down; the top stays full, under the menu bar.
            let y = (CGFloat(row) + 0.5) / CGFloat(size)
            let vertical = ease((1 - y) / bottomFade)
            for column in 0..<size {
                let x = (CGFloat(column) + 0.5) / CGFloat(size)
                let fromMiddle = abs(x - 0.5) * 2
                let horizontal = ease((1 - fromMiddle) / (1 - solidWidth))
                pixels[(row * size + column) * 4 + 3] = UInt8((horizontal * vertical * 255).rounded())
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }()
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
