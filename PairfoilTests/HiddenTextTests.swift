//
//  HiddenTextTests.swift
//  PairfoilTests
//
//  Letting KDE Connect read notifications Android hides, against a stand-in
//  phone: what's run, what's checked, and what the person is told.
//

import Foundation
import Testing
@testable import Pairfoil

/// One phone on adb that keeps the setting, or refuses it.
private nonisolated final class FakeADBPhone: ADBCommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [String] = []
    private var modes = [HiddenTextAccess.notifications: "ignore"]
    var devices = "List of devices attached\nABC123  device usb:1-1 product:caiman model:Pixel_9_Pro device:caiman\n"
    /// Printed in place of making the change.
    var refusal: String?
    var ignoresChange = false
    /// Android 17, which hides texts with a code too.
    var hidesTexts: Bool {
        get { lock.withLock { modes[HiddenTextAccess.texts] != nil } }
        set { lock.withLock { modes[HiddenTextAccess.texts] = newValue ? "ignore" : nil } }
    }
    var hangs = false

    var ran: [String] { lock.withLock { commands } }

    func run(_ arguments: [String], stdin: FileHandle?, stdout: FileHandle?,
             started: @escaping @Sendable (_ stop: @escaping @Sendable () -> Void) -> Void) async throws -> ADBOutput {
        func answer(_ text: String, status: Int32 = 0) -> ADBOutput {
            ADBOutput(status: status, stdout: Data(text.utf8), stderr: "")
        }
        if arguments.first == "devices" { return answer(devices) }
        if hangs {
            await withCheckedContinuation { continuation in started { continuation.resume() } }
            return answer("", status: 15)
        }
        #expect(Array(arguments.prefix(3)) == ["-s", "ABC123", "shell"])
        let command = arguments[3]
        lock.withLock { commands.append(command) }
        guard command.hasPrefix("cmd appops") else { return answer("") }
        let words = command.split(separator: " ").map(String.init)
        let operation = words[6]
        guard let mode = lock.withLock({ modes[operation] }) else {
            return answer("Error: Unknown operation string: \(operation)\n", status: 255)
        }
        if words[2] == "get" { return answer("\(operation): \(mode); time=+1m2s ago\n") }
        if let refusal { return answer(refusal, status: 255) }
        if !ignoresChange { lock.withLock { modes[operation] = words[7] == "allow" ? "allow" : "ignore" } }
        return answer("")
    }
}

@MainActor
@Suite struct HiddenTextTests {
    @Test func readsAdbsListOfPhones() {
        let phones = HiddenTextAccess.parsePhones("""
        * daemon started successfully
        List of devices attached
        ABC123         device usb:1-1 product:caiman model:Pixel_9_Pro device:caiman transport_id:1
        XYZ            unauthorized usb:1-2 transport_id:2
        10.0.0.2:5555  offline transport_id:3

        """)
        #expect(phones.map(\.serial) == ["ABC123", "XYZ", "10.0.0.2:5555"])
        #expect(phones[0].name == "Pixel 9 Pro")
        #expect(phones.map(\.state) == [.ready, .needsApproval, .offline])
        // The one that's ready goes first, unless another was chosen.
        #expect(HiddenTextFixer.pick(from: phones.reversed(), chosen: nil)?.serial == "ABC123")
        #expect(HiddenTextFixer.pick(from: phones, chosen: "XYZ")?.serial == "XYZ")
    }

    @Test func runsWhatKDEDocuments() {
        #expect(HiddenTextAccess.setCommand(HiddenTextAccess.notifications, allowed: true)
            == "cmd appops set --user 0 org.kde.kdeconnect_tp RECEIVE_SENSITIVE_NOTIFICATIONS allow")
        #expect(HiddenTextAccess.stopCommand == "am force-stop org.kde.kdeconnect_tp")
    }

    @Test func turnsItOnThenRestartsAndReopensKDEConnect() async throws {
        let phone = FakeADBPhone()
        try await HiddenTextAccess(runner: phone).setAllowed(true, on: "ABC123")
        // Android 15 and 16 have no setting for texts, and that's fine.
        #expect(phone.ran == [HiddenTextAccess.setCommand(HiddenTextAccess.notifications, allowed: true),
                              HiddenTextAccess.checkCommand(HiddenTextAccess.notifications),
                              HiddenTextAccess.checkCommand(HiddenTextAccess.texts),
                              HiddenTextAccess.stopCommand, HiddenTextAccess.openCommand])
    }

    /// Android 17 keeps texts with a code from Messages by a second setting.
    @Test func allowsTextsWithCodesToo() async throws {
        let phone = FakeADBPhone(), access = HiddenTextAccess(runner: phone)
        try await access.setAllowed(true, on: "ABC123")
        // Set up before texts were hidden: it isn't all allowed any more.
        phone.hidesTexts = true
        #expect(try await !access.isAllowed(on: "ABC123"))
        try await access.setAllowed(true, on: "ABC123")
        #expect(phone.ran.contains("cmd appops set --user 0 org.kde.kdeconnect_tp READ_OTP_SMS allow"))
        #expect(try await access.isAllowed(on: "ABC123"))
        try await access.setAllowed(false, on: "ABC123")
        #expect(phone.ran.contains(HiddenTextAccess.setCommand(HiddenTextAccess.texts, allowed: false)))
        #expect(try await !access.isAllowed(on: "ABC123"))
    }

    @Test func turnsItOffAgain() async throws {
        let access = HiddenTextAccess(runner: FakeADBPhone())
        try await access.setAllowed(true, on: "ABC123")
        #expect(try await access.isAllowed(on: "ABC123"))
        try await access.setAllowed(false, on: "ABC123")
        #expect(try await !access.isAllowed(on: "ABC123"))
    }

    /// Nothing is restarted, and it isn't called done, when it didn't work.
    @Test func saysWhenThePhoneDidntKeepIt() async {
        let phone = FakeADBPhone()
        phone.ignoresChange = true
        await #expect(throws: HiddenTextError.notKept) {
            try await HiddenTextAccess(runner: phone).setAllowed(true, on: "ABC123")
        }
        #expect(!phone.ran.contains(HiddenTextAccess.stopCommand))
    }

    @Test func turnsAdbsWordsIntoSomethingToDo() {
        #expect(HiddenTextError.reading("java.lang.SecurityException: uid 2000 does not have android.permission.MANAGE_APP_OPS_MODES.") == .blockedByPhone)
        #expect(HiddenTextError.reading("Error: Unknown operation string: RECEIVE_SENSITIVE_NOTIFICATIONS") == .notSupported)
        #expect(HiddenTextError.reading("Error: No UID for org.kde.kdeconnect_tp in user 0") == .kdeConnectMissing)
        #expect(HiddenTextError.reading("adb: device 'ABC123' not found") == .disconnected)
        #expect(HiddenTextError.reading("something else\n") == .failed("something else"))
    }

    @Test func stopsWaitingForAPhoneThatDoesntAnswer() async {
        let phone = FakeADBPhone()
        phone.hangs = true
        await #expect(throws: HiddenTextError.timedOut) {
            _ = try await HiddenTextAccess(runner: phone, timeout: .milliseconds(20)).isAllowed(on: "ABC123")
        }
    }

    // MARK: - The steps

    private func fixer(_ phone: FakeADBPhone, hasADB: Bool = true, usb: AndroidUSB.Phone? = nil,
                       learned: @escaping (HiddenTextAccess.Phone, Bool) -> Void = { _, _ in }) -> HiddenTextFixer {
        HiddenTextFixer(access: HiddenTextAccess(runner: phone), isADBInstalled: { hasADB }, pluggedIn: { usb }, learned: learned)
    }

    /// Plugged in with USB debugging off, adb lists nothing at all.
    @Test func tellsDebuggingOffFromNotPluggedIn() async {
        let phone = FakeADBPhone()
        phone.devices = "List of devices attached\n"
        #expect(await stage(fixer(phone)) == .needsPhone)
        #expect(await stage(fixer(phone, usb: .init(name: "Pixel 9 Pro", hasDebugging: false))) == .needsDebugging(name: "Pixel 9 Pro"))
    }

    /// Debugging just turned on: adb gets a moment before it's a problem.
    @Test func asksToReconnectOnlyWhenAdbKeepsGettingNoAnswer() async {
        let phone = FakeADBPhone()
        phone.devices = "List of devices attached\n"
        let fixer = fixer(phone, usb: .init(name: "Pixel 9 Pro", hasDebugging: true))
        #expect(await stage(fixer) == .checking)
        #expect(await stage(fixer) == .checking)
        #expect(await stage(fixer) == .needsReconnect(name: "Pixel 9 Pro"))
    }

    @Test func knowsAnAndroidPhoneOnUSB() {
        typealias Interface = AndroidUSB.Interface
        let mtp = Interface(name: "MTP", number: (6, 1, 1)), adb = Interface(name: "ADB Interface", number: (0xFF, 0x42, 1))
        #expect(AndroidUSB.phone(product: "Pixel 9 Pro", interfaces: [mtp]) == .init(name: "Pixel 9 Pro", hasDebugging: false))
        #expect(AndroidUSB.phone(product: "SAMSUNG_Android", interfaces: [mtp, adb]) == .init(name: "SAMSUNG Android", hasDebugging: true))
        // An iPhone and a disk.
        #expect(AndroidUSB.phone(product: "iPhone", interfaces: [Interface(name: "PTP", number: (6, 1, 1))]) == nil)
        #expect(AndroidUSB.phone(product: "Disk", interfaces: [Interface(name: "", number: (8, 6, 80))]) == nil)
    }

    @Test func findsAdbInTheDownloadedFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilADB-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let tools = root.appendingPathComponent("platform-tools")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        #expect(ADBTransport.executable(in: root) == nil)
        let adb = tools.appendingPathComponent("adb")
        #expect(FileManager.default.createFile(atPath: adb.path, contents: Data(), attributes: [.posixPermissions: 0o755]))
        for picked in [root, tools, adb] { #expect(ADBTransport.executable(in: picked) == adb.path) }
    }

    @Test func searchesForThePhonesOwnSteps() {
        #expect(HiddenTextSetupView.search(for: "Pixel 9 Pro")?.absoluteString
            == "https://www.google.com/search?q=turn%20on%20USB%20debugging%20Pixel%209%20Pro")
    }

    @Test func followsThePhoneAsItsConnected() async {
        let phone = FakeADBPhone()
        let connected = phone.devices
        #expect(await stage(fixer(phone, hasADB: false)) == .needsADB)

        var learned: [Bool] = []
        let fixer = fixer(phone) { learned.append($1) }
        phone.devices = "List of devices attached\n"
        #expect(await stage(fixer) == .needsPhone)
        phone.devices = "ABC123 unauthorized usb:1-1\n"
        guard case .needsApproval = await stage(fixer) else { Issue.record("expected needsApproval"); return }
        phone.devices = connected
        guard case .ready(let found, isAllowed: false) = await stage(fixer) else { Issue.record("expected ready"); return }
        #expect(found.name == "Pixel 9 Pro")
        // Looking never changes anything.
        #expect(phone.ran == [HiddenTextAccess.checkCommand(HiddenTextAccess.notifications)])

        await fixer.change(to: true)
        #expect(fixer.stage == .done(found, isAllowed: true))
        #expect(learned == [false, true])
        // The result stays up while the page goes on looking.
        #expect(await stage(fixer) == .done(found, isAllowed: true))
    }

    @Test func saysWhyThePhoneRefused() async {
        let phone = FakeADBPhone()
        phone.refusal = "java.lang.SecurityException: uid 2000 does not have android.permission.MANAGE_APP_OPS_MODES."
        let fixer = fixer(phone)
        await fixer.look()
        await fixer.change(to: true)
        guard case .failed(_, let message) = fixer.stage else { Issue.record("expected failed"); return }
        #expect(message == HiddenTextError.blockedByPhone.localizedDescription)
    }

    private func stage(_ fixer: HiddenTextFixer) async -> HiddenTextFixer.Stage {
        await fixer.look()
        return fixer.stage
    }

    // MARK: - Where it's offered

    private static func note(isRedacted: Bool, app: String = "Bank") -> PhoneNotification {
        var note = PhoneNotification(id: "h", deviceId: "d", appName: app, title: "Northwind",
                                     text: isRedacted ? "Sensitive notification content hidden" : "Hello", date: .now,
                                     replyId: nil, isDismissable: true)
        note.isRedacted = isRedacted
        return note
    }

    private func preferences() throws -> (NotificationPreferences, UserDefaults, String) {
        let suite = "PairfoilTests.HiddenText.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (NotificationPreferences(defaults: defaults), defaults, suite)
    }

    /// Closed, it comes back with the next hidden notification, but not
    /// with old ones the phone sends again when it reconnects.
    @Test func aClosedWarningComesBackForANewOne() throws {
        let (preferences, defaults, suite) = try preferences()
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(preferences.showsHiddenTextWarning("a"))
        preferences.dismissHiddenTextWarning("a")
        preferences.noteHiddenNotification("a", isNew: false)
        #expect(!preferences.showsHiddenTextWarning("a"))
        preferences.noteHiddenNotification("a", isNew: true)
        #expect(preferences.showsHiddenTextWarning("a"))
    }

    @Test func dontShowAgainLastsUntilTurnedBackOnOrUnpaired() throws {
        let (preferences, defaults, suite) = try preferences()
        defer { defaults.removePersistentDomain(forName: suite) }
        preferences.setWarnsOfHiddenText(false, deviceId: "a")
        preferences.noteHiddenNotification("a", isNew: true)
        let reopened = NotificationPreferences(defaults: defaults)
        #expect(!reopened.showsHiddenTextWarning("a"))
        #expect(reopened.showsHiddenTextWarning("b"))
        #expect(reopened.hiddenText["a"]?.isAllowed == false)
        reopened.forget(deviceId: "a")
        #expect(NotificationPreferences(defaults: defaults).hiddenText["a"] == nil)
    }

    @Test func settingsFollowsOnlyTheSamePhone() {
        let pixel = HiddenTextAccess.Phone(serial: "s", name: "Pixel 9 Pro")
        #expect(HiddenTextAccess.isSamePhone(pixel, as: "My Phone", pairedCount: 1))
        #expect(!HiddenTextAccess.isSamePhone(pixel, as: "My Phone", pairedCount: 2))
        #expect(HiddenTextAccess.isSamePhone(pixel, as: "pixel 9 pro", pairedCount: 2))
        #expect(HiddenTextAccess.isSamePhone(pixel, as: "Pixel 9", pairedCount: 2))
    }

    @Test func aHiddenNotificationSaysWhoHidIt() {
        #expect(Self.note(isRedacted: true).shownText == PhoneNotification.hiddenText)
        #expect(Self.note(isRedacted: false).shownText == "Hello")
    }

    /// The banner's one button is the fix, unless there's a code to copy.
    @Test func theBannerOffersTheFix() {
        func category(code: Bool = false, reply: Bool = false, text: Bool = false) -> String {
            NotificationPlugin.category(hasCode: code, hasReply: reply, isText: text, isHidden: true)
        }
        #expect(category() == NotificationPlugin.hiddenCategory)
        #expect(category(reply: true) == NotificationPlugin.hiddenCategory)
        #expect(category(text: true) == NotificationPlugin.hiddenCategory)
        #expect(category(code: true) == NotificationPlugin.codeCategory)
    }
}
