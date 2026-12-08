//
//  PayloadLimiterTests.swift
//  PairfoilTests
//
//  PayloadTransferLimiter: a burst of payloads runs a few at a time, in the
//  order they arrived, and each finished one lets the next start.
//

import Foundation
import Testing
@testable import Pairfoil

struct PayloadLimiterTests {
    /// Records which transfers started, and holds each one's `done`.
    private nonisolated final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var started: [Int] = []
        private var dones: [Int: @Sendable () -> Void] = [:]

        func start(_ id: Int, done: @escaping @Sendable () -> Void) {
            lock.withLock {
                started.append(id)
                dones[id] = done
            }
        }

        var order: [Int] { lock.withLock { started } }

        func finish(_ id: Int) {
            let done = lock.withLock { dones.removeValue(forKey: id) }
            done?()
        }
    }

    private static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("timed out")
    }

    @Test func runsAtMostTheLimitAndQueuesTheRestInOrder() async throws {
        let limiter = PayloadTransferLimiter(limit: 3)
        let recorder = Recorder()
        for id in 0..<10 {
            limiter.run { done in recorder.start(id, done: done) }
        }
        #expect(recorder.order == [0, 1, 2])
        #expect(limiter.runningCount == 3)
        #expect(limiter.waitingCount == 7)

        recorder.finish(1)
        try await Self.waitUntil { recorder.order.count == 4 }
        #expect(recorder.order == [0, 1, 2, 3])
        #expect(limiter.runningCount == 3)

        // Calling done twice gives up only one slot.
        recorder.finish(1)
        try await Task.sleep(for: .milliseconds(50))
        #expect(recorder.order.count == 4)

        try await Self.waitUntil {
            for id in 0..<10 { recorder.finish(id) }
            return recorder.order.count == 10 && limiter.runningCount == 0
        }
        // Every one ran. The rest start in the order they queued, though two
        // handed a slot at the same moment may begin in either order.
        #expect(recorder.order.sorted() == Array(0..<10))
        #expect(limiter.waitingCount == 0)
    }

    private nonisolated final class Load: @unchecked Sendable {
        private let lock = NSLock()
        private var active = 0, peakValue = 0, finishedValue = 0
        func begin() { lock.withLock { active += 1; peakValue = max(peakValue, active) } }
        func end() { lock.withLock { active -= 1; finishedValue += 1 } }
        var peak: Int { lock.withLock { peakValue } }
        var finished: Int { lock.withLock { finishedValue } }
    }

    @Test func neverRunsMoreThanTheLimitUnderLoad() async throws {
        let limiter = PayloadTransferLimiter(limit: 4)
        let load = Load()
        for _ in 0..<200 {
            limiter.run { done in
                load.begin()
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(Int.random(in: 0...3))) {
                    load.end()
                    done()
                }
            }
        }
        try await Self.waitUntil { load.finished == 200 }
        #expect(load.peak <= 4)
        #expect(limiter.runningCount == 0)
    }
}
