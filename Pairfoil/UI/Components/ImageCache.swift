//
//  ImageCache.swift
//  Pairfoil
//
//  Pictures from the phone (contact photos, app glyphs, attachment previews,
//  album art) decoded once and downsampled to the size they're drawn at,
//  not decoded again on every redraw at full size.
//

import AppKit
import ImageIO

enum ImageCache {
    /// Bounded: album art alone is over a megabyte decoded, and the cache
    /// lives as long as the app.
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 300
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    /// The image in `data`, at most `maxPixels` on its longer side. `key`
    /// names the picture; by default its bytes do.
    static func image(_ data: Data, key: String? = nil, maxPixels: Int = 256) -> NSImage? {
        let cacheKey = "\(key ?? String(data.hashValue)):\(data.count):\(maxPixels)" as NSString
        if let cached = cache.object(forKey: cacheKey) { return cached }
        return decode(data, maxPixels: maxPixels, into: cacheKey)
    }

    /// The picture named `key`, decoded from `data` only the first time:
    /// for pictures that cost something to get at, such as base64 text.
    static func image(key: String, maxPixels: Int = 256, data: () -> Data?) -> NSImage? {
        let cacheKey = "named:\(key):\(maxPixels)" as NSString
        if let cached = cache.object(forKey: cacheKey) { return cached }
        guard let data = data() else { return nil }
        return decode(data, maxPixels: maxPixels, into: cacheKey)
    }

    /// Everything, as on unpair or when memory runs short.
    static func removeAll() { cache.removeAllObjects() }

    private static func decode(_ data: Data, maxPixels: Int, into cacheKey: NSString) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cgImage, size: .zero)
        cache.setObject(image, forKey: cacheKey, cost: cgImage.bytesPerRow * cgImage.height)
        return image
    }
}
