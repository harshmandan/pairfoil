//
//  PhoneIntentsTests.swift
//  PairfoilTests
//
//  The decisions behind the Shortcuts actions: which phone, and whether an
//  SMS is fit to send.
//

import Foundation
import Testing
@testable import Pairfoil

struct PhoneChoiceTests {
    typealias Candidate = PhoneChoice.Candidate

    private let pixel = Candidate(id: "pixel", name: "Pixel", isConnected: true, lastSeen: nil)
    private let galaxy = Candidate(id: "galaxy", name: "Galaxy", isConnected: true, lastSeen: nil)
    private let oldPhone = Candidate(id: "old", name: "Old Phone", isConnected: false, lastSeen: Date(timeIntervalSince1970: 100))
    private let tablet = Candidate(id: "tablet", name: "Tablet", isConnected: false, lastSeen: Date(timeIntervalSince1970: 500))
    private let neverSeen = Candidate(id: "never", name: "Never", isConnected: false, lastSeen: nil)

    @Test func theOnlyPhoneIsTheDefaultEvenWhenAway() {
        #expect(PhoneChoice.defaultDevice(among: [oldPhone], preferred: nil) == oldPhone)
        #expect(PhoneChoice.defaultDevice(among: [pixel], preferred: "elsewhere") == pixel)
    }

    @Test func aConnectedPhoneBeatsOnesSeenRecently() {
        #expect(PhoneChoice.defaultDevice(among: [tablet, pixel, oldPhone], preferred: nil) == pixel)
    }

    @Test func thePhoneTheWindowPointsAtWinsAmongConnected() {
        #expect(PhoneChoice.defaultDevice(among: [pixel, galaxy], preferred: "pixel") == pixel)
        // A preferred phone that isn't connected doesn't beat one that is.
        #expect(PhoneChoice.defaultDevice(among: [oldPhone, galaxy], preferred: "old") == galaxy)
    }

    @Test func twoConnectedWithoutPreferencePickByNameSoItsStable() {
        #expect(PhoneChoice.defaultDevice(among: [pixel, galaxy], preferred: nil) == galaxy)
        #expect(PhoneChoice.defaultDevice(among: [galaxy, pixel], preferred: nil) == galaxy)
    }

    @Test func noneConnectedPicksTheMostRecentlySeen() {
        #expect(PhoneChoice.defaultDevice(among: [oldPhone, neverSeen, tablet], preferred: nil) == tablet)
        #expect(PhoneChoice.defaultDevice(among: [neverSeen, oldPhone], preferred: nil) == oldPhone)
    }

    @Test func nothingPairedHasNoDefault() {
        #expect(PhoneChoice.defaultDevice(among: [], preferred: "pixel") == nil)
        #expect(throws: PhoneIntentError.noPairedPhone) {
            try PhoneChoice.resolve(requested: nil, among: [], preferred: nil)
        }
    }

    @Test func aNamedPhoneIsUsedEvenIfAnotherIsConnected() throws {
        let chosen = try PhoneChoice.resolve(requested: "old", among: [pixel, oldPhone], preferred: "pixel")
        #expect(chosen == oldPhone)
    }

    /// What the service said is what Shortcuts shows.
    @Test func aRefusalIsThrownInItsOwnWords() throws {
        try PhoneIntentError.check(nil)
        let refusal = ShareRefusal.pluginOff(plugin: "Find My Phone", name: "Pixel")
        #expect(throws: PhoneIntentError.refused(refusal)) { try PhoneIntentError.check(refusal) }
        let words = String(localized: PhoneIntentError.refused(refusal).localizedStringResource)
        #expect(words.contains(refusal.title) && words.contains(refusal.message))
    }

    @Test func aNamedPhoneThatWasUnpairedIsAnErrorNotAnotherPhone() {
        #expect(throws: PhoneIntentError.phoneNotPaired) {
            try PhoneChoice.resolve(requested: "gone", among: [pixel], preferred: nil)
        }
    }

    @Test func noPhoneNamedFallsBackToTheDefault() throws {
        #expect(try PhoneChoice.resolve(requested: nil, among: [oldPhone, pixel], preferred: nil) == pixel)
    }
}

@MainActor
struct SMSIntentValidationTests {
    private let dualSIM = [
        PhoneSIM(id: 3, number: 1, networkType: "5G"),
        PhoneSIM(id: 7, number: 2, networkType: "4G"),
    ]

    @Test(arguments: [
        ("+44 7700 900123", "+447700900123"),
        ("(555) 010-9999", "5550109999"),
        ("  0612.34.56.78 ", "0612345678"),
        ("911", "911"),
        ("12345", "12345"),
    ])
    func formattingIsDroppedFromNumbers(raw: String, expected: String) throws {
        let sms = try SMSIntentValidation.validate(number: raw, message: "Hi", simNumber: nil, sims: [])
        #expect(sms.address == expected)
        #expect(sms.subId == nil)
    }

    @Test(arguments: ["", "  ", "12", "Mum", "+44 77OO 900123", "44+7700", "123456789012345678901"])
    func implausibleNumbersAreRefused(raw: String) {
        #expect(throws: PhoneIntentError.invalidNumber) {
            try SMSIntentValidation.validate(number: raw, message: "Hi", simNumber: nil, sims: [])
        }
    }

    @Test(arguments: ["", " ", "\n\t"])
    func blankMessagesAreRefused(text: String) {
        #expect(throws: PhoneIntentError.emptyMessage) {
            try SMSIntentValidation.validate(number: "5550100", message: text, simNumber: nil, sims: [])
        }
    }

    @Test func theMessageIsSentAsWritten() throws {
        let sms = try SMSIntentValidation.validate(number: "5550100", message: "  On my way\n", simNumber: nil, sims: [])
        #expect(sms.text == "  On my way\n")
    }

    @Test func aSIMNumberBecomesItsSubscriptionId() throws {
        let second = try SMSIntentValidation.validate(number: "5550100", message: "Hi", simNumber: 2, sims: dualSIM)
        #expect(second.subId == 7)
        let first = try SMSIntentValidation.validate(number: "5550100", message: "Hi", simNumber: 1, sims: dualSIM)
        #expect(first.subId == 3)
    }

    @Test func aSIMThePhoneDoesntHaveIsRefused() {
        #expect(throws: PhoneIntentError.noSuchSIM(3, available: 2)) {
            try SMSIntentValidation.validate(number: "5550100", message: "Hi", simNumber: 3, sims: dualSIM)
        }
        #expect(throws: PhoneIntentError.noSuchSIM(2, available: 0)) {
            try SMSIntentValidation.validate(number: "5550100", message: "Hi", simNumber: 2, sims: [])
        }
    }

    /// Before its connectivity report the phone lists no SIMs; SIM 1 is
    /// what it would use anyway, so that still goes, letting the phone pick.
    @Test func simOneIsFineBeforeThePhoneListsItsSIMs() throws {
        let sms = try SMSIntentValidation.validate(number: "5550100", message: "Hi", simNumber: 1, sims: [])
        #expect(sms.subId == nil)
    }
}

struct StagedFilesTests {
    @Test func onlyOldSendsAreRemoved() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pairfoil-staged-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("send/0", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("a.txt"))
        StagedFiles.removeOld(in: root)
        #expect(FileManager.default.fileExists(atPath: folder.path))
        StagedFiles.removeOld(in: root, now: .now.addingTimeInterval(StagedFiles.lifetime + 60))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}

struct SharedTextTests {
    @Test(arguments: [
        "https://kde.org/",
        "  http://example.com/a?b=c  ",
        "HTTPS://Example.com",
    ])
    func aLinkOnItsOwnOpensOnThePhone(text: String) {
        #expect(SharedText.link(in: text) != nil)
    }

    @Test(arguments: [
        "see https://kde.org/",
        "https://kde.org/ is nice",
        "kde.org",
        "ftp://example.com/file",
        "mailto:someone@example.com",
        "https://",
        "Just some text",
    ])
    func anythingElseIsSentAsText(text: String) {
        #expect(SharedText.link(in: text) == nil)
    }
}
