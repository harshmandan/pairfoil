//
//  ContactsPlugin.swift
//  Pairfoil
//
//  Keeps a copy of the phone's contacts so Messages and call notifications
//  show names and photos. Like desktop KDE Connect: ask for every contact's ID
//  and last-changed time, then fetch only the vCards that are new or changed.
//  The phone asks the user for contacts permission the first time.
//
//  Copies live in ~/Library/Application Support/Pairfoil/Contacts/<device>,
//  readable only by this user, and are deleted when the device is unpaired.
//

import Foundation
import Combine

final class ContactsPlugin: ObservableObject, PairfoilPlugin {

    let supportedPacketTypes = [PacketType.contactsResponseUidsTimestamps, PacketType.contactsResponseVcards]

    /// Contacts per device, published on the main thread.
    @Published private(set) var books: [String: ContactBook] = [:]

    // Reading and parsing vCards, and the files behind them, happen on this
    // queue, off the main actor; `timestamps` and `working` are used only on it.
    nonisolated private let queue = DispatchQueue(label: "com.harshmandan.pairfoil.contacts")
    /// Last-changed time per contact ID, per device, as the phone reported it.
    nonisolated(unsafe) private var timestamps: [String: [String: Int64]] = [:]
    nonisolated(unsafe) private var working: [String: ContactBook] = [:]
    /// Timestamps of contacts asked for, kept once their vCard arrives: a
    /// vCard lost when the connection dropped is then asked for again at
    /// the next sync, not only after a relaunch. Only on `queue`, as above.
    nonisolated(unsafe) private var awaiting: [String: [String: Int64]] = [:]
    /// Holds one folder per device.
    nonisolated private let root: URL

    /// Tests pass their own `root` so they never touch the real copies.
    init(root: URL = DeviceStorage.standard.contactsRoot) {
        self.root = root
    }

    // MARK: - Lookup

    /// The contact on `deviceId` with this phone number, from the copy
    /// already published on the main thread. It never waits for the contacts
    /// queue: that queue can spend seconds parsing vCards just after the phone
    /// connects, and a call arriving then must not freeze the UI. A contact
    /// still being parsed is simply not found yet.
    func contact(for number: String, on deviceId: String) -> Contact? {
        books[deviceId]?.contact(for: number)
    }

    // MARK: - Plugin

    func onConnected(connection: DeviceConnection) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId else { return }
        queue.async {
            self.loadFromDisk(deviceId)
            // KDE Connect on Android answers only once it may read the phone's
            // contacts; without that permission this goes unanswered and
            // messages show numbers instead of names.
            PairfoilLog("[Contacts] Asked \(connection.peerDeviceInfo?.deviceName ?? "the phone") for its contacts")
            connection.send(packet: NetworkPacket(type: PacketType.contactsRequestAllUidsTimestamps))
        }
    }

    /// Its state belongs to the device, not the connection, and is kept.
    func onConnectionReplaced(old: DeviceConnection, new: DeviceConnection) {}

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId else { return }
        queue.async {
            switch packet.type {
            case PacketType.contactsResponseUidsTimestamps: self.reconcile(packet, deviceId: deviceId, connection: connection)
            case PacketType.contactsResponseVcards: self.store(packet, deviceId: deviceId)
            default: break
            }
        }
    }

    /// Deletes the copy of a device's contacts, when it's unpaired. On the
    /// contacts queue, after any vCards already being saved, so none is
    /// written back after the folder goes.
    func forget(deviceId: String) {
        // Waits for it, so the folder is gone before unpairing reports done
        // and a sync still running can't write it back after.
        queue.sync {
            self.working[deviceId] = nil
            self.timestamps[deviceId] = nil
            self.awaiting[deviceId] = nil
            try? FileManager.default.removeItem(at: self.directory(for: deviceId))
            self.publish(deviceId)
        }
    }

    // MARK: - Sync

    nonisolated private func reconcile(_ packet: NetworkPacket, deviceId: String, connection: DeviceConnection) {
        let uids = packet.stringArray(for: "uids")
        let known = timestamps[deviceId] ?? [:]
        var changed: [String] = []
        for uid in uids where known[uid] != packet.int64(for: uid) {
            changed.append(uid)
        }

        // Contacts deleted on the phone.
        let removed = Set(known.keys).subtracting(uids)
        for uid in removed {
            working[deviceId, default: ContactBook()].set(nil, for: uid)
            timestamps[deviceId]?[uid] = nil
            try? FileManager.default.removeItem(at: self.file(for: uid, deviceId: deviceId))
        }
        // The phone's timestamps are kept once each vCard arrives (store).
        for uid in changed { awaiting[deviceId, default: [:]][uid] = packet.int64(for: uid) }
        if !removed.isEmpty { saveIndex(deviceId) }

        PairfoilLog("[Contacts] \(uids.count) contact(s) on the phone, \(changed.count) to fetch, \(removed.count) removed")
        if !removed.isEmpty { publish(deviceId) }
        guard !changed.isEmpty else { return }
        // Singular "uid", unlike the other three: that is the name on both sides.
        connection.send(packet: NetworkPacket(type: PacketType.contactsRequestVcardsByUid, body: ["uids": changed]))
    }

    nonisolated private func store(_ packet: NetworkPacket, deviceId: String) {
        let directory = self.directory(for: deviceId)
        Self.makePrivateDirectory(directory)
        var book = working[deviceId] ?? ContactBook()
        let uids = packet.stringArray(for: "uids")
        for uid in uids {
            guard let text = packet.string(for: uid) else { continue }
            try? Data(text.utf8).write(to: self.file(for: uid, deviceId: deviceId), options: .atomic)
            book.set(VCard.parse(text), for: uid)
            if let time = awaiting[deviceId]?.removeValue(forKey: uid) {
                timestamps[deviceId, default: [:]][uid] = time
            }
        }
        working[deviceId] = book
        saveIndex(deviceId)
        PairfoilLog("[Contacts] Saved \(uids.count) contact(s)")
        publish(deviceId)
    }

    nonisolated private func loadFromDisk(_ deviceId: String) {
        guard working[deviceId] == nil else { return }
        var book = ContactBook()
        var index = (try? JSONDecoder().decode([String: Int64].self, from: Data(contentsOf: self.indexFile(deviceId)))) ?? [:]
        for (uid, _) in index {
            guard let text = try? String(contentsOf: self.file(for: uid, deviceId: deviceId), encoding: .utf8) else {
                index[uid] = nil // Missing file: fetch it again.
                continue
            }
            book.set(VCard.parse(text), for: uid)
        }
        timestamps[deviceId] = index
        working[deviceId] = book
        publish(deviceId)
    }

    nonisolated private func saveIndex(_ deviceId: String) {
        Self.makePrivateDirectory(self.directory(for: deviceId))
        guard let data = try? JSONEncoder().encode(timestamps[deviceId] ?? [:]) else { return }
        try? data.write(to: self.indexFile(deviceId), options: .atomic)
    }

    nonisolated private func publish(_ deviceId: String) {
        let book = working[deviceId]
        DispatchQueue.main.async { if self.books[deviceId] != book { self.books[deviceId] = book } }
    }

    // MARK: - Files

    nonisolated func directory(for deviceId: String) -> URL {
        root.appendingPathComponent(deviceId.filter { $0.isLetter || $0.isNumber || $0 == "_" }, isDirectory: true)
    }

    nonisolated private func indexFile(_ deviceId: String) -> URL {
        directory(for: deviceId).appendingPathComponent("index.json")
    }

    /// A contact ID comes from the phone, so only its safe characters make the file name.
    nonisolated private func file(for uid: String, deviceId: String) -> URL {
        let safe = uid.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : String(format: "_%x", $0.value) }.joined()
        return directory(for: deviceId).appendingPathComponent(safe + ".vcf")
    }

    nonisolated private static func makePrivateDirectory(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
}
