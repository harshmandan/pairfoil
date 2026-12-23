//
//  NotificationPreferences.swift
//  Pairfoil
//
//  Settings › Notifications: the sound phone notifications make on this
//  Mac, the phone apps muted here, and the word filters. Muting and
//  filtering are this Mac's alone: the phone keeps sending, the
//  notifications stay in the list, and only the banners and sounds stop.
//  Turning an app off for every computer is KDE Connect's own setting on
//  the phone.
//

import AppKit
import Observation
import UserNotifications

@Observable
final class NotificationPreferences {
    static let shared = NotificationPreferences()

    static let soundKey = "pairfoil_notification_sound"
    static let mutedKey = "pairfoil_muted_notification_apps"
    static let filtersKey = "pairfoil_notification_filters"
    static let hiddenTextKey = "pairfoil_hidden_notification_text"
    /// Where macOS keeps the sounds offered in System Settings › Sound.
    nonisolated static let systemSoundsDirectory = URL(fileURLWithPath: "/System/Library/Sounds")

    enum Sound: Hashable, Sendable {
        /// The system's notification sound.
        case standard
        case none
        /// A sound file by name, such as "Glass.aiff".
        case named(String)
    }

    /// An app muted on this Mac. `key` is its Android package where known
    /// (the name otherwise), so two apps of one name stay apart.
    struct MutedApp: Codable, Hashable, Identifiable, Sendable {
        let key: String
        let name: String
        var id: String { key }
    }

    @ObservationIgnored private let defaults: UserDefaults

    var sound: Sound {
        didSet { defaults.set(Self.stored(sound), forKey: Self.soundKey) }
    }

    /// By device ID, in the order they were muted.
    private(set) var muted: [String: [MutedApp]] {
        didSet { defaults.set(try? JSONEncoder().encode(muted), forKey: Self.mutedKey) }
    }

    /// Word filters by device ID, in the order they were added.
    private(set) var filters: [String: [NotificationFilterRule]] {
        didSet { defaults.set(try? JSONEncoder().encode(filters), forKey: Self.filtersKey) }
    }

    /// What's known about text Android hides, by device ID.
    struct HiddenText: Codable, Equatable, Sendable {
        /// Whether KDE Connect may read it; nil until something says.
        var isAllowed: Bool?
        /// Off after Don't Show Again.
        var warns = true
    }

    private(set) var hiddenText: [String: HiddenText] {
        didSet { defaults.set(try? JSONEncoder().encode(hiddenText), forKey: Self.hiddenTextKey) }
    }
    /// Phones whose warning was closed, until another notification comes
    /// hidden.
    private var dismissedHiddenText = Set<String>()

    /// Tests pass their own defaults so they never touch the real settings.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        sound = Self.sound(from: defaults.string(forKey: Self.soundKey))
        muted = defaults.data(forKey: Self.mutedKey)
            .flatMap { try? JSONDecoder().decode([String: [MutedApp]].self, from: $0) } ?? [:]
        filters = defaults.data(forKey: Self.filtersKey)
            .flatMap { try? JSONDecoder().decode([String: [NotificationFilterRule]].self, from: $0) } ?? [:]
        hiddenText = defaults.data(forKey: Self.hiddenTextKey)
            .flatMap { try? JSONDecoder().decode([String: HiddenText].self, from: $0) } ?? [:]
    }

    // MARK: - Sound

    nonisolated static func sound(from stored: String?) -> Sound {
        switch stored {
        case nil, "", "default": .standard
        case "none": .none
        case let name?: .named(name)
        }
    }

    nonisolated static func stored(_ sound: Sound) -> String {
        switch sound {
        case .standard: "default"
        case .none: "none"
        case .named(let name): name
        }
    }

    /// What a banner plays. macOS looks for a named sound in the app, then
    /// in the Library/Sounds folders, the system's included; a name it
    /// can't find plays the standard sound rather than none.
    nonisolated static func notificationSound(for sound: Sound) -> UNNotificationSound? {
        switch sound {
        case .standard: .default
        case .none: nil
        case .named(let name): UNNotificationSound(named: UNNotificationSoundName(name))
        }
    }

    /// The system's sounds as file names, sorted by what they're called.
    nonisolated static func systemSounds(in directory: URL = systemSoundsDirectory) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return files
            .filter { ["aiff", "aif", "caf", "wav"].contains(($0 as NSString).pathExtension.lowercased()) }
            .sorted { displayName(of: $0).localizedStandardCompare(displayName(of: $1)) == .orderedAscending }
    }

    /// "Glass" for "Glass.aiff".
    nonisolated static func displayName(of file: String) -> String {
        (file as NSString).deletingPathExtension
    }

    /// Plays a system sound once, so picking one lets you hear it.
    static func preview(_ sound: Sound) {
        guard case .named(let name) = sound else { return }
        let url = systemSoundsDirectory.appendingPathComponent(name)
        NSSound(contentsOf: url, byReference: true)?.play()
    }

    // MARK: - Muted apps

    func isMuted(_ item: PhoneNotification) -> Bool {
        isMuted(key: item.glyphKey, deviceId: item.deviceId)
    }

    func isMuted(key: String, deviceId: String) -> Bool {
        muted[deviceId]?.contains { $0.key == key } == true
    }

    func mute(key: String, name: String, deviceId: String) {
        guard !key.isEmpty, !isMuted(key: key, deviceId: deviceId) else { return }
        muted[deviceId, default: []].append(MutedApp(key: key, name: name))
    }

    func unmute(key: String, deviceId: String) {
        guard isMuted(key: key, deviceId: deviceId) else { return }
        muted[deviceId]?.removeAll { $0.key == key }
        if muted[deviceId]?.isEmpty == true { muted[deviceId] = nil }
    }

    // MARK: - Filters

    /// Whether a filter keeps this notification from alerting.
    func isFiltered(_ item: PhoneNotification) -> Bool {
        filters[item.deviceId]?.firstMatch(for: item) != nil
    }

    /// Adds a rule, unless it's empty or the same words for the same app are
    /// already there. Returns whether it was added.
    @discardableResult
    func addFilter(_ rule: NotificationFilterRule, deviceId: String) -> Bool {
        guard rule.isUsable else { return false }
        var rule = rule
        rule.phrase = rule.phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = NotificationFilterRule.folded(rule.phrase)
        let existing = filters[deviceId] ?? []
        guard !existing.contains(where: { NotificationFilterRule.folded($0.phrase) == folded && $0.appKey == rule.appKey }) else {
            return false
        }
        filters[deviceId] = existing + [rule]
        return true
    }

    func removeFilter(id: NotificationFilterRule.ID, deviceId: String) {
        guard filters[deviceId]?.contains(where: { $0.id == id }) == true else { return }
        filters[deviceId]?.removeAll { $0.id == id }
        if filters[deviceId]?.isEmpty == true { filters[deviceId] = nil }
    }

    // MARK: - Text Android hides

    /// Whether to say that Android hid something, on this phone.
    func warnsOfHiddenText(_ deviceId: String) -> Bool { hiddenText[deviceId]?.warns ?? true }

    func setWarnsOfHiddenText(_ warns: Bool, deviceId: String) {
        if warnsOfHiddenText(deviceId) != warns { hiddenText[deviceId, default: HiddenText()].warns = warns }
        if warns { dismissedHiddenText.remove(deviceId) }
    }

    /// The warning in the window and the menus, while a hidden notification
    /// is listed.
    func showsHiddenTextWarning(_ deviceId: String) -> Bool {
        warnsOfHiddenText(deviceId) && !dismissedHiddenText.contains(deviceId)
    }

    func dismissHiddenTextWarning(_ deviceId: String) { dismissedHiddenText.insert(deviceId) }

    /// A notification came hidden. `isNew`: not one the phone sends again
    /// after reconnecting, which would bring back a warning just closed.
    func noteHiddenNotification(_ deviceId: String, isNew: Bool) {
        setHiddenTextAllowed(false, deviceId: deviceId)
        if isNew { dismissedHiddenText.remove(deviceId) }
    }

    func setHiddenTextAllowed(_ isAllowed: Bool, deviceId: String) {
        if hiddenText[deviceId]?.isAllowed != isAllowed {
            hiddenText[deviceId, default: HiddenText()].isAllowed = isAllowed
        }
    }

    /// The device was unpaired; what was muted and filtered for it goes too.
    func forget(deviceId: String) {
        if muted[deviceId] != nil { muted[deviceId] = nil }
        if filters[deviceId] != nil { filters[deviceId] = nil }
        if hiddenText[deviceId] != nil { hiddenText[deviceId] = nil }
        dismissedHiddenText.remove(deviceId)
    }
}
