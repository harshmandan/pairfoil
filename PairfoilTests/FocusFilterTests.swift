//
//  FocusFilterTests.swift
//  PairfoilTests
//
//  Which mirrored notifications get a banner under a Focus.
//

import Foundation
import Testing
@testable import Pairfoil

struct FocusFilterTests {
    private func defaults() -> UserDefaults {
        let name = "FocusFilterTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func notification(package: String?, appName: String) -> PhoneNotification {
        let id = package.map { "0|\($0)|12|null|10345" } ?? "opaque-id"
        return PhoneNotification(id: id, deviceId: "phone", appName: appName, title: "Title", text: "Text",
                                 date: .now, replyId: nil, isDismissable: true)
    }

    @Test func withNoFocusEverythingShows() {
        let defaults = defaults()
        #expect(FocusNotificationFilter.mode(in: defaults) == .all)
        #expect(FocusNotificationFilter.allowsBanner(for: notification(package: "com.instagram.android", appName: "Instagram"), defaults: defaults))
    }

    @Test(arguments: [
        ("com.google.android.apps.messaging", "Messages", true),
        ("com.samsung.android.messaging", "Messages", true),
        ("com.google.android.dialer", "Phone", true),
        ("com.samsung.android.incallui", "Call", true),
        ("com.whatsapp", "WhatsApp", false),
        ("org.thoughtcrime.securesms", "Signal", false),
        // The package decides, not a look-alike name.
        ("com.example.fake", "Messages", false),
    ])
    func callsAndTextsLetsOnlyThoseThrough(package: String, appName: String, expected: Bool) {
        #expect(FocusNotificationFilter.allowsBanner(packageName: package, appName: appName, mode: .callsAndTexts) == expected)
    }

    @Test(arguments: [("Messages", true), (" phone ", true), ("WhatsApp", false), ("Gmail", false)])
    func withoutAPackageTheAppNameDecides(appName: String, expected: Bool) {
        #expect(FocusNotificationFilter.allowsBanner(packageName: nil, appName: appName, mode: .callsAndTexts) == expected)
    }

    @Test func showNoneHoldsBackEvenCallsAndTexts() {
        #expect(!FocusNotificationFilter.allowsBanner(packageName: "com.google.android.apps.messaging", appName: "Messages", mode: .none))
        #expect(!FocusNotificationFilter.allowsBanner(packageName: nil, appName: "Anything", mode: .none))
    }

    @Test func theFilterFollowsWhatTheFocusSet() {
        let defaults = defaults()
        let chat = notification(package: "com.whatsapp", appName: "WhatsApp")
        let text = notification(package: "com.google.android.apps.messaging", appName: "Messages")

        FocusNotificationFilter.setMode(.callsAndTexts, in: defaults)
        #expect(!FocusNotificationFilter.allowsBanner(for: chat, defaults: defaults))
        #expect(FocusNotificationFilter.allowsBanner(for: text, defaults: defaults))

        FocusNotificationFilter.setMode(.none, in: defaults)
        #expect(!FocusNotificationFilter.allowsBanner(for: text, defaults: defaults))

        // The Focus ending sends the default, Show All, which clears it.
        FocusNotificationFilter.setMode(.all, in: defaults)
        #expect(defaults.object(forKey: FocusNotificationFilter.modeKey) == nil)
        #expect(FocusNotificationFilter.allowsBanner(for: chat, defaults: defaults))
    }

    @Test func anUnknownStoredValueMeansShowAll() {
        let defaults = defaults()
        defaults.set("somethingNew", forKey: FocusNotificationFilter.modeKey)
        #expect(FocusNotificationFilter.mode(in: defaults) == .all)
    }
}
