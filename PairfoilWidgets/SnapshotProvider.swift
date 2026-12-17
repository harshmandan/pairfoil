//
//  SnapshotProvider.swift
//  PairfoilWidgets
//
//  Reads the snapshot Pairfoil writes. Pairfoil reloads the widgets when it
//  writes a new one; the 15-minute refresh only notices Pairfoil quitting.
//

import AppKit
import WidgetKit

struct PhoneEntry: TimelineEntry {
    enum State {
        case notRunning
        /// No phone connected; `paired` says whether one is paired at all.
        case noPhone(paired: Bool)
        case phone(WidgetSnapshot.Device)
    }

    let date: Date
    let state: State

    /// The gallery's example, and the placeholder while loading.
    static let preview = PhoneEntry(date: .now, state: .phone(WidgetSnapshot.Device(
        id: "preview",
        name: "Pixel",
        symbol: "iphone",
        battery: WidgetSnapshot.Battery(level: 76, isCharging: false),
        unread: WidgetSnapshot.Unread(count: 3, latestSender: "Alex"),
        nowPlaying: WidgetSnapshot.NowPlaying(title: "Midnight City", artist: "M83", player: "Spotify", isPlaying: true)
    )))

    static func current() -> PhoneEntry {
        // The snapshot outlives Pairfoil; without it running, it's stale.
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: WidgetShared.appBundleIdentifier).isEmpty else {
            return PhoneEntry(date: .now, state: .notRunning)
        }
        guard let snapshot = WidgetShared.read() else {
            return PhoneEntry(date: .now, state: .noPhone(paired: true))
        }
        guard let device = snapshot.device else {
            return PhoneEntry(date: .now, state: .noPhone(paired: snapshot.hasPairedPhone ?? true))
        }
        return PhoneEntry(date: .now, state: .phone(device))
    }
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> PhoneEntry { .preview }

    func getSnapshot(in context: Context, completion: @escaping (PhoneEntry) -> Void) {
        completion(context.isPreview ? .preview : .current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PhoneEntry>) -> Void) {
        completion(Timeline(entries: [.current()], policy: .after(.now.addingTimeInterval(15 * 60))))
    }
}
