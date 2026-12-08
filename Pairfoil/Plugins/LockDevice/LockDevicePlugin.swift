//
//  LockDevicePlugin.swift
//  Pairfoil
//
//  KDE Connect's lockdevice plugin, receiving side: the phone locks this Mac.
//  The phone sends kdeconnect.lock.request with setLocked to lock, or with
//  requestLocked to ask; the Mac answers with kdeconnect.lock, carrying
//  isLocked and, after a lock, lockResult. macOS has no way for an app to
//  unlock the screen, so setLocked false only reports the real state.
//

import Foundation

/// The Mac's screen lock, replaceable so tests can see what was asked of it.
@MainActor
protocol ScreenLocking {
    var isLocked: Bool { get }
    /// Locks now. False when locking isn't possible.
    func lock() -> Bool
}

struct SystemScreenLock: ScreenLocking {
    var isLocked: Bool { ScreenLock.isLocked }
    func lock() -> Bool { ScreenLock.lock() }
}

final class LockDevicePlugin: PairfoilPlugin {
    /// Settings › General › "Let your phone lock this Mac". On by default,
    /// as in desktop KDE Connect: only a paired phone can ask, a lock is
    /// undone with the user's own password, and nothing can unlock.
    static let settingKey = "pairfoil_phone_can_lock"

    let supportedPacketTypes = [PacketType.lockRequest]

    private let locker: any ScreenLocking
    private let defaults: UserDefaults
    /// How long the window server takes to report a lock it was just asked for.
    private let settle: Duration
    private var observers: [NSObjectProtocol] = []

    /// Tests pass their own lock, `defaults` and no wait.
    init(locker: any ScreenLocking = SystemScreenLock(), defaults: UserDefaults = .standard,
         settle: Duration = .milliseconds(500)) {
        self.locker = locker
        self.defaults = defaults
        self.settle = settle
        // Like KDE, the phone hears whenever the lock changes, however it changed.
        for (name, locked) in [(ScreenLock.lockedNotification, true), (ScreenLock.unlockedNotification, false)] {
            observers.append(DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { _ in
                // Delivered on the main queue, as asked above.
                MainActor.assumeIsolated { LockDevicePlugin.report(isLocked: locked) }
            })
        }
    }

    private var isAllowed: Bool { defaults.object(forKey: Self.settingKey) as? Bool ?? true }

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        let name = connection.peerDeviceInfo?.deviceName ?? "Phone"
        Task {
            for reply in await replies(to: packet, from: name) { connection.send(packet: reply) }
        }
    }

    /// Acts on a lock request and returns the answers, in the order KDE
    /// sends them: the lock's result, then the state.
    func replies(to packet: NetworkPacket, from name: String) async -> [NetworkPacket] {
        var replies: [NetworkPacket] = []
        if packet.has("setLocked") {
            if packet.bool(for: "setLocked") {
                var success = false
                if !isAllowed {
                    PairfoilLog("[LockDevice] \(name) asked to lock this Mac; not allowed in Settings")
                } else if locker.isLocked {
                    success = true
                } else if locker.lock() {
                    PairfoilLog("[LockDevice] \(name) locked this Mac")
                    try? await Task.sleep(for: settle)
                    success = locker.isLocked
                }
                replies.append(NetworkPacket(type: PacketType.lock, body: ["lockResult": success]))
            } else {
                PairfoilLog("[LockDevice] \(name) asked to unlock this Mac; macOS doesn't let apps unlock the screen")
            }
        } else if !packet.has("requestLocked") {
            return []
        }
        replies.append(Self.state(isLocked: locker.isLocked))
        return replies
    }

    private static func state(isLocked: Bool) -> NetworkPacket {
        NetworkPacket(type: PacketType.lock, body: ["isLocked": isLocked])
    }

    /// Tells every connected phone that can hear it whether the Mac is locked.
    private static func report(isLocked: Bool) {
        let packet = state(isLocked: isLocked)
        for connection in PairfoilService.shared.pluginConnections
        where connection.peerDeviceInfo?.incomingCapabilities.contains(PacketType.lock) == true {
            connection.send(packet: packet)
        }
    }
}
