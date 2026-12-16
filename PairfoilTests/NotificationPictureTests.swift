import AppKit
import Testing
@testable import Pairfoil

struct NotificationPictureTests {
    /// A 32×32 picture: a filled circle, on a clear or a solid background.
    private func picture(clearBackground: Bool) throws -> Data {
        let side = 32
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        if !clearBackground {
            context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fillEllipse(in: CGRect(x: 4, y: 4, width: 24, height: 24))
        let image = try #require(context.makeImage())
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    /// An app icon on a clear background is inset like a glyph; a photo,
    /// such as a contact's, fills its square.
    @Test func tellsAnIconOnAClearBackgroundFromAPhoto() throws {
        #expect(NotificationImages.hasTransparency(try picture(clearBackground: true)))
        #expect(!NotificationImages.hasTransparency(try picture(clearBackground: false)))
        #expect(!NotificationImages.hasTransparency(Data("not a picture".utf8)))
    }
}
