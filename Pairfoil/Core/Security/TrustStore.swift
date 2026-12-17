//
//  TrustStore.swift
//  Pairfoil
//

import Foundation
import Combine

/// Connection queues read and change it, so it isn't tied to the main actor.
nonisolated final class TrustStore: ObservableObject, @unchecked Sendable {
    static let shared = TrustStore()

    /// Guarded by `lock`. Not @Published: that would announce each change on
    /// the connection queue that made it. `modify` announces it on the main
    /// thread instead, once it has landed.
    private var devices: [String: PairedDevice] = [:]

    var pairedDevices: [String: PairedDevice] {
        lock.withLock { devices }
    }

    private let userDefaultsKey = "pairfoil_paired_devices"
    private let lock = NSLock()
    private let defaults: UserDefaults

    /// The ID of every device removed, sent on the main thread once the
    /// removal has landed. Whatever is stored about a device is forgotten
    /// from here (PairfoilService.forgetDevice), so every way a pairing ends
    /// (on this Mac, on the phone, a phone asking to pair again) forgets it,
    /// including any added later.
    let removals = PassthroughSubject<String, Never>()

    /// Tests pass their own `defaults` so they never touch the real pairings.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadDevices()
    }

    /// Build 1.2 shipped with the author's own phone pre-trusted on every install.
    /// It is removed on load so nobody trusts a device they never paired.
    private static let removedPreloadedDeviceIds: Set<String> = ["5bbcb3e152d34b9597997d39ca4587ce"]

    private func loadDevices() {
        let stored = Self.decode(key: userDefaultsKey, from: defaults) ?? []
        // The device ID names folders, so an entry with an invalid one is dropped.
        let kept = stored.filter {
            !Self.removedPreloadedDeviceIds.contains($0.deviceId) && DeviceInfo.isValidDeviceId($0.deviceId)
        }

        self.devices = Dictionary(kept.map { ($0.deviceId, $0) }, uniquingKeysWith: { _, latest in latest })

        if kept.count != stored.count {
            write(encodedDevices())
        }
    }

    private static func decode(key: String, from defaults: UserDefaults) -> [PairedDevice]? {
        guard let data = defaults.data(forKey: key) else { return nil }
        do {
            let list = try JSONDecoder().decode([PairedDevice].self, from: data)
            return list.isEmpty ? nil : list
        } catch {
            // Never silently treat unreadable pairings as "none": that would let
            // the next save overwrite them. Keep the raw bytes for recovery.
            PairfoilLog("[TrustStore] Could not read \(key): \(error)")
            defaults.set(data, forKey: "\(key)_unreadable_backup")
            return nil
        }
    }

    /// Encodes under the lock; call `write(_:)` with the result after
    /// releasing it. Writing defaults posts a notification that waits on
    /// observers, some on the main thread, and the main thread takes this
    /// lock: writing while holding it froze the app.
    private func encodedDevices() -> Snapshot? {
        guard let data = try? JSONEncoder().encode(Array(devices.values)) else { return nil }
        snapshotCount += 1
        return Snapshot(number: snapshotCount, data: data)
    }

    /// Two saves on different threads can reach here in either order; the
    /// older one is skipped.
    private func write(_ snapshot: Snapshot?) {
        guard let snapshot else { return }
        writeLock.withLock {
            guard snapshot.number > lastWritten else { return }
            lastWritten = snapshot.number
            defaults.set(snapshot.data, forKey: userDefaultsKey)
        }
    }

    private struct Snapshot { let number: Int; let data: Data }
    private var snapshotCount = 0
    private var lastWritten = 0
    private let writeLock = NSLock()

    func isTrusted(deviceId: String) -> Bool {
        lock.withLock {
            devices[deviceId] != nil
        }
    }

    func pairedDevice(for deviceId: String) -> PairedDevice? {
        lock.withLock {
            devices[deviceId]
        }
    }

    /// Changes the devices under the lock and saves them after releasing it,
    /// as `encodedDevices` asks. `change` returns false when nothing changed.
    private func modify(_ change: () -> Bool) {
        let data = lock.withLock { change() ? encodedDevices() : nil }
        // Nothing changed: nothing to save, and no one to tell.
        guard data != nil else { return }
        write(data)
        DispatchQueue.main.async {
            self.objectWillChange.send()
        }
    }

    func add(device: PairedDevice) {
        modify {
            devices[device.deviceId] = device
            return true
        }
    }

    /// Forgets a paired device. `reason` is logged so a lost pairing can always be traced.
    /// Announced even when the device wasn't there: forgetting is safe to
    /// repeat, and it clears anything left from an unpairing that was cut short.
    func remove(deviceId: String, reason: String) {
        modify {
            let name = devices[deviceId]?.deviceName ?? "unknown"
            PairfoilLog("[TrustStore] Removing \(name) (\(deviceId)): \(reason)")
            devices.removeValue(forKey: deviceId)
            return true
        }
        DispatchQueue.main.async {
            self.removals.send(deviceId)
        }
    }

    func updateLastSeen(deviceId: String) {
        modify {
            guard devices[deviceId] != nil else { return false }
            devices[deviceId]?.lastSeenDate = Date()
            return true
        }
    }

    /// A verified connection: the device was seen now, and may have been
    /// renamed since it was paired (KDE Connect's updateTrustedDeviceInfo).
    func noteConnected(deviceId: String, name: String, type: DeviceType) {
        update(deviceId: deviceId) {
            $0.deviceName = name
            $0.deviceType = type
            $0.lastSeenDate = Date()
        }
    }

    /// Changes several of a device's settings at once, as Restore Defaults does.
    func update(deviceId: String, _ change: (inout PairedDevice) -> Void) {
        modify {
            guard var device = devices[deviceId] else { return false }
            change(&device)
            devices[deviceId] = device
            return true
        }
    }

    func updateSetting(deviceId: String, _ setting: WritableKeyPath<PairedDevice, Bool>, to value: Bool) {
        modify {
            guard devices[deviceId] != nil else { return false }
            devices[deviceId]?[keyPath: setting] = value
            return true
        }
    }
}
