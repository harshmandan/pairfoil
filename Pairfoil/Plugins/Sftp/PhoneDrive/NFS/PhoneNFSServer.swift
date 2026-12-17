//
//  PhoneNFSServer.swift
//  Pairfoil
//
//  An NFS version 3 server (RFC 1813, plus the MOUNT protocol) on the Mac's
//  loopback interface, backed by the phone's storage through SFTP or ADB.
//  macOS mounts it as a drive named after the phone; see PhoneMount.
//
//  - Reads fetch only what's asked for, in 128 KB chunks with read-ahead, so
//    videos start playing while the rest is still on the phone.
//  - Writes land in a local file and go on to the phone as they arrive,
//    into a hidden temporary file that replaces the real one once writing
//    stops (see PhoneFileWriter). A failed copy leaves the phone's earlier
//    version, never a partial file.
//  - macOS's own metadata files ("._*" and .DS_Store) stay on the Mac.
//

import Foundation

private nonisolated enum NFSStatus: UInt32 {
    case ok = 0
    case noEntry = 2
    case io = 5
    case access = 13
    case exists = 17
    case notDirectory = 20
    case isDirectory = 21
    case invalid = 22
    case nameTooLong = 63
    case notEmpty = 66
    case stale = 70
    case badHandle = 10001
    case badCookie = 10003
    case notSupported = 10004
    case serverFault = 10006
}

private nonisolated struct NFSFailure: Error {
    let status: NFSStatus
}

/// Where the server's phone operations go: PhoneFilesRouter in the app, a
/// stand-in phone in tests. `operation` is `@Sendable` because it runs on
/// the router's actor, not the caller's.
protocol PhoneFileRouting: Actor {
    func run<T: Sendable>(_ operation: @Sendable (any PhoneFileTransport) async throws -> T) async throws -> T
    /// `path` changed: every way to the phone drops what it keeps of it.
    func invalidate(_ path: String) async
}

extension PhoneFilesRouter: PhoneFileRouting {}

actor PhoneNFSServer {
    private static let nfsProgram: UInt32 = 100003
    private static let mountProgram: UInt32 = 100005
    /// Reads fetch 128 KB at a time, so peeking at a file (as Finder does
    /// for previews) costs little; reading in order grows the read-ahead.
    private static let chunkSize = 128 * 1024
    private static let maxReadAhead = 16          // chunks, i.e. 2 MB
    private static let maxPrefetches = 4
    /// A listing younger than this is used as is; older but usable ones are
    /// served immediately while a fresh copy loads in the background.
    private static let listingFresh: TimeInterval = 5
    private static let listingUsable: TimeInterval = 120

    /// The one path MNT hands out the root for. It carries 128 random bits,
    /// made fresh for each mount and given only to mount_nfs, so a process
    /// that finds the port by scanning loopback can't mount the phone. It
    /// isn't a password: `mount` lists every mount's source to any local user,
    /// so the uid check in RPCServer is the other half.
    let exportPath: String

    /// "/<secret>/<name>": Finder names an NFS volume after the export path's
    /// last component, so the name has to come last.
    nonisolated static func makeExportPath(name: String) -> String {
        // SystemRandomNumberGenerator is arc4random on Apple platforms: cryptographically secure.
        var random = SystemRandomNumberGenerator()
        let secret = (0..<2).map { _ in String(format: "%016llx", random.next() as UInt64) }.joined()
        return "/" + secret + "/" + name
    }

    private let router: any PhoneFileRouting
    private let rpc: RPCServer
    private let fsid: UInt64
    private let session: UInt64 = .random(in: 1...UInt64.max)
    private let writeVerifier: UInt64 = .random(in: 1...UInt64.max)
    private let uid = getuid(), gid = getgid()

    // File handles: a random session number plus a per-path number.
    private var paths: [UInt64: String] = [1: PhoneFiles.rootPath]
    private var ids: [String: UInt64] = [PhoneFiles.rootPath: 1]

    private var listings: [String: (files: [RemoteFile], fetched: Date)] = [:]

    /// A folder as the drive shows it: the phone's listing plus files that so
    /// far exist only on the Mac, sorted as Finder sorts, with an index by
    /// name. Built when a folder's contents change, not on every call:
    /// opening a folder of 5,000 photos makes about 5,000 LOOKUPs, which
    /// each searched the whole listing, and dozens of READDIR pages, which
    /// each sorted it again.
    ///
    /// A view never changes once built, and READDIR pages are served from the
    /// view the first page came from, named by `version` in the cookie
    /// verifier. A listing refreshed mid-way through can then neither skip
    /// nor repeat entries for a client paging through it.
    private final class FolderView {
        let version: UInt64
        let entries: [RemoteFile]
        let byName: [String: RemoteFile]

        init(version: UInt64, entries: [RemoteFile]) {
            self.version = version
            self.entries = entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            byName = Dictionary(entries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }
    /// The current view of each folder; nil when it must be built again.
    private var views: [String: FolderView] = [:]
    /// Recent views by version, for clients still paging through one.
    private var recentViews: [UInt64: FolderView] = [:]
    private var recentViewOrder: [UInt64] = []
    private static let recentViewLimit = 64
    private var nextViewVersion: UInt64 = 1
    /// Folders whose saved Finder metadata has been read from disk.
    private var metadataLoaded = Set<String>()

    /// What the root lists, and, with one storage volume, that volume's real
    /// path (the root shows its contents).
    private var rootEntries = Set<String>()
    private var volumeRoot: String?
    private var attributes: [String: RemoteFile] = [:]
    private var chunks = ChunkCache(limit: 128 * 1024 * 1024)
    /// Chunks on their way from the phone, by path and index. One that isn't
    /// here any more when it arrives is from before the file changed, so it
    /// isn't kept.
    private struct ChunkLoad {
        let id: UInt64
        let task: Task<Data, Error>
    }
    private var chunkLoads: [String: [Int64: ChunkLoad]] = [:]
    private var nextChunkLoad: UInt64 = 0
    /// Paths the transports are being told to drop their handles for. Reads
    /// wait for it, or they'd use a handle to the file's old contents.
    private var invalidations: [String: Task<Void, Never>] = [:]

    /// A folder listing on its way from the phone.
    private final class ListingLoad {
        var task: Task<[RemoteFile], Error>?
        /// What the Mac changed in the folder meanwhile. The phone may have
        /// read the folder before or after each change, so they're applied
        /// to its answer, or a deleted file would come back.
        private var removed = Set<String>()
        private var added: [String: RemoteFile] = [:]

        func note(removed path: String) {
            removed.insert(path)
            added[path] = nil
        }

        func note(added file: RemoteFile) {
            removed.remove(file.path)
            added[file.path] = file
        }

        func corrected(_ files: [RemoteFile]) -> [RemoteFile] {
            guard !removed.isEmpty || !added.isEmpty else { return files }
            return files.filter { !removed.contains($0.path) && added[$0.path] == nil } + added.values
        }
    }
    private var listingLoads: [String: ListingLoad] = [:]
    /// Counts the changes made from the Mac, so an answer about one file that
    /// was asked for before a change isn't kept after it.
    private var changeCount = 0
    /// Per file: where the last read ended and how far ahead to fetch.
    private var readPattern: [String: (end: Int64, window: Int)] = [:]
    private var prefetching = 0
    /// Fetches from the phone run at most four at a time, so previews being
    /// generated for a whole folder can't crowd out what you actually opened.
    private static let maxFetches = 4
    private var activeFetches = 0
    private var waitingFetches: [CheckedContinuation<Void, Never>] = []
    private var stats = Stats()

    private struct Stats {
        var reads = 0, servedBytes = 0, fetchedBytes = 0, listings = 0, files = Set<String>()
        var isEmpty: Bool { reads == 0 && listings == 0 }
    }

    /// Files being written, held on the Mac until uploaded.
    ///
    /// A Staged owns its descriptor and closes it when the last reference
    /// goes. Whatever uses `descriptor` across a suspension (an upload, a
    /// download) must hold the Staged itself, not just the number: once it's
    /// closed, the next file opened can get the same number, and an upload
    /// still reading it would send that file's bytes under this one's name.
    private final class Staged {
        var url: URL
        let descriptor: Int32
        /// Finder's own files, kept on the Mac across mounts.
        var persistent = false
        var size: Int64 = 0
        var modified = Date()
        var dirty = true
        /// Counts writes, so an upload knows whether what it sent is still
        /// the latest. Size alone misses a write that overwrites in place.
        var generation = 0
        var lastWrite = Date()
        /// What's been written here but not yet sent to the phone.
        var unsent = ByteRanges()
        /// The upload under way, or one that failed.
        var upload: Upload?
        /// What the phone has, once it's uploaded.
        var landed: RemoteFile?

        init(url: URL, descriptor: Int32) {
            self.url = url
            self.descriptor = descriptor
        }

        deinit {
            close(descriptor)
            if !persistent { try? FileManager.default.removeItem(at: url) }
        }
    }
    private var staged: [String: Staged] = [:]

    /// A phone file being fetched so part of it can be changed. WRITEs to one
    /// file come several at a time, and share it.
    private final class StagingLoad {
        /// Follows a RENAME.
        var path: String
        var task: Task<Void, Error>?
        var file: Staged?
        /// The file was deleted on the Mac meanwhile.
        var isDiscarded = false

        init(path: String) { self.path = path }
    }
    private var stagingLoads: [String: StagingLoad] = [:]
    /// Paths a RENAME is moving on the phone right now: for a moment, the
    /// phone says there's nothing at the old name.
    private var movingPaths: [String] = []

    /// One staged file on its way to the phone.
    private final class Upload {
        let id = UUID()
        /// Where it ends up: a real phone folder and a name. A RENAME while
        /// it's still going changes these.
        var folder: String
        var name: String
        var writer: (any PhoneFileWriter)?
        /// The temporary file it's written to; see `reserveTemporary`.
        var temporary: String?
        /// Cancelled: it must not be put in place any more.
        var isCancelled = false
        /// Cancelled because the file was deleted: if it was just being put
        /// in place, it's deleted there.
        var deleteIfLanded = false
        /// The path it's being put in place at, while that happens. Nothing
        /// else may be put there or moved there meanwhile.
        var placing: String?
        /// How many RENAMEs are moving it, or a folder it's in, on the phone.
        /// It isn't put in place until they're done.
        var holds = 0
        /// The `Staged.generation` that reached the phone last.
        var landedGeneration: Int?
        /// The file shrank: the phone's temporary copy has bytes past the new
        /// end, so it's written again from the start.
        var restart = false
        var failure: Error?
        var attempts = 0
        var task: Task<Void, Never>?

        init(folder: String, name: String) {
            self.folder = folder
            self.name = name
        }

        var path: String { joinPath(folder, name) }
    }
    /// Every upload whose task hasn't ended, cancelled ones included.
    private var running: [UUID: (staging: Staged, upload: Upload)] = [:]
    private var temporaries = Set<String>()

    /// The file was written to, or moved with its folder, just as its upload
    /// was going to be put in place: it's sent again instead.
    private struct UploadOutdated: Error {}

    // Each NFS reply must come well inside the mount's timeout (timeo=100,
    // ten seconds, then retries; see PhoneMount.mountOptions) or macOS
    // reports the server as not responding, and a soft mount then fails the
    // call. So no call waits for a whole upload any more: a WRITE waits only
    // while more than `maxUnsent` is queued for the phone, and a COMMIT only
    // for what's queued to be sent, each for at most `maxReplyWait`.

    /// How far local writes may run ahead of the upload. It keeps Finder's
    /// progress bar close to what has reached the phone, and keeps the last
    /// COMMIT short.
    private static let maxUnsent: Int64 = 32 * 1024 * 1024
    private static let maxReplyWait: Duration = .seconds(5)
    /// Bytes per write to the phone.
    private static let uploadPiece: Int64 = 1024 * 1024
    /// A file is complete once nothing has been written to it for this long:
    /// NFS has no "close", and COMMIT also comes mid-copy.
    private static let uploadIdle: TimeInterval = 2
    /// Set once the drive is unmounted: no more writes can come, so an upload
    /// is complete as soon as everything is sent.
    private var filesClosed = false
    /// How long `stop` waits for cancelled uploads to remove their temporary
    /// files from the phone.
    private static let maxStopWait: Duration = .seconds(5)
    /// Names of the files that were still being written when the drive was
    /// taken away.
    private var cutOff: [String] = []

    /// What the app hears about uploads.
    enum UploadEvent: Sendable {
        /// How many files are on their way to the phone.
        case count(Int)
        /// A file couldn't be copied; the phone keeps what it had.
        case failed(name: String, reason: String)
        /// The drive stopped before these files were on the phone.
        case unfinished([String])
    }
    private var observer: (@Sendable (UploadEvent) -> Void)?
    private var reportedCount = 0

    private let stagingDirectory: URL
    /// Where Finder's .DS_Store and "._" files for this phone are kept, mirroring
    /// the phone's folders, so view settings (such as turning off previews) stick.
    private let metadataDirectory: URL

    /// `metadataDirectory` is for tests; the app keeps metadata in Application Support.
    init(name: String, deviceId: String, router: any PhoneFileRouting, metadataDirectory: URL? = nil) {
        exportPath = Self.makeExportPath(name: name)
        self.router = router
        fsid = Self.stableHash(deviceId)
        // Both folders are where DeviceStorage says, so unpairing finds them.
        // Each server has a folder of its own in the phone's, so a server
        // that's stopping can't delete what the next one stages.
        let stagingRoot = DeviceStorage.standard.driveStaging(for: deviceId)
        Self.sweepStaging(stagingRoot)
        stagingDirectory = stagingRoot.appendingPathComponent(Self.stagingName(), isDirectory: true)
        try? FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        self.metadataDirectory = metadataDirectory ?? DeviceStorage.standard.finderMetadataRoot
            .appendingPathComponent(DeviceStorage.folderName(for: deviceId), isDirectory: true)

        let owner = WeakServer()
        rpc = RPCServer { call in
            guard let server = owner.server else { return .programUnavailable }
            return await server.handle(call)
        }
        owner.server = self
    }

    nonisolated static func stagingName(process: pid_t = getpid()) -> String {
        "\(process)-\(UUID().uuidString)"
    }

    /// Deletes what servers of a Pairfoil that has quit or crashed left in a
    /// phone's staging folder.
    nonisolated static func sweepStaging(_ root: URL, isRunning: (pid_t) -> Bool = { kill($0, 0) == 0 }) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] {
            if let dash = name.firstIndex(of: "-"), let process = pid_t(name[..<dash]), process > 0, isRunning(process) { continue }
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }

    func start() async throws -> UInt16 {
        let port = try await rpc.start()
        Task { [weak self] in
            while let self, await self.logActivity() {
                // Once a minute: it only logs, and ran all the while a
                // drive was mounted.
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(15))
            }
        }
        return port
    }

    /// Logs what Finder asked for in the last minute. Returns false once stopped.
    private func logActivity() -> Bool {
        if !stats.isEmpty {
            PairfoilLog("[NFS] Last minute: \(stats.reads) reads of \(stats.files.count) file(s), served \(stats.servedBytes / 1024) KB, fetched \(stats.fetchedBytes / 1024) KB from the phone, \(stats.listings) listing(s)")
            stats = Stats()
        }
        return !stopped
    }

    private var stopped = false

    /// Stops serving and cancels what's still uploading, waiting a few
    /// seconds for it to remove its temporary files from the phone. The
    /// observer hears which files didn't make it.
    func stop() async {
        guard !stopped else { return }
        stopped = true
        rpc.stop()
        let left = running.values.filter { !$0.upload.isCancelled }
        for (_, upload) in left { cancel(upload) }
        // An upload being cancelled keeps its Staged (and descriptor) until it has stopped.
        staged.removeAll()
        views.removeAll()
        recentViews.removeAll()
        let clock = ContinuousClock(), deadline = ContinuousClock().now + Self.maxStopWait
        while !running.isEmpty, clock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }

        let unfinished = cutOff + left.filter { $0.upload.landedGeneration != $0.staging.generation }.map(\.upload.name)
        if !unfinished.isEmpty { observer?(.unfinished(unfinished.sorted { $0.localizedStandardCompare($1) == .orderedAscending })) }
        try? FileManager.default.removeItem(at: stagingDirectory)
    }

    func setObserver(_ observer: @escaping @Sendable (UploadEvent) -> Void) {
        self.observer = observer
    }

    /// Names of the files still on their way to the phone.
    func uploadingNames() -> [String] {
        staged.values.compactMap { file in
            guard let upload = file.upload, upload.failure == nil, !upload.isCancelled else { return nil }
            return upload.name
        }
    }

    /// The drive is unmounted, so nothing more is written. After a clean
    /// unmount every file is whole. After a forced one, a file written to a
    /// moment ago may have been cut off halfway: the phone keeps its earlier
    /// version of that one.
    func driveUnmounted(cleanly: Bool) {
        filesClosed = true
        guard !cleanly else { return }
        for (staging, upload) in running.values
        where !upload.isCancelled && Date().timeIntervalSince(staging.lastWrite) < Self.uploadIdle {
            cutOff.append(upload.name)
            cancel(upload)
        }
        uploadsChanged()
    }

    /// Returns once no upload is left (done or failed), after `limit`, or as
    /// soon as the phone isn't `reachable`, since waiting for it is no use.
    func finishUploads(within limit: Duration? = nil, while reachable: @Sendable () async -> Bool = { true }) async {
        let clock = ContinuousClock()
        let deadline = limit.map { clock.now + $0 }
        while !uploadingNames().isEmpty, !Task.isCancelled {
            if let deadline, clock.now >= deadline { return }
            guard await reachable() else { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func uploadsChanged() {
        let count = uploadingNames().count
        guard count != reportedCount else { return }
        reportedCount = count
        observer?(.count(count))
    }

    // MARK: - Dispatch

    private func handle(_ call: RPCCall) async -> RPCResult {
        guard !stopped else { return .programUnavailable }
        var args = XDRReader(call.arguments)
        do {
            switch (call.program, call.version) {
            case (Self.mountProgram, 3):
                return .success(try mount(call.procedure, &args))
            case (Self.nfsProgram, 3):
                return .success(try await nfs(call.procedure, &args))
            default:
                return .programUnavailable
            }
        } catch is WireError {
            return .garbageArguments
        } catch {
            return .procedureUnavailable
        }
    }

    private func mount(_ procedure: UInt32, _ args: inout XDRReader) throws -> Data {
        var reply = XDRWriter()
        switch procedure {
        case 1: // MNT
            let path = try args.string()
            guard path == exportPath else {
                reply.uint32(13) // MNT3ERR_ACCES: the same answer whatever was guessed
                return reply.data
            }
            reply.uint32(0)
            reply.opaque(handle(for: PhoneFiles.rootPath))
            reply.uint32(1)
            reply.uint32(1) // AUTH_UNIX
        default: break // NULL and UMNT reply with nothing
        }
        return reply.data
    }

    // MARK: - Handles and attributes

    /// File IDs are derived from the path, so they're the same every time the
    /// phone is mounted: macOS can then reuse the previews it already made.
    private func handle(for path: String) -> Data {
        let id: UInt64
        if let existing = ids[path] {
            id = existing
        } else {
            var candidate = max(2, Self.stableHash(path))
            while let taken = paths[candidate], taken != path { candidate &+= 1 }
            id = candidate
            ids[path] = id
            paths[id] = path
        }
        var writer = XDRWriter()
        writer.uint64(session)
        writer.uint64(id)
        return writer.data
    }

    private func path(from handle: Data) throws -> String {
        guard handle.count == 16 else { throw NFSFailure(status: .badHandle) }
        var reader = XDRReader(handle)
        guard try reader.uint64() == session, let path = paths[try reader.uint64()] else {
            throw NFSFailure(status: .stale)
        }
        return path
    }

    private func readHandle(_ args: inout XDRReader) throws -> String {
        try path(from: try args.opaque(maxLength: 64))
    }

    private func renameHandle(from old: String, to new: String) {
        // A handle to a file that was replaced is stale: writing through it
        // must not reach the file that has its name now.
        if let replaced = ids.removeValue(forKey: new) { paths[replaced] = nil }
        for (id, path) in paths where isPath(path, in: old) {
            let moved = new + path.dropFirst(old.count)
            paths[id] = moved
            ids.removeValue(forKey: path)
            ids[moved] = id
        }
    }

    /// FNV-1a: stable across launches, unlike Swift's hashValue.
    nonisolated static func stableHash(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100_0000_01b3
        }
        return hash
    }

    private static func isMacMetadata(_ name: String) -> Bool {
        name.hasPrefix("._") || name == ".DS_Store"
    }

    /// Refuses a name that isn't a single path component: empty, "." or "..",
    /// or containing "/" or NUL, or longer than the 255 bytes PATHCONF promises.
    /// Names are joined onto phone paths and onto the Mac folder that keeps
    /// Finder's metadata, so "../../x" would otherwise reach outside both.
    /// The macOS client never sends such names, so refusing them costs nothing.
    /// LOOKUP may ask for "." and "..", which it answers without joining.
    private static func checkName(_ name: String, allowDotEntries: Bool = false) throws {
        if allowDotEntries, name == "." || name == ".." { return }
        guard name.utf8.count <= 255 else { throw NFSFailure(status: .nameTooLong) }
        guard !name.isEmpty, name != ".", name != "..",
              !name.utf8.contains(UInt8(ascii: "/")), !name.utf8.contains(0)
        else { throw NFSFailure(status: .invalid) }
    }

    /// The folder a path appears in, in the drive's terms (the root is "").
    private func parent(of path: String) -> String {
        if path == PhoneFiles.rootPath || rootEntries.contains(path) { return PhoneFiles.rootPath }
        let parent = (path as NSString).deletingLastPathComponent
        return parent == volumeRoot ? PhoneFiles.rootPath : parent
    }

    private func listing(_ folder: String, fresh: Bool = false) async throws -> FolderView {
        if !fresh, let cached = listings[folder] {
            let age = Date().timeIntervalSince(cached.fetched)
            if age < Self.listingUsable {
                if age >= Self.listingFresh { _ = loadListing(folder) } // refresh in the background
                return view(of: folder, files: cached.files)
            }
        }
        let files: [RemoteFile]
        do {
            files = try await loadListing(folder).value
        } catch {
            throw Self.failure(for: error)
        }
        // What's kept is at least as new: the Mac may have changed the folder
        // since the listing came.
        return view(of: folder, files: listings[folder]?.files ?? files)
    }

    /// Lists a folder on the phone, sharing one request between everyone asking.
    private func loadListing(_ folder: String) -> Task<[RemoteFile], Error> {
        if let loading = listingLoads[folder]?.task { return loading }
        stats.listings += 1
        let router = router
        let load = ListingLoad()
        let task = Task { () throws -> [RemoteFile] in
            defer { if listingLoads[folder] === load { listingLoads[folder] = nil } }
            let files = load.corrected(try await router.run { try await $0.list(folder) })
            // The folder itself was moved or deleted meanwhile: not kept.
            if listingLoads[folder] === load { store(files, in: folder) }
            return files
        }
        load.task = task
        listingLoads[folder] = load
        return task
    }

    private func store(_ files: [RemoteFile], in folder: String) {
        // A refresh that found nothing new keeps the view, and its version,
        // so clients paging through it carry on undisturbed.
        let old = listings[folder]?.files
        listings[folder] = (files, Date())
        if old == files { return }
        views[folder] = nil
        if folder == PhoneFiles.rootPath {
            rootEntries = Set(files.map(\.path))
            let parents = Set(files.map { ($0.path as NSString).deletingLastPathComponent })
            volumeRoot = parents.count == 1 ? parents.first : nil
        }
        for file in files { note(file) }
        let kept = Set(files.map(\.path))
        for file in old ?? [] where !kept.contains(file.path) {
            forget(file.path, isDirectory: file.isDirectory)
            if let staging = staged[file.path], staging.landed != nil, !staging.dirty { setStaged(file.path, nil) }
        }
    }

    /// Keeps what the phone said about a file. If it isn't the version the
    /// cached contents came from, they go.
    private func note(_ file: RemoteFile) {
        let before = attributes.updateValue(file, forKey: file.path)
        guard !file.isDirectory else { return }
        if let before, before.size != file.size || before.modified != file.modified { contentsChanged(file.path) }
        // The Mac's copy of a file it has just uploaded. The phone may round
        // the date (an SD card keeps every other second).
        if let staging = staged[file.path], !staging.dirty, let landed = staging.landed,
           landed.size != file.size
            || abs((landed.modified ?? .distantPast).timeIntervalSince(file.modified ?? .distantPast)) > 2 {
            setStaged(file.path, nil)
        }
    }

    /// The file isn't the one its cached contents came from any more.
    private func contentsChanged(_ path: String) {
        chunks.remove(path: path)
        chunkLoads[path] = nil
        readPattern[path] = nil
        let earlier = invalidations[path], router = router
        let task = Task {
            await earlier?.value
            await router.invalidate(path)
        }
        invalidations[path] = task
        Task {
            await task.value
            if invalidations[path] == task { invalidations[path] = nil }
        }
    }

    /// Drops everything known about a path that's gone or was replaced, and,
    /// for a folder, about what was in it.
    private func forget(_ path: String, isDirectory: Bool) {
        attributes[path] = nil
        contentsChanged(path)
        guard isDirectory else { return }
        for key in attributes.keys where isPath(key, in: path) { attributes[key] = nil }
        for key in chunks.paths.union(chunkLoads.keys).union(readPattern.keys) where isPath(key, in: path) { contentsChanged(key) }
        for key in listings.keys where isPath(key, in: path) { listings[key] = nil }
        for key in views.keys where isPath(key, in: path) { views[key] = nil }
        for key in listingLoads.keys where isPath(key, in: path) { listingLoads[key] = nil }
    }

    /// Notes a change made from the Mac in what's known of `folder`, so that
    /// copying many files into it doesn't list it again for each one.
    private func noteChange(in folder: String, removed: String? = nil, added: RemoteFile? = nil) {
        changeCount += 1
        if let removed { listingLoads[folder]?.note(removed: removed) }
        if let added { listingLoads[folder]?.note(added: added) }
        listings[folder]?.files.removeAll { $0.path == removed || $0.path == added?.path }
        if let added {
            listings[folder]?.files.append(added)
            note(added)
        }
        views[folder] = nil
    }

    /// Where the Mac keeps a phone path's metadata, or nil if the path would
    /// land outside `base`. Names are checked as they arrive, but folder paths
    /// come from the phone's listings, so check the joined result too: after
    /// resolving "." and "..", it must still be inside the metadata folder.
    /// The resolving is done here, on the components, rather than by
    /// standardizedFileURL, which also rewrites "/private/var" and the like
    /// depending on what exists on disk.
    nonisolated static func metadataURL(in base: URL, for path: String) -> URL? {
        guard !path.utf8.contains(0) else { return nil } // the file system would cut the path short there
        var components: [Substring] = []
        for component in path.split(separator: "/") {
            switch component {
            case ".": continue
            case "..": guard components.popLast() != nil else { return nil } // would climb out of the folder
            default: components.append(component)
            }
        }
        guard !components.isEmpty else { return nil }
        let url = base.appendingPathComponent(components.joined(separator: "/"))
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        // Belt and braces: whatever the components were, the result is inside.
        guard url.path.hasPrefix(prefix), url.path.count > prefix.count else { return nil }
        return url
    }

    private func metadataURL(for path: String) throws -> URL {
        guard let url = Self.metadataURL(in: metadataDirectory, for: path) else {
            PairfoilLog("[NFS] Refused a metadata path outside the metadata folder")
            throw NFSFailure(status: .access)
        }
        return url
    }

    /// Opens Finder's saved files for a folder, so they're served like staged
    /// ones. Once per folder: after that, every change to them goes through
    /// this server, which keeps `staged` up to date.
    private func loadSavedMetadata(in folder: String) {
        let real = folder == PhoneFiles.rootPath ? volumeRoot : folder
        guard let real, metadataLoaded.insert(real).inserted, let folderURL = try? metadataURL(for: real),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folderURL.path) else { return }
        for name in names where Self.isMacMetadata(name) {
            let path = joinPath(real, name)
            guard staged[path] == nil, let url = try? metadataURL(for: path) else { continue }
            // Pairfoil never makes links here; don't follow one that something else made.
            let descriptor = open(url.path, O_RDWR | O_NOFOLLOW)
            guard descriptor >= 0 else { continue }
            let file = Staged(url: url, descriptor: descriptor)
            file.persistent = true
            file.dirty = false
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            file.size = (attributes?[.size] as? Int64) ?? 0
            file.modified = (attributes?[.modificationDate] as? Date) ?? Date()
            staged[path] = file
        }
    }

    /// The folder's current view, built from the phone's listing `files` if
    /// something changed since the last one.
    private func view(of folder: String, files: [RemoteFile]) -> FolderView {
        if let current = views[folder] { return current }
        loadSavedMetadata(in: folder)
        // An upload's temporary file is an implementation detail.
        var entries = files.filter { staged[$0.path] == nil && !PhoneUpload.isTemporaryName($0.name) }
        for (path, file) in staged where parent(of: path) == folder {
            entries.append(RemoteFile(path: path, name: (path as NSString).lastPathComponent,
                                      isDirectory: false, size: file.size, modified: file.modified))
        }
        let view = FolderView(version: nextViewVersion, entries: entries)
        nextViewVersion += 1
        views[folder] = view
        recentViews[view.version] = view
        recentViewOrder.append(view.version)
        if recentViewOrder.count > Self.recentViewLimit {
            recentViews.removeValue(forKey: recentViewOrder.removeFirst())
        }
        return view
    }

    /// The latest attributes of an entry from a view: one being written on
    /// the Mac has grown since the view was built.
    private func current(_ file: RemoteFile) -> RemoteFile {
        guard let staging = staged[file.path] else { return file }
        return RemoteFile(path: file.path, name: file.name, isDirectory: false,
                          size: staging.size, modified: staging.modified)
    }

    /// Adds, replaces or removes a file held on the Mac. Its folder's view
    /// is built again next time, since it lists such files too.
    private func setStaged(_ path: String, _ file: Staged?) {
        staged[path] = file
        views[parent(of: path)] = nil
    }

    /// Whether the phone itself has `path`, as opposed to only the Mac, for
    /// a file being written. Asks the phone when there's no listing to go by.
    private func isOnPhone(_ path: String, in folder: String) async throws -> Bool {
        if listings[folder] == nil { _ = try await listing(folder, fresh: true) }
        return listings[folder]?.files.contains { $0.path == path } ?? false
    }

    private func info(_ path: String) async throws -> RemoteFile {
        if path == PhoneFiles.rootPath {
            return RemoteFile(path: path, name: "", isDirectory: true, size: 0, modified: nil)
        }
        if let file = staged[path] {
            return RemoteFile(path: path, name: (path as NSString).lastPathComponent, isDirectory: false,
                              size: file.size, modified: file.modified)
        }
        if let cached = attributes[path],
           let listing = listings[parent(of: path)], Date().timeIntervalSince(listing.fetched) < Self.listingUsable {
            return cached
        }
        let before = changeCount
        let file = try await transport { try await $0.info(path) }
        if changeCount == before { note(file) }
        return file
    }

    private func transport<T: Sendable>(_ operation: @Sendable (any PhoneFileTransport) async throws -> T) async throws -> T {
        do {
            return try await router.run(operation)
        } catch {
            throw Self.failure(for: error)
        }
    }

    private static func failure(for error: Error) -> NFSFailure {
        switch error {
        case let failure as NFSFailure: return failure
        case SFTPError.noSuchFile: return NFSFailure(status: .noEntry)
        case SFTPError.permissionDenied: return NFSFailure(status: .access)
        case PhoneFileError.notEmpty: return NFSFailure(status: .notEmpty)
        case PhoneFileError.isDirectory: return NFSFailure(status: .isDirectory)
        case PhoneFileError.notDirectory: return NFSFailure(status: .notDirectory)
        default:
            PairfoilLog("[NFS] \(error.localizedDescription)")
            return NFSFailure(status: .io)
        }
    }

    // MARK: - Encoding

    private func writeAttributes(_ file: RemoteFile, path: String, to writer: inout XDRWriter) {
        let time = UInt32(clamping: Int((file.modified ?? Date()).timeIntervalSince1970))
        writer.uint32(file.isDirectory ? 2 : 1)                 // type
        writer.uint32(file.isDirectory ? 0o755 : 0o644)         // mode
        writer.uint32(file.isDirectory ? 2 : 1)                 // nlink
        writer.uint32(uid)
        writer.uint32(gid)
        let size = UInt64(max(0, file.isDirectory ? 4096 : file.size))
        writer.uint64(size)                                     // size
        writer.uint64(size)                                     // used
        writer.uint32(0); writer.uint32(0)                      // rdev
        writer.uint64(fsid)
        _ = handle(for: path)
        writer.uint64(ids[path] ?? 1)                           // fileid
        for _ in 0..<3 { writer.uint32(time); writer.uint32(0) } // atime, mtime, ctime
    }

    private func postOpAttributes(_ path: String, to writer: inout XDRWriter) async {
        if let file = try? await info(path) {
            writer.bool(true)
            writeAttributes(file, path: path, to: &writer)
        } else {
            writer.bool(false)
        }
    }

    /// wcc_data without the "before" half, which clients only use as a hint.
    private func wcc(_ path: String, to writer: inout XDRWriter) async {
        writer.bool(false)
        await postOpAttributes(path, to: &writer)
    }

    // MARK: - NFS procedures

    private func nfs(_ procedure: UInt32, _ args: inout XDRReader) async throws -> Data {
        var reply = XDRWriter()
        do {
            switch procedure {
            case 0: return Data()                                       // NULL
            case 1: try await getattr(&args, &reply)
            case 2: try await setattr(&args, &reply)
            case 3: try await lookup(&args, &reply)
            case 4: try await access(&args, &reply)
            case 6: try await read(&args, &reply)
            case 7: try await write(&args, &reply)
            case 8: try await create(&args, &reply)
            case 9: try await mkdir(&args, &reply)
            case 12: try await remove(&args, &reply, directory: false)
            case 13: try await remove(&args, &reply, directory: true)
            case 14: try await rename(&args, &reply)
            case 16: try await readdir(&args, &reply, plus: false)
            case 17: try await readdir(&args, &reply, plus: true)
            case 18: try await fsstat(&args, &reply)
            case 19: try await fsinfo(&args, &reply)
            case 20: try await pathconf(&args, &reply)
            case 21: try await commit(&args, &reply)
            default:                                                    // READLINK, SYMLINK, MKNOD, LINK
                reply.uint32(NFSStatus.notSupported.rawValue)
                reply.bool(false)
                if procedure == 10 || procedure == 11 || procedure == 15 { reply.bool(false) }
            }
        } catch let failure as NFSFailure {
            // Every failure reply starts with the status; most then carry
            // optional attributes, which "not present" satisfies.
            var error = XDRWriter()
            error.uint32(failure.status.rawValue)
            error.bool(false)
            if [2, 7, 8, 9, 12, 13, 21].contains(procedure) { error.bool(false) } // wcc_data has two halves
            if procedure == 14 { error.bool(false); error.bool(false); error.bool(false) }
            return error.data
        }
        return reply.data
    }

    private func getattr(_ args: inout XDRReader, _ reply: inout XDRWriter) async throws {
        let path = try readHandle(&args)
        let file = try await info(path)
        reply.uint32(0)
        writeAttributes(file, path: path, to: &reply)
    }

    private func setattr(_ args: inout XDRReader, _ reply: inout XDRWriter) async throws {
        let path = try readHandle(&args)
        let changes = try SetAttributes(&args)
        if let size = changes.size {
            let file = try await info(path)
            guard !file.isDirectory else { throw NFSFailure(status: .isDirectory) }
            let (staging, path) = try await stage(path, keepContents: size > 0)
            guard ftruncate(staging.descriptor, off_t(size)) == 0 else { throw NFSFailure(status: .io) }
            if size == 0 { startAnew(staging) }
            resize(staging, to: Int64(size))
            touch(staging, path: path)
        }
        if let modified = changes.modified, let staging = staged[path] {
            staging.modified = modified
        }
        reply.uint32(0)
        await wcc(path, to: &reply)
    }

    private func lookup(_ args: inout XDRReader, _ reply: inout XDRWriter) async throws {
        let folder = try readHandle(&args)
        let name = try args.string()
        try Self.checkName(name, allowDotEntries: true)
        let child: RemoteFile
        if name == "." {
            child = try await info(folder)
        } else if name == ".." {
            child = try await info(parent(of: folder))
        } else if let match = try await listing(folder).byName[name] {
            child = current(match)
        } else {
            var failure = XDRWriter()
            failure.uint32(NFSStatus.noEntry.rawValue)
            await postOpAttributes(folder, to: &failure)
            reply = failure
            return
        }
        let childPath = name == "." ? folder : (name == ".." ? parent(of: folder) : child.path)
        reply.uint32(0)
        reply.opaque(handle(for: childPath))
        reply.bool(true)
        writeAttributes(child, path: childPath, to: &reply)
        await postOpAttributes(folder, to: &reply)
    }

    private func access(_ args: inout XDRReader, _ reply: inout XDRWriter) async throws {
        let path = try readHandle(&args)
        let requested = try args.uint32()
        _ = try await info(path)
        reply.uint32(0)
        await postOpAttributes(path, to: &reply)
        reply.uint32(requested)
    }

    private func read(_ args: inout XDRReader, _ reply: inout XDRWriter) async throws {
        let path = try readHandle(&args)
        let offset = Int64(clamping: try args.uint64())
        let count = Int(min(try args.uint32(), 1 << 20))

        let data: Data
        let size: Int64
        if let staging = staged[path] {
            size = staging.size
            var buffer = Data(count: max(0, min(count, Int(size - offset))))
            let read = buffer.withUnsafeMutableBytes { pread(staging.descriptor, $0.baseAddress, $0.count, off_t(offset)) }
            data = buffer.prefix(max(0, read))
        } else {
            var file = try await info(path)
            guard !file.isDirectory else { throw NFSFailure(status: .isDirectory) }
            var bytes = try await readRange(path, offset: offset, count: count, size: file.size)
            // Found to have changed on the phone while it was read: the bytes
            // may be the old version's, and would be cached as the new one's.
            for _ in 0..<2 {
                guard let now = attributes[path], now.size != file.size || now.modified != file.modified else { break }
                file = now
                bytes = try await readRange(path, offset: offset, count: count, size: file.size)
            }
            size = file.size
            data = bytes
        }
        reply.uint32(0)
        await postOpAttributes(path, to: &reply)
        reply.uint32(UInt32(data.count))
        reply.bool(offset + Int64(data.count) >= size)
        reply.opaque(data)
    }

    /// Serves a read from 128 KB chunks, fetching missing ones and reading ahead.
    private func readRange(_ path: String, offset: Int64, count: Int, size: Int64) async throws -> Data {
        guard offset < size, count > 0 else { return Data() }
        let end = min(offset + Int64(count), size)
        let chunkSize = Int64(Self.chunkSize)
        let first = offset / chunkSize, last = (end - 1) / chunkSize

        var result = Data()
        for index in first...last {
            let chunk = try await loadChunk(path, index: index, size: size)
            let chunkStart = index * chunkSize
            let from = Int(max(offset, chunkStart) - chunkStart)
            let to = Int(min(end, chunkStart + Int64(chunk.count)) - chunkStart)
            if from < to { result.append(chunk[chunk.startIndex + from..<chunk.startIndex + to]) }
        }

        // Read ahead only for reading in order (playing, copying), growing the
        // window as it continues. A one-off read, like a preview, fetches nothing extra.
        let previous = readPattern[path]
        let inOrder = previous.map { abs($0.end - offset) <= chunkSize } ?? false
        let window = inOrder ? min(max(2, (previous?.window ?? 0) * 2), Self.maxReadAhead) : 0
        if readPattern.count > 256 { readPattern.removeAll() }
        readPattern[path] = (end, window)
        if window > 0 {
            for ahead in (last + 1)...(last + Int64(window)) where ahead * chunkSize < size {
                if prefetching >= Self.maxPrefetches { break }
                _ = startChunkLoad(path, index: ahead, size: size, prefetch: true)
            }
        }
        stats.reads += 1
        stats.servedBytes += result.count
        stats.files.insert(path)
        return result
    }

    private func loadChunk(_ path: String, index: Int64, size: Int64) async throws -> Data {
        if let cached = chunks.get(path: path, index: index) { return cached }
        do {
            return try await startChunkLoad(path, index: index, size: size).value
        } catch {
            throw NFSFailure(status: .io)
        }
    }

    private func startChunkLoad(_ path: String, index: Int64, size: Int64, prefetch: Bool = false) -> Task<Data, Error> {
        if let loading = chunkLoads[path]?[index] { return loading.task }
        if let cached = chunks.get(path: path, index: index) { return Task { cached } }
        if prefetch { prefetching += 1 }
        let offset = index * Int64(Self.chunkSize)
        let length = Int(min(Int64(Self.chunkSize), size - offset))
        let router = router
        let task = Task { () throws -> Data in
            await self.beginFetch(urgent: !prefetch)
            defer { Task { self.endFetch() } }
            await self.invalidations[path]?.value
            return try await router.run { try await $0.read(path, offset: offset, length: length) }
        }
        let id = nextChunkLoad
        nextChunkLoad += 1
        chunkLoads[path, default: [:]][index] = ChunkLoad(id: id, task: task)
        Task {
            let data = try? await task.value
            if let data { stats.fetchedBytes += data.count }
            if chunkLoads[path]?[index]?.id == id {
                if let data { chunks.put(path: path, index: index, data: data) }
                chunkLoads[path]?[index] = nil
                if chunkLoads[path]?.isEmpty == true { chunkLoads[path] = nil }
            }
            if prefetch { prefetching -= 1 }
        }
        return task
    }

    private func beginFetch(urgent: Bool) async {
        if activeFetches < Self.maxFetches {
            activeFetches += 1
            return
        }
        await withCheckedContinuation { continuation in
            // What someone is waiting for goes ahead of read-ahead.
            if urgent { waitingFetches.insert(continuation, at: 0) } else { waitingFetches.append(continuation) }
        }
    }

    private func endFetch() {
        if waitingFetches.isEmpty {
            activeFetches -= 1
        } else {
            waitingFetches.removeFirst().resume() // hand the slot straight on
        }
    }

    private func write(_ args: inout XDRReader, _ reply: inout XDRWriter) async throws {
        let asked = try readHandle(&args)
        let offset = Int64(clamping: try args.uint64())
        _ = try args.uint32() // count
        _ = try args.uint32() // stable_how: we always answer UNSTABLE
        let data = try args.opaque()

        let (staging, path) = try await stage(asked, keepContents: true)
        if staging.upload?.failure != nil { throw NFSFailure(status: .io) }
        let written = data.withUnsafeBytes { pwrite(staging.descriptor, $0.baseAddress, $0.count, off_t(offset)) }
        guard written == data.count else { throw NFSFailure(status: .io) }
        staging.size = max(staging.size, offset + Int64(data.count))
        staging.unsent.insert(offset..<offset + Int64(data.count))
        touch(staging, path: path)

        // Hold the reply while the phone is far behind, so Finder's progress
        // follows the upload rather than the local copy. Never past the
        // reply budget: the data is safe on the Mac either way.
        let clock = ContinuousClock()
        let deadline = clock.now + Self.maxReplyWait
        while let upload = staging.upload, upload.failure == nil, upload.writer?.writesAsItGoes != false,
              staging.unsent.byteCount > Self.maxUnsent, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        if staging.upload?.failure != nil { throw NFSFailure(status: .io) }

        reply.uint32(0)
        await wcc(path, to: &reply)
        reply.uint32(UInt32(data.count))
        reply.uint32(0) // UNSTABLE
        reply.uint64(writeVerifier)
    }

    private func create(_ args: inout XDRReader, _ reply: inout XDRWriter) async throws {
        let folder = try readHandle(&args)
        let name = try args.string()
        let mode = try args.uint32()
        if mode == 2 { _ = try args.fixed(8) } else { _ = try SetAttributes(&args) }
        try Self.checkName(name)

        let path = joinPath(try await realFolder(folder), name)
        if mode != 0, try await listing(folder).byName[name] != nil {
            throw NFSFailure(status: .exists)
        }
        let staging = try await stage(path, keepContents: false).file
        guard ftruncate(staging.descriptor, 0) == 0 else { throw NFSFailure(status: .io) }
        startAnew(staging)
        resize(staging, to: 0)
        touch(staging, path: path)

        reply.uint32(0)
        reply.bool(true)
        reply.opaque(handle(for: path))
        await postOpAttributes(path, to: &reply)
        await wcc(folder, to: &reply)
    }

    private func mkdir(_ args: inout XDRReader, _ reply: inout XDRWriter) async throws {
        let folder = try readHandle(&args)
        let name = try args.string()
        _ = try SetAttributes(&args)
        try Self.checkName(name)
        let real = try await realFolder(folder)
        let directory = try await transport { try await $0.makeDirectory(folder: real, name: name) }
        noteChange(in: folder, added: directory)

        reply.uint32(0)
        reply.bool(true)
        reply.opaque(handle(for: directory.path))
        reply.bool(true)
        writeAttributes(directory, path: directory.path, to: &reply)
        await wcc(folder, to: &reply)
    }

    private func remove(_ args: inout XDRReader, _ reply: inout XDRWriter, directory: Bool) async throws {
        let folder = try readHandle(&args)
        let name = try args.string()
        try Self.checkName(name)
        guard let target = try await listing(folder).byName[name] else {
            throw NFSFailure(status: .noEntry)
        }
        if directory {
            guard target.isDirectory else { throw NFSFailure(status: .notDirectory) }
            let contents = try await listing(target.path, fresh: true)
            guard contents.entries.isEmpty else { throw NFSFailure(status: .notEmpty) }
        } else if target.isDirectory {
            throw NFSFailure(status: .isDirectory)
        }
        var onlyOnMac = Self.isMacMetadata(name)
        if staged[target.path] != nil, !onlyOnMac {
            onlyOnMac = !(try await isOnPhone(target.path, in: folder))
        }
        stagingLoads[target.path]?.isDiscarded = true
        if let removed = staged[target.path] {
            setStaged(target.path, nil)
            // Don't finish sending a file that's being deleted. A running
            // upload holds its own reference, so the descriptor stays valid.
            if let upload = removed.upload { cancel(upload, deleteIfLanded: true) }
            if removed.persistent { try? FileManager.default.removeItem(at: removed.url) }
        }
        if !onlyOnMac {
            do {
                try await transport { try await $0.delete(target.path, isDirectory: directory) }
            } catch let failure as NFSFailure where failure.status == .noEntry {
                noteChange(in: folder, removed: target.path) // already gone from the phone
                throw failure
            }
        }
        forget(target.path, isDirectory: directory)
        noteChange(in: folder, removed: target.path)

        reply.uint32(0)
        await wcc(folder, to: &reply)
    }

    private func rename(_ args: inout XDRReader, _ reply: inout XDRWriter) async throws {
        let fromFolder = try readHandle(&args)
        let fromName = try args.string()
        let toFolder = try readHandle(&args)
        let toName = try args.string()
        try Self.checkName(fromName)
        try Self.checkName(toName)

        guard let source = try await listing(fromFolder).byName[fromName] else {
            throw NFSFailure(status: .noEntry)
        }
        let destinationFolder = try await realFolder(toFolder)
        let destination = joinPath(destinationFolder, toName)
        // Into itself.
        if source.isDirectory, destination != source.path, isPath(destination, in: source.path) {
            throw NFSFailure(status: .invalid)
        }

        if let staging = staged[source.path], Self.isMacMetadata(fromName) || Self.isMacMetadata(toName) {
            // Metadata never leaves the Mac; move its saved copy along.
            let target = staging.persistent ? try metadataURL(for: destination) : nil
            setStaged(source.path, nil)
            if let target {
                try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: target)
                if (try? FileManager.default.moveItem(at: staging.url, to: target)) != nil { staging.url = target }
            }
            setStaged(destination, staging)
            renameHandle(from: source.path, to: destination)
        } else if source.path != destination {
            try await move(source, from: fromFolder, to: destination, named: toName, in: toFolder, realFolder: destinationFolder)
        }

        reply.uint32(0)
        await wcc(fromFolder, to: &reply)
        await wcc(toFolder, to: &reply)
    }

    /// Renames a phone file or folder as rename(2) does: a file replaces a
    /// file, a folder replaces an empty folder, and anything else is refused.
    private func move(_ source: RemoteFile, from fromFolder: String, to destination: String, named toName: String,
                      in toFolder: String, realFolder: String) async throws {
        if let target = try await listing(toFolder).byName[toName], target.path != source.path {
            guard source.isDirectory == target.isDirectory else {
                throw NFSFailure(status: target.isDirectory ? .isDirectory : .notDirectory)
            }
            if target.isDirectory, !(try await listing(target.path, fresh: true).entries.isEmpty) {
                throw NFSFailure(status: .notEmpty)
            }
        }

        // Files in it that are on their way to the phone carry on, but none
        // is put in place while the phone is renaming, or it could end up
        // under the old name. Putting one in place takes a moment, unlike the
        // upload, so waiting for that is all right.
        let held = running.values.map(\.upload).filter { isPath($0.path, in: source.path) }
        for upload in held { upload.holds += 1 }
        movingPaths.append(source.path)
        defer {
            for upload in held { upload.holds -= 1 }
            if let index = movingPaths.firstIndex(of: source.path) { movingPaths.remove(at: index) }
        }
        // The file being replaced doesn't need to arrive any more, and must
        // not arrive on top of this one.
        let replaced = staged[destination]
        if let upload = replaced?.upload {
            cancel(upload)
            replaced?.upload = nil
        }
        while running.values.contains(where: { entry in
            entry.upload.placing.map { isPath($0, in: source.path) || $0 == destination } ?? false
        }) { try? await Task.sleep(for: .milliseconds(20)) }

        // A file that's only on the Mac so far lands under the new name.
        var moved: RemoteFile?
        do {
            if try await isOnPhone(source.path, in: fromFolder) {
                moved = try await transport { try await $0.move(source.path, toFolder: realFolder, name: toName) }
            }
        } catch {
            // The target stays after all, so it still has to be sent.
            if let replaced, staged[destination] === replaced, replaced.dirty, replaced.upload == nil {
                startUpload(replaced, path: destination)
            }
            throw error
        }
        movePath(from: source.path, to: destination, isDirectory: source.isDirectory)
        noteChange(in: fromFolder, removed: source.path)
        if var moved {
            moved.path = destination
            moved.name = toName
            noteChange(in: toFolder, added: moved)
        }
    }

    /// Moves everything kept by path from `old` to `new`, and, for a folder,
    /// for all that's in it. What was known of a target it replaced goes.
    private func movePath(from old: String, to new: String, isDirectory: Bool) {
        changeCount += 1
        if staged[new] != nil { setStaged(new, nil) }
        stagingLoads.removeValue(forKey: new)?.isDiscarded = true
        forget(new, isDirectory: isDirectory)
        forget(old, isDirectory: isDirectory)

        func moved(_ path: String) -> String { new + path.dropFirst(old.count) }
        if isDirectory {
            // Finder's files for the folder, kept on the Mac.
            if let from = try? metadataURL(for: old), let to = try? metadataURL(for: new),
               FileManager.default.fileExists(atPath: from.path) {
                try? FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: to) // an empty folder's, if any
                try? FileManager.default.moveItem(at: from, to: to)
            }
            for folder in metadataLoaded where isPath(folder, in: old) {
                metadataLoaded.remove(folder)
                metadataLoaded.insert(moved(folder))
            }
        }
        for (path, file) in staged where isPath(path, in: old) {
            let target = moved(path)
            setStaged(path, nil)
            if file.persistent, let url = try? metadataURL(for: target) { file.url = url }
            setStaged(target, file)
            guard let upload = file.upload else { continue }
            upload.folder = (target as NSString).deletingLastPathComponent
            upload.name = (target as NSString).lastPathComponent
            // Its temporary file moved along with the folder.
            if path != old { upload.restart = true }
        }
        for (path, load) in stagingLoads where isPath(path, in: old) {
            stagingLoads[path] = nil
            load.path = moved(path)
            stagingLoads[load.path] = load
        }
        renameHandle(from: old, to: new)
    }

    private func readdir(_ args: inout XDRReader, _ reply: inout XDRWriter, plus: Bool) async throws {
        let folder = try readHandle(&args)
        let cookie = try args.uint64()
        var verifier = XDRReader(try args.fixed(8))
        let version = try verifier.uint64()
        let dirCount = Int(clamping: try args.uint32())
        let maxCount = plus ? Int(try args.uint32()) : dirCount
        // Leave room for the reply header and trailing fields.
        let budget = max(maxCount - 512, 1024)

        // The first page comes from the folder as it is now; later pages from
        // the same view as the first, so a refresh in between can't shift
        // what the cookies point at. A view too old to be kept means the
        // client must start again, which BAD_COOKIE tells it.
        let view: FolderView
        if cookie == 0 || version == 0 {
            view = try await listing(folder)
        } else if let kept = recentViews[version] {
            view = kept
        } else {
            throw NFSFailure(status: .badCookie)
        }
        let dots: [(name: String, path: String)] = [(".", folder), ("..", parent(of: folder))]
        let count = dots.count + view.entries.count

        reply.uint32(0)
        await postOpAttributes(folder, to: &reply)
        reply.uint64(view.version) // cookie verifier

        var used = 0
        var index = Int(clamping: cookie)
        while index < count {
            let name: String, path: String
            if index < dots.count {
                (name, path) = dots[index]
            } else {
                let file = view.entries[index - dots.count]
                (name, path) = (file.name, file.path)
            }
            var item = XDRWriter()
            item.bool(true)
            _ = handle(for: path)
            item.uint64(ids[path] ?? 1)
            item.string(name)
            item.uint64(UInt64(index + 1))
            if plus {
                let file = index < dots.count ? try await info(path) : current(view.entries[index - dots.count])
                item.bool(true)
                writeAttributes(file, path: path, to: &item)
                item.bool(true)
                item.opaque(handle(for: path))
            }
            if used + item.data.count > budget, index > Int(clamping: cookie) { break }
            used += item.data.count
            reply.append(item)
            index += 1
        }
        reply.bool(false)
        reply.bool(index >= count)
    }

    /// What the phone last said about its space, and when.
    private var space: (value: PhoneSpace, fetched: Date)?
    private static let spaceFresh: TimeInterval = 30
    /// Reported when the phone doesn't say (an SFTP server without the
    /// statvfs extension). Generous, so Finder doesn't refuse a copy that
    /// would fit; one that doesn't fails cleanly, leaving the phone's files
    /// as they were.
    nonisolated static let unknownSpace = PhoneSpace(total: 512 << 30, free: 256 << 30)

    private func phoneSpace() async -> PhoneSpace {
        if let space, Date().timeIntervalSince(space.fetched) < Self.spaceFresh { return space.value }
        let folder = volumeRoot ?? PhoneFiles.rootPath
        let value = (try? await router.run { try await $0.space(folder) }) ?? nil
        // Cache the fallback too: asking again on every FSSTAT won't change it.
        space = (value ?? Self.unknownSpace, Date())
        return space!.value
    }

    private func fsstat(_ args: inout XDRReader, _ reply: inout XDRWriter) async throws {
        let path = try readHandle(&args)
        reply.uint32(0)
        await postOpAttributes(path, to: &reply)
        // Finder checks the free space before a copy, so a real figure lets
        // it refuse one that won't fit, up front.
        let space = await phoneSpace()
        reply.uint64(space.total); reply.uint64(space.free); reply.uint64(space.free)
        reply.uint64(1 << 30); reply.uint64(1 << 29); reply.uint64(1 << 29)
        reply.uint32(0)
    }

    private func fsinfo(_ args: inout XDRReader, _ reply: inout XDRWriter) async throws {
        let path = try readHandle(&args)
        reply.uint32(0)
        await postOpAttributes(path, to: &reply)
        for value: UInt32 in [1 << 20, 1 << 20, 4096, 1 << 20, 1 << 20, 4096, 64 * 1024] { reply.uint32(value) }
        reply.uint64(UInt64(Int64.max))
        reply.uint32(1); reply.uint32(0) // time delta: 1 s
        reply.uint32(0x08 | 0x10)       // homogeneous, can set time
    }

    private func pathconf(_ args: inout XDRReader, _ reply: inout XDRWriter) async throws {
        let path = try readHandle(&args)
        reply.uint32(0)
        await postOpAttributes(path, to: &reply)
        reply.uint32(1)      // link max
        reply.uint32(255)    // name max
        reply.bool(true)     // no truncation
        reply.bool(true)     // chown restricted
        reply.bool(false)    // case insensitive
        reply.bool(true)     // case preserving
    }

    private func commit(_ args: inout XDRReader, _ reply: inout XDRWriter) async throws {
        let path = try readHandle(&args)
        // The data is already safe in the local copy, which is this server's
        // stable storage: the upload goes on from it whatever happens to the
        // reply. Waiting for what's queued just lets an error show in Finder
        // when it comes quickly.
        if let staging = staged[path], let upload = staging.upload {
            let clock = ContinuousClock()
            let deadline = clock.now + Self.maxReplyWait
            while upload.failure == nil, staging.upload === upload, upload.writer?.writesAsItGoes != false,
                  !staging.unsent.isEmpty, clock.now < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
            if upload.failure != nil { throw NFSFailure(status: .io) }
        }
        reply.uint32(0)
        await wcc(path, to: &reply)
        reply.uint64(writeVerifier)
    }

    // MARK: - Writing

    /// The real phone folder behind a handle; the root maps to the storage volume.
    private func realFolder(_ folder: String) async throws -> String {
        guard folder == PhoneFiles.rootPath else { return folder }
        if volumeRoot == nil { _ = try await listing(folder) }
        guard let volumeRoot else { throw NFSFailure(status: .access) } // several volumes: pick one first
        return volumeRoot
    }

    /// The local copy of a file being written, creating it if needed, and
    /// the path it's at, which a RENAME can change while it's being fetched.
    private func stage(_ path: String, keepContents: Bool) async throws -> (file: Staged, path: String) {
        if let existing = staged[path] { return (existing, path) }
        guard keepContents, !Self.isMacMetadata((path as NSString).lastPathComponent) else {
            let staging = try makeStaged(path)
            setStaged(path, staging)
            return (staging, path)
        }
        let load: StagingLoad
        if let loading = stagingLoads[path] {
            load = loading
        } else {
            load = StagingLoad(path: path)
            stagingLoads[path] = load
            load.task = Task {
                defer { if stagingLoads[load.path] === load { stagingLoads[load.path] = nil } }
                try await fetch(load)
            }
        }
        try await load.task?.value
        guard let file = load.file, let now = staged.first(where: { $0.value === file })?.key else {
            throw NFSFailure(status: .stale) // deleted meanwhile
        }
        return (file, now)
    }

    private func makeStaged(_ path: String) throws -> Staged {
        let isMetadata = Self.isMacMetadata((path as NSString).lastPathComponent)
        let url = isMetadata ? try metadataURL(for: path) : stagingDirectory.appendingPathComponent(UUID().uuidString)
        if isMetadata {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        // O_NOFOLLOW: a link planted in the metadata folder can't redirect the write.
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o644)
        guard descriptor >= 0 else { throw NFSFailure(status: .io) }
        let staging = Staged(url: url, descriptor: descriptor)
        staging.persistent = isMetadata
        return staging
    }

    /// Fetches a file's current contents, for changing part of it. Only a
    /// phone that says there's no such file makes it start out empty: after
    /// any other failure, the parts that weren't written would reach the
    /// phone as zeros.
    private func fetch(_ load: StagingLoad) async throws {
        while true {
            let path = load.path
            // Held here during the download, so its descriptor stays open.
            let staging = try makeStaged(path)
            do {
                try await download(path, into: staging)
            } catch let failure as NFSFailure where failure.status == .noEntry {
                // Or it's being renamed: look again once that's done.
                let isMoving = movingPaths.contains { isPath(path, in: $0) }
                while movingPaths.contains(where: { isPath(path, in: $0) }) { try await Task.sleep(for: .milliseconds(20)) }
                if isMoving || load.path != path { continue }
            }
            guard !load.isDiscarded else { throw NFSFailure(status: .stale) }
            if let other = staged[load.path] {
                load.file = other // created anew meanwhile
            } else {
                setStaged(load.path, staging)
                load.file = staging
            }
            return
        }
    }

    private func download(_ path: String, into staging: Staged) async throws {
        // Asked again rather than taken from the cache, which can be minutes old.
        let file = try await transport { try await $0.info(path) }
        guard !file.isDirectory else { throw NFSFailure(status: .isDirectory) }
        guard file.size > 0 else { return }
        let descriptor = staging.descriptor
        try await transport { try await $0.download(path, to: descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw NFSFailure(status: .io) }
        // Another size than the phone said: fine only if the file changed.
        if status.st_size != file.size {
            guard try await transport({ try await $0.info(path) }).size == status.st_size else { throw NFSFailure(status: .io) }
        }
        staging.size = status.st_size
    }

    /// The file is being written anew: an earlier failed copy no longer counts.
    private func startAnew(_ staging: Staged) {
        if staging.upload?.failure != nil { staging.upload = nil }
    }

    private func touch(_ staging: Staged, path: String) {
        staging.dirty = true
        staging.generation += 1
        staging.lastWrite = Date()
        staging.modified = Date()
        chunks.remove(path: path)
        guard !Self.isMacMetadata((path as NSString).lastPathComponent), staging.upload == nil else { return }
        startUpload(staging, path: path)
    }

    private func startUpload(_ staging: Staged, path: String) {
        guard !stopped else { return }
        // Staged paths are real phone paths.
        let upload = Upload(folder: (path as NSString).deletingLastPathComponent,
                            name: (path as NSString).lastPathComponent)
        staging.upload = upload
        running[upload.id] = (staging, upload)
        upload.task = Task {
            await self.pump(staging, upload)
            running[upload.id] = nil
        }
        uploadsChanged()
    }

    /// Ends an upload whose file isn't wanted on the phone any more.
    private func cancel(_ upload: Upload, deleteIfLanded: Bool = false) {
        upload.isCancelled = true
        upload.deleteIfLanded = deleteIfLanded
        upload.task?.cancel()
    }

    /// Notes a new size from SETATTR or CREATE.
    private func resize(_ staging: Staged, to size: Int64) {
        if size < staging.size {
            // The phone's temporary copy may hold bytes past the new end.
            staging.upload?.restart = true
            staging.unsent.remove(size..<Int64.max)
        } else if size > staging.size {
            staging.unsent.insert(staging.size..<size)
        }
        staging.size = size
    }

    /// A name to write `name` under in `folder` until it's complete, for
    /// PhoneFileTransport.beginUpload. It's the same each time, except while
    /// another upload still uses that one: a file saved under a temporary name
    /// and renamed is often followed at once by the next with the same name.
    private func reserveTemporary(for upload: Upload) -> String {
        var name = upload.name, attempt = 1
        func path() -> String { joinPath(upload.folder, PhoneUpload.temporaryName(for: name)) }
        while temporaries.contains(path()) {
            attempt += 1
            name = "\(upload.name)#\(attempt)"
        }
        upload.temporary = path()
        temporaries.insert(path())
        return name
    }

    /// Done with an upload's writer, and its temporary file if it's still there.
    private func endWriter(of upload: Upload, abort: Bool = true) async {
        let writer = upload.writer, temporary = upload.temporary
        upload.writer = nil
        upload.temporary = nil
        if abort { await writer?.abort() }
        if let temporary { temporaries.remove(temporary) }
    }

    /// Where to put an upload whose temporary file is complete, asked by its
    /// writer. Throws if it isn't to be put in place after all.
    private func beginPlacing(_ id: UUID, generation: Int) async throws -> (folder: String, name: String) {
        while let (staging, upload) = running[id], !upload.isCancelled {
            if upload.restart || staging.generation != generation { throw UploadOutdated() }
            let path = upload.path
            if upload.holds == 0, !running.values.contains(where: { $0.upload.placing == path }) {
                upload.placing = path
                return (upload.folder, upload.name)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CancellationError()
    }

    /// Sends a staged file to the phone as it's written, then puts it in
    /// place once writing has stopped. Runs until the file is on the phone,
    /// the upload fails, or it's cancelled (the file was deleted, or the
    /// drive went away), in which case the phone's temporary file goes too.
    private func pump(_ staging: Staged, _ upload: Upload) async {
        defer { uploadsChanged() }
        while !upload.isCancelled {
            do {
                if upload.restart {
                    upload.restart = false
                    await endWriter(of: upload)
                    continue
                }
                guard let writer = upload.writer else {
                    let folder = upload.folder, name = reserveTemporary(for: upload)
                    let writer = try await router.run { try await $0.beginUpload(folder: folder, name: name) }
                    upload.writer = writer
                    // It starts empty: everything written so far goes again.
                    staging.unsent.removeAll()
                    staging.unsent.insert(0..<staging.size)
                    continue
                }
                if writer.writesAsItGoes {
                    if let range = staging.unsent.first(limit: Self.uploadPiece) {
                        // Taken off first: a write landing there meanwhile
                        // puts it back, and it's sent again.
                        staging.unsent.remove(range)
                        var data = Data(count: Int(range.count))
                        let read = data.withUnsafeMutableBytes {
                            pread(staging.descriptor, $0.baseAddress, $0.count, off_t(range.lowerBound))
                        }
                        guard read == data.count else { throw NFSFailure(status: .io) }
                        try await writer.write(data, at: range.lowerBound)
                        continue
                    }
                } else {
                    staging.unsent.removeAll() // sent whole by finish
                }

                let idle = Date().timeIntervalSince(staging.lastWrite)
                guard filesClosed || idle >= Self.uploadIdle else {
                    try await Task.sleep(for: .milliseconds(min(250, max(20, Int((Self.uploadIdle - idle) * 1000)))))
                    continue
                }

                let generation = staging.generation, id = upload.id
                defer { upload.placing = nil }
                // The writer stays set while it finishes, so a failure
                // below aborts it and removes its temporary file.
                let landed = try await writer.finish(from: staging.descriptor, size: staging.size, modified: staging.modified) {
                    try await self.beginPlacing(id, generation: generation)
                }
                await endWriter(of: upload, abort: false) // used up: what follows starts a new one
                upload.landedGeneration = generation
                if upload.deleteIfLanded {
                    // Deleted while it was being put in place.
                    _ = try? await router.run { try await $0.delete(landed.path, isDirectory: false) }
                    return
                }
                contentsChanged(landed.path)
                noteChange(in: parent(of: landed.path), added: landed)
                if upload.isCancelled { return }
                if staging.generation != generation || upload.restart {
                    continue // written again meanwhile: send the new version
                }
                complete(staging, landed)
                return
            } catch {
                if upload.isCancelled { break }
                await endWriter(of: upload)
                if error is UploadOutdated { continue }
                // One that failed because its folder was renamed has a new place to go.
                if !upload.restart { upload.attempts += 1 }
                // Once more from the start, as a dropped session reconnects.
                if upload.attempts < 2 {
                    PairfoilLog("[NFS] Upload of \(upload.name) failed, trying again: \(error.localizedDescription)")
                    try? await Task.sleep(for: .seconds(1))
                    continue
                }
                PairfoilLog("[NFS] Upload of \(upload.name) failed: \(error.localizedDescription)")
                upload.failure = error
                upload.task = nil
                observer?(.failed(name: upload.name, reason: error.localizedDescription))
                return
            }
        }
        // Cancelled: nothing of it stays on the phone.
        await endWriter(of: upload)
    }

    private func complete(_ staging: Staged, _ landed: RemoteFile) {
        staging.dirty = false
        staging.upload = nil
        staging.landed = landed
        // Keep the local copy briefly for reads; drop it once idle. Looked up
        // by itself, not by path: it may have been renamed by then.
        Task {
            try? await Task.sleep(for: .seconds(30))
            if !staging.dirty, let path = staged.first(where: { $0.value === staging })?.key { setStaged(path, nil) }
        }
    }
}

/// The settable attributes in SETATTR, CREATE and MKDIR (sattr3).
private nonisolated struct SetAttributes {
    var size: UInt64?
    var modified: Date?

    init(_ args: inout XDRReader) throws {
        if try args.bool() { _ = try args.uint32() } // mode
        if try args.bool() { _ = try args.uint32() } // uid
        if try args.bool() { _ = try args.uint32() } // gid
        if try args.bool() { size = try args.uint64() }
        switch try args.uint32() {                    // atime
        case 2: _ = try args.uint32(); _ = try args.uint32()
        default: break
        }
        switch try args.uint32() {                    // mtime
        case 1: modified = Date()
        case 2:
            let seconds = try args.uint32()
            _ = try args.uint32()
            modified = Date(timeIntervalSince1970: TimeInterval(seconds))
        default: break
        }
    }
}

/// Recently read chunks of phone files, least recently used dropped first.
private nonisolated struct ChunkCache {
    private var entries: [String: [Int64: (data: Data, used: UInt64)]] = [:]
    private var bytes = 0
    private var clock: UInt64 = 0
    let limit: Int

    init(limit: Int) { self.limit = limit }

    var paths: Set<String> { Set(entries.keys) }

    mutating func get(path: String, index: Int64) -> Data? {
        guard let data = entries[path]?[index]?.data else { return nil }
        clock += 1
        entries[path]?[index]?.used = clock
        return data
    }

    mutating func put(path: String, index: Int64, data: Data) {
        clock += 1
        remove(path: path, index: index)
        entries[path, default: [:]][index] = (data, clock)
        bytes += data.count
        while bytes > limit, let oldest = entries.lazy.flatMap({ path, chunks in
            chunks.lazy.map { (path: path, index: $0.key, used: $0.value.used) }
        }).min(by: { $0.used < $1.used }) {
            remove(path: oldest.path, index: oldest.index)
        }
    }

    mutating func remove(path: String) {
        for chunk in (entries.removeValue(forKey: path) ?? [:]).values { bytes -= chunk.data.count }
    }

    private mutating func remove(path: String, index: Int64) {
        guard let chunk = entries[path]?.removeValue(forKey: index) else { return }
        bytes -= chunk.data.count
        if entries[path]?.isEmpty == true { entries[path] = nil }
    }
}

nonisolated private final class WeakServer: @unchecked Sendable {
    weak var server: PhoneNFSServer?
}

/// Byte ranges of a file, kept sorted and merged.
nonisolated struct ByteRanges: Equatable {
    private(set) var ranges: [Range<Int64>] = []

    var isEmpty: Bool { ranges.isEmpty }
    var byteCount: Int64 { ranges.reduce(0) { $0 + Int64($1.count) } }

    mutating func insert(_ range: Range<Int64>) {
        guard !range.isEmpty else { return }
        var merged = range
        var kept: [Range<Int64>] = []
        for existing in ranges {
            if existing.upperBound < merged.lowerBound || existing.lowerBound > merged.upperBound {
                kept.append(existing)
            } else {
                merged = min(existing.lowerBound, merged.lowerBound)..<max(existing.upperBound, merged.upperBound)
            }
        }
        kept.append(merged)
        ranges = kept.sorted { $0.lowerBound < $1.lowerBound }
    }

    mutating func remove(_ range: Range<Int64>) {
        guard !range.isEmpty else { return }
        ranges = ranges.flatMap { existing -> [Range<Int64>] in
            guard existing.overlaps(range) else { return [existing] }
            // What's left on either side; clamped, since a range can't run backwards.
            let before = existing.lowerBound..<max(existing.lowerBound, range.lowerBound)
            let after = min(existing.upperBound, range.upperBound)..<existing.upperBound
            return [before, after].filter { !$0.isEmpty }
        }
    }

    mutating func removeAll() { ranges.removeAll() }

    /// The start of the first range, at most `limit` bytes of it.
    func first(limit: Int64) -> Range<Int64>? {
        ranges.first.map { $0.lowerBound..<min($0.upperBound, $0.lowerBound + limit) }
    }
}
