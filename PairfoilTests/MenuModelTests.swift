//
//  MenuModelTests.swift
//  PairfoilTests
//
//  What both menu styles share: which phone they show, and what opening and
//  closing does.
//

import AppKit
import SwiftUI
import Testing
@testable import Pairfoil

@MainActor
struct MenuModelTests {
    /// Its own pasteboard, so the person's clipboard isn't read.
    private static func menu(_ appModel: PairfoilAppModel, pasteboard: NSPasteboard? = nil) -> MenuModel {
        MenuModel(appModel: appModel, pasteboard: pasteboard ?? .withUniqueName())
    }

    // MARK: - Phones

    @Test func aTabShowsItsPhoneAndAllShowsNone() {
        let menu = Self.menu(.mock())
        #expect(menu.showsTabs)
        #expect(menu.shownDevice == nil)
        // On All, a drop goes to the phone the window is on.
        #expect(menu.dropDevice?.id == "mock_phone")
        menu.tab = .phone("mock_tablet")
        #expect(menu.shownDevice?.id == "mock_tablet")
        #expect(menu.dropDevice?.id == "mock_tablet")
    }

    @Test func aPhoneThatLeavesGivesItsTabBackToAll() {
        let appModel = PairfoilAppModel.mock()
        let menu = Self.menu(appModel)
        menu.tab = .phone("mock_tablet")
        menu.leaveGoneTab()
        #expect(menu.tab == .phone("mock_tablet"))
        appModel.connectedDevices.removeAll { $0.id == "mock_tablet" }
        menu.leaveGoneTab()
        #expect(menu.tab == .all)
        // One phone left: no tabs, and it's the one shown.
        #expect(!menu.showsTabs)
        #expect(menu.shownDevice?.id == "mock_phone")
    }

    @Test func onlyTheAllTabsRowsCarryTheirPhonesChip() throws {
        let appModel = PairfoilAppModel.mock()
        let menu = Self.menu(appModel)
        let phone = try #require(appModel.connectedDevices.first)
        #expect(menu.allPhones.chip(for: phone.id)?.tint == menu.tint(for: phone))
        #expect(menu.scope(for: phone).chip(for: phone.id) == nil)
    }

    // MARK: - Opening and closing

    @Test func looksForPhonesOnlyOnceOpened() {
        let appModel = PairfoilAppModel.mockEmpty()
        let menu = Self.menu(appModel)
        #expect(!appModel.isLooking)
        menu.opened()
        #expect(appModel.isLooking)
    }

    @Test func doesNotLookWithAPhoneConnected() {
        let appModel = PairfoilAppModel.mock()
        Self.menu(appModel).opened()
        #expect(!appModel.isLooking)
    }

    @Test func readsTheClipboardAsItOpens() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("First line\nSecond", forType: .string)
        let menu = Self.menu(.mock(), pasteboard: pasteboard)
        #expect(menu.clipboardPreview == nil)
        menu.opened()
        #expect(menu.clipboardPreview == "First line")
        menu.closed()
        pasteboard.clearContents()
        menu.opened()
        #expect(menu.clipboardPreview == nil)
    }

    @Test func reopensOnTheStripNotTheEnlargedPhoto() {
        let menu = Self.menu(.mock())
        menu.opened()
        menu.enlargedPhoto = PhonePhoto(path: "/DCIM/a.jpg", size: 1, modified: .now)
        menu.closed()
        #expect(menu.enlargedPhoto == nil)
        #expect(!menu.isOpen)
    }

    /// The glass menu's window takes its height from the stack, which is
    /// laid out before the menu is ever shown.
    @Test func theGlassMenuIsMeasuredBeforeItsFirstOpening() {
        let state = GlassMenuState()
        let menu = Self.menu(.mock())
        let panel = GlassMenuPanel()
        let host = NSHostingView(rootView: GlassMenuRoot(menu: menu, state: state))
        host.sizingOptions = []
        panel.contentView = host
        panel.setContentSize(NSSize(width: GlassMenuRoot.width, height: state.maxHeight))
        host.layoutSubtreeIfNeeded()
        defer { panel.contentView = nil }
        let before = state.contentHeight
        #expect(before > 300)
        // Opening changes nothing about it.
        menu.opened()
        host.layoutSubtreeIfNeeded()
        #expect(state.contentHeight == before)
    }
}
