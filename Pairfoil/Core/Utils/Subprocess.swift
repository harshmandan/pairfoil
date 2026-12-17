//
//  Subprocess.swift
//  Pairfoil
//
//  Runs a command-line tool and waits for its answer.
//

import Foundation

nonisolated enum Subprocess {
    struct Result: Sendable {
        let status: Int32
        let output: Data
        let errors: Data

        var text: String { String(decoding: output, as: UTF8.self) }
        var errorText: String { String(decoding: errors, as: UTF8.self) }
    }

    /// Runs `tool` (a full path, no shell) and returns what it printed. Nil
    /// when it couldn't be started, or took longer than `timeout` and was
    /// stopped. Blocks, so call it off the main thread.
    static func run(_ tool: String, _ arguments: [String], environment: [String: String]? = nil,
                    timeout: TimeInterval? = nil) -> Result? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        do { try process.run() } catch { return nil }

        // Both read while it runs: a full pipe would stall it.
        let reading = DispatchGroup()
        let read = Collected()
        for (pipe, isError) in [(output, false), (errors, true)] {
            DispatchQueue.global(qos: .userInitiated).async(group: reading) {
                read.keep(pipe.fileHandleForReading.readDataToEndOfFile(), isError: isError)
            }
        }
        if let timeout, ended.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            // One that ignores being asked would hold its readers for good.
            if ended.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            return nil
        }
        if timeout == nil { ended.wait() }
        // Something it left running can hold the pipes open after it.
        if reading.wait(timeout: .now() + (timeout ?? 5)) == .timedOut { return nil }
        let (outputData, errorData) = read.both
        return Result(status: process.terminationStatus, output: outputData, errors: errorData)
    }

    /// Safe to share: every access holds `lock`.
    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var output = Data(), errors = Data()

        func keep(_ data: Data, isError: Bool) {
            lock.withLock { if isError { errors = data } else { output = data } }
        }

        var both: (Data, Data) { lock.withLock { (output, errors) } }
    }
}
