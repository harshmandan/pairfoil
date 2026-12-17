//
//  NotificationPreferencesTests.swift
//  PairfoilTests
//
//  The sound for phone notifications and the apps muted on this Mac.
//

import Foundation
import Testing
import UserNotifications
@testable import Pairfoil

@MainActor
struct NotificationPreferencesTests {
    /// Defaults of their own, so the real settings are never touched.
    private func freshDefaults() -> UserDefaults {
        let name = "pairfoil-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func item(package: String, app: String, device: String = "pixel") -> PhoneNotification {
        PhoneNotification(id: "0|\(package)|7|null|10001", deviceId: device, appName: app, title: "Hi", text: "Hello",
                          date: Date(), replyId: nil, isDismissable: true)
    }

    // MARK: - Sound

    @Test func soundChoiceIsStoredAndRead() {
        #expect(NotificationPreferences.sound(from: nil) == .standard)
        #expect(NotificationPreferences.sound(from: "default") == .standard)
        #expect(NotificationPreferences.sound(from: "none") == .none)
        #expect(NotificationPreferences.sound(from: "Glass.aiff") == .named("Glass.aiff"))
        for sound in [NotificationPreferences.Sound.standard, .none, .named("Ping.aiff")] {
            #expect(NotificationPreferences.sound(from: NotificationPreferences.stored(sound)) == sound)
        }
    }

    @Test func soundChoiceMapsToANotificationSound() {
        #expect(NotificationPreferences.notificationSound(for: .standard) == .default)
        #expect(NotificationPreferences.notificationSound(for: .none) == nil)
        #expect(NotificationPreferences.notificationSound(for: .named("Glass.aiff"))
                == UNNotificationSound(named: UNNotificationSoundName("Glass.aiff")))
    }

    @Test func soundChoiceSurvivesARestart() {
        let defaults = freshDefaults()
        NotificationPreferences(defaults: defaults).sound = .named("Submarine.aiff")
        #expect(NotificationPreferences(defaults: defaults).sound == .named("Submarine.aiff"))
    }

    @Test func listsSoundFilesByName() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sounds-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for file in ["Tink.aiff", "basso.aiff", "Glass.caf", "README.txt"] {
            FileManager.default.createFile(atPath: folder.appendingPathComponent(file).path, contents: Data())
        }
        #expect(NotificationPreferences.systemSounds(in: folder) == ["basso.aiff", "Glass.caf", "Tink.aiff"])
        #expect(NotificationPreferences.displayName(of: "Glass.caf") == "Glass")
    }

    // MARK: - Muted apps

    @Test func mutesOneAppOnOnePhone() {
        let preferences = NotificationPreferences(defaults: freshDefaults())
        let chat = item(package: "com.example.chat", app: "Chat")
        preferences.mute(key: chat.glyphKey, name: chat.appName, deviceId: chat.deviceId)
        #expect(preferences.isMuted(chat))
        // Another app, the same app name from another package, the same app on another phone.
        #expect(!preferences.isMuted(item(package: "com.example.mail", app: "Mail")))
        #expect(!preferences.isMuted(item(package: "com.other.chat", app: "Chat")))
        #expect(!preferences.isMuted(item(package: "com.example.chat", app: "Chat", device: "tablet")))
    }

    @Test func mutingTwiceKeepsOneEntryAndUnmuteClears() {
        let preferences = NotificationPreferences(defaults: freshDefaults())
        preferences.mute(key: "com.example.chat", name: "Chat", deviceId: "pixel")
        preferences.mute(key: "com.example.chat", name: "Chat", deviceId: "pixel")
        #expect(preferences.muted["pixel"]?.count == 1)
        preferences.unmute(key: "com.example.chat", deviceId: "pixel")
        #expect(preferences.muted["pixel"] == nil)
        #expect(!preferences.isMuted(key: "com.example.chat", deviceId: "pixel"))
    }

    @Test func mutedAppsSurviveARestartAndGoWithTheDevice() {
        let defaults = freshDefaults()
        let first = NotificationPreferences(defaults: defaults)
        first.mute(key: "com.example.chat", name: "Chat", deviceId: "pixel")
        first.mute(key: "com.example.news", name: "News", deviceId: "tablet")

        let second = NotificationPreferences(defaults: defaults)
        #expect(second.muted["pixel"] == [.init(key: "com.example.chat", name: "Chat")])
        second.forget(deviceId: "pixel")
        #expect(NotificationPreferences(defaults: defaults).muted.keys.sorted() == ["tablet"])
    }

    /// Without a package in the ID, the app's name is what's muted.
    @Test func mutesByNameWithoutAPackage() {
        let preferences = NotificationPreferences(defaults: freshDefaults())
        let opaque = PhoneNotification(id: "42", deviceId: "pixel", appName: "Chat", title: "", text: "",
                                       date: Date(), replyId: nil, isDismissable: true)
        preferences.mute(key: opaque.glyphKey, name: opaque.appName, deviceId: "pixel")
        #expect(preferences.isMuted(opaque))
    }
}
