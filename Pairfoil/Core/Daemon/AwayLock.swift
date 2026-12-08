//
//  AwayLock.swift
//  Pairfoil
//
//  Optionally locks the Mac when the phone leaves: half a minute after a
//  paired phone disconnects, if it hasn't come back. A phone switching
//  networks reconnects well within that, and when the Mac itself lost its
//  network the phone didn't go anywhere, so neither locks.
//

import CoreGraphics
import Foundation
import Network

@MainActor
final class AwayLock {
    static let shared = AwayLock()

    /// Settings › General › "Lock this Mac when your phone leaves". Off by default.
    static let settingKey = "pairfoil_lock_when_phone_leaves"
    static let grace: TimeInterval = 30

    private var pending: [String: Task<Void, Never>] = [:]
    private let pathMonitor = NWPathMonitor()
    /// When the Mac's own network last changed.
    private var networkChangedAt = Date.distantPast

    private init() {
        pathMonitor.pathUpdateHandler = { _ in
            Task { @MainActor in AwayLock.shared.networkChangedAt = .now }
        }
        pathMonitor.start(queue: .main)
    }

    private var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.settingKey) }

    func phoneConnected(_ deviceId: String) {
        pending.removeValue(forKey: deviceId)?.cancel()
    }

    /// An unpaired phone leaving is no reason to lock the Mac.
    func forget(_ deviceId: String) {
        pending.removeValue(forKey: deviceId)?.cancel()
    }

    func phoneDisconnected(_ deviceId: String, name: String) {
        guard isEnabled else { return }
        pending[deviceId]?.cancel()
        let disconnectedAt = Date.now
        pending[deviceId] = Task {
            try? await Task.sleep(for: .seconds(Self.grace))
            guard !Task.isCancelled else { return }
            pending[deviceId] = nil
            // Only a verified connection means the phone is back: anything
            // could claim its ID.
            guard isEnabled, PairfoilService.shared.connection(for: deviceId)?.pairState != .paired else { return }
            // The Mac changed networks around then: every phone dropped, none left.
            guard networkChangedAt < disconnectedAt.addingTimeInterval(-5) else {
                PairfoilLog("[AwayLock] \(name) disconnected while this Mac changed networks; not locking")
                return
            }
            PairfoilLog("[AwayLock] \(name) left; locking this Mac")
            ScreenLock.lock()
        }
    }
}

/// Locking the Mac's screen, and whether it is locked. Shared by AwayLock
/// and the phone's lock request, so both lock the same way.
nonisolated enum ScreenLock {
    /// The same lock as the menu bar's Lock Screen. Returns false when this
    /// macOS doesn't offer it.
    @discardableResult
    static func lock() -> Bool {
        typealias Lock = @convention(c) () -> Void
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let symbol = dlsym(handle, "SACLockScreenImmediate") else {
            PairfoilLog("[ScreenLock] Locking isn't available on this macOS")
            return false
        }
        unsafeBitCast(symbol, to: Lock.self)()
        return true
    }

    /// Whether the login window is covering the session. The window server
    /// sets this key only while the screen is locked.
    static var isLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }

    /// Posted by the system when the screen locks and unlocks.
    static let lockedNotification = Notification.Name("com.apple.screenIsLocked")
    static let unlockedNotification = Notification.Name("com.apple.screenIsUnlocked")
}
