import AppKit
import Testing
@testable import Pairfoil

struct NotificationPictureTests {
    /// A 32×32 picture: a filled circle `diameter` wide, on a clear or a
    /// solid background.
    private func picture(clearBackground: Bool, diameter: CGFloat = 20) throws -> Data {
        let side = 32
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        if !clearBackground {
            context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fillEllipse(in: CGRect(x: (32 - diameter) / 2, y: (32 - diameter) / 2, width: diameter, height: diameter))
        let image = try #require(context.makeImage())
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    /// An app icon on a clear background is inset like a glyph; a photo,
    /// square or round (a contact's or a group's), fills its square.
    @Test func tellsAnIconOnAClearBackgroundFromAPhoto() throws {
        #expect(NotificationImages.isIconOnClearBackground(try picture(clearBackground: true)))
        #expect(!NotificationImages.isIconOnClearBackground(try picture(clearBackground: false)))
        #expect(!NotificationImages.isIconOnClearBackground(try picture(clearBackground: true, diameter: 32)))
        #expect(!NotificationImages.isIconOnClearBackground(Data("not a picture".utf8)))
    }

    private func notification(image: Data?) -> PhoneNotification {
        PhoneNotification(id: "0|com.google.android.deskclock|1|tag|10", deviceId: "pixel", appName: "Clock",
                          title: "Upcoming alarm", text: "Wed 8:15 PM", date: .now,
                          replyId: nil, isDismissable: true, imageData: image)
    }

    /// The app's glyph first; failing that, the notification's own picture
    /// rather than an initial; a glyph-shaped picture is drawn as a glyph.
    @MainActor @Test func picksTheGlyphThenTheNotificationsPicture() throws {
        let device = DeviceViewModel(id: "pixel", name: "Pixel")
        let photo = try picture(clearBackground: false)
        let glyph = try picture(clearBackground: true)

        let withPhoto = device.icon(for: notification(image: photo))
        #expect(withPhoto.glyph == nil)
        #expect(withPhoto.picture == photo)

        let withGlyph = device.icon(for: notification(image: glyph))
        #expect(withGlyph.glyph == glyph)
        #expect(withGlyph.picture == nil)

        device.appGlyphs["com.google.android.deskclock"] = glyph
        let known = device.icon(for: notification(image: photo))
        #expect(known.glyph == glyph)
        #expect(known.picture == nil)
    }

    /// A banner's icon is set on a square tile at a fixed size, its corners
    /// clear, so it shows at a proper size with an edge.
    @Test func setsAnIconOnATile() throws {
        let tiled = try #require(NotificationImages.tiled(try picture(clearBackground: true), isGlyph: true))
        let source = try #require(CGImageSourceCreateWithData(tiled as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 128 && image.height == 128)
        // Rounded: the corner is clear, the middle of the edge isn't.
        #expect(NotificationImages.isIconOnClearBackground(tiled) == false)
        if let dir = ProcessInfo.processInfo.environment["PAIRFOIL_SNAPSHOT_DIR"] {
            try tiled.write(to: URL(fileURLWithPath: dir).appendingPathComponent("banner-tile.png"))
        }
    }
}
