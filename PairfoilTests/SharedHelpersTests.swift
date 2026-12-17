//
//  SharedHelpersTests.swift
//  PairfoilTests
//

import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Pairfoil

struct SubprocessTests {
    @Test func returnsBothOutputsAndTheStatus() throws {
        let result = try #require(Subprocess.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"]))
        #expect(result.status == 3)
        #expect(result.text == "out\n")
        #expect(result.errorText == "err\n")
    }

    /// More than a pipe holds, on both: neither may stall the tool.
    @Test func readsMoreThanAPipeHolds() throws {
        let script = "head -c 300000 /dev/zero >&2; head -c 300000 /dev/zero"
        let result = try #require(Subprocess.run("/bin/sh", ["-c", script], timeout: 20))
        #expect(result.output.count == 300_000)
        #expect(result.errors.count == 300_000)
    }

    @Test func givesUpOnAToolThatHangs() {
        let started = Date()
        #expect(Subprocess.run("/bin/sleep", ["30"], timeout: 0.3) == nil)
        #expect(Date().timeIntervalSince(started) < 10)
    }

    @Test func aToolThatIsntThereIsNil() {
        #expect(Subprocess.run("/nowhere/tool", []) == nil)
    }
}

struct ContentKeyTests {
    /// Same start and length, as two JPEGs from one app have.
    @Test func differsForPicturesThatBeginAlike() {
        let start = Data(repeating: 7, count: 4000)
        #expect((start + [1]).contentKey != (start + [2]).contentKey)
        #expect((start + [1]).contentKey == (start + [1]).contentKey)
    }
}

struct ImageScalerTests {
    private func picture(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        return try #require(ImageScaler.encoded(image, as: .png))
    }

    @Test func shrinksToTheLongerSideAndNeverEnlarges() throws {
        let large = try #require(ImageScaler.scaled(picture(width: 400, height: 200), maxPixels: 100))
        #expect((large.width, large.height) == (100, 50))
        let small = try #require(ImageScaler.scaled(picture(width: 40, height: 20), maxPixels: 100))
        #expect((small.width, small.height) == (40, 20))
        #expect(ImageScaler.scaled(Data("no picture".utf8), maxPixels: 100) == nil)
    }

    @Test func pixelsAreRedGreenBlueAlpha() throws {
        let image = try #require(ImageScaler.scaled(picture(width: 16, height: 16), maxPixels: 16))
        #expect(ImageScaler.pixels(of: image, side: 4)?.prefix(4) == [255, 0, 0, 255])
    }
}
