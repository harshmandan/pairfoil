//
//  PhotoThumbnailer.swift
//  Pairfoil
//
//  Small pictures for the popover's strip, made from as little of the photo
//  as possible. A camera JPEG carries a ready-made thumbnail in its EXIF
//  block, within its first 64 KB, so reading that much instead of the
//  whole 3–8 MB photo is enough.
//

import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum PhotoThumbnailer {
    /// The longer side of a stored thumbnail, in pixels: the strip draws
    /// them at 72 points, twice that on a Retina screen, with some to spare.
    static let maxPixels = 320
    /// How much of a JPEG is read to find its thumbnail: EXIF must fit in
    /// one 64 KB segment, which comes before the picture itself.
    static let headLength = 64 * 1024
    /// A photo with no thumbnail of its own is fetched whole to make one, up
    /// to this size. Screenshots (PNG, no EXIF) are 0.3–3 MB and HEIC
    /// photos 2–4 MB; anything larger, such as a RAW file, gets a
    /// placeholder instead.
    static let maxWholeFileForThumbnail: Int64 = 8 * 1024 * 1024

    /// Whether the start of the photo is worth reading for a thumbnail.
    /// HEIC has one too, but its bytes sit wherever the container's item
    /// table says, often past the picture, so HEIC is fetched whole.
    static func mayHaveEmbeddedThumbnail(_ photo: PhonePhoto) -> Bool {
        ["jpg", "jpeg"].contains(photo.fileExtension)
    }

    /// The thumbnail embedded in the start of a photo, upright, or nil when
    /// the bytes hold none. Never decodes the photo itself: the bytes are
    /// usually cut off partway through it.
    static func embeddedThumbnail(in head: Data) -> CGImage? {
        if let exif = exifThumbnail(in: head),
           let image = decode(exif.jpeg, maxPixels: maxPixels) {
            return upright(image, exif.orientation)
        }
        // A layout the parser doesn't follow: ImageIO, told not to fall back
        // to the full image, answers only with an embedded thumbnail.
        guard let source = CGImageSourceCreateWithData(head as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
            kCGImageSourceCreateThumbnailFromImageAlways: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }

    /// A thumbnail of a whole photo on disk, upright. Read through ImageIO
    /// from the file, so a large photo isn't loaded into memory to shrink it.
    static func thumbnail(ofFileAt url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }

    /// A thumbnail as the JPEG kept in the cache. A video's length goes in
    /// its EXIF user comment, so it lives and dies with the thumbnail.
    static func jpegData(_ image: CGImage, videoDuration: Double? = nil) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.8]
        if let videoDuration {
            properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifUserComment: VideoDuration.tag(videoDuration)]
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// The video length written into a thumbnail by `jpegData`, if any.
    static func videoDuration(inThumbnail data: Data) -> Double? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] else { return nil }
        return VideoDuration.seconds(fromTag: exif[kCGImagePropertyExifUserComment] as? String)
    }

    // MARK: - EXIF

    /// The JPEG thumbnail in a JPEG's EXIF block (IFD1's
    /// JPEGInterchangeFormat), with the photo's orientation from IFD0,
    /// which the thumbnail shares. Parsed by hand: it needs only the APP1
    /// segment, wherever the bytes end.
    static func exifThumbnail(in data: Data) -> (jpeg: Data, orientation: CGImagePropertyOrientation)? {
        let bytes = [UInt8](data.prefix(headLength))
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
        var index = 2
        while index + 4 <= bytes.count {
            guard bytes[index] == 0xFF else { return nil }
            let marker = bytes[index + 1]
            if marker == 0xFF { index += 1; continue } // fill byte
            if marker == 0xDA || marker == 0xD9 { return nil } // image data starts: no EXIF
            let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            guard length >= 2 else { return nil }
            let start = index + 4, end = index + 2 + length
            if marker == 0xE1, end <= bytes.count, start + 6 <= end,
               bytes[start..<start + 6].elementsEqual([0x45, 0x78, 0x69, 0x66, 0x00, 0x00]) { // "Exif\0\0"
                return thumbnail(inTIFF: Array(bytes[(start + 6)..<end]))
            }
            index = end
        }
        return nil
    }

    private static func thumbnail(inTIFF tiff: [UInt8]) -> (jpeg: Data, orientation: CGImagePropertyOrientation)? {
        guard tiff.count >= 8 else { return nil }
        let little: Bool
        switch (tiff[0], tiff[1]) {
        case (0x49, 0x49): little = true
        case (0x4D, 0x4D): little = false
        default: return nil
        }
        func u16(_ at: Int) -> Int? {
            guard at >= 0, at + 2 <= tiff.count else { return nil }
            return little ? Int(tiff[at]) | Int(tiff[at + 1]) << 8 : Int(tiff[at]) << 8 | Int(tiff[at + 1])
        }
        func u32(_ at: Int) -> Int? {
            guard let a = u16(at), let b = u16(at + 2) else { return nil }
            return little ? a | b << 16 : a << 16 | b
        }
        /// The IFD's tags as tag → (type, value field offset), and the next IFD's offset.
        func readIFD(_ offset: Int) -> (tags: [Int: (type: Int, field: Int)], next: Int)? {
            guard let count = u16(offset), count < 1000 else { return nil }
            var tags: [Int: (type: Int, field: Int)] = [:]
            for entry in 0..<count {
                let at = offset + 2 + entry * 12
                guard let tag = u16(at), let type = u16(at + 2) else { return nil }
                tags[tag] = (type, at + 8)
            }
            return (tags, u32(offset + 2 + count * 12) ?? 0)
        }
        func value(_ entry: (type: Int, field: Int)?) -> Int? {
            guard let entry else { return nil }
            return entry.type == 3 ? u16(entry.field) : u32(entry.field) // SHORT or LONG
        }

        guard u16(2) == 42, let first = u32(4), let ifd0 = readIFD(first), ifd0.next > 0,
              let ifd1 = readIFD(ifd0.next),
              let offset = value(ifd1.tags[0x0201]), let length = value(ifd1.tags[0x0202]),
              // Two bytes at least: the JPEG marker read next.
              length >= 2, offset + length <= tiff.count,
              tiff[offset] == 0xFF, tiff[offset + 1] == 0xD8 else { return nil }
        let orientation = value(ifd0.tags[0x0112]).flatMap { CGImagePropertyOrientation(rawValue: UInt32($0)) } ?? .up
        return (Data(tiff[offset..<(offset + length)]), orientation)
    }

    private static func decode(_ data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }

    /// Costly to make, and safe to share between threads: kept for every
    /// turned thumbnail.
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// Turns the thumbnail the way the photo is shown: phones store photos
    /// as the sensor saw them and say in EXIF how to turn them.
    private static func upright(_ image: CGImage, _ orientation: CGImagePropertyOrientation) -> CGImage? {
        guard orientation != .up else { return image }
        let turned = CIImage(cgImage: image).oriented(orientation)
        return context.createCGImage(turned, from: turned.extent)
    }
}
