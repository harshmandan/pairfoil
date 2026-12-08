//
//  ServicesProviderTests.swift
//  PairfoilTests
//
//  "Send to Phone with Pairfoil" from the Services menu: what it reads off
//  the pasteboard, and which phone it goes to.
//

import AppKit
import Testing
@testable import Pairfoil

@MainActor
struct ServicesProviderTests {
    /// A private pasteboard, so the tests never touch the person's clipboard.
    private func withPasteboard(_ body: (NSPasteboard) throws -> Void) rethrows {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try body(pasteboard)
    }

    @Test func readsSelectedFiles() {
        withPasteboard { pasteboard in
            let a = URL(fileURLWithPath: "/tmp/a.jpg"), b = URL(fileURLWithPath: "/tmp/b.pdf")
            pasteboard.writeObjects([a as NSURL, b as NSURL])
            #expect(ServicesProvider.payload(from: pasteboard) == .files([a, b]))
        }
    }

    @Test func filesWinOverTheirNamesAsText() {
        withPasteboard { pasteboard in
            let file = URL(fileURLWithPath: "/tmp/report.pdf")
            let item = NSPasteboardItem()
            item.setString(file.absoluteString, forType: .fileURL)
            item.setString("report.pdf", forType: .string)
            pasteboard.writeObjects([item])
            #expect(ServicesProvider.payload(from: pasteboard) == .files([file]))
        }
    }

    @Test func readsSelectedText() {
        withPasteboard { pasteboard in
            pasteboard.setString("Meet at 8, gate B", forType: .string)
            #expect(ServicesProvider.payload(from: pasteboard) == .text("Meet at 8, gate B"))
        }
    }

    @Test func aWebLinkGoesAsText() {
        withPasteboard { pasteboard in
            pasteboard.setString("https://example.com/a", forType: .string)
            #expect(ServicesProvider.payload(from: pasteboard) == .text("https://example.com/a"))
        }
    }

    @Test func blankTextIsNothing() {
        withPasteboard { pasteboard in
            pasteboard.setString("  \n ", forType: .string)
            #expect(ServicesProvider.payload(from: pasteboard) == nil)
        }
        withPasteboard { pasteboard in
            #expect(ServicesProvider.payload(from: pasteboard) == nil)
        }
    }

    @Test func picksThePhone() {
        #expect(ServicesProvider.target(connected: [], selected: "a") == .noneConnected)
        #expect(ServicesProvider.target(connected: ["a"], selected: nil) == .device("a"))
        // The only one, even if another (offline) phone is picked.
        #expect(ServicesProvider.target(connected: ["a"], selected: "b") == .device("a"))
        #expect(ServicesProvider.target(connected: ["a", "b"], selected: "b") == .device("b"))
        #expect(ServicesProvider.target(connected: ["a", "b"], selected: "c") == .ask(["a", "b"]))
        #expect(ServicesProvider.target(connected: ["a", "b"], selected: nil) == .ask(["a", "b"]))
    }
}
