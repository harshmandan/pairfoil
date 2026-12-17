//
//  PhoneMount.swift
//  Pairfoil
//
//  Mounts a phone as a drive: starts its NFS server on loopback, gives it a
//  local-only Bonjour name (so Finder shows "motorola-edge-50.local" rather
//  than 127.0.0.1), and mounts the share, named after the phone, with
//  mount_nfs. No administrator password is needed for any of it.
//
//  The mount is "soft": if Pairfoil stops answering, file operations fail after
//  a timeout instead of hanging Finder. Pairfoil unmounts when the phone
//  disconnects and when it quits, and cleans up after a crash at launch.
//
//  Pairfoil never looks inside a mounted drive itself. macOS asks the user
//  whether an app may "access files on a network volume" the first time that
//  app, or a tool it starts, lists or opens anything on one. Mounting,
//  unmounting and reading the mount table don't count; listing does, and so
//  does handing the drive to Finder through NSWorkspace, LaunchServices or
//  `open` (see FinderOpener). Finder's own reads are Finder's.
//

import AppKit
import dnssd
import Foundation

nonisolated enum MountError: LocalizedError {
    case mountFailed(String)

    var errorDescription: String? {
        switch self {
        case .mountFailed(let detail): String(localized: "Couldn't mount the phone: \(detail)")
        }
    }
}

@MainActor
final class PhoneMount {
    let deviceId: String
    /// The phone's name as it was when mounted.
    let phoneName: String
    /// The drive's name: the phone's, or "Pixel 9 2" for a second one.
    let name: String
    let mountPoint: URL
    private let server: PhoneNFSServer
    private let router: PhoneFilesRouter
    private var hostName: LocalHostName?
    private var watcher: Process?

    /// Read by every drive's watcher. Nothing is written; it reaches end of
    /// file when Pairfoil exits, however it exits.
    private static let lifeline = Lifeline()

    /// Unmounts the drive once Pairfoil has gone. After a crash or force-quit
    /// its server is gone with it, and macOS would show "Server connections
    /// interrupted" until the drive was ejected by hand. A clean quit or an
    /// eject stops the watcher first.
    private static let watcherScript = """
    trap 'exit 0' TERM
    while read -r _; do :; done
    /sbin/umount "$1" 2>/dev/null || /sbin/umount -f "$1"
    /bin/rmdir "$1"
    """

    /// Where phones are mounted. Kept out of the way; Finder lists the drives by name.
    /// Its existence also tells PhoneFilesController a drive was mounted before.
    static var mountsDirectory: URL { DeviceStorage.standard.mountsRoot }

    /// `driveName` is from `driveName(for:paired:inUse:)`.
    init(deviceId: String, phoneName: String, driveName: String, router: PhoneFilesRouter) {
        self.deviceId = deviceId
        self.phoneName = phoneName
        self.router = router
        name = driveName
        mountPoint = Self.mountsDirectory.appendingPathComponent(self.name, isDirectory: true)
        server = PhoneNFSServer(name: self.name, deviceId: deviceId, router: router)
    }

    func mount() async throws {
        let port: UInt16
        do {
            port = try await server.start()
        } catch {
            await server.stop()
            throw error
        }

        let host = LocalHostName.register(for: name)
        hostName = host
        var serverName = host?.name ?? "localhost"
        // The name is registered with mDNSResponder, which takes a moment
        // to answer for it; mount_nfs started at once could fail with
        // "can't resolve host" (seen on another Mac).
        if let host, !(await LocalHostName.waitUntilResolvable(host.name)) {
            PairfoilLog("[Files] \(host.name) didn't resolve in time; mounting from localhost")
            serverName = "localhost"
        }

        try? FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        var result = await Self.run("/sbin/mount_nfs", ["-o", Self.mountOptions(port: port),"\(serverName):\(server.exportPath)", mountPoint.path])
        // Still unresolved by mount_nfs: once more from localhost, which
        // always resolves. Finder then names the server "localhost".
        if result.status != 0, serverName != "localhost", Self.isUnresolvedHost(result.output) {
            PairfoilLog("[Files] mount_nfs couldn't resolve \(serverName); trying localhost")
            serverName = "localhost"
            result = await Self.run("/sbin/mount_nfs", ["-o", Self.mountOptions(port: port), "localhost:\(server.exportPath)", mountPoint.path])
        }
        guard result.status == 0 else {
            await server.stop()
            hostName?.remove()
            hostName = nil
            throw MountError.mountFailed(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        PairfoilLog("[Files] Mounted \(name) from \(serverName) port \(port)")
        startWatcher()
    }

    /// Tells `observer` how many files are on their way to the phone, and
    /// which couldn't be copied.
    func observeUploads(_ observer: @escaping @Sendable (PhoneNFSServer.UploadEvent) -> Void) async {
        await server.setObserver(observer)
    }

    /// Whether mount_nfs failed because it couldn't look the server's name up.
    nonisolated static func isUnresolvedHost(_ output: String) -> Bool {
        output.contains("can't resolve host") || output.contains("no usable addresses")
    }

    /// Returns once every upload under way is done or has failed.
    func finishUploads() async {
        await server.finishUploads()
    }

    nonisolated static func mountOptions(port: UInt16) -> String {
        // The timeouts stay as they were: the server now answers every call
        // within a few seconds (PhoneNFSServer.maxReplyWait) however long an
        // upload takes, so a longer timeout would only make a server that
        // really stopped answering hang Finder for longer.
        [
            "vers=3", "tcp", "port=\(port)", "mountport=\(port)",
            "soft", "intr", "timeo=100", "retrans=5",       // give up after ~50 s, never hang
            "locallocks", "nonegnamecache",
            "rsize=131072", "wsize=262144", "readahead=1",   // Pairfoil decides how far to read ahead
            // Folders checked again every 30 s rather than 10: each check
            // can wake the phone's radio.
            "acregmax=10", "acdirmax=30",
        ].joined(separator: ",")
    }

    private func startWatcher() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", Self.watcherScript, "sh", mountPoint.standardizedFileURL.path]
        process.standardInput = Self.lifeline.input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            watcher = process
        } catch {
            PairfoilLog("[Files] Couldn't start the drive watcher: \(error.localizedDescription)")
        }
    }

    private func stopWatcher() {
        watcher?.terminate()
        watcher = nil
    }

    /// Takes the drive out of Finder. Its server still runs, for the files on
    /// their way to the phone; `close` must follow.
    func unmount() async {
        // Off the main thread: a polite unmount waits for the drive to flush,
        // and answering the drive can need the main thread.
        stopWatcher()
        let mountPoint = mountPoint
        let cleanly = await Task.detached { () -> Bool in
            if Self.politeUnmount(mountPoint) { return true }
            Self.forceUnmount(mountPoint)
            return false
        }.value
        await server.driveUnmounted(cleanly: cleanly)
        PairfoilLog("[Files] Unmounted \(name)")
    }

    /// The drive is out of Finder: finishes the uploads under way, for at
    /// most `limit` and only while the phone is `reachable`, then stops the
    /// server and its session with the phone.
    func close(finishingFor limit: Duration, while reachable: @escaping @Sendable () async -> Bool) async {
        stopWatcher()
        hostName?.remove()
        hostName = nil
        Self.removeMountPoint(mountPoint)
        await server.finishUploads(within: limit, while: reachable)
        // Before the session: cancelled uploads remove their temporary files through it.
        await server.stop()
        await router.close()
    }

    /// Unmounts synchronously, for when Pairfoil is quitting.
    func unmountNow() {
        stopWatcher()
        Self.forceUnmount(mountPoint)
        hostName?.remove()
        Self.removeMountPoint(mountPoint)
    }

    // MARK: - Helpers

    /// The phone's name as one safe path component: no "/", no leading dot,
    /// never "..". macOS shows ":" for "/" in names anyway.
    static func mountName(_ name: String?) -> String {
        SafeFilename.sanitize(name?.replacingOccurrences(of: "/", with: "-"), fallback: "Phone")
    }

    /// The name for a phone's drive: the phone's own, as one safe path
    /// component. Phones that share a name are numbered by device ID, so each
    /// gets the same one every time; a name another drive is using now is
    /// skipped. Compared without case, as the Mac's disk does.
    static func driveName(for deviceId: String, paired: [String: String], inUse: Set<String>) -> String {
        let name = mountName(paired[deviceId])
        let sameName = paired.filter { mountName($0.value).lowercased() == name.lowercased() }.keys.sorted()
        let taken = Set(inUse.map { $0.lowercased() })
        var number = (sameName.firstIndex(of: deviceId) ?? 0) + 1
        func candidate() -> String { number == 1 ? name : "\(name) \(number)" }
        while taken.contains(candidate().lowercased()) { number += 1 }
        return candidate()
    }

    /// Unmounts unless something has a file open there, which then may not
    /// be written completely.
    nonisolated static func politeUnmount(_ url: URL) -> Bool {
        Darwin.unmount(url.standardizedFileURL.path, 0) == 0
    }

    /// Unmounts with the system call rather than diskutil, which waits on a
    /// server that's gone. Tries politely first, then forces it (an open file
    /// can't be kept anyway once the phone is gone).
    @discardableResult
    nonisolated static func forceUnmount(_ url: URL) -> Bool {
        politeUnmount(url) || Darwin.unmount(url.standardizedFileURL.path, MNT_FORCE) == 0
    }

    /// Removes an empty mount folder. Never a recursive delete: if the drive
    /// were somehow still mounted, that would delete files on the phone.
    nonisolated static func removeMountPoint(_ url: URL) {
        Darwin.rmdir(url.standardizedFileURL.path)
    }

    /// Whether a phone drive is mounted at `url`. Read from the kernel's
    /// mount table, never from the drive: anything in Pairfoil that looks
    /// inside a network volume makes macOS ask whether Pairfoil may access
    /// files on a network volume.
    static func isMounted(_ url: URL) -> Bool {
        MountTable.isPhoneDrive(at: url.standardizedFileURL.path, in: MountTable.current())
    }

    /// Unmounts phones left mounted by a previous run that didn't quit cleanly.
    static func cleanUpStaleMounts() {
        // Another copy of Pairfoil (a development build, say) may be serving
        // those drives right now; they're only leftovers when it's alone.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        guard others.isEmpty else {
            PairfoilLog("[Files] Another Pairfoil is running; leaving its phone drives alone")
            return
        }
        let directory = mountsDirectory.standardizedFileURL.path
        for path in MountTable.phoneDrives(under: directory, in: MountTable.current()) {
            forceUnmount(URL(fileURLWithPath: path))
            PairfoilLog("[Files] Unmounted leftover \(path)")
        }
        // Lists the local folder the drives were mounted on, not a drive:
        // the leftovers were unmounted above, and an empty folder is all
        // that's removed.
        if let leftovers = try? FileManager.default.contentsOfDirectory(atPath: directory) {
            for item in leftovers { removeMountPoint(URL(fileURLWithPath: directory + "/" + item)) }
        }
    }

    private static func run(_ tool: String, _ arguments: [String]) async -> (status: Int32, output: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: runNow(tool, arguments))
            }
        }
    }

    nonisolated private static func runNow(_ tool: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
    }
}

/// The kernel's list of mounted file systems. getmntinfo with MNT_NOWAIT
/// returns what the kernel already holds and asks nothing of the file
/// systems, so it neither touches a phone drive (which would make macOS ask
/// about network volumes) nor waits on one whose server has gone.
nonisolated enum MountTable {
    struct Entry: Equatable {
        /// Where it's mounted.
        let path: String
        /// The file system type: "nfs" for a phone drive.
        let type: String
    }

    static func current() -> [Entry] {
        var pointer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&pointer, MNT_NOWAIT)
        guard let pointer, count > 0 else { return [] }
        return (0..<Int(count)).map { index in
            Entry(path: string(pointer[index].f_mntonname), type: string(pointer[index].f_fstypename))
        }
    }

    /// Whether a phone drive (an NFS mount) is at `path`. The empty folder
    /// left when it's unmounted, or another kind of disk there, isn't one.
    static func isPhoneDrive(at path: String, in entries: [Entry]) -> Bool {
        entries.contains { $0.type == "nfs" && $0.path == path }
    }

    /// The phone drives mounted inside `directory`.
    static func phoneDrives(under directory: String, in entries: [Entry]) -> [String] {
        let prefix = directory.hasSuffix("/") ? directory : directory + "/"
        return entries.filter { $0.type == "nfs" && $0.path.hasPrefix(prefix) }.map(\.path)
    }

    /// A fixed-size C string field of statfs, without reading past its end.
    private static func string<T>(_ field: T) -> String {
        withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

/// A Bonjour host name pointing at 127.0.0.1, registered on this Mac only
/// (never announced on the network), so the drive's server has a readable name.
@MainActor
final class LocalHostName {
    let name: String
    private var connection: DNSServiceRef?
    private var record: DNSRecordRef?
    private static var taken = Set<String>()

    private init(name: String) {
        self.name = name
    }

    static func register(for deviceName: String) -> LocalHostName? {
        var base = deviceName.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        while base.contains("--") { base = base.replacingOccurrences(of: "--", with: "-") }
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if base.isEmpty { base = "phone" }

        var candidate = base
        var suffix = 2
        while taken.contains(candidate) {
            candidate = "\(base)-\(suffix)"
            suffix += 1
        }

        let host = LocalHostName(name: candidate + ".local")
        var connection: DNSServiceRef?
        guard DNSServiceCreateConnection(&connection) == kDNSServiceErr_NoError, let connection else { return nil }
        var address: [UInt8] = [127, 0, 0, 1]
        var record: DNSRecordRef?
        let status = DNSServiceRegisterRecord(
            connection, &record, DNSServiceFlags(kDNSServiceFlagsShared),
            UInt32(kDNSServiceInterfaceIndexLocalOnly), host.name,
            UInt16(kDNSServiceType_A), UInt16(kDNSServiceClass_IN), 4, &address, 120,
            { _, _, _, _, _ in }, nil
        )
        guard status == kDNSServiceErr_NoError else {
            DNSServiceRefDeallocate(connection)
            return nil
        }
        DNSServiceSetDispatchQueue(connection, .main)
        host.connection = connection
        host.record = record
        taken.insert(candidate)
        return host
    }

    /// Waits, off the main thread, until `name` resolves, for at most
    /// `timeout` seconds. True once it does.
    nonisolated static func waitUntilResolvable(_ name: String, timeout: TimeInterval = 3) async -> Bool {
        await Task.detached(priority: .utility) {
            let deadline = Date.now.addingTimeInterval(timeout)
            repeat {
                var hints = addrinfo()
                hints.ai_family = AF_INET
                var result: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo(name, nil, &hints, &result)
                if let result { freeaddrinfo(result) }
                if status == 0 { return true }
                try? await Task.sleep(for: .milliseconds(100))
            } while Date.now < deadline
            return false
        }.value
    }

    func remove() {
        if let connection {
            DNSServiceRefDeallocate(connection)
            self.connection = nil
        }
        Self.taken.remove(String(name.dropLast(".local".count)))
    }
}
