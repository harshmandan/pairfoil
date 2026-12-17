//
//  GlassStatusRing.swift
//  Pairfoil
//
//  The status card's other style for the phone's stats, as a Duo status
//  ring: the battery as an arc over the top with its number inside, how the
//  phone is reached (Wi-Fi or Tailscale) in the middle, and the carrier's
//  signal as four dots in the arc's gap.
//

import SwiftUI
import AppKit

enum GlassStatusStyle: String, CaseIterable, Identifiable {
    /// Wi-Fi, battery and network, each a symbol and its word.
    case details
    case ring

    /// Settings › General › Menu Bar › Phone Status.
    static let settingKey = "pairfoil_menu_status_style"

    var id: String { rawValue }
}

struct GlassStatusRing: View {
    let battery: Int?
    let isCharging: Bool
    /// The carrier's bars, 0...4, when the phone reports them.
    let signal: Int?
    let isViaTailscale: Bool
    let size: CGFloat

    init(battery: Int?, isCharging: Bool, signal: Int?, isViaTailscale: Bool = false, size: CGFloat = 40) {
        self.battery = battery
        self.isCharging = isCharging
        self.signal = signal
        self.isViaTailscale = isViaTailscale
        self.size = size
    }

    init(device: DeviceViewModel, size: CGFloat) {
        self.init(battery: device.batteryPercent, isCharging: device.isCharging, signal: device.signalStrength,
                  isViaTailscale: device.isViaTailscale, size: size)
    }

    /// The arc runs from bottom left over the top to bottom right; the gap
    /// under it holds the signal dots.
    private static let start: Double = 150
    private static let sweep: Double = 240

    /// Named and drawn as the status line does.
    private var connection: DeviceStatusItem { .connection(viaTailscale: isViaTailscale) }

    /// Red when low, green while charging, else the text's colour.
    static func batteryStyle(_ percent: Int, charging: Bool) -> Color {
        if charging { return .green }
        return LowBattery.isLow(percent, charging: charging) ? .red : .primary
    }

    /// Keeps the stroke inside the frame.
    private var inset: CGFloat { size * 0.045 }

    var body: some View {
        let line = size * 0.075
        // The stroke's middle, where the dots sit too.
        let radius = size / 2 - inset
        let number = battery.map { Self.outline(of: String($0), size: size * 0.3) }
        // The arc stops either side of the number, its round ends an equal
        // gap from the digits.
        let halfGap = number.map { path -> Double in
            let half = path.boundingRect.width / 2 + size * 0.05 + line / 2
            return asin(min(half / radius, 1)) * 180 / .pi
        } ?? 0
        let top = Self.start + Self.sweep / 2
        let segments = halfGap > 0
            ? [(Self.start, top - halfGap), (top + halfGap, Self.start + Self.sweep)]
            : [(Self.start, Self.start + Self.sweep)]
        let filled = Self.start + Self.sweep * Double(min(max(battery ?? 0, 0), 100)) / 100
        ZStack {
            ForEach(segments.indices, id: \.self) { index in
                let (from, to) = segments[index]
                arc(from: from, to: to)
                    .stroke(Color.primary.opacity(0.3), style: StrokeStyle(lineWidth: line, lineCap: .round))
                if let battery, filled > from {
                    arc(from: from, to: min(to, filled))
                        .stroke(Self.batteryStyle(battery, charging: isCharging),
                                style: StrokeStyle(lineWidth: line, lineCap: .round))
                }
            }
            if let battery, let number {
                // Real text, which draws as bright as the other labels (a
                // filled shape came out dim on the glass), moved so the
                // digits' own box, not the line's, sits on the arc's line.
                let fix = Self.glyphOffset(String(battery), size: size * 0.3, glyphBox: number.boundingRect)
                Text(verbatim: "\(battery)")
                    .font(.system(size: size * 0.3, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.primary)
                    .fixedSize()
                    .position(x: size / 2 + fix.width, y: inset + fix.height)
            }
            Image(systemName: connection.systemImage ?? "wifi")
                .font(.system(size: size * 0.34, weight: .bold))
                .foregroundStyle(Color.primary)
                .offset(y: size * 0.02)
            dots(radius: radius, line: line)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(spoken))
    }

    /// From one angle to another, clockwise from the right as SwiftUI
    /// measures them.
    private func arc(from: Double, to: Double) -> some Shape {
        Circle()
            .inset(by: inset)
            .trim(from: 0, to: max(to - from, 0) / 360)
            .rotation(.degrees(from))
    }

    /// How far the digits' own box sits from the centre of their text
    /// frame, turned round: what moves the frame so the digits centre.
    static func glyphOffset(_ text: String, size: CGFloat, glyphBox: CGRect) -> CGSize {
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .bold)
        let width = NSAttributedString(string: text, attributes: [.font: font]).size().width
        // The text frame runs from the ascender down to the descender;
        // glyphBox is in the same top-down terms, from the baseline.
        let frameMidY = (font.ascender - font.descender) / 2
        let glyphMidY = font.ascender + glyphBox.midY
        return CGSize(width: width / 2 - glyphBox.midX, height: frameMidY - glyphMidY)
    }

    /// The digits as one path, laid out as text but filled as a shape, in
    /// SwiftUI's top-down coordinates.
    static func outline(of text: String, size: CGFloat) -> Path {
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .bold)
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
                // Glyphs are drawn y-up; SwiftUI is y-down.
                path.addPath(shape, transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: position.x, ty: -position.y))
            }
        }
        return Path(path)
    }

    private func dots(radius: CGFloat, line: CGFloat) -> some View {
        let dot = size * 0.09
        return ZStack {
            ForEach(0..<4, id: \.self) { index in
                // Spread round the bottom, at the arc's radius, left to right.
                let angle = Angle.degrees(90 + (1.5 - Double(index)) * 21)
                Circle()
                    .fill(index < (signal ?? 0) ? Color.primary : Color.primary.opacity(0.35))
                    .frame(width: dot, height: dot)
                    .offset(x: cos(angle.radians) * radius, y: sin(angle.radians) * radius)
            }
        }
    }

    var spoken: String {
        var parts: [String] = [connection.text]
        if let battery {
            parts.append(String(localized: "battery \(MenuBarIcon.batteryText(battery))")
                + (isCharging ? ", " + String(localized: "charging") : ""))
        }
        if let signal { parts.append(String(localized: "signal \(signal) of 4")) }
        return parts.joined(separator: ", ")
    }
}
