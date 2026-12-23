import AppKit
import Testing
@testable import Pairfoil

/// Where the call card slides in from and out to.
@MainActor
struct CallCardSlideTests {
    private let screen = NSRect(x: 0, y: 0, width: 1500, height: 900)
    private let card = NSRect(x: 1115, y: 755, width: 400, height: 130)

    @Test func startsPastTheRightEdge() {
        let start = CallCard.offEdge(card, screen: screen, others: [])
        #expect(start.minX == screen.maxX)
        #expect(start.minY == card.minY)
        #expect(start.size == card.size)
    }

    @Test func staysOffADisplayOnTheRight() {
        let right = NSRect(x: 1500, y: 0, width: 1920, height: 1080)
        #expect(CallCard.offEdge(card, screen: screen, others: [right]).minX == card.minX + 40)
    }

    @Test func aDisplayOnTheLeftChangesNothing() {
        let left = NSRect(x: -1920, y: 0, width: 1920, height: 1080)
        #expect(CallCard.offEdge(card, screen: screen, others: [left]).minX == screen.maxX)
    }
}
