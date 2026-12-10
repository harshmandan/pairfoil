//
//  PayloadBenchmarkTests.swift
//  PairfoilTests
//
//  Payload speed over loopback, both ends ours. Opt-in: set
//  PAIRFOIL_PAYLOAD_BENCH to a folder (TEST_RUNNER_PAIRFOIL_PAYLOAD_BENCH for
//  xcodebuild) and the results are appended to bench.txt there. Loopback has
//  no Wi-Fi in the way, so this measures what our own code costs: the
//  ceiling a real transfer can't go past.
//

import Foundation
import Testing
@testable import Pairfoil

/// Outside the suite: its own trait can't refer back into it.
private let payloadBenchDirectory = ProcessInfo.processInfo.environment["PAIRFOIL_PAYLOAD_BENCH"]

@Suite(.serialized, .enabled(if: payloadBenchDirectory != nil))
struct PayloadBenchmarkTests {
    nonisolated static let outputDirectory = payloadBenchDirectory

    @Test func oneLargeFile() async throws {
        let url = try Self.makeFile(megabytes: 1024)
        defer { try? FileManager.default.removeItem(at: url) }
        let seconds = try await Self.time { try await Self.roundTrip(url) }
        Self.report("1 × 1024 MB", bytes: 1024 << 20, seconds: seconds)
    }

    @Test func manySmallFiles() async throws {
        let url = try Self.makeFile(megabytes: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let count = 100
        // One after another, as the phone sends a batch.
        let seconds = try await Self.time {
            for _ in 0..<count { try await Self.roundTrip(url) }
        }
        Self.report("\(count) × 2 MB", bytes: count * (2 << 20), seconds: seconds)
    }

    // MARK: - Helpers

    private static func time(_ work: () async throws -> Void) async throws -> Double {
        let clock = ContinuousClock()
        let elapsed = try await clock.measure { try await work() }
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    private static func report(_ label: String, bytes: Int, seconds: Double) {
        let line = String(format: "%@: %.2f s, %.0f MB/s\n", label, seconds, Double(bytes) / 1_048_576 / seconds)
        print("[PayloadBenchmark] \(line)", terminator: "")
        guard let outputDirectory else { return }
        let file = URL(fileURLWithPath: outputDirectory).appendingPathComponent("bench.txt")
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: file)
        }
    }

    /// Random bytes, so nothing along the way can shortcut repeated data.
    private static func makeFile(megabytes: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pairfoil-bench-\(UUID().uuidString).bin")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var block = Data(count: 1 << 20)
        block.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
        for _ in 0..<megabytes { try handle.write(contentsOf: block) }
        return url
    }

    /// Sends the file to ourselves and checks the size that arrived.
    private static func roundTrip(_ url: URL) async throws {
        let fingerprint = DeviceIdentity.shared.certificateFingerprint
        let once = Once()
        let uploader = PayloadUploader()
        let received: URL = try await withCheckedThrowingContinuation { continuation in
            uploader.start(
                fileURL: url,
                expectedPeerFingerprint: fingerprint,
                onReady: { offer in
                    PayloadDownloader.download(host: "127.0.0.1", port: offer.port, size: offer.size,
                                               expectedPeerFingerprint: fingerprint) { result in
                        if once.claim() { continuation.resume(with: result) }
                    }
                },
                onProgress: { _ in },
                onComplete: { result in
                    if case .failure(let error) = result, once.claim() { continuation.resume(throwing: error) }
                }
            )
        }
        defer { try? FileManager.default.removeItem(at: received) }
        let expected = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber
        let actual = try FileManager.default.attributesOfItem(atPath: received.path)[.size] as? NSNumber
        #expect(expected == actual)
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false
        func claim() -> Bool { lock.withLock { taken ? false : { taken = true; return true }() } }
    }
}
