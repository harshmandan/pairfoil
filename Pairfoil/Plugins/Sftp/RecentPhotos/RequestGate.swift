//
//  RequestGate.swift
//  Pairfoil
//
//  Lets a few thumbnail loads at a time through to the phone, the newest
//  request first. Scrolling the gallery asks for thumbnails faster than the
//  phone can answer; the cells on screen now asked last, so they go first,
//  and a cell scrolled away gives up its place without costing a read.
//

import Foundation

actor RequestGate {
    private let width: Int
    private var running = 0
    private var waiting: [(id: UInt64, continuation: CheckedContinuation<Void, Error>)] = []
    private var nextId: UInt64 = 0

    init(width: Int) {
        self.width = max(1, width)
    }

    /// Waits for a turn. Throws CancellationError, without taking a turn,
    /// if the task is cancelled first; otherwise `leave` must follow.
    func enter() async throws {
        try Task.checkCancellation()
        if running < width {
            running += 1
            return
        }
        nextId += 1
        let id = nextId
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                // Cancelled before this ran: the handler found nothing to
                // remove, so it's answered here.
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiting.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    /// Gives the turn to the newest waiter, or frees it.
    func leave() {
        if let next = waiting.popLast() {
            next.continuation.resume()
        } else {
            running -= 1
        }
    }

    var waitingCount: Int { waiting.count }

    private func cancel(_ id: UInt64) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}
