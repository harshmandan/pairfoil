//
//  ADBTransportTests.swift
//  PairfoilTests
//
//  ADBTransport against a stand-in `adb`: parallel reads of one file share
//  one `cat`, streams that are dropped stop copying and leave no files, and
//  commands don't each pay for an extra `adb get-state`.
//

import Foundation
import Testing
@testable import Pairfoil

/// Answers the commands ADBTransport runs, from files held in memory.
private nonisolated final class FakeADB: ADBCommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]
    private var commands: [[String]] = []
    private var stopped: Set<String> = []
    private var offlineOnce = false
    /// `adb connect` fails, as after wireless debugging restarts on a new port.
    var isUnreachable = false
    /// Bytes a `cat` sends before waiting to be stopped; nil sends it all.
    var catSendsOnly: Int?

    func add(_ path: String, _ data: Data) { lock.withLock { files[path] = data } }
    func goOfflineOnce() { lock.withLock { offlineOnce = true } }
    var ran: [[String]] { lock.withLock { commands } }
    var cats: [String] { ran.compactMap { $0.count == 4 && $0[3].hasPrefix("cat '") ? $0[3] : nil } }
    func wasStopped(_ path: String) -> Bool { lock.withLock { stopped.contains(path) } }

    func run(_ arguments: [String], stdin: FileHandle?, stdout: FileHandle?,
             started: @escaping @Sendable (_ stop: @escaping @Sendable () -> Void) -> Void) async throws -> ADBOutput {
        lock.withLock { commands.append(arguments) }
        if arguments.first == "connect", isUnreachable { return ADBOutput(status: 0, stdout: Data("failed to connect\n".utf8), stderr: "") }
        if arguments.first == "connect" { return ADBOutput(status: 0, stdout: Data("connected to \(arguments[1])\n".utf8), stderr: "") }
        if arguments.contains("get-state") { return ADBOutput(status: 0, stdout: Data("device\n".utf8), stderr: "") }
        guard arguments.count == 4 else { return ADBOutput(status: 1, stdout: Data(), stderr: "bad call") }
        let wentOffline = lock.withLock { () -> Bool in
            defer { offlineOnce = false }
            return offlineOnce
        }
        if wentOffline { return ADBOutput(status: 1, stdout: Data(), stderr: "error: device offline") }

        let command = arguments[3]
        let quoted = command.split(separator: "'", omittingEmptySubsequences: false)
        let path = String(quoted[quoted.count - 2]) // the last quoted argument
        let data = lock.withLock { files[path] }
        if command.hasPrefix("stat -c") {
            guard let data else { return ADBOutput(status: 1, stdout: Data(), stderr: "stat: No such file") }
            return ADBOutput(status: 0, stdout: Data("\(data.count)|1700000000|81a4|\(path)\n".utf8), stderr: "")
        }
        if command.hasPrefix("cat '"), let stdout {
            guard let data else { return ADBOutput(status: 0, stdout: Data(), stderr: "cat: No such file") }
            let isStopped = StopFlag()
            started { isStopped.set(); self.lock.withLock { _ = self.stopped.insert(path) } }
            let limit = catSendsOnly ?? data.count
            try stdout.write(contentsOf: data.prefix(limit))
            if limit < data.count {
                while !isStopped.value { try await Task.sleep(for: .milliseconds(5)) }
                return ADBOutput(status: 15, stdout: Data(), stderr: "")
            }
            return ADBOutput(status: 0, stdout: Data(), stderr: "")
        }
        return ADBOutput(status: 0, stdout: Data(), stderr: "")
    }
}

private nonisolated final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isSet = false
    func set() { lock.withLock { isSet = true } }
    var value: Bool { lock.withLock { isSet } }
}

struct ADBTransportTests {
    private let cacheRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("PairfoilADBTest-\(UUID().uuidString)", isDirectory: true)

    private func pattern(_ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 7) }) }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<400 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("timed out")
    }

    @Test func parallelReadsOfOneFileShareOneStream() async throws {
        let adb = FakeADB()
        let contents = pattern(600_000)
        adb.add("/sdcard/video.mp4", contents)
        let transport = ADBTransport(address: "10.0.0.2:5555", runner: adb, cacheRoot: cacheRoot)
        defer { try? FileManager.default.removeItem(at: cacheRoot) }

        // As the NFS server does: several chunks of one file at once.
        let chunk = 128 * 1024
        let pieces = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            for index in 0..<4 {
                group.addTask { (index, try await transport.read("/sdcard/video.mp4", offset: Int64(index * chunk), length: chunk)) }
            }
            return try await group.reduce(into: [Int: Data]()) { $0[$1.0] = $1.1 }
        }
        for index in 0..<4 {
            #expect(pieces[index] == contents.subdata(in: index * chunk..<(index + 1) * chunk))
        }
        #expect(adb.cats.count == 1)
        #expect(await transport.streamsStarted == 1)
        await transport.close()
    }

    @Test func droppedStreamsStopCopyingAndCloseLeavesNoFiles() async throws {
        let adb = FakeADB()
        adb.catSendsOnly = 1000 // then the "cat" keeps going until stopped
        for index in 0..<8 { adb.add("/sdcard/f\(index)", pattern(50_000)) }
        let transport = ADBTransport(address: "10.0.0.2:5555", runner: adb, cacheRoot: cacheRoot)
        defer { try? FileManager.default.removeItem(at: cacheRoot) }

        for index in 0..<7 {
            _ = try await transport.read("/sdcard/f\(index)", offset: 0, length: 100)
            try await Task.sleep(for: .milliseconds(2)) // distinct "last read" times
        }
        // Six are kept; the least recently read one's cat was stopped.
        try await waitUntil { adb.wasStopped("/sdcard/f0") }
        for index in 1..<7 { #expect(!adb.wasStopped("/sdcard/f\(index)")) }

        let folders = try FileManager.default.contentsOfDirectory(atPath: cacheRoot.path)
        #expect(folders.count == 1)
        try await waitUntil {
            (try? FileManager.default.contentsOfDirectory(atPath: cacheRoot.appendingPathComponent(folders[0]).path).count) == 6
        }

        await transport.close()
        for index in 0..<7 { #expect(adb.wasStopped("/sdcard/f\(index)")) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: cacheRoot.path).isEmpty)
    }

    @Test func connectsOnceAndNeverChecksStateFirst() async throws {
        let adb = FakeADB()
        adb.add("/sdcard/a", Data("a".utf8))
        let transport = ADBTransport(address: "10.0.0.2:5555", runner: adb, cacheRoot: cacheRoot)
        defer { try? FileManager.default.removeItem(at: cacheRoot) }

        for _ in 0..<5 { _ = try await transport.info("/sdcard/a") }
        #expect(adb.ran.filter { $0.first == "connect" }.count == 1)
        #expect(!adb.ran.contains { $0.contains("get-state") })
        #expect(adb.ran.count == 6)

        // adb lost the phone: it connects again and the command still answers.
        adb.goOfflineOnce()
        #expect(try await transport.info("/sdcard/a").size == 1)
        #expect(adb.ran.filter { $0.first == "connect" }.count == 2)
        await transport.close()
    }

    /// Shows before anything is copied, so the drive can use SFTP instead.
    @Test func anUnreachablePhoneRefusesAnUploadAtOnce() async throws {
        let adb = FakeADB()
        adb.isUnreachable = true
        let transport = ADBTransport(address: "10.0.0.2:5555", runner: adb, cacheRoot: cacheRoot)
        await #expect(throws: ADBError.self) { _ = try await transport.beginUpload(folder: "/sdcard", name: "a") }
    }

    // MARK: Renaming and deleting, with the real shell

    private func runInShell(_ command: String) throws -> (status: Int32, error: String) {
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.standardError = errors
        try process.run()
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    @Test func renamesAndDeletesNeverEraseAFolder() throws {
        let files = FileManager.default
        defer { try? files.removeItem(at: cacheRoot) }
        func path(_ name: String) -> String { cacheRoot.appendingPathComponent(name).path }
        for folder in ["A it's", "Full", "Empty", "Leftover"] { try files.createDirectory(atPath: path(folder), withIntermediateDirectories: true) }
        for file in ["A it's/in", "Full/keep", "new", "old", "Leftover/" + PhoneUpload.temporaryName(for: "x")] {
            try Data(file.utf8).write(to: URL(fileURLWithPath: path(file)))
        }
        func move(_ from: String, _ to: String) throws -> (status: Int32, error: String) {
            try runInShell(ADBTransport.moveCommand(path(from), to: path(to)))
        }

        var result = try move("A it's", "Full")
        #expect(result.status != 0 && result.error.contains("not empty"))
        result = try move("new", "Full")
        #expect(result.status != 0 && result.error.contains("Is a directory"))
        result = try move("A it's", "old")
        #expect(result.status != 0 && result.error.contains("Not a directory"))
        result = try runInShell(ADBTransport.removeFolderCommand(path("Full")))
        #expect(result.status != 0 && result.error.contains("not empty"))
        #expect(files.fileExists(atPath: path("Full/keep")) && files.fileExists(atPath: path("new")))

        #expect(try move("A it's", "Empty").status == 0)
        #expect(files.fileExists(atPath: path("Empty/in")) && !files.fileExists(atPath: path("A it's")))
        #expect(try move("new", "old").status == 0)
        #expect(try String(contentsOfFile: path("old"), encoding: .utf8) == "new")
        #expect(try move("old", "elsewhere").status == 0)
        #expect(try runInShell(ADBTransport.removeFolderCommand(path("Leftover"))).status == 0)
        #expect(!files.fileExists(atPath: path("Leftover")))
    }
}
