//
//  CommandRun.swift
//  Pairfoil
//
//  Runs a command's process and hands over its output as it comes, all of it
//  before saying that it finished.
//

import Foundation

nonisolated final class CommandRun: @unchecked Sendable {
    /// One of the command's two outputs.
    private final class Output {
        let pipe = Pipe()
        let isError: Bool
        var source: DispatchSourceRead?
        var text = UTF8Pieces()

        init(isError: Bool) { self.isError = isError }
    }

    let process: Process
    private let onOutput: @Sendable (_ lines: [String], _ isError: Bool) -> Void
    private let onFinish: @Sendable (_ exitCode: Int32) -> Void
    /// Everything below, the outputs included, is touched only here once
    /// `start` has set it up, so output and finish can't pass each other.
    private let queue = DispatchQueue(label: "com.harshmandan.pairfoil.runcommand")
    private let outputs = [Output(isError: false), Output(isError: true)]

    /// Both closures are called on the run's own queue, `onFinish` once, last.
    init(_ process: Process, onOutput: @escaping @Sendable (_ lines: [String], _ isError: Bool) -> Void,
         onFinish: @escaping @Sendable (_ exitCode: Int32) -> Void) {
        self.process = process
        self.onOutput = onOutput
        self.onFinish = onFinish
    }

    /// The run keeps itself until the process ends. Throws, and never
    /// calls `onFinish`, when the process can't be started.
    func start() throws {
        process.standardOutput = outputs[0].pipe
        process.standardError = outputs[1].pipe
        process.terminationHandler = { process in
            self.queue.async { self.finish(process.terminationStatus) }
        }
        do {
            try process.run()
        } catch {
            // It holds the run, which holds the process.
            process.terminationHandler = nil
            throw error
        }
        queue.async { for output in self.outputs { self.listen(to: output) } }
    }

    private func listen(to output: Output) {
        let source = DispatchSource.makeReadSource(fileDescriptor: output.pipe.fileHandleForReading.fileDescriptor, queue: queue)
        source.setEventHandler { [weak self] in
            // A read that finds nothing is the end: every writer has closed it.
            if self?.read(output) == 0 { source.cancel() }
        }
        // Keeps the pipe open for as long as the source watches it.
        source.setCancelHandler { _ = output.pipe }
        output.source = source
        source.resume()
    }

    /// Passes on what's waiting in the pipe, and returns how much it was.
    /// Called only when there is something or the end, so it never waits.
    @discardableResult
    private func read(_ output: Output) -> Int {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let count = Darwin.read(output.pipe.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
        if count > 0 { pass(output.text.adding(buffer[..<count]), isError: output.isError) }
        return max(count, 0)
    }

    /// The process has ended, so all it wrote is in the pipes by now. That is
    /// read, and nothing more waited for: something it left running in the
    /// background can hold a pipe open for hours.
    private func finish(_ exitCode: Int32) {
        for output in outputs where output.source?.isCancelled != true {
            var waiting: Int32 = 0
            let descriptor = output.pipe.fileHandleForReading.fileDescriptor
            if ioctl(descriptor, Self.bytesWaiting, &waiting) == 0 {
                var left = Int(waiting)
                while left > 0 {
                    let count = read(output)
                    if count == 0 { break }
                    left -= count
                }
            }
            output.source?.cancel()
        }
        for output in outputs { pass(output.text.rest(), isError: output.isError) }
        // It holds the run, which holds the process.
        process.terminationHandler = nil
        onFinish(exitCode)
    }

    /// FIONREAD, which Swift doesn't import: _IOR('f', 127, int).
    private static let bytesWaiting: UInt = 0x4004_667F

    private func pass(_ text: String, isError: Bool) {
        let lines = text.components(separatedBy: .newlines).filter { !$0.isEmpty }
        if !lines.isEmpty { onOutput(lines, isError) }
    }
}

/// Turns bytes into text piece by piece. A character whose bytes fall in two
/// pieces waits for the rest; bytes that are no character become "\u{FFFD}".
nonisolated struct UTF8Pieces {
    private var held: [UInt8] = []

    mutating func adding(_ bytes: some Sequence<UInt8>) -> String {
        held += bytes
        let cut = held.count - Self.unfinished(held)
        defer { held.removeFirst(cut) }
        return String(decoding: held[..<cut], as: UTF8.self)
    }

    /// Whatever is still held, at the end.
    mutating func rest() -> String {
        defer { held = [] }
        return String(decoding: held, as: UTF8.self)
    }

    /// How many bytes at the end start a character without finishing it.
    private static func unfinished(_ bytes: [UInt8]) -> Int {
        // A character is at most four bytes, so only the last three can be.
        for length in 1...3 where length <= bytes.count {
            let byte = bytes[bytes.count - length]
            if byte & 0b1100_0000 == 0b1000_0000 { continue } // inside a character
            let needed = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1
            return needed > length ? length : 0
        }
        return 0
    }
}
