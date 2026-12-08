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

    private init() {
        loadDevices()
    }

    /// Build 1.2 shipped with the author's own phone pre-trusted on every install.
    /// It is removed on load so nobody trusts a device they never paired.
    private static let removedPreloadedDeviceIds: Set<String> = ["5bbcb3e152d34b9597997d39ca4587ce"]

    private func loadDevices() {
        let stored = Self.decode(key: userDefaultsKey) ?? []
        // The device ID names folders, so an entry with an invalid one is dropped.
        let kept = stored.filter {
            !Self.removedPreloadedDeviceIds.contains($0.deviceId) && DeviceInfo.isValidDeviceId($0.deviceId)
        }

        self.devices = Dictionary(kept.map { ($0.deviceId, $0) }, uniquingKeysWith: { _, latest in latest })

        if kept.count != stored.count {
            write(encodedDevices())
        }
    }

    private static func decode(key: String) -> [PairedDevice]? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        do {
            let list = try JSONDecoder().decode([PairedDevice].self, from: data)
            return list.isEmpty ? nil : list
        } catch {
            // Never silently treat unreadable pairings as "none": that would let
            // the next save overwrite them. Keep the raw bytes for recovery.
            PairfoilLog("[TrustStore] Could not read \(key): \(error)")
            UserDefaults.standard.set(data, forKey: "\(key)_unreadable_backup")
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
            UserDefaults.standard.set(snapshot.data, forKey: userDefaultsKey)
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
    func remove(deviceId: String, reason: String) {
        modify {
            let name = devices[deviceId]?.deviceName ?? "unknown"
            PairfoilLog("[TrustStore] Removing \(name) (\(deviceId)): \(reason)")
            devices.removeValue(forKey: deviceId)
            return true
        }
    }

    func updateLastSeen(deviceId: String) {
        modify {
            guard devices[deviceId] != nil else { return false }
            devices[deviceId]?.lastSeenDate = Date()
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
