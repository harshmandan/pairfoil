//
//  NotificationDeduperTests.swift
//  PairfoilTests
//
//  The same notification under two IDs makes one banner (KDE bug 529902).
//

import Foundation
import Testing
@testable import Pairfoil

struct NotificationDeduperTests {
    private let start = Date(timeIntervalSince1970: 2_000_000)

    private func item(_ id: String, app: String = "com.example.chat", title: String = "Alex",
                      text: String = "On my way", device: String = "pixel") -> PhoneNotification {
        PhoneNotification(id: "0|\(app)|\(id)|null|10001", deviceId: device, appName: "Chat", title: title, text: text,
                          date: start, replyId: nil, isDismissable: true)
    }

    @Test func firstOneAlerts() {
        var deduper = NotificationDeduper()
        #expect(deduper.handle(item("1"), previous: nil, listed: [], silent: false, now: start) == .list(alerts: true))
    }

    @Test func copyOfOneOnScreenIsHidden() {
        var deduper = NotificationDeduper()
        let first = item("1")
        _ = deduper.handle(first, previous: nil, listed: [], silent: false, now: start)
        let copy = item("2")
        // Even long after, while the first is still listed.
        #expect(deduper.handle(copy, previous: nil, listed: [first], silent: false, now: start.addingTimeInterval(60)) == .hide)
        #expect(deduper.isHidden(id: copy.id, deviceId: "pixel"))
        // Silent copies (the resync after connecting) too.
        #expect(deduper.handle(item("3"), previous: nil, listed: [first], silent: true, now: start) == .hide)
    }

    /// The app cancelled it and posted it again under a new ID.
    @Test func repostWithinTheWindowIsListedQuietly() {
        var deduper = NotificationDeduper()
        _ = deduper.handle(item("1"), previous: nil, listed: [], silent: false, now: start)
        #expect(deduper.handle(item("2"), previous: nil, listed: [], silent: false, now: start.addingTimeInterval(2))
                == .list(alerts: false))
    }

    @Test func sameWordsAfterTheWindowAlertAgain() {
        var deduper = NotificationDeduper()
        _ = deduper.handle(item("1"), previous: nil, listed: [], silent: false, now: start)
        let later = start.addingTimeInterval(NotificationDeduper.window + 1)
        #expect(deduper.handle(item("2"), previous: nil, listed: [], silent: false, now: later) == .list(alerts: true))
    }

    @Test func differentWordsAppOrDeviceAlert() {
        var deduper = NotificationDeduper()
        let first = item("1")
        _ = deduper.handle(first, previous: nil, listed: [], silent: false, now: start)
        #expect(deduper.handle(item("2", text: "Running late"), previous: nil, listed: [first], silent: false, now: start)
                == .list(alerts: true))
        #expect(deduper.handle(item("3", title: "Sam"), previous: nil, listed: [first], silent: false, now: start)
                == .list(alerts: true))
        #expect(deduper.handle(item("4", app: "com.example.other"), previous: nil, listed: [first], silent: false, now: start)
                == .list(alerts: true))
        #expect(deduper.handle(item("1", device: "tablet"), previous: nil, listed: [], silent: false, now: start)
                == .list(alerts: true))
    }

    /// A silent update (a download's progress) still updates.
    @Test func updatesStillWork() {
        var deduper = NotificationDeduper()
        let first = item("1", text: "10%")
        _ = deduper.handle(first, previous: nil, listed: [], silent: false, now: start)
        let progress = item("1", text: "20%")
        #expect(deduper.handle(progress, previous: first, listed: [first], silent: true, now: start) == .list(alerts: false))
        // An update the phone wants to alert, with new words, does.
        let done = item("1", text: "Done")
        #expect(deduper.handle(done, previous: progress, listed: [progress], silent: false, now: start.addingTimeInterval(1))
                == .list(alerts: true))
        // The same words again don't.
        #expect(deduper.handle(done, previous: done, listed: [done], silent: false, now: start.addingTimeInterval(9))
                == .list(alerts: false))
    }

    /// One already listed that now reads like another stays listed.
    @Test func listedUpdateIsNeverHidden() {
        var deduper = NotificationDeduper()
        let a = item("1"), b = item("2", text: "Typing…")
        let bNow = item("2")
        #expect(deduper.handle(bNow, previous: b, listed: [a, b], silent: false, now: start) == .list(alerts: false))
    }

    @Test func hiddenCopyTakesOverWhenTheFirstGoes() {
        var deduper = NotificationDeduper()
        let first = item("1"), copy = item("2")
        _ = deduper.handle(first, previous: nil, listed: [], silent: false, now: start)
        _ = deduper.handle(copy, previous: nil, listed: [first], silent: false, now: start)
        #expect(deduper.removed(id: first.id, deviceId: "pixel", listedItem: first)?.id == copy.id)
        #expect(!deduper.isHidden(id: copy.id, deviceId: "pixel"))
    }

    @Test func cancelledCopyIsForgotten() {
        var deduper = NotificationDeduper()
        let first = item("1"), copy = item("2")
        _ = deduper.handle(copy, previous: nil, listed: [first], silent: false, now: start)
        #expect(deduper.removed(id: copy.id, deviceId: "pixel", listedItem: nil) == nil)
        #expect(deduper.removed(id: first.id, deviceId: "pixel", listedItem: first) == nil)
    }

    @Test func dismissingTakesTheCopiesWithIt() {
        var deduper = NotificationDeduper()
        let first = item("1")
        _ = deduper.handle(item("2"), previous: nil, listed: [first], silent: false, now: start)
        _ = deduper.handle(item("3", text: "Other"), previous: nil, listed: [first, item("4", text: "Other")], silent: false, now: start)
        #expect(deduper.takeCopies(of: first) == [item("2").id])
        #expect(deduper.removed(id: first.id, deviceId: "pixel", listedItem: first) == nil)
    }

    /// The one it copied changed its words, so the copy says something of its own.
    @Test func aCopyIsListedOnceNothingListedSaysTheSame() {
        var deduper = NotificationDeduper()
        let first = item("1"), updated = item("1", text: "Here now")
        for id in ["2", "3"] { _ = deduper.handle(item(id), previous: nil, listed: [first], silent: false, now: start) }
        #expect(deduper.hasCopies(of: first))
        #expect(!deduper.hasCopies(of: updated))
        #expect(deduper.takeStrays(deviceId: "pixel", listed: [first]).isEmpty)

        let strays = deduper.takeStrays(deviceId: "pixel", listed: [updated])
        #expect(strays.map(\.id) == [item("3").id])
        // The other is a copy of that one now.
        #expect(deduper.isHidden(id: item("2").id, deviceId: "pixel"))
        #expect(deduper.takeStrays(deviceId: "pixel", listed: [updated] + strays).isEmpty)
    }

    /// An app that posts everything twice: the copy follows the update.
    @Test func aCopyUpdatedWithItsOriginalStaysHidden() {
        var deduper = NotificationDeduper()
        let first = item("1"), updated = item("1", text: "2 new")
        _ = deduper.handle(item("2"), previous: nil, listed: [first], silent: false, now: start)
        _ = deduper.handle(updated, previous: first, listed: [first], silent: false, now: start)
        #expect(deduper.handle(item("2", text: "2 new"), previous: nil, listed: [updated], silent: false, now: start) == .hide)
        #expect(deduper.takeStrays(deviceId: "pixel", listed: [updated]).isEmpty)
    }

    @Test func forgettingADeviceClearsIt() {
        var deduper = NotificationDeduper()
        let first = item("1")
        _ = deduper.handle(first, previous: nil, listed: [], silent: false, now: start)
        _ = deduper.handle(item("2"), previous: nil, listed: [first], silent: false, now: start)
        deduper.removeDevice("pixel")
        #expect(!deduper.isHidden(id: item("2").id, deviceId: "pixel"))
        #expect(deduper.handle(item("5"), previous: nil, listed: [], silent: false, now: start) == .list(alerts: true))
    }

    @Test func whitespaceDoesntMakeItDifferent() {
        #expect(NotificationDeduper.fingerprint(of: item("1", text: "On my way ")) == NotificationDeduper.fingerprint(of: item("2")))
    }
}
