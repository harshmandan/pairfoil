//
//  NotificationFilterTests.swift
//  PairfoilTests
//
//  Word filters for phone notifications: what they catch, what they
//  don't, and how they're kept per device.
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
struct NotificationFilterTests {
    private func freshDefaults() -> UserDefaults {
        let name = "pairfoil-filter-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func item(package: String = "com.shop.app", app: String = "Shop", title: String = "Hello",
                      text: String = "", device: String = "pixel") -> PhoneNotification {
        PhoneNotification(id: "0|\(package)|7|null|10001", deviceId: device, appName: app, title: title, text: text,
                          date: Date(), replyId: nil, isDismissable: true)
    }

    // MARK: - Matching

    @Test(arguments: [
        ("sale", "Big SALE today", true),
        ("SALE", "big sale today", true),
        // Accents either side.
        ("cafe", "Your Café order is ready", true),
        ("café", "your cafe order", true),
        ("Über", "uber eats", true),
        // Full-width letters, as some phones send them.
        ("sale", "ｓａｌｅ ends soon", true),
        ("sale", "Nothing to see", false),
        // A phrase, not separate words; extra spaces and line breaks don't matter.
        ("flash sale", "FLASH SALE now", true),
        ("flash sale", "Flash  sale", true),
        ("flash sale", "Flash\nsale", true),
        ("flash sale", "sale on flash drives", false),
    ])
    func matchesIgnoringCaseAndAccents(phrase: String, title: String, expected: Bool) {
        let rule = NotificationFilterRule(phrase: phrase)
        #expect(rule.matches(item(title: title)) == expected)
    }

    @Test func matchesTheTextAsWellAsTheTitle() {
        let rule = NotificationFilterRule(phrase: "promo")
        #expect(rule.matches(item(title: "Shop", text: "New PROMO code inside")))
        #expect(!rule.matches(item(title: "Shop", text: "Your parcel shipped")))
    }

    @Test func surroundingSpacesInThePhraseDontCount() {
        #expect(NotificationFilterRule(phrase: "  sale \n").matches(item(title: "sale")))
    }

    @Test(arguments: ["", "   ", "\n\t"])
    func anEmptyRuleCatchesNothing(phrase: String) {
        let rule = NotificationFilterRule(phrase: phrase)
        #expect(!rule.isUsable)
        #expect(!rule.matches(item(title: "anything", text: "at all")))
        #expect(!rule.matches(item(title: "", text: "")))
    }

    @Test func aRuleForOneAppLeavesOtherAppsAlone() {
        let rule = NotificationFilterRule(phrase: "sale", appKey: "com.shop.app", appName: "Shop")
        #expect(rule.matches(item(package: "com.shop.app", app: "Shop", title: "Sale!")))
        #expect(!rule.matches(item(package: "com.whatsapp", app: "WhatsApp", title: "Sale!")))
        // The package decides, not a look-alike name.
        #expect(!rule.matches(item(package: "com.fake.shop", app: "Shop", title: "Sale!")))
    }

    @Test func aRuleForAnyAppCatchesEveryApp() {
        let rule = NotificationFilterRule(phrase: "sale")
        #expect(rule.matches(item(package: "com.shop.app", title: "sale")))
        #expect(rule.matches(item(package: "com.whatsapp", app: "WhatsApp", title: "sale")))
    }

    @Test func noRulesCatchNothing() {
        let rules: [NotificationFilterRule] = []
        #expect(rules.firstMatch(for: item(title: "sale")) == nil)
    }

    @Test func suggestedPhraseIsTheTitleOrTheTextsFirstLine() {
        #expect(NotificationFilterRule.suggestedPhrase(for: item(title: "  Flash sale ", text: "x")) == "Flash sale")
        #expect(NotificationFilterRule.suggestedPhrase(for: item(title: "", text: "Backup done\nmore")) == "Backup done")
        // A title that's only the app's name says nothing.
        #expect(NotificationFilterRule.suggestedPhrase(for: item(app: "Shop", title: "Shop", text: "Order shipped")) == "Order shipped")
    }

    // MARK: - Stored per device

    @Test func filtersApplyOnlyToTheirDevice() {
        let preferences = NotificationPreferences(defaults: freshDefaults())
        preferences.addFilter(NotificationFilterRule(phrase: "sale"), deviceId: "pixel")
        #expect(preferences.isFiltered(item(title: "Sale", device: "pixel")))
        #expect(!preferences.isFiltered(item(title: "Sale", device: "tablet")))
        #expect(!preferences.isFiltered(item(title: "Hello", device: "pixel")))
    }

    @Test func emptyAndRepeatedRulesAreNotAdded() {
        let preferences = NotificationPreferences(defaults: freshDefaults())
        #expect(!preferences.addFilter(NotificationFilterRule(phrase: "  "), deviceId: "pixel"))
        #expect(preferences.addFilter(NotificationFilterRule(phrase: "Sale"), deviceId: "pixel"))
        #expect(!preferences.addFilter(NotificationFilterRule(phrase: " sale "), deviceId: "pixel"))
        // The same words for one app is a different rule.
        #expect(preferences.addFilter(NotificationFilterRule(phrase: "sale", appKey: "com.shop.app"), deviceId: "pixel"))
        #expect(preferences.filters["pixel"]?.map(\.phrase) == ["Sale", "sale"])
    }

    @Test func filtersSurviveARestartAndCanBeRemoved() throws {
        let defaults = freshDefaults()
        let rule = NotificationFilterRule(phrase: "sale", appKey: "com.shop.app", appName: "Shop")
        NotificationPreferences(defaults: defaults).addFilter(rule, deviceId: "pixel")

        let reloaded = NotificationPreferences(defaults: defaults)
        let stored = try #require(reloaded.filters["pixel"]?.first)
        #expect(stored == rule)
        reloaded.removeFilter(id: stored.id, deviceId: "pixel")
        #expect(reloaded.filters["pixel"] == nil)
        #expect(NotificationPreferences(defaults: defaults).filters.isEmpty)
    }

    @Test func forgettingADeviceDropsItsFilters() {
        let preferences = NotificationPreferences(defaults: freshDefaults())
        preferences.addFilter(NotificationFilterRule(phrase: "sale"), deviceId: "pixel")
        preferences.addFilter(NotificationFilterRule(phrase: "sale"), deviceId: "tablet")
        preferences.forget(deviceId: "pixel")
        #expect(preferences.filters["pixel"] == nil)
        #expect(preferences.filters["tablet"]?.count == 1)
    }
}
