//
//  WidgetSnapshot.swift
//  Pairfoil and PairfoilWidgets
//
//  What Pairfoil tells its widgets, and how the widgets ask it to act. Built
//  into both the app and the widget extension, so the two can't disagree.
//
//  Without an Apple team ID there's no App Group to share a container, so
//  Pairfoil writes this as a small JSON file in its own Application Support
//  folder, and the sandboxed extension reads it there through a read-only
//  temporary-exception entitlement for that one folder
//  (PairfoilWidgets/PairfoilWidgets.entitlements). Buttons go the other way
//  as distributed notifications, which a sandboxed process may post as long
//  as it sends no userInfo.
//

import Foundation

/// The phone as the widgets show it. Nothing private beyond a sender's name:
/// no message text, no numbers.
nonisolated struct WidgetSnapshot: Codable, Equatable, Sendable {
    /// Bumped when a field changes meaning; a widget ignores a snapshot newer
    /// than it understands instead of showing it wrong.
    static let currentVersion = 1

    var version = Self.currentVersion
    var updated: Date
    /// The phone the menu bar acts on, nil when none is connected.
    var device: Device?
    /// Whether any phone is paired, so a widget with no phone to show can
    /// say "pair one" rather than "not connected". Optional so a snapshot
    /// written before it existed still reads; nil reads as paired.
    var hasPairedPhone: Bool?

    struct Device: Codable, Equatable, Sendable {
        var id: String
        var name: String
        /// An SF Symbol for the kind of device.
        var symbol: String
        var battery: Battery?
        var unread: Unread
        var nowPlaying: NowPlaying?
    }

    struct Battery: Codable, Equatable, Sendable {
        var level: Int
        var isCharging: Bool
    }

    struct Unread: Codable, Equatable, Sendable {
        var count: Int
        /// Who sent the newest unread text, as the Messages list names them.
        var latestSender: String?
    }

    struct NowPlaying: Codable, Equatable, Sendable {
        var title: String
        var artist: String?
        var player: String?
        var isPlaying: Bool
    }
}

nonisolated enum WidgetShared {
    static let appBundleIdentifier = "com.harshmandan.Pairfoil"

    /// Widget kinds, also used to reload one kind at a time.
    enum Kind {
        static let battery = "com.harshmandan.Pairfoil.widget.battery"
        static let unread = "com.harshmandan.Pairfoil.widget.unread"
        static let nowPlaying = "com.harshmandan.Pairfoil.widget.nowPlaying"
        static let ringControl = "com.harshmandan.Pairfoil.control.ring"
        static let playPauseControl = "com.harshmandan.Pairfoil.control.playPause"
    }

    /// The folder, from the home folder. Must match the entitlement's path.
    static let folderPathInHome = "Library/Application Support/Pairfoil/Widgets"
    static let fileName = "snapshot.json"

    /// The user's real home folder. In the sandboxed extension
    /// `NSHomeDirectory()` is its container, while the entitlement's path is
    /// relative to the real home, so this asks the user database instead.
    static var realHomeDirectory: URL {
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    static var snapshotURL: URL {
        realHomeDirectory.appendingPathComponent(folderPathInHome, isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
    }

    static func encode(_ snapshot: WidgetSnapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(snapshot)
    }

    /// Nil for anything unreadable or from a newer Pairfoil.
    static func decode(_ data: Data) -> WidgetSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let snapshot = try? decoder.decode(WidgetSnapshot.self, from: data),
              snapshot.version <= WidgetSnapshot.currentVersion else { return nil }
        return snapshot
    }

    static func read(from url: URL = snapshotURL) -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decode(data)
    }

    /// What a widget or control button asks Pairfoil to do. Each is its own
    /// distributed notification; the object, when there is one, is the
    /// device ID. Only harmless, easily undone actions belong here: any
    /// process on the Mac can post these.
    enum Command: String, CaseIterable, Sendable {
        case playPause
        case next
        case ring

        var notificationName: Notification.Name {
            Notification.Name("com.harshmandan.Pairfoil.widget.\(rawValue)")
        }
    }
}
