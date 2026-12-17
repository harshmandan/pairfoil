//
//  MenuBarIcon.swift
//  Pairfoil
//
//  The menu bar icon: a phone. Empty when nothing is waiting; with the
//  count on its screen when notifications or unread texts are. A template image, so
//  macOS tints it for light, dark and highlighted menu bars. When the user
//  asks for it, the phone's battery follows as a percentage. While Pairfoil
//  is paused, a pause sign takes the count's place.
//

import AppKit

enum MenuBarIcon {
    static let size = NSSize(width: 13, height: 19)

    /// Settings › General › "Show your phone's battery in the menu bar".
    /// Off by default: the menu bar is crowded, and the popover shows it.
    static let batterySettingKey = "pairfoil_menu_bar_battery"

    /// Room between the phone and the percentage, and after the percentage
    /// so it doesn't touch the next item.
    private static let gap: CGFloat = 3
    private static let trailing: CGFloat = 1
    /// The menu bar's own text size, with digits of one width so the icon
    /// doesn't shift as the charge falls.
    private static var batteryFont: NSFont { .monospacedDigitSystemFont(ofSize: 12, weight: .regular) }

    /// "82%", as the menu bar shows it.
    static func batteryText(_ percent: Int) -> String {
        (Double(min(max(percent, 0), 100)) / 100).formatted(.percent)
    }

    /// - Parameters:
    ///   - count: Notifications and unread texts waiting; above 9 shows "*".
    ///   - isConnected: No phone connected draws the outline faintly.
    ///   - battery: The phone's charge, to show beside it, or nil for none.
    ///   - isPaused: Pairfoil is paused from the menu bar.
    static func image(count: Int, isConnected: Bool, battery: Int? = nil, isPaused: Bool = false) -> NSImage {
        let text = battery.map { NSAttributedString(string: batteryText($0), attributes: [.font: batteryFont]) }
        let textWidth = text.map { ceil($0.size().width) + gap + trailing } ?? 0
        let image = NSImage(size: NSSize(width: size.width + textWidth, height: size.height), flipped: false) { _ in
            draw(count: count, isConnected: isConnected, isPaused: isPaused)
            if let text {
                // Centred on the phone, so the digits sit on the menu bar's own line.
                text.draw(at: NSPoint(x: size.width + gap, y: (size.height - text.size().height) / 2))
            }
            return true
        }
        image.isTemplate = true
        var description = isPaused ? String(localized: "Pairfoil paused") : count > 0
            ? String(localized: "\(count) waiting on your phone")
            : (isConnected ? String(localized: "Phone connected") : String(localized: "No phone connected"))
        if let battery {
            description += ", " + String(localized: "battery \(batteryText(battery))")
        }
        image.accessibilityDescription = description
        return image
    }

    private static func draw(count: Int, isConnected: Bool, isPaused: Bool) {
        let ink = NSColor.black.withAlphaComponent(isConnected ? 1 : 0.45)
        let body = NSRect(x: 1, y: 0.5, width: size.width - 2, height: size.height - 1)

        // A phone, not a pill: tight corners, and thicker bezels at the top
        // and bottom than at the sides. Drawn as the body with its glass cut
        // out, so the bezels can differ.
        let side: CGFloat = 1.1, end: CGFloat = 1.9
        let glass = NSRect(x: body.minX + side, y: body.minY + end,
                           width: body.width - side * 2, height: body.height - end * 2)
        let frame = NSBezierPath(roundedRect: body, xRadius: 1.75, yRadius: 1.75)
        frame.append(NSBezierPath(roundedRect: glass, xRadius: 0.8, yRadius: 0.8))
        frame.windingRule = .evenOdd
        ink.setFill()
        frame.fill()

        if isPaused {
            // Two bars, the pause sign everyone knows, in place of the
            // count: while paused, nothing waiting is announced anyway.
            let bar = CGSize(width: 1.6, height: glass.height * 0.45)
            for offset in [-1.6, 1.6] {
                let rect = NSRect(x: glass.midX + offset - bar.width / 2, y: glass.midY - bar.height / 2,
                                  width: bar.width, height: bar.height)
                NSBezierPath(roundedRect: rect, xRadius: 0.4, yRadius: 0.4).fill()
            }
            return
        }

        guard count > 0 else { return }

        // The count, drawn inside the glass and centred on its own outline.
        let text = count > 9 ? "*" : "\(count)"
        guard let outline = outline(of: text, in: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)) else { return }
        // Filled as a shape: the outline that's centred is exactly the one
        // drawn, with no text layout or hinting in between.
        let bounds = outline.boundingBoxOfPath
        var move = CGAffineTransform(translationX: glass.midX - bounds.midX, y: glass.midY - bounds.midY)
        guard let placed = outline.copy(using: &move), let context = NSGraphicsContext.current?.cgContext else { return }
        context.addPath(placed)
        context.setFillColor(ink.cgColor)
        context.fillPath()
    }

    /// The glyphs of `text`, laid out on one line, as a single path.
    private static func outline(of text: String, in font: NSFont) -> CGPath? {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            for (glyph, position) in zip(glyphs, positions) {
                guard let shape = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
                path.addPath(shape, transform: CGAffineTransform(translationX: position.x, y: position.y))
            }
        }
        return path.isEmpty ? nil : path
    }
}
