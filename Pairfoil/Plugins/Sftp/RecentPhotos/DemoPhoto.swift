//
//  DemoPhoto.swift
//  Pairfoil
//
//  Made-up photos for screenshots: a sky, a sun and a hill in colours that
//  change with the seed, so a grid of them reads as a camera roll.
//

#if DEBUG
import AppKit

enum DemoPhoto {
    static func jpeg(seed: Int, size: CGSize = CGSize(width: 300, height: 300)) -> Data {
        let image = NSImage(size: size, flipped: false) { rect in
            let hue = CGFloat((seed * 37) % 100) / 100
            let sky = NSGradient(colors: [
                NSColor(hue: hue, saturation: 0.45, brightness: 0.95, alpha: 1),
                NSColor(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.6, brightness: 0.75, alpha: 1),
            ])
            sky?.draw(in: rect, angle: -90)
            NSColor(hue: (hue + 0.15).truncatingRemainder(dividingBy: 1), saturation: 0.3, brightness: 1, alpha: 0.9).setFill()
            let sun = CGFloat(40 + (seed * 13) % 50)
            NSBezierPath(ovalIn: CGRect(x: CGFloat((seed * 53) % 200) + 20, y: rect.height * 0.55, width: sun, height: sun)).fill()
            NSColor(hue: (hue + 0.35).truncatingRemainder(dividingBy: 1), saturation: 0.5, brightness: 0.45, alpha: 1).setFill()
            let hill = NSBezierPath()
            hill.move(to: CGPoint(x: 0, y: 0))
            hill.line(to: CGPoint(x: 0, y: rect.height * 0.35))
            hill.curve(to: CGPoint(x: rect.width, y: rect.height * 0.3),
                       controlPoint1: CGPoint(x: rect.width * 0.3, y: rect.height * 0.55),
                       controlPoint2: CGPoint(x: rect.width * 0.6, y: rect.height * 0.15))
            hill.line(to: CGPoint(x: rect.width, y: 0))
            hill.close()
            hill.fill()
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return Data() }
        return data
    }
}
#endif
