//
//  ADBTransport.swift
//  Pairfoil
//
//  Phone storage over ADB, using the phone's wireless debugging and the `adb`
//  tool installed on the Mac (Android SDK or `brew install android-platform-tools`).
//  It's opt-in and meant for people who already use ADB: they enter the
//  address and port shown under Developer options › Wireless debugging.
//
//  ADB gives full access to the phone, so this only runs file commands
//  (find, stat, cat, mkdir, rm, rmdir, mv) on paths Finder asked for, each quoted.
//

import Foundation

nonisolated enum ADBError: LocalizedError {
    case notInstalled
    case unreachable(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled: String(localized: "adb isn't installed. Install it with: brew install android-platform-tools")
        case .unreachable(let detail): String(localized: "Couldn't reach the phone over wireless debugging. \(detail)")
        case .failed(let detail): detail
        }
    }
}

/// What one run of `adb` printed and how it ended.
nonisolated struct ADBOutput: Sendable {
    let status: Int32
    let stdout: Data
    let stderr: String
}

/// Runs the `adb` tool: the real one in the app, a stand-in in tests.
protocol ADBCommandRunning: Sendable {
    /// Runs adb with `arguments` until it exits. `stdin` and `stdout`, when
    /// given, replace the pipes; output written to `stdout` isn't returned.
    /// `started` is called once it's running, with a way to stop it early.
    func run(_ arguments: [String], stdin: FileHandle?, stdout: FileHandle?,
             started: @escaping @Sendable (_ stop: @escaping @Sendable () -> Void) -> Void) async throws -> ADBOutput
}

/// Runs the `adb` executable found on the Mac.
nonisolated struct ADBProcessRunner: ADBCommandRunning {
    func run(_ arguments: [String], stdin: FileHandle?, stdout: FileHandle?,
             started: @escaping @Sendable (_ stop: @escaping @Sendable () -> Void) -> Void) async throws -> ADBOutput {
        guard let adb = ADBTransport.executable else { throw ADBError.notInstalled }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: adb)
        process.arguments = arguments
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = stdout ?? outPipe
        process.standardError = errPipe
        process.standardInput = stdin ?? FileHandle.nullDevice

        return try await withCheckedThrowingContinuation { continuation in
            // Read both pipes while it runs, so a large listing can't fill a pipe and stall adb.
            let group = DispatchGroup()
            // Read on two threads; the group orders the reads before the result.
            let collected = Collected()
            group.enter()
            DispatchQueue.global().async {
                if stdout == nil { collected.set(out: outPipe.fileHandleForReading.readDataToEndOfFile()) }
                group.leave()
            }
            group.enter()
            DispatchQueue.global().async {
                collected.set(err: errPipe.fileHandleForReading.readDataToEndOfFile())
                group.leave()
            }
            process.terminationHandler = { process in
                group.notify(queue: .global()) {
                    let (out, err) = collected.values
                    continuation.resume(returning: ADBOutput(status: process.terminationStatus, stdout: out,
                                                             stderr: String(decoding: err, as: UTF8.self)))
                }
            }
            do {
                try process.run()
                started { if process.isRunning { process.terminate() } }
            } catch {
                continuation.resume(throwing: ADBError.failed("Couldn't run adb: \(error.localizedDescription)"))
            }
        }
    }
}

actor ADBTransport: PhoneFileTransport {
    /// Internal storage, which is what ADB shares here.
    static let storagePath = "/storage/emulated/0"
    static let storageName = "Internal shared storage"

    static let searchPaths: [String] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "\(home)/Library/Android/sdk/platform-tools/adb",
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
        ]
    }()

    static var executable: String? {
        let chosen = UserDefaults.standard.string(forKey: chosenPathKey)
        return ([chosen].compactMap { $0 } + searchPaths).first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Where the person said adb is, when they downloaded it from Google
    /// rather than installing it.
    static let chosenPathKey = "pairfoil_adb_path"

    /// adb in what the person picked: the tool, or the folder it came in.
    static func executable(in picked: URL) -> String? {
        [picked, picked.appendingPathComponent("adb"), picked.appendingPathComponent("platform-tools/adb")]
            .first { url in
                var isFolder: ObjCBool = false
                return url.lastPathComponent == "adb"
                    && FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && !isFolder.boolValue
                    && FileManager.default.isExecutableFile(atPath: url.path)
            }?.path
    }

    let address: String
    private let runner: any ADBCommandRunning
    /// Set by `adb connect` and trusted from then on. A command finds out
    /// soon enough when the phone has gone (adb says so on stderr), so
    /// checking first with `adb get-state` only doubled the processes spawned
    /// per file operation.
    private var isConnected = false
    /// This transport's copies of files being read; removed on close.
    private let cacheDirectory: URL

    init(address: String, runner: any ADBCommandRunning = ADBProcessRunner(),
         cacheRoot: URL = FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilADBReads", isDirectory: true)) {
        self.address = address
        self.runner = runner
        cacheDirectory = cacheRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    // MARK: - Running adb

    private func run(_ arguments: [String], stdin: FileHandle? = nil, stdout: FileHandle? = nil,
                     started: @escaping @Sendable (_ stop: @escaping @Sendable () -> Void) -> Void = { _ in }) async throws -> ADBOutput {
        try await runner.run(arguments, stdin: stdin, stdout: stdout, started: started)
    }

    private func ensureConnected() async throws {
        if isConnected { return }
        let result = try await run(["connect", address])
        let text = String(decoding: result.stdout, as: UTF8.self) + result.stderr
        guard text.contains("connected to") else {
            throw ADBError.unreachable(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        isConnected = true
    }

    /// adb's own complaints that it has no connection to the device, which
    /// it prints before running anything on the phone.
    nonisolated static func meansNotConnected(_ output: String) -> Bool {
        output.contains("offline") || output.contains("not found") || output.contains("no devices")
    }

    /// Runs a shell command on the phone and returns its output. If adb says
    /// it has lost the phone, the command never ran, so it connects again
    /// and runs it once more.
    private func shell(_ command: String, stdin: FileHandle? = nil, stdout: FileHandle? = nil,
                       started: @escaping @Sendable (_ stop: @escaping @Sendable () -> Void) -> Void = { _ in }) async throws -> Data {
        do {
            return try await shellOnce(command, stdin: stdin, stdout: stdout, started: started)
        } catch ADBError.unreachable(let detail) where Self.meansNotConnected(detail) {
            return try await shellOnce(command, stdin: stdin, stdout: stdout, started: started)
        }
    }

    private func shellOnce(_ command: String, stdin: FileHandle?, stdout: FileHandle?,
                           started: @escaping @Sendable (_ stop: @escaping @Sendable () -> Void) -> Void) async throws -> Data {
        try await ensureConnected()
        let verb = stdin != nil ? "exec-in" : (stdout != nil ? "exec-out" : "shell")
        let result = try await run(["-s", address, verb, command], stdin: stdin, stdout: stdout, started: started)
        // `shell` reports the command's exit status; exec-in/exec-out don't, so
        // for those an error message on stderr is the only sign of failure.
        let failedQuietly = verb != "shell" && (result.stderr.contains("No such file") || result.stderr.contains("Permission denied"))
        if result.status != 0 || failedQuietly {
            let output = (stdout == nil ? String(decoding: result.stdout, as: UTF8.self) : "") + result.stderr
            if output.contains("No such file") { throw SFTPError.noSuchFile }
            if output.contains("Permission denied") { throw SFTPError.permissionDenied }
            if output.contains("not empty") { throw PhoneFileError.notEmpty }
            if output.contains("Is a directory") { throw PhoneFileError.isDirectory }
            if output.contains("Not a directory") { throw PhoneFileError.notDirectory }
            if Self.meansNotConnected(output) || output.contains("closed") {
                isConnected = false
                throw ADBError.unreachable(output.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            throw ADBError.failed(output.isEmpty ? "adb exited with status \(result.status)" : output)
        }
        return result.stdout
    }

    /// Single-quotes a path for the phone's shell.
    nonisolated static func quote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func resolve(_ folder: String) -> String {
        folder == PhoneFiles.rootPath ? storagePath : folder
    }

    /// Parses `stat -c '%s|%Y|%f|%n'` lines: size, modified, raw mode (hex), path.
    nonisolated static func parse(_ output: Data) -> [RemoteFile] {
        String(decoding: output, as: UTF8.self).split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count == 4, let size = Int64(fields[0]), let seconds = TimeInterval(fields[1]),
                  let mode = UInt32(fields[2], radix: 16) else { return nil }
            let path = String(fields[3])
            return RemoteFile(path: path, name: (path as NSString).lastPathComponent,
                              isDirectory: mode & 0o170000 == 0o040000, size: size,
                              modified: Date(timeIntervalSince1970: seconds))
        }
    }

    private static let statFormat = "'%s|%Y|%f|%n'"

    // MARK: - PhoneFileTransport

    func list(_ path: String) async throws -> [RemoteFile] {
        let folder = Self.resolve(path)
        let output = try await shell("find \(Self.quote(folder)) -mindepth 1 -maxdepth 1 -exec stat -c \(Self.statFormat) {} + 2>/dev/null; true")
        return Self.parse(output)
    }

    func info(_ path: String) async throws -> RemoteFile {
        if path == PhoneFiles.rootPath {
            return RemoteFile(path: path, name: Self.storageName, isDirectory: true, size: 0, modified: nil)
        }
        guard let file = Self.parse(try await shell("stat -c \(Self.statFormat) \(Self.quote(path))")).first else {
            throw SFTPError.noSuchFile
        }
        return file
    }

    func download(_ path: String, to fileDescriptor: Int32) async throws {
        let expected = try await info(path).size
        let sink = FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: false)
        _ = try await shell("cat \(Self.quote(path))", stdout: sink)
        let written = lseek(fileDescriptor, 0, SEEK_END)
        guard written == expected else {
            throw ADBError.failed("The download from the phone stopped early.")
        }
    }

    // MARK: Reads

    /// A file being streamed from the phone into a local cache file. ADB can't
    /// read from an arbitrary position cheaply, so a read waits until the
    /// stream has passed it.
    private final class Stream: @unchecked Sendable {
        let url: URL
        let size: Int64
        private let lock = NSLock()
        private var isFinished = false
        private var error: Error?
        private var stopCommand: (@Sendable () -> Void)?
        private var isStopped = false
        var used = Date()

        init(url: URL, size: Int64) {
            self.url = url
            self.size = size
        }

        var finished: Bool { lock.withLock { isFinished } }
        var failure: Error? { lock.withLock { error } }

        func finish(failure: Error?) {
            lock.withLock {
                isFinished = true
                error = failure
            }
        }

        /// Called once `cat` is running; stops it at once if `stop` came first.
        func started(_ stop: @escaping @Sendable () -> Void) {
            let stopNow = lock.withLock { () -> Bool in
                stopCommand = stop
                return isStopped
            }
            if stopNow { stop() }
        }

        /// Ends the `cat`: an evicted or closed stream would otherwise copy
        /// the rest of the file, possibly gigabytes, into a deleted file.
        func stop() {
            let stop = lock.withLock { () -> (@Sendable () -> Void)? in
                isStopped = true
                return stopCommand
            }
            stop?()
        }

        var available: Int64 {
            (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        }
    }

    /// Streams by path, each held first as the task that opens it. The entry
    /// goes in before the first suspension, so the NFS server's parallel
    /// reads of one file share one `cat` instead of each starting its own.
    private struct Entry {
        let id = UUID()
        let opening: Task<Stream, Error>
        /// Set once it has opened.
        var stream: Stream?
    }
    private var streams: [String: Entry] = [:]
    private static let maxStreams = 6
    /// How many `cat`s this transport has started, for tests.
    private(set) var streamsStarted = 0

    func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        let stream = try await stream(for: path)
        stream.used = Date()
        let end = min(offset + Int64(length), stream.size)
        guard offset < end else { return Data() }

        let deadline = Date().addingTimeInterval(120)
        while stream.available < end, !stream.finished {
            if Date() > deadline { throw ADBError.failed("Reading from the phone timed out.") }
            try await Task.sleep(for: .milliseconds(30))
        }
        if let failure = stream.failure { throw failure }

        let handle = try FileHandle(forReadingFrom: stream.url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: Int(end - offset)) ?? Data()
    }

    private func stream(for path: String) async throws -> Stream {
        if let entry = streams[path] {
            if let stream = try? await entry.opening.value, stream.failure == nil { return stream }
            // It failed. Start over, unless another read already has.
            if let current = streams[path], current.id != entry.id { return try await current.opening.value }
            discard(path)
        }

        let entry = Entry(opening: Task { try await self.openStream(path) })
        streams[path] = entry
        do {
            let stream = try await entry.opening.value
            if streams[path]?.id == entry.id {
                streams[path]?.stream = stream
                evictIfFull(keeping: path)
            }
            return stream
        } catch {
            if streams[path]?.id == entry.id { streams[path] = nil }
            throw error
        }
    }

    private func openStream(_ path: String) async throws -> Stream {
        let size = try await info(path).size
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let url = cacheDirectory.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let stream = Stream(url: url, size: size)
        let sink = try FileHandle(forWritingTo: url)
        streamsStarted += 1
        Task {
            do {
                _ = try await self.shell("cat \(Self.quote(path))", stdout: sink, started: { stream.started($0) })
                stream.finish(failure: nil)
            } catch {
                stream.finish(failure: error)
            }
            try? sink.close()
        }
        return stream
    }

    /// Keeps a few files; stops and deletes the least recently read. One
    /// still opening was just asked for, so it's never the one dropped.
    private func evictIfFull(keeping path: String) {
        while streams.count > Self.maxStreams {
            let candidates = streams.compactMap { key, entry in
                key == path ? nil : entry.stream.map { (key, $0.used) }
            }
            guard let oldest = candidates.min(by: { $0.1 < $1.1 }) else { return }
            discard(oldest.0)
        }
    }

    /// Stops a stream's `cat` and deletes its copy.
    private func discard(_ path: String) {
        guard let entry = streams.removeValue(forKey: path) else { return }
        Task {
            guard let stream = try? await entry.opening.value else { return }
            stream.stop()
            try? FileManager.default.removeItem(at: stream.url)
        }
    }

    /// Drops the cached copies of a path that changed, and of what's in it.
    func invalidate(_ path: String) async { discardAll(in: path) }

    private func discardAll(in path: String) {
        for key in streams.keys where isPath(key, in: path) { discard(key) }
    }

    func beginUpload(folder: String, name: String) async throws -> any PhoneFileWriter {
        // Nothing is sent until the end, so a phone that can't be reached has
        // to show now, while the caller can still use SFTP instead.
        try await ensureConnected()
        return ADBFileWriter(transport: self, temporary: joinPath(Self.resolve(folder), PhoneUpload.temporaryName(for: name)))
    }

    /// Sends a whole file to `temporary`, checks it, and moves it over the target.
    fileprivate func upload(from fileDescriptor: Int32, size: Int64, temporary: String,
                            target: PhoneUpload.Target) async throws -> RemoteFile {
        lseek(fileDescriptor, 0, SEEK_SET)
        let source = FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: false)
        _ = try await shell("cat > \(Self.quote(temporary))", stdin: source)
        let written = try await info(temporary)
        guard written.size == size else {
            _ = try? await shell("rm -f \(Self.quote(temporary))")
            throw ADBError.failed("The upload to the phone stopped early.")
        }
        let (folder, name) = try await target()
        let path = joinPath(Self.resolve(folder), name)
        discardAll(in: path)
        _ = try await shell(Self.moveCommand(temporary, to: path))
        return try await info(path)
    }

    fileprivate func removeTemporary(_ temporary: String) async {
        _ = try? await shell("rm -f \(Self.quote(temporary))")
    }

    func makeDirectory(folder: String, name: String) async throws -> RemoteFile {
        let path = joinPath(Self.resolve(folder), name)
        _ = try await shell("mkdir \(Self.quote(path))")
        return try await info(path)
    }

    func delete(_ path: String, isDirectory: Bool) async throws {
        discardAll(in: path)
        _ = try await shell(isDirectory ? Self.removeFolderCommand(path) : "rm -f \(Self.quote(path))")
    }

    func move(_ path: String, toFolder folder: String, name: String) async throws -> RemoteFile {
        let destination = joinPath(Self.resolve(folder), name)
        discardAll(in: path)
        discardAll(in: destination)
        _ = try await shell(Self.moveCommand(path, to: destination))
        return try await info(destination)
    }

    /// Renames as rename(2) does. On its own, `mv` puts the source inside a
    /// folder that has the target's name. `mv -f` replaces a file in one step;
    /// rmdir deletes a folder only if it's empty. "-ef" is the same file under
    /// another spelling: Android's shared storage ignores case.
    nonisolated static func moveCommand(_ source: String, to destination: String) -> String {
        let from = quote(source), to = quote(destination)
        return "if [ -e \(to) ] && ! [ \(from) -ef \(to) ]; then "
            + "if [ -d \(from) ]; then [ -d \(to) ] || { echo 'Not a directory' >&2; exit 1; }; \(removeFolderCommand(destination)) || exit 1; "
            + "elif [ -d \(to) ]; then echo 'Is a directory' >&2; exit 1; fi; fi; "
            + "mv -f \(from) \(to)"
    }

    /// Deletes a folder if it's empty but for what cut-off uploads left there,
    /// which the drive never shows.
    nonisolated static func removeFolderCommand(_ path: String) -> String {
        "{ rm -f \(quote(path))/.pairfoil-*.part; rmdir \(quote(path)); }"
    }

    func space(_ path: String) async throws -> PhoneSpace? {
        let output = try await shell("stat -f -c '%S %b %a' \(Self.quote(Self.resolve(path)))")
        return Self.parseSpace(output)
    }

    /// Parses `stat -f -c '%S %b %a'`: block size, total blocks, blocks free to apps.
    nonisolated static func parseSpace(_ output: Data) -> PhoneSpace? {
        let fields = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isWhitespace).compactMap { UInt64($0) }
        guard fields.count == 3 else { return nil }
        return PhoneSpace(total: fields[0].multipliedReportingOverflow(by: fields[1]).partialValue,
                          free: fields[0].multipliedReportingOverflow(by: fields[2]).partialValue)
    }

    /// Stops every `cat` still copying and deletes the copies, which would
    /// otherwise stay in the temporary folder until the Mac restarts.
    func close() async {
        let open = Array(streams.values)
        streams.removeAll()
        for entry in open {
            if let stream = try? await entry.opening.value { stream.stop() }
        }
        try? FileManager.default.removeItem(at: cacheDirectory)
    }
}

/// An upload over ADB. adb can't write into a file at an offset, so the
/// whole file goes in one `cat` when it's finished.
actor ADBFileWriter: PhoneFileWriter {
    private let transport: ADBTransport
    private let temporary: String

    nonisolated var writesAsItGoes: Bool { false }

    init(transport: ADBTransport, temporary: String) {
        self.transport = transport
        self.temporary = temporary
    }

    func write(_ data: Data, at offset: Int64) async throws {}

    func finish(from fileDescriptor: Int32, size: Int64, folder: String, name: String,
                modified: Date?) async throws -> RemoteFile {
        try await finish(from: fileDescriptor, size: size, modified: modified) { (folder, name) }
    }

    func finish(from fileDescriptor: Int32, size: Int64, modified: Date?,
                target: @escaping PhoneUpload.Target) async throws -> RemoteFile {
        try await transport.upload(from: fileDescriptor, size: size, temporary: temporary, target: target)
    }

    func abort() async {
        await transport.removeTemporary(temporary)
    }
}

/// A command's output, read on two threads.
private nonisolated final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data()
    private var err = Data()

    func set(out data: Data) { lock.withLock { out = data } }
    func set(err data: Data) { lock.withLock { err = data } }
    var values: (Data, Data) { lock.withLock { (out, err) } }
}
