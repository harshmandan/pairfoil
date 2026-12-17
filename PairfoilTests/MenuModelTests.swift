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

    // MARK: - Messages and notifications

    private static func item(_ threadId: Int64, on phone: DeviceViewModel) throws -> MenuBarFeed.MessageItem {
        try #require(MenuBarFeed.messages(on: [phone]).first { $0.threadId == threadId })
    }

    @Test func aDismissedTextStaysOffUntilANewerOneComes() throws {
        let appModel = PairfoilAppModel.mock()
        let menu = Self.menu(appModel)
        let phone = try #require(appModel.connectedDevices.first)
        let scope = menu.scope(for: phone)
        func shows(_ id: String) -> Bool {
            menu.messages.content(of: scope, showsItems: true, hidesPreviews: false).items.contains { $0.id == id }
        }
        let text = try Self.item(104, on: phone)
        #expect(shows(text.id))
        menu.messages.dismiss(text, on: phone)
        #expect(!shows(text.id))
        // Still off at the next opening.
        menu.opened()
        #expect(!shows(text.id))
        let index = try #require(phone.smsThreads.firstIndex { $0.threadId == 104 })
        phone.smsThreads[index] = SMSConversation(threadId: 104, addresses: ["NORTHWIND"], messages: [
            SMSMessage(body: "Welcome back", addresses: ["NORTHWIND"], date: .now, type: 1, threadId: 104, read: false)
        ])
        #expect(shows(text.id))
    }

    @Test func anUnreadTextOffersItsCodeThenReplyThenMarkAsRead() throws {
        let appModel = PairfoilAppModel.mock()
        let messages = Self.menu(appModel).messages
        let phone = try #require(appModel.connectedDevices.first)
        let item = MenuBarFeed.MessageItem(deviceId: phone.id, source: .thread(101), title: "Alex", snippet: "Hi",
                                           date: .now, isUnread: true, code: "739104", photo: nil, isSenderID: false)
        #expect(messages.actions(for: item, on: phone).map(\.title)
                == [GlassCardAction.copy("739104").title, GlassCardAction.reply().title, String(localized: "Mark as Read")])
        // A business's sender ID takes no replies.
        let business = MenuBarFeed.MessageItem(deviceId: phone.id, source: .thread(101), title: "VM-HDFCBK", snippet: "Hi",
                                               date: .now, isUnread: false, code: nil, photo: nil, isSenderID: true)
        #expect(messages.actions(for: business, on: phone).isEmpty)
        #expect(messages.draft(for: business) == nil)
    }

    @Test func messagesTurnedOffLeaveOnlyTheUnreadCount() throws {
        let appModel = PairfoilAppModel.mock()
        let menu = Self.menu(appModel)
        let phone = try #require(appModel.connectedDevices.first)
        let content = menu.messages.content(of: menu.scope(for: phone), showsItems: false, hidesPreviews: false)
        #expect(content.items.isEmpty)
        #expect(content.unread == MenuBarFeed.unreadMessages(on: [phone]))
        #expect(content.isEmpty == (content.unread == 0))
    }

    @Test func openingStartsFoldedAndKeepsWhatWasTyped() throws {
        let appModel = PairfoilAppModel.mock()
        let menu = Self.menu(appModel)
        let phone = try #require(appModel.connectedDevices.first)
        let note = try #require(phone.notifications.first { $0.id == "n1" })
        menu.opened()
        menu.notifications.showAll()
        menu.notifications.openItem = note.id
        menu.notifications.draft(for: note).wrappedValue = "On my way"
        menu.messages.openItem = "a text"
        menu.closed()
        #expect(menu.messages.openItem == nil)
        #expect(menu.notifications.openItem == nil)
        #expect(!menu.notifications.showsAll)
        #expect(menu.notifications.draft(for: note).wrappedValue == "On my way")
        menu.notifications.send("On my way", to: note, on: phone)
        #expect(menu.notifications.draft(for: note).wrappedValue.isEmpty)
    }

    @Test func theRestOfTheNotificationsAreAClickAway() {
        let phone = DeviceViewModel.mockConnectedPhone()
        phone.notifications = (0..<5).map {
            PhoneNotification(id: "0|com.example|\($0)|tag|10", deviceId: phone.id, appName: "Example", title: "\($0)",
                              text: "Text", date: .now, replyId: nil, isDismissable: $0 == 0)
        }
        let appModel = PairfoilAppModel.mockEmpty()
        appModel.connectedDevices = [phone]
        let menu = Self.menu(appModel)
        var content = menu.notifications.content(of: menu.scope(for: phone), isPaused: false)
        #expect(content.shown.count == MenuBarFeed.rowsShown)
        #expect(content.moreTitle?.contains("2") == true)
        #expect(content.clearTitle != nil)
        menu.notifications.showAll()
        content = menu.notifications.content(of: menu.scope(for: phone), isPaused: false)
        #expect(content.shown.count == 5)
        #expect(content.moreTitle == nil)
    }

    // MARK: - Quick actions

    @Test func quickActionsFollowThePhonesPlugins() {
        let menu = Self.menu(.mock())
        let phone = DeviceViewModel.mockConnectedPhone()
        #expect(menu.quickActions(on: phone).map(\.id) == [.ring, .sendFiles, .clipboard, .pointer])
        phone.disabledPlugins = [.share, .remotecontrol]
        #expect(menu.quickActions(on: phone).map(\.id) == [.ring, .clipboard])
        #expect(menu.quickActions(on: .mockOfflinePhone()).isEmpty)
    }

    @Test func clipboardSaysWhatItWouldSend() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        let menu = Self.menu(.mock(), pasteboard: pasteboard)
        let phone = DeviceViewModel.mockConnectedPhone()
        func clipboard() throws -> MenuQuickAction {
            try #require(menu.quickActions(on: phone).first { $0.id == .clipboard })
        }
        menu.opened()
        #expect(try !clipboard().isEnabled)
        pasteboard.clearContents()
        pasteboard.setString("Gate 14", forType: .string)
        menu.opened()
        #expect(try clipboard().isEnabled)
        #expect(try clipboard().help.contains("Gate 14"))
    }

    @Test func ringingShowsForAWhile() async throws {
        let menu = Self.menu(.mock())
        let phone = DeviceViewModel.mockConnectedPhone()
        menu.ring(phone, showsFor: .milliseconds(50))
        #expect(menu.isRinging(phone))
        #expect(menu.quickActions(on: phone).first?.isOn == true)
        for _ in 0..<200 where menu.isRinging(phone) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!menu.isRinging(phone))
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
