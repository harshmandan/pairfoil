//
//  SnapshotDrawing.swift
//  PairfoilTests
//
//  Shared by the UI snapshots, marketing captures and README graphics:
//  presenting a capture window without disturbing whoever is using the Mac,
//  and drawing a window's view into a PNG at a chosen scale.
//

import AppKit

/// A window that draws as the one in use (accent-coloured selection, an
/// undimmed toolbar) without Pairfoil having to take focus.
final class SnapshotWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

enum SnapshotDrawing {
    /// Set PAIRFOIL_SNAPSHOT_FRONT=1 to bring captures to the front and
    /// activate Pairfoil, as earlier versions did. Without it, captures stay
    /// behind every other window and never take focus, so they can run while
    /// someone is working.
    nonisolated static let bringsToFront = ProcessInfo.processInfo.environment["PAIRFOIL_SNAPSHOT_FRONT"] != nil

    /// Shows `window` for capturing. ScreenCaptureKit and cacheDisplay both
    /// draw a window that's covered by others, so it never needs to be in front.
    @MainActor
    static func present(_ window: NSWindow) {
        if bringsToFront {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderBack(nil)
        }
    }

    /// Draws `view` at `scale` times its size and writes it as a PNG.
    /// cacheDisplay can't draw Liquid Glass or live materials.
    @MainActor
    static func write(_ view: NSView, scale: CGFloat, to url: URL) throws {
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
