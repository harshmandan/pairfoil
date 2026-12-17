//
//  ImageScaler.swift
//  Pairfoil
//
//  Shrinks and encodes pictures through ImageIO, which reads only what the
//  smaller size needs. Nothing here is tied to a thread: large pictures go
//  through it off the main one.
//

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum ImageScaler {
    /// The picture at most `maxPixels` on its longer side, never enlarged.
    /// `upright` turns it the way its EXIF orientation says.
    static func scaled(_ data: Data, maxPixels: Int, upright: Bool = true) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { scaled($0, maxPixels: maxPixels, upright: upright) }
    }

    /// The same from a file, which isn't loaded whole.
    static func scaled(_ file: URL, maxPixels: Int) -> CGImage? {
        CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { scaled($0, maxPixels: maxPixels) }
    }

    static func scaled(_ source: CGImageSource, maxPixels: Int, upright: Bool = true) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: upright,
        ] as CFDictionary)
    }

    /// The picture as a file of `type`. `quality` (0 to 1) is for types that
    /// lose some, such as JPEG; `properties` adds metadata.
    static func encoded(_ image: CGImage, as type: UTType, quality: Double? = nil, properties: [CFString: Any] = [:]) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        var properties = properties
        if let quality { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// The picture drawn `side` pixels square, as red, green, blue and alpha
    /// bytes, for judging what kind of picture it is.
    static func pixels(of image: CGImage, side: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn ? pixels : nil
    }
}
