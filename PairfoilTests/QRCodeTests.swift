import CoreGraphics
import Foundation
import Testing
@testable import Pairfoil

struct QRCodeTests {
    @Test func everyStoreLinkMakesACode() throws {
        for store in KDEConnectStore.allCases {
            let image = try #require(QRCode.image(for: store.url.absoluteString))
            // A QR code is square, with at least version 1's 21 modules.
            #expect(image.width == image.height)
            #expect(image.width >= 21)
        }
    }
}
