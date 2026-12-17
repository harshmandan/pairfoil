//
//  GlassMenuTests.swift
//  PairfoilTests
//
//  The glass menu: where its window goes under the icon, which actions a
//  card offers, and what its × clears on the phone.
//

import AppKit
import Foundation
import Testing
@testable import Pairfoil

@MainActor
struct GlassMenuTests {
    private static let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)

    // MARK: - Placement

    @Test func centresOnTheIcon() {
        let frame = GlassMenuLayout.frame(iconMidX: 756, visibleFrame: Self.screen, height: 600, width: 448, halo: 44)
        #expect(frame.midX == 756)
        #expect(frame.maxY == Self.screen.maxY)
        #expect(frame.height == 600)
    }

    @Test func movesInNearTheRightEdge() {
        let frame = GlassMenuLayout.frame(iconMidX: 1490, visibleFrame: Self.screen, height: 600, width: 448, halo: 44)
        // The stack, not its halo, keeps clear of the edge.
        #expect(frame.maxX - 44 == Self.screen.maxX - GlassMenuLayout.screenMargin)
    }

    @Test func movesInNearTheLeftEdge() {
        let frame = GlassMenuLayout.frame(iconMidX: 20, visibleFrame: Self.screen, height: 600, width: 448, halo: 44)
        #expect(frame.minX + 44 == Self.screen.minX + GlassMenuLayout.screenMargin)
    }

    @Test func neverTallerThanTheScreen() {
        let frame = GlassMenuLayout.frame(iconMidX: 756, visibleFrame: Self.screen, height: 3000, width: 448, halo: 44)
        #expect(frame.height == Self.screen.height)
        #expect(frame.minY == Self.screen.minY)
    }

    @Test func followsASecondScreen() {
        let second = CGRect(x: 1512, y: 200, width: 1920, height: 1050)
        let frame = GlassMenuLayout.frame(iconMidX: 2000, visibleFrame: second, height: 500, width: 448, halo: 44)
        #expect(frame.midX == 2000)
        #expect(frame.maxY == second.maxY)
    }

    @Test func staysUnderAMenuBarThatHidesItself() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let area = GlassMenuLayout.area(visibleFrame: screen, screenFrame: screen, barHeight: 33)
        #expect(area == CGRect(x: 0, y: 0, width: 1512, height: 949))
        // With the Dock at the bottom, only the top moves.
        let overDock = CGRect(x: 0, y: 70, width: 1512, height: 912)
        #expect(GlassMenuLayout.area(visibleFrame: overDock, screenFrame: screen, barHeight: 33)
                == CGRect(x: 0, y: 70, width: 1512, height: 879))
    }

    @Test func aMenuBarThatStaysIsLeftToTheVisibleFrame() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 949)
        #expect(GlassMenuLayout.area(visibleFrame: visible, screenFrame: screen, barHeight: 37) == visible)
    }

    // MARK: - Closing

    @Test func anotherAppInFrontClosesTheMenu() {
        #expect(GlassMenuLayout.closes(forActivated: 2, policy: .regular, own: 1))
    }

    @Test func itsOwnPanelsAndSystemAlertsDoNot() {
        #expect(!GlassMenuLayout.closes(forActivated: 1, policy: .regular, own: 1))
        #expect(!GlassMenuLayout.closes(forActivated: 2, policy: .accessory, own: 1))
        #expect(!GlassMenuLayout.closes(forActivated: 2, policy: .prohibited, own: 1))
    }

    // MARK: - Arrow keys

    @Test func arrowKeysWalkTheRowsAndWrap() {
        let rows = ["header", "transfer-a", "transfer-b"]
        #expect(PopoverFocus.popover.moved(by: 1, in: rows) == .row("header"))
        #expect(PopoverFocus.popover.moved(by: -1, in: rows) == .row("transfer-b"))
        #expect(PopoverFocus.row("transfer-a").moved(by: 1, in: rows) == .row("transfer-b"))
        #expect(PopoverFocus.row("transfer-b").moved(by: 1, in: rows) == .row("header"))
        #expect(PopoverFocus.popover.moved(by: 1, in: []) == nil)
    }

    // MARK: - Actions

    private static func note(code: String? = nil, replyId: String? = nil, actions: [String] = []) -> PhoneNotification {
        PhoneNotification(id: "0|com.whatsapp|1|tag|10", deviceId: "pixel", appName: "WhatsApp", title: "Alex",
                          text: "Hi", date: .now, replyId: replyId, isDismissable: true, code: code, actions: actions)
    }

    @Test func codeComesFirstThenReplyThenThePhonesButtons() {
        let titles = GlassMenuFeed.actions(for: Self.note(code: "739104", replyId: "r", actions: ["Mark as read"])) { _ in }
            .map(\.title)
        #expect(titles == ["Copy 739104", "Reply", "Mark as read"])
    }

    @Test func aPhoneButtonRunsWithItsTitle() {
        var performed: [String] = []
        let actions = GlassMenuFeed.actions(for: Self.note(actions: ["Mute"])) { performed.append($0) }
        if case .perform(let run) = actions.first?.kind { run() }
        #expect(performed == ["Mute"])
    }

    @Test func replyOpensTheFieldAndNothingElse() {
        var opened = false, copied = false
        GlassCardAction.reply().run(reply: { opened = true }, copied: { copied = true })
        #expect(opened && !copied)
    }

    @Test func noButtonsWhenThePhoneOffersNone() {
        #expect(GlassMenuFeed.actions(for: Self.note()) { _ in }.isEmpty)
    }

    // MARK: - Avatars

    @Test func aChatWithoutAPhotoGetsInitials() {
        guard case .contact = GlassMenuFeed.avatar(for: Self.note(replyId: "r"), glyph: nil, picture: nil) else {
            Issue.record("expected a contact avatar")
            return
        }
    }

    @Test func anAppNotificationGetsTheAppsIcon() {
        guard case .app = GlassMenuFeed.avatar(for: Self.note(), glyph: nil, picture: nil) else {
            Issue.record("expected the app's icon")
            return
        }
    }

    // MARK: - Dismiss

    @Test func aConversationsCrossClearsItsTextOnThePhone() {
        let phone = DeviceViewModel.mockConnectedPhone()
        let item = MenuBarFeed.messages(on: [phone]).first { $0.threadId == 104 }
        #expect(item != nil)
        let notes = item.map { GlassMenuFeed.textNotifications(for: $0, on: phone) } ?? []
        #expect(notes.map(\.id) == ["n0"])
    }

    @Test func aConversationWithNoNotificationHasNothingToClear() {
        let phone = DeviceViewModel.mockConnectedPhone()
        let item = MenuBarFeed.messages(on: [phone]).first { $0.threadId == 102 }
        #expect(item != nil)
        #expect(item.map { GlassMenuFeed.textNotifications(for: $0, on: phone) }?.isEmpty == true)
    }

    @Test(arguments: [("AX-BSELTD-S", true), ("VM-HDFCBK", true), ("JD-ICICIT-T", true),
                      ("Mom", false), ("+918952815902", false), ("AMAZON", false), ("Alex Rivera", false)])
    func findsSenderIDs(name: String, expected: Bool) {
        #expect(DeviceViewModel.looksLikeSenderID(name) == expected)
    }

    @Test func aBlankSecondLineGetsAThirdLine() {
        #expect(GlassNotificationCard.previewLines("Offers on NOW!\n\nShop again") == 3)
        #expect(GlassNotificationCard.previewLines("One\nTwo\nThree") == 2)
        #expect(GlassNotificationCard.previewLines("Just one line") == 2)
        #expect(GlassNotificationCard.previewLines("Ends with a gap\n\n") == 2)
    }
}

/// One decision for what an empty notifications list shows, in both menus
/// and the window.
struct NotificationListStateTests {
    @Test func notificationsWinOverEverything() {
        #expect(NotificationListState.of(count: 2, isLoading: true, isPaused: true) == .list)
    }

    @Test func loadingComesBeforeEmptyAndPaused() {
        #expect(NotificationListState.of(count: 0, isLoading: true, isPaused: false) == .loading)
        #expect(NotificationListState.of(count: 0, isLoading: true, isPaused: true) == .loading)
    }

    @Test func pausedOrEmptyWhenNothingIsComing() {
        #expect(NotificationListState.of(count: 0, isLoading: false, isPaused: true) == .paused)
        #expect(NotificationListState.of(count: 0, isLoading: false, isPaused: false) == .empty)
    }
}
