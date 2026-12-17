//
//  SftpPlugin.swift
//  Pairfoil
//
//  Asks the phone to start KDE Connect's SFTP server and returns how to log
//  in. The phone answers `kdeconnect.sftp.request` (`startBrowsing`) with
//  `kdeconnect.sftp`: its address, port, user, a fresh password, and the
//  storage volumes it shares. It sends `serverRunning` alone when the plugin
//  starts and `errorMessage` when it can't share storage.
//

import Foundation
import Observation

/// What each phone last said when asked for its files, for Settings ›
/// Permissions: Android decides, on the phone, whether KDE Connect may
/// share storage.
@MainActor
@Observable
final class PhoneFileAccess {
    static let shared = PhoneFileAccess()

    enum Answer: Equatable {
        case shared
        case refused(String)
        case noAnswer
    }

    private(set) var answers: [String: Answer] = [:]

    nonisolated static func forget(_ deviceId: String) {
        Task { @MainActor in shared.answers[deviceId] = nil }
    }

    nonisolated static func record(_ answer: Answer, for deviceId: String) {
        Task { @MainActor in
            if shared.answers[deviceId] != answer { shared.answers[deviceId] = answer }
        }
    }
}

nonisolated final class SftpPlugin: PairfoilPlugin, @unchecked Sendable {
    let supportedPacketTypes = [PacketType.sftp]

    struct Credentials: Sendable {
        let address: String
        let port: UInt16
        let user: String
        let password: String
        /// Shared storage volumes: path and display name.
        let volumes: [(path: String, name: String)]
    }

    enum RequestError: LocalizedError {
        case notConnected
        case refused(String)
        case timedOut

        var errorDescription: String? {
            switch self {
            case .notConnected: String(localized: "The phone isn't connected.")
            case .refused(let message): message
            case .timedOut: String(localized: "The phone didn't start its file server. Check that KDE Connect's Filesystem expose plugin is on.")
            }
        }
    }

    private let lock = NSLock()
    private var connections: [String: DeviceConnection] = [:]
    private var waiters: [String: [UUID: CheckedContinuation<Credentials, Error>]] = [:]
    /// The newest login the phone sent, in memory only. Each start of the
    /// phone's server makes a new password, and a dozing phone can send
    /// several answers at once: only the last one's still works.
    private var latest: [String: Credentials] = [:]

    /// The newest login the phone sent, for a login that was refused.
    func latestCredentials(deviceId: String) -> Credentials? {
        lock.withLock { latest[deviceId] }
    }

    init() {}

    func onConnected(connection: DeviceConnection) {
        guard let id = connection.peerDeviceInfo?.deviceId else { return }
        lock.withLock { connections[id] = connection }
    }

    func onDisconnected(connection: DeviceConnection) {
        guard let id = connection.peerDeviceInfo?.deviceId else { return }
        let pending = lock.withLock { () -> [CheckedContinuation<Credentials, Error>] in
            guard connections[id] === connection else { return [] }
            connections.removeValue(forKey: id)
            latest.removeValue(forKey: id)
            return Array((waiters.removeValue(forKey: id) ?? [:]).values)
        }
        pending.forEach { $0.resume(throwing: RequestError.notConnected) }
    }

    /// The device was unpaired: anything waiting for its file server gives
    /// up, and what it last said about sharing storage is dropped.
    func forget(deviceId: String) {
        let pending = lock.withLock { () -> [CheckedContinuation<Credentials, Error>] in
            connections.removeValue(forKey: deviceId)
            latest.removeValue(forKey: deviceId)
            return Array((waiters.removeValue(forKey: deviceId) ?? [:]).values)
        }
        pending.forEach { $0.resume(throwing: RequestError.notConnected) }
        PhoneFileAccess.forget(deviceId)
    }

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        guard packet.type == PacketType.sftp, let id = connection.peerDeviceInfo?.deviceId else { return }

        let result: Result<Credentials, Error>
        if let message = packet.string(for: "errorMessage") {
            result = .failure(RequestError.refused(message))
        } else if let password = packet.string(for: "password"), let user = packet.string(for: "user") {
            let port = UInt16(clamping: packet.int(for: "port"))
            let paths = packet.body["multiPaths"].map { _ in packet.stringArray(for: "multiPaths") }
                ?? [packet.string(for: "path") ?? "/"]
            let names = packet.stringArray(for: "pathNames")
            let volumes = paths.enumerated().map { index, path in
                (path: path, name: index < names.count ? names[index] : (path as NSString).lastPathComponent)
            }
            // Connect to the address this connection uses: the one the phone
            // reports may be on a network the Mac can't reach (e.g. over Tailscale).
            result = .success(Credentials(address: connection.host, port: port, user: user,
                                          password: password, volumes: volumes))
        } else {
            return // `serverRunning` status
        }

        if case .success(let credentials) = result {
            lock.withLock { latest[id] = credentials }
        }
        switch result {
        case .success: PhoneFileAccess.record(.shared, for: id)
        case .failure(let error): PhoneFileAccess.record(.refused(error.localizedDescription), for: id)
        }
        let pending = lock.withLock { Array((waiters.removeValue(forKey: id) ?? [:]).values) }
        pending.forEach { $0.resume(with: result) }
    }

    /// How long the phone has to start its file server. A dozing phone
    /// holds its packets for most of a minute (56 s seen); after this the
    /// menu says it couldn't open the photos, with Try Again.
    nonisolated static let answerWait: TimeInterval = 40

    /// Starts the phone's SFTP server and returns fresh login details.
    func requestCredentials(deviceId: String) async throws -> Credentials {
        guard let connection = lock.withLock({ connections[deviceId] }) else { throw RequestError.notConnected }
        let token = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            let first = lock.withLock { () -> Bool in
                defer { waiters[deviceId, default: [:]][token] = continuation }
                return waiters[deviceId]?.isEmpty ?? true
            }
            if first {
                connection.send(packet: NetworkPacket(type: PacketType.sftpRequest, body: ["startBrowsing": true]))
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.answerWait) { [weak self] in
                guard let self else { return }
                guard let waiter = lock.withLock({ self.waiters[deviceId]?.removeValue(forKey: token) }) else { return }
                PhoneFileAccess.record(.noAnswer, for: deviceId)
                waiter.resume(throwing: RequestError.timedOut)
            }
        }
    }
}
