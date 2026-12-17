//
//  WidgetBridge.swift
//  Pairfoil
//
//  Keeps the desktop widgets (PairfoilWidgets) up to date and carries out
//  their buttons. The format and names are in Shared/WidgetSnapshot.swift.
//

import AppKit
import WidgetKit

/// When to hand the widgets a new snapshot. A widget reload costs the
/// system a timeline and a render, and the battery moves a percent at a
/// time, so battery-only changes wait until `interval` has passed since the
/// last reload. Anything else (a text, a new track, the phone coming or
/// going) is shown at once.
nonisolated struct WidgetReloadThrottle: Sendable {
    enum Decision: Equatable {
        /// Nothing the widgets show has changed.
        case skip
        case now
        /// Battery only: reload after this many seconds.
        case after(TimeInterval)
    }

    var interval: TimeInterval = 30
    var lastReload: Date?

    /// - Parameters:
    ///   - published: what the widgets have, or nil if nothing was published yet.
    func decide(published: WidgetSnapshot.Device??, new: WidgetSnapshot.Device?, now: Date) -> Decision {
        guard let published else { return .now }
        if published == new { return .skip }
        if !Self.isBatteryOnly(from: published, to: new) { return .now }
        guard let lastReload else { return .now }
        let elapsed = now.timeIntervalSince(lastReload)
        return elapsed >= interval ? .now : .after(interval - elapsed)
    }

    static func isBatteryOnly(from old: WidgetSnapshot.Device?, to new: WidgetSnapshot.Device?) -> Bool {
        guard var old, let new else { return false }
        old.battery = new.battery
        return old == new
    }
}

@MainActor
final class WidgetBridge {
    static let shared = WidgetBridge()

    private let snapshotURL: URL
    private let now: () -> Date
    private let reload: () -> Void
    private var isStarted = false
    private var throttle = WidgetReloadThrottle()
    /// What was last written: `.some(nil)` is "no phone", `nil` is "nothing yet".
    private(set) var published: WidgetSnapshot.Device??
    private var pending: WidgetSnapshot.Device?
    /// Whether a phone is paired, as last written and as next to write.
    /// Kept beside the device: the throttle only compares devices.
    private var publishedPaired: Bool?
    private var pendingPaired = true
    private var scheduled: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init(snapshotURL: URL = WidgetShared.snapshotURL,
         now: @escaping () -> Date = Date.init,
         reload: @escaping () -> Void = { WidgetCenter.shared.reloadAllTimelines() }) {
        self.snapshotURL = snapshotURL
        self.now = now
        self.reload = reload
    }

    /// Starts publishing and listening for widget buttons. Not called while
    /// unit tests run, so they never touch the real snapshot.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        for command in WidgetShared.Command.allCases {
            observers.append(DistributedNotificationCenter.default().addObserver(
                forName: command.notificationName, object: nil, queue: .main
            ) { note in
                let deviceId = note.object as? String
                Task { @MainActor in WidgetBridge.shared.perform(command, deviceId: deviceId) }
            })
        }
        let model = PairfoilAppModel.shared
        publish(model.primaryDevice.map(WidgetSnapshot.Device.init), hasPairedPhone: model.hasPairedPhone)
    }

    /// For tests: publishes without listening for buttons.
    func startPublishingOnly() { isStarted = true }

    /// Called after every device state update; cheap when nothing changed.
    func publish(_ device: WidgetSnapshot.Device?, hasPairedPhone: Bool = true) {
        guard isStarted else { return }
        pending = device
        pendingPaired = hasPairedPhone
        // Pairing or unpairing the last phone changes what the widgets say
        // at once, like any change that isn't the battery.
        let pairingChanged = publishedPaired != nil && publishedPaired != hasPairedPhone
        let decision = pairingChanged ? .now : throttle.decide(published: published, new: device, now: now())
        switch decision {
        case .skip:
            scheduled?.cancel()
            scheduled = nil
        case .now:
            flush()
        case .after(let delay):
            guard scheduled == nil else { return }
            scheduled = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.flush()
            }
        }
    }

    private func flush() {
        scheduled?.cancel()
        scheduled = nil
        let snapshot = WidgetSnapshot(updated: now(), device: pending, hasPairedPhone: pendingPaired)
        do {
            // Under a kilobyte, written at most every 30 seconds unless a text
            // or track changes, so it stays on the main thread.
            try FileManager.default.createDirectory(at: snapshotURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try WidgetShared.encode(snapshot).write(to: snapshotURL, options: .atomic)
        } catch {
            PairfoilLog("[Widgets] Couldn't write the snapshot: \(error.localizedDescription)")
            return
        }
        published = .some(pending)
        publishedPaired = pendingPaired
        throttle.lastReload = snapshot.updated
        reload()
    }

    /// A widget or control button, posted by the extension.
    private func perform(_ command: WidgetShared.Command, deviceId: String?) {
        let model = PairfoilAppModel.shared
        guard let device = model.connectedDevices.first(where: { $0.id == deviceId }) ?? model.primaryDevice else {
            PairfoilLog("[Widgets] \(command.rawValue) with no phone connected")
            return
        }
        switch command {
        case .playPause: PairfoilService.shared.mediaAction("PlayPause", deviceId: device.id)
        case .next: PairfoilService.shared.mediaAction("Next", deviceId: device.id)
        case .ring: RefusalNotice.post(PairfoilService.shared.ringPhone(device.id))
        }
    }
}

extension WidgetSnapshot.Device {
    init(_ device: DeviceViewModel) {
        let title = (device.nowPlayingTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = device.nowPlayingArtist?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only looked for when there's something unread: a phone can have
        // thousands of threads, and this runs on every plugin update.
        let latest = device.unreadMessageCount > 0 ? device.recentUnreadThreads(limit: 1).first : nil
        self.init(
            id: device.id,
            name: device.name,
            symbol: device.deviceType.systemImageName,
            battery: device.batteryPercent.map { WidgetSnapshot.Battery(level: $0, isCharging: device.isCharging) },
            unread: WidgetSnapshot.Unread(count: device.unreadMessageCount, latestSender: latest.map(device.title(for:))),
            nowPlaying: title.isEmpty ? nil : WidgetSnapshot.NowPlaying(
                title: title,
                artist: (artist?.isEmpty ?? true) ? nil : artist,
                player: device.currentMediaPlayer,
                isPlaying: device.nowPlayingIsPlaying
            )
        )
    }
}
