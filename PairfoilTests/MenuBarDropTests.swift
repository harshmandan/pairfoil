//
//  MenuBarDropTests.swift
//  PairfoilTests
//
//  Files dropped on the menu bar icon or an open menu: which phone takes
//  them, and when the drop is refused.
//

import AppKit
import Testing
@testable import Pairfoil

@MainActor
struct MenuBarDropTests {
    @Test func aConnectedPhoneTakesFiles() {
        let phone = DeviceViewModel.mockConnectedPhone()
        #expect(MenuBarDrop.target(phone) === phone)
        #expect(MenuBarDrop.target(nil) == nil)
    }

    @Test func aPhoneWithShareOffRefusesThem() {
        let phone = DeviceViewModel.mockConnectedPhone()
        phone.disabledPlugins = [.share]
        #expect(MenuBarDrop.target(phone) == nil)
    }

    @Test func aPhoneThatIsAwayRefusesThem() {
        #expect(MenuBarDrop.target(.mockOfflinePhone()) == nil)
    }

    @Test func onlyFilesAreRead() throws {
        // Its own pasteboard: the drag's and the person's are left alone.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let file = URL(fileURLWithPath: "/tmp/photo.jpg")
        let link = try #require(URL(string: "https://example.com"))
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL, link as NSURL])
        #expect(MenuBarDrop.files(on: pasteboard) == [file])
        pasteboard.clearContents()
        pasteboard.writeObjects([link as NSURL])
        #expect(MenuBarDrop.files(on: pasteboard).isEmpty)
    }
}
