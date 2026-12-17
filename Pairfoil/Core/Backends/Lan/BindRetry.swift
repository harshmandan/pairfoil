//
//  BindRetry.swift
//  Pairfoil
//
//  Tries again to bind a port another app holds, for the TCP listener and
//  UDP discovery. Waits 10 s, then twice as long each time up to 5 minutes:
//  an app that holds the port (KDE Connect desktop, GSConnect) usually keeps
//  it all day, and each try wakes the Mac.
//

import Foundation

/// Only touched on `queue`, the owner's own.
nonisolated final class BindRetry {
    static let firstDelay: TimeInterval = 10
    static let maxDelay: TimeInterval = 300

    private let queue: DispatchQueue
    private var timer: DispatchSourceTimer?
    /// The wait before the next try.
    private(set) var delay = BindRetry.firstDelay

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    /// Runs `attempt` once after the current wait, and makes the next wait
    /// longer. Does nothing while a try is already waiting.
    func schedule(_ attempt: @escaping () -> Void) {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + delay, leeway: .seconds(max(1, Int(delay / 10))))
        timer.setEventHandler { [weak self] in
            self?.stopTimer()
            attempt()
        }
        delay = min(Self.maxDelay, delay * 2)
        timer.resume()
        self.timer = timer
    }

    /// The port is bound: no more tries, and the next failure starts again
    /// at the shortest wait.
    func reset() {
        stopTimer()
        delay = Self.firstDelay
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }
}
