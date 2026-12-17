//
//  BannerPictureLimitTests.swift
//  PairfoilTests
//

import Foundation
import Testing
@testable import Pairfoil

struct BannerPictureLimitTests {
    @Test func aSlowPictureDoesNotHoldTheBannerBack() async {
        let started = ContinuousClock.now
        // Ignores being cancelled, as Quick Look does.
        let late = await ReceivedFilePreview.first(within: .milliseconds(100), discarding: { (_: Int) in }) {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + 8) { continuation.resume(returning: 1) }
            }
        }
        #expect(late == nil)
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(await ReceivedFilePreview.first(within: .seconds(10), discarding: { (_: Int) in }, of: { 2 }) == 2)
    }
}
