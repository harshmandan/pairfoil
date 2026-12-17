import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import UserNotifications

/// KDE Connect sends notification artwork (often a contact photo), not a
/// guaranteed application logo. Never reuse it by app name or package name.
final class NotificationImages {
    nonisolated static let maximumPayloadSize: Int64 = 1_048_576
    private let cache = NSCache<NSString, NSData>()
    private static let ioQueue = DispatchQueue(label: "com.harshmandan.pairfoil.notification-images", qos: .utility)
    /// Kept on disk as well: the phone sends a picture once and afterwards
    /// names it by hash, so without this every relaunch loses them all.
    /// One folder per device, so unpairing one deletes exactly its pictures.
    private let directory: URL?
    /// Where the app keeps them when nothing else is asked for.
    static var defaultDirectory: URL {
        // Tests run inside the app; they get a folder of their own, so
        // clearing the store there can't wipe the real one.
        let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        return isTesting
            ? FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilTests/Pairfoil/NotificationImages", isDirectory: true)
            : DeviceStorage.standard.notificationImagesRoot
    }
    nonisolated private static let diskLimit = 400

    init(directory: URL? = NotificationImages.defaultDirectory) {
        self.directory = directory
        cache.countLimit = 128
        cache.totalCostLimit = 8 * 1_048_576
        if let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Both are nonisolated: they only touch files, so they run here.
            Self.ioQueue.async {
                Self.removeUnsortedPictures(in: directory)
                Self.prune(directory)
            }
        }
    }

    func image(deviceId: String, hash: String?) -> Data? {
        guard let hash, !hash.isEmpty else { return nil }
        let key = key(deviceId: deviceId, hash: hash)
        if let cached = cache.object(forKey: key) as Data? { return cached }
        // At most 128 px square, already validated when it was stored.
        guard let url = fileURL(for: key, deviceId: deviceId), let data = try? Data(contentsOf: url) else { return nil }
        cache.setObject(data as NSData, forKey: key, cost: data.count)
        return data
    }

    private func deviceDirectory(_ deviceId: String) -> URL? {
        directory?.appendingPathComponent(DeviceStorage.folderName(for: deviceId), isDirectory: true)
    }

    private func fileURL(for key: NSString, deviceId: String) -> URL? {
        let digest = SHA256.hash(data: Data((key as String).utf8)).map { String(format: "%02x", $0) }.joined()
        return deviceDirectory(deviceId)?.appendingPathComponent(digest + ".png")
    }

    /// Pictures saved before they were kept per device sat in the root,
    /// named only by a hash, so nothing could say which phone sent them.
    /// They're a cache: the phone sends a picture again with a new
    /// notification that has none stored.
    nonisolated private static func removeUnsortedPictures(in directory: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for item in items where (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
            try? FileManager.default.removeItem(at: item)
        }
    }

    /// Drops the oldest pictures beyond the limit, across all devices.
    nonisolated private static func prune(_ directory: URL) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let files = folders.flatMap {
            (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        }
        guard files.count > diskLimit else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (url, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - diskLimit) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Validate and downsample before retaining any peer-supplied image. The
    /// hash is an opaque protocol cache key, not an authentication mechanism.
    @discardableResult
    func store(_ data: Data, deviceId: String, hash: String?) -> Data? {
        guard let png = Self.normalized(data) else { return nil }
        keep(png, deviceId: deviceId, hash: hash)
        return png
    }

    /// The decoding and re-encoding half of `store`. It touches nothing
    /// shared, so it can run off the main thread.
    nonisolated static func normalized(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= Self.maximumPayloadSize,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 128,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { return nil }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// Retains a picture that `normalized` produced.
    private var keptSincePrune = 0

    func keep(_ png: Data, deviceId: String, hash: String?) {
        if let hash, !hash.isEmpty {
            let key = key(deviceId: deviceId, hash: hash)
            cache.setObject(png as NSData, forKey: key, cost: png.count)
            if let url = fileURL(for: key, deviceId: deviceId) {
                // The cap is checked every so often too, not only at launch:
                // the app runs for weeks.
                keptSincePrune += 1
                let prunes = keptSincePrune >= 50
                if prunes { keptSincePrune = 0 }
                let directory = directory
                Self.ioQueue.async {
                    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? png.write(to: url, options: .atomic)
                    if prunes, let directory { Self.prune(directory) }
                }
            }
        }
    }

    /// Forgets every picture, in memory and on disk. Waits for the disk, so
    /// a picture can't be read back in the moment before it's deleted.
    func removeAll() {
        cache.removeAllObjects()
        Self.ioQueue.sync {
            guard let directory,
                  let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
            for file in files { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Forgets one device's pictures, as when it's unpaired. Waits for the
    /// disk, after any picture of it still being written, so none is left
    /// behind. The memory cache can't be searched by device, so all of it
    /// goes; other devices' pictures are read from disk again.
    func removeDevice(_ deviceId: String) {
        cache.removeAllObjects()
        guard let folder = deviceDirectory(deviceId) else { return }
        Self.ioQueue.sync { try? FileManager.default.removeItem(at: folder) }
    }

    /// Android's status-bar icon: one flat colour on transparency. The phone
    /// sends it when a notification has no picture of its own (Tailscale,
    /// Truecaller), and it needs drawing as a tinted symbol, not a photo.
    /// Whether a picture is an app's icon on a clear background rather than
    /// a photo. A photo, even a round one (a contact or a group, about 78%
    /// of its square), is mostly solid; an icon's shape covers much less.
    nonisolated static func isIconOnClearBackground(_ data: Data) -> Bool {
        // Asked from view bodies on every render; the answer for a picture
        // never changes, and finding it means decoding the picture.
        let key = "\(data.count):\(data.hashValue)" as NSString
        if let known = iconAnswers.object(forKey: key) { return known.boolValue }
        let answer = measureIconOnClearBackground(data)
        iconAnswers.setObject(NSNumber(value: answer), forKey: key)
        return answer
    }

    /// Safe to share across threads: NSCache locks itself.
    nonisolated(unsafe) private static let iconAnswers: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 500
        return cache
    }()

    private nonisolated static func measureIconOnClearBackground(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        let side = 16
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
        guard drawn else { return false }
        let solid = stride(from: 3, to: pixels.count, by: 4).filter { pixels[$0] > 128 }.count
        return Double(solid) / Double(side * side) < 0.6
    }

    nonisolated static func isGlyph(_ png: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
        let side = 32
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
        guard drawn else { return false }

        var transparent = 0
        var solid = 0
        var low = [255, 255, 255]
        var high = [0, 0, 0]
        for pixel in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = pixels[pixel + 3]
            if alpha < 16 {
                transparent += 1
            } else if alpha > 200 {
                // Edges are left out: antialiasing blends them with the background.
                solid += 1
                for channel in 0..<3 {
                    let value = Int(pixels[pixel + channel])
                    low[channel] = min(low[channel], value)
                    high[channel] = max(high[channel], value)
                }
            }
        }
        // A round contact photo has transparent corners too, but it has more
        // than one colour in it.
        guard solid > 0, transparent >= side * side / 4 else { return false }
        return (0..<3).allSatisfy { high[$0] - low[$0] <= 40 }
    }

    private func key(deviceId: String, hash: String) -> NSString {
        // Length-prefix the device ID so peer-controlled components cannot collide.
        "\(deviceId.utf8.count):\(deviceId)\(hash)" as NSString
    }

    /// UserNotifications may move the source file into its own store. Give it
    /// a fresh, disposable copy every time; never hand it a cache file.
    struct PreparedAttachment {
        let attachment: UNNotificationAttachment
        let sourceURL: URL

        nonisolated func removeSource() { try? FileManager.default.removeItem(at: sourceURL) }
    }

    /// An app's icon or glyph on a clear background, set on a rounded tile
    /// as the menu bar draws it, so a banner shows it at a proper size with
    /// an edge instead of a loose shape. A glyph (one colour, as Android's
    /// are) turns white on the tile; a coloured icon keeps its colours.
    /// The tile is a fixed dark grey: a banner's picture can't follow light
    /// and dark, and an app icon's tile reads well on both.
    nonisolated static func tiled(_ data: Data, isGlyph: Bool) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let icon = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let side = 128
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let tile = CGPath(roundedRect: bounds, cornerWidth: 30, cornerHeight: 30, transform: nil)
        context.addPath(tile)
        context.setFillColor(CGColor(red: 0.24, green: 0.24, blue: 0.26, alpha: 1))
        context.fillPath()

        // The icon in the middle 60%, keeping its shape.
        let room = CGFloat(side) * 0.6
        let scale = min(room / CGFloat(icon.width), room / CGFloat(icon.height))
        let size = CGSize(width: CGFloat(icon.width) * scale, height: CGFloat(icon.height) * scale)
        let rect = CGRect(x: (CGFloat(side) - size.width) / 2, y: (CGFloat(side) - size.height) / 2,
                          width: size.width, height: size.height)
        if isGlyph {
            context.saveGState()
            context.clip(to: rect, mask: icon)
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(rect)
            context.restoreGState()
        } else {
            context.draw(icon, in: rect)
        }
        guard let image = context.makeImage() else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }

    static func attachment(_ png: Data) -> PreparedAttachment? {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("pairfoil-notification-\(UUID().uuidString).png")
        do {
            try png.write(to: file, options: [.atomic, .completeFileProtection])
            let attachment = try UNNotificationAttachment(identifier: "android-notification-image", url: file, options: [
                UNNotificationAttachmentOptionsTypeHintKey: UTType.png.identifier,
                UNNotificationAttachmentOptionsThumbnailHiddenKey: false
            ])
            return PreparedAttachment(attachment: attachment, sourceURL: file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
    }
}

/// Only the current revision may finish a deferred alert. Late payloads can
/// update the list, but must never re-alert or resurrect a dismissed item.
struct NotificationImageTracker {
    struct Key: Hashable {
        let deviceId: String
        let notificationId: String
    }
    private struct Revision {
        let packetId: Int64
        let token: UUID
        let hash: String?
        var waiting: Bool
    }
    private var revisions: [Key: Revision] = [:]

    mutating func begin(_ key: Key, packetId: Int64, hash: String? = nil, waiting: Bool) -> UUID {
        let token = UUID()
        revisions[key] = Revision(packetId: packetId, token: token, hash: hash, waiting: waiting)
        return token
    }

    /// A repost that doesn't alert. An alert of the same notification that's
    /// still on its way, waiting for its picture or just being posted, stays
    /// due: the repost only changes what it will say.
    mutating func refresh(_ key: Key, packetId: Int64, hash: String? = nil) -> UUID {
        guard let current = revisions[key] else { return begin(key, packetId: packetId, hash: hash, waiting: false) }
        revisions[key] = Revision(packetId: packetId, token: current.token, hash: hash, waiting: current.waiting)
        return current.token
    }

    func token(for key: Key, packetId: Int64, hash: String? = nil) -> UUID? {
        guard let revision = revisions[key] else { return nil }
        // Android may send a hash-only update while the identical artwork is
        // still downloading for an earlier revision of this notification.
        guard revision.packetId == packetId || (hash?.isEmpty == false && revision.hash == hash) else { return nil }
        return revision.token
    }

    func currentToken(for key: Key) -> UUID? { revisions[key]?.token }

    mutating func takeWaiting(_ key: Key, token: UUID) -> Bool {
        guard let revision = revisions[key], revision.token == token, revision.waiting else { return false }
        revisions[key]?.waiting = false
        return true
    }

    mutating func remove(_ key: Key) { revisions.removeValue(forKey: key) }
    mutating func removeDevice(_ deviceId: String) {
        revisions = revisions.filter { $0.key.deviceId != deviceId }
    }
}
