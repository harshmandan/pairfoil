//
//  CommandRunTests.swift
//  PairfoilTests
//
//  A phone's command hands over all of its output before it says it's done.
//

import Foundation
import Testing
@testable import Pairfoil

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var _lines: [String] = [], _errors: [String] = [], _exitCode: Int32?, _late = 0

    func add(_ new: [String], isError: Bool) {
        lock.withLock {
            if _exitCode != nil { _late += 1 }
            if isError { _errors += new } else { _lines += new }
        }
    }
    func finish(_ code: Int32) { lock.withLock { _exitCode = code } }
    var lines: [String] { lock.withLock { _lines } }
    var errors: [String] { lock.withLock { _errors } }
    var exitCode: Int32? { lock.withLock { _exitCode } }
    /// Output that came after the finish.
    var late: Int { lock.withLock { _late } }
}

struct CommandRunTests {
    /// Runs a shell command, waiting at most `limit` for it.
    private func run(_ command: String, limit: Duration = .seconds(20)) async throws -> Collected {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        let collected = Collected()
        try CommandRun(process, onOutput: { collected.add($0, isError: $1) }, onFinish: { collected.finish($0) }).start()
        let deadline = ContinuousClock.now + limit
        while collected.exitCode == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        return collected
    }

    /// Short commands used to lose their output now and then.
    @Test func aShortCommandNeverLosesItsOutput() async throws {
        for index in 0..<100 {
            let result = try await run("echo \(index); echo oops >&2")
            #expect(result.lines == ["\(index)"])
            #expect(result.errors == ["oops"])
            #expect(result.exitCode == 0 && result.late == 0)
        }
    }

    @Test func handsOverALotOfOutputAndTheExitCode() async throws {
        let result = try await run("i=0; while [ $i -lt 20000 ]; do echo aaaaaaaaaaaaaaaaaaaa; i=$((i+1)); done; exit 3")
        // Lines may be cut where one read ends, so it's the letters that count.
        #expect(result.lines.joined().count == 400_000)
        #expect(result.exitCode == 3)
    }

    @Test func somethingLeftInTheBackgroundDoesNotHoldUpTheFinish() async throws {
        let started = ContinuousClock.now
        let result = try await run("sleep 15 & echo done")
        #expect(result.lines == ["done"])
        #expect(result.exitCode == 0)
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test func saysWhenItCannotStart() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/nonexistent")
        #expect(throws: (any Error).self) {
            try CommandRun(process, onOutput: { _, _ in }, onFinish: { _ in }).start()
        }
    }

    @Test func aCharacterSplitBetweenReadsIsKept() {
        let text = "né 日本 👩‍👩‍👧!"
        for size in 1...5 {
            var pieces = UTF8Pieces(), read = ""
            let bytes = Array(text.utf8)
            for start in stride(from: 0, to: bytes.count, by: size) {
                read += pieces.adding(bytes[start..<min(start + size, bytes.count)])
            }
            read += pieces.rest()
            #expect(read == text)
        }
    }

    @Test func bytesThatAreNoTextDoNotHideTheRest() {
        var pieces = UTF8Pieces()
        let first = pieces.adding([0x61, 0xFF, 0x62])
        #expect(first == "a\u{FFFD}b")
        // Cut short for good.
        let second = pieces.adding([0xE6, 0x97]), rest = pieces.rest()
        #expect(second == "")
        #expect(rest == "\u{FFFD}")
    }
}
