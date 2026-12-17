//
//  SharePlugin.swift
//  Pairfoil
//

import Foundation
import Combine
import AppKit
import UserNotifications
import UniformTypeIdentifiers

final class SharePlugin: ObservableObject, PairfoilPlugin {
    nonisolated static let shareRequestType = PacketType.shareRequest
    static let shareUpdateType = PacketType.shareRequestUpdate

    var supportedPacketTypes: [String] {
        [Self.shareRequestType, Self.shareUpdateType]
    }

    @Published private(set) var transfers: [TransferItem] = []
    /// Files arriving together, by device, while they arrive.
    @Published private(set) var incomingBatches: [String: IncomingBatch] = [:]

    nonisolated let lock = NSLock()
    // nonisolated(unsafe) is safe for these six: every access holds `lock`.
    nonisolated(unsafe) private var pendingIncomingItems: [Int64: TransferItem] = [:]
    /// Downloads in progress, by the packet that announced them.
    nonisolated(unsafe) private var activeDownloads: [Int64: PayloadDownloader.Handle] = [:]
    /// Received files being moved into place, by row, with the device they
    /// came from. One taken out meanwhile was cancelled, or its device unpaired.
    nonisolated(unsafe) private var saving: [UUID: String] = [:]
    /// Files, folders and packages being sent, by their row.
    nonisolated(unsafe) private var activeJobs: [UUID: ActiveSend] = [:]
    /// Everything handed over in one go, so unpairing also stops the files
    /// that have no row yet.
    nonisolated(unsafe) private var wholeSends: [UUID: ActiveSend] = [:]
    /// One queue per device: files go to a device in order, and one that has
    /// left doesn't hold up what another is being sent.
    nonisolated(unsafe) private var sendQueues: [String: DispatchQueue] = [:]

    /// A send that can be stopped, and the device it goes to.
    nonisolated private struct ActiveSend {
        let deviceId: String
        let job: SendJob
    }

    /// Tests pass their own, so they never put up a banner.
    private let post: (UNNotificationRequest) -> Void
    private let batchIdleLimit: Duration

    init(batchIdleLimit: Duration = .seconds(60),
         post: @escaping (UNNotificationRequest) -> Void = { UNUserNotificationCenter.current().add($0) }) {
        self.batchIdleLimit = batchIdleLimit
        self.post = post
    }

    // MARK: - Packet Handling
    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId else { return }
        let deviceName = connection.peerDeviceInfo?.deviceName ?? "Device"

        if packet.type == Self.shareUpdateType {
            // More files joined a share that's under way. Only the batch's
            // figures change; the files themselves are announced as usual.
            incomingBatches[deviceId]?.update(numberOfFiles: Self.numberOfFiles(in: packet),
                                              totalPayloadSize: Self.totalPayloadSize(in: packet))
            return
        }

        if let text = packet.string(for: "text"), !text.isEmpty {
            handleReceivedText(text, from: deviceName, deviceId: deviceId)
            return
        }

        if let urlString = packet.string(for: "url"), let url = URL(string: urlString) {
            handleReceivedURL(url, from: deviceName, deviceId: deviceId)
            return
        }

        announced(packet, deviceId: deviceId, deviceName: deviceName)
    }

    /// Lists a file the device is about to send.
    func announced(_ packet: NetworkPacket, deviceId: String, deviceName: String) {
        if packet.payloadTransferInfo != nil, let size = packet.payloadSize {
            let cleanFilename = SafeFilename.sanitize(packet.string(for: "filename"))

            let item = TransferItem(
                deviceId: deviceId,
                deviceName: deviceName,
                filename: cleanFilename,
                totalBytes: size,
                direction: .incoming,
                status: .transferring
            )

            lock.withLock {
                self.pendingIncomingItems[packet.id] = item
            }
            addTransfer(item)
            joinBatch(item, packet: packet)
            PairfoilLog("[SharePlugin] Incoming file '\(cleanFilename)' (\(size) bytes) announced from \(deviceName)")
        }
    }

    func handlePayloadProgress(connection: DeviceConnection, packet: NetworkPacket, fraction: Double) {
        guard let item = lock.withLock({ pendingIncomingItems[packet.id] }) else { return }
        updateTransfer(item.id) {
            $0.progress = fraction
            $0.transferredBytes = Int64(Double($0.totalBytes) * fraction)
        }
        incomingBatches[item.deviceId]?.progress(item.id, bytes: Int64(Double(item.totalBytes) * fraction))
    }

    func handlePayloadFailure(connection: DeviceConnection, packet: NetworkPacket, error: Error) {
        guard let item = lock.withLock({ () -> TransferItem? in
            activeDownloads[packet.id] = nil
            return pendingIncomingItems.removeValue(forKey: packet.id)
        }) else { return }
        endBatch(after: item, savedTo: nil, bytes: 0, deviceName: item.deviceName, failed: true)
        updateTransfer(item.id) { $0.end(TransferStatus(failure: error)) }
    }

    /// Changes a listed transfer on the main queue, where the list is read.
    nonisolated func updateTransfer(_ id: UUID?, _ change: @escaping @Sendable (inout TransferItem) -> Void) {
        DispatchQueue.main.async {
            guard let index = self.transfers.firstIndex(where: { $0.id == id }) else { return }
            change(&self.transfers[index])
        }
    }

    /// The newest transfers are kept; older finished ones drop off, so the
    /// list doesn't grow for as long as Pairfoil runs.
    private static let transferHistoryLimit = 50

    func addTransfer(_ item: TransferItem) {
        transfers.insert(item, at: 0)
        guard transfers.count > Self.transferHistoryLimit,
              let oldestFinished = transfers.lastIndex(where: { $0.status != .transferring }) else { return }
        transfers.remove(at: oldestFinished)
    }

    // MARK: - Received notifications

    /// The "File Received" notifications, which offer Open and Show in Finder.
    nonisolated static let receivedCategory = "PAIRFOIL_FILE_RECEIVED_CATEGORY"
    nonisolated static let openAction = "PAIRFOIL_OPEN_RECEIVED_ACTION"
    nonisolated static let showInFinderAction = "PAIRFOIL_SHOW_IN_FINDER_ACTION"

    /// The saved files a received notification names, those still there.
    /// A single file is "filePath", a batch "filePaths".
    nonisolated static func receivedFiles(in userInfo: [AnyHashable: Any], fileManager: FileManager = .default) -> [URL] {
        var paths = userInfo["filePaths"] as? [String] ?? []
        if let path = userInfo["filePath"] as? String { paths.append(path) }
        return paths.filter { fileManager.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// Selects a received notification's files in Finder. False when it
    /// names none, so the caller handles the click some other way.
    @discardableResult
    static func showReceivedFiles(from userInfo: [AnyHashable: Any]) -> Bool {
        let files = receivedFiles(in: userInfo)
        guard !files.isEmpty else { return false }
        NSWorkspace.shared.activateFileViewerSelecting(files)
        return true
    }

    /// Opens a received notification's files in their apps.
    @discardableResult
    static func openReceivedFiles(from userInfo: [AnyHashable: Any]) -> Bool {
        let files = receivedFiles(in: userInfo)
        guard !files.isEmpty else { return false }
        ReceivedFilePreview.open(files)
        return true
    }

    // MARK: - Batches

    nonisolated static func numberOfFiles(in packet: NetworkPacket) -> Int? {
        packet.has("numberOfFiles") ? packet.int(for: "numberOfFiles") : nil
    }

    nonisolated static func totalPayloadSize(in packet: NetworkPacket) -> Int64? {
        packet.has("totalPayloadSize") ? packet.int64(for: "totalPayloadSize") : nil
    }

    /// Adds an announced file to its device's running batch, or starts one
    /// when the packet says more files are coming.
    private func joinBatch(_ item: TransferItem, packet: NetworkPacket) {
        let count = Self.numberOfFiles(in: packet)
        let size = Self.totalPayloadSize(in: packet)
        if var batch = incomingBatches[item.deviceId], batch.isOpen {
            batch.update(numberOfFiles: count, totalPayloadSize: size)
            batch.add(item.id)
            incomingBatches[item.deviceId] = batch
        } else if var batch = IncomingBatch.announced(numberOfFiles: count, totalPayloadSize: size) {
            batch.add(item.id)
            incomingBatches[item.deviceId] = batch
        } else {
            incomingBatches[item.deviceId] = nil
        }
    }

    /// Records a batch file as done and updates the batch's notification.
    /// The batch ends when its last file is in, or when one fails: the phone
    /// gives up on the rest of a share when one file of it fails, so waiting
    /// for them would leave "4 of 10" showing for good.
    private func endBatch(after item: TransferItem, savedTo url: URL?, bytes: Int64, deviceName: String, failed: Bool) {
        guard var batch = incomingBatches[item.deviceId], batch.contains(item.id) else { return }
        batch.finish(item.id, bytes: bytes, savedTo: url)
        let isOver = failed || !batch.isOpen
        incomingBatches[item.deviceId] = isOver ? nil : batch
        notifyBatch(batch, deviceId: item.deviceId, deviceName: deviceName, isOver: isOver)
        if !isOver { closeBatchIfIdle(batch, deviceId: item.deviceId, deviceName: deviceName) }
    }

    /// Ends a batch whose next file never comes: the phone left between two
    /// files, or the share was cancelled there. It would otherwise show
    /// "4 of 10" for good and take in the next share's files.
    private func closeBatchIfIdle(_ batch: IncomingBatch, deviceId: String, deviceName: String) {
        guard !batch.hasFileInProgress else { return }
        Task { [weak self, batchIdleLimit] in
            try? await Task.sleep(for: batchIdleLimit)
            guard let self, let current = self.incomingBatches[deviceId], current.id == batch.id,
                  current.finishedFiles == batch.finishedFiles, !current.hasFileInProgress else { return }
            PairfoilLog("[SharePlugin] No more files came; \(current.finishedFiles) of \(current.numberOfFiles) arrived")
            self.incomingBatches[deviceId] = nil
            self.notifyBatch(current, deviceId: deviceId, deviceName: deviceName, isOver: true)
        }
    }

    /// One notification per batch, replaced as files arrive, rather than a
    /// banner per file: a phone's 40 photos would bury everything else.
    private func notifyBatch(_ batch: IncomingBatch, deviceId: String, deviceName: String, isOver: Bool) {
        let content = UNMutableNotificationContent()
        let saved = batch.savedFiles
        if isOver {
            guard !saved.isEmpty else {
                // Nothing to show; the failed row in the Files pane says why.
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [batch.notificationIdentifier])
                return
            }
            content.title = saved.count == batch.numberOfFiles
                ? String(localized: "\(saved.count) Files Received")
                : String(localized: "\(saved.count) of \(batch.numberOfFiles) Files Received")
            content.body = String(localized: "From \(deviceName)")
            content.sound = .default
            content.categoryIdentifier = Self.receivedCategory
        } else {
            content.title = String(localized: "Receiving Files from \(deviceName)")
            content.body = batch.summary
            // Each update replaces the last; passive keeps them from
            // sounding or lighting the screen once per file.
            content.interruptionLevel = .passive
        }
        var userInfo: [String: Any] = ["deviceId": deviceId]
        if !saved.isEmpty { userInfo["filePaths"] = saved.map(\.path) }
        content.userInfo = userInfo
        let request = { UNNotificationRequest(identifier: batch.notificationIdentifier, content: content, trigger: nil) }
        // The finished batch shows its first file's picture; the updates
        // while it arrives don't wait for one.
        guard isOver, let first = saved.first else {
            post(request())
            return
        }
        Task {
            if let attachment = await ReceivedFilePreview.attachment(for: first) {
                content.attachments = [attachment]
            }
            post(request())
        }
    }

    /// Remembers a download so it can be cancelled.
    nonisolated func track(_ handle: PayloadDownloader.Handle, forPacket packetId: Int64) {
        lock.withLock { activeDownloads[packetId] = handle }
    }

    func handlePayload(connection: DeviceConnection, packet: NetworkPacket, fileURL payloadURL: URL) {
        let deviceId = connection.peerDeviceInfo?.deviceId ?? ""
        let deviceName = connection.peerDeviceInfo?.deviceName ?? "Device"
        // The phone's own folder, else Settings › Files, or Downloads when
        // that folder is gone.
        let folder = DownloadFolder.shared.folderForReceivedFile(deviceId: deviceId, deviceName: deviceName)
        downloaded(payloadURL, packet: packet, deviceId: deviceId, deviceName: deviceName, into: folder)
    }

    /// Saves a finished download in `folder`, in the background.
    func downloaded(_ payloadURL: URL, packet: NetworkPacket, deviceId: String, deviceName: String, into folder: URL) {
        let (matchingItem, wasCancelled) = lock.withLock { () -> (TransferItem?, Bool) in
            let handle = activeDownloads.removeValue(forKey: packet.id)
            return (pendingIncomingItems.removeValue(forKey: packet.id), handle?.isCancelled ?? false)
        }
        let filename = matchingItem?.filename ?? SafeFilename.sanitize(packet.string(for: "filename"))
        let itemId = matchingItem?.id
        let fail = { [self] (error: Error) in
            if let matchingItem { endBatch(after: matchingItem, savedTo: nil, bytes: 0, deviceName: deviceName, failed: true) }
            updateTransfer(itemId) { $0.end(TransferStatus(failure: error)) }
        }
        // Cancelled just as its last bytes came in.
        guard !wasCancelled else { return fail(PayloadError.cancelled) }

        // The caller deletes the download once this returns, so it is claimed
        // first: a rename beside it, instant whatever the file's size.
        let claimedURL: URL
        do {
            claimedURL = try Self.claim(payloadURL)
        } catch {
            PairfoilLog("[SharePlugin] Couldn't claim incoming file \(filename): \(error)")
            return fail(error)
        }

        // The move, quarantine and dates are file IO: off the main thread,
        // so a batch of photos doesn't stall the UI between files.
        let savingId = itemId ?? UUID()
        lock.withLock { saving[savingId] = deviceId }
        Task {
            let saved = await Self.save(claimedURL, as: filename, in: folder, deviceName: deviceName, packet: packet)
            let isWanted = lock.withLock { saving.removeValue(forKey: savingId) } != nil
            switch saved {
            case .success(let (destinationURL, _)) where !isWanted:
                // Cancelled, or the device unpaired, while it was moved: it
                // goes, as it would have a moment earlier, and no banner
                // names a device that's been forgotten.
                await Self.discard(destinationURL)
                fail(PayloadError.cancelled)
            case .success(let (destinationURL, size)):
                PairfoilLog("[SharePlugin] Saved \(size) bytes to \(destinationURL.path)")
                updateTransfer(itemId) {
                    $0.localURL = destinationURL
                    $0.complete(bytes: size)
                }

                // A file of a batch is told about in the batch's notification.
                if let matchingItem, incomingBatches[matchingItem.deviceId]?.contains(matchingItem.id) == true {
                    endBatch(after: matchingItem, savedTo: destinationURL, bytes: size, deviceName: deviceName, failed: false)
                } else {
                    notify(title: String(localized: "File Received"), body: String(localized: "\(destinationURL.lastPathComponent) from \(deviceName)"),
                           userInfo: ["filePath": destinationURL.path, "deviceId": deviceId],
                           category: Self.receivedCategory, preview: destinationURL)
                }
            case .failure(let error):
                PairfoilLog("[SharePlugin] Failed to move incoming file \(filename) to \(folder.path): \(error)")
                fail(isWanted ? error : PayloadError.cancelled)
            }
        }
    }

    @concurrent
    nonisolated private static func discard(_ url: URL) async {
        try? FileManager.default.removeItem(at: url)
    }

    /// Renames a finished download out of its caller's reach, in the same
    /// folder, so it's still there when the background move gets to it.
    nonisolated static func claim(_ payloadURL: URL) throws -> URL {
        let claimed = payloadURL.deletingLastPathComponent()
            .appendingPathComponent("saving-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: payloadURL, to: claimed)
        return claimed
    }

    /// Moves a downloaded payload into place under a name of its own, marks
    /// it as downloaded and gives it the phone's dates. Returns where it went
    /// and its size.
    @concurrent
    nonisolated static func save(_ payloadURL: URL, as filename: String, in folder: URL, deviceName: String,
                                 packet: NetworkPacket) async -> Result<(URL, Int64), Error> {
        // Gone already when the move worked; a failed one leaves nothing.
        defer { try? FileManager.default.removeItem(at: payloadURL) }
        return Result {
            // Picks the name and moves in one step, so two files of the same
            // name finishing together don't both pick "name" and lose one.
            let destinationURL = try SafeFilename.moveToUniqueURL(payloadURL, in: folder, for: filename)
            Quarantine.mark(destinationURL, from: deviceName)
            // After the move: moving keeps the temporary file's dates, which
            // are the download's.
            ReceivedFileDates.apply(from: packet, to: destinationURL)
            let size = (try? FileManager.default.attributesOfItem(atPath: destinationURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            return (destinationURL, size)
        }
    }

    // MARK: - Outgoing File Transfers
    func sendFiles(_ urls: [URL], to connection: DeviceConnection) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId else { return }
        let deviceName = connection.peerDeviceInfo?.deviceName ?? "Device"

        // Looked up afresh for each file: a phone that reconnects mid-send
        // has a new connection.
        let service = PairfoilService.shared
        let currentConnection: @Sendable (String) -> DeviceConnection? = { service.connection(for: $0) }
        let sftp = service.sftpPlugin
        let target = SendTarget(deviceId: deviceId, deviceName: deviceName,
                                currentConnection: currentConnection,
                                phoneStorage: {
                                    // The per-device switch for the phone's file server.
                                    guard service.isPluginEnabled(.sftp, for: deviceId) else { return nil }
                                    return SFTPTransport(deviceId: deviceId, plugin: sftp)
                                })
        send(urls, to: target)
    }

    /// Sends files, folders and packages in order, after whatever the device
    /// is already being sent.
    func send(_ urls: [URL], to target: SendTarget) {
        let sendId = UUID()
        let queue = lock.withLock { () -> DispatchQueue in
            wholeSends[sendId] = ActiveSend(deviceId: target.deviceId, job: target.whole)
            if let queue = sendQueues[target.deviceId] { return queue }
            let queue = DispatchQueue(label: "com.harshmandan.pairfoil.share.send", qos: .userInitiated)
            sendQueues[target.deviceId] = queue
            return queue
        }
        // Rows for packages, made now so a slow zip shows at once.
        var packages: [(url: URL, item: TransferItem, job: SendJob)] = []
        var others: [URL] = []
        for url in urls {
            if case .folder = Self.sendCheck(url), FolderWalk.isPackage(url.resolvingSymlinksInPath()) {
                let item = TransferItem(deviceId: target.deviceId, deviceName: target.deviceName, filename: PackageZip.zipName(for: url),
                                        totalBytes: 0, direction: .outgoing, status: .transferring, localURL: url,
                                        isPreparing: true)
                let job = SendJob()
                lock.withLock { activeJobs[item.id] = ActiveSend(deviceId: target.deviceId, job: job) }
                addTransfer(item)
                packages.append((url, item, job))
            } else {
                others.append(url)
            }
        }
        queue.async { [weak self, packages, others] in
            guard let self else { return }
            defer { self.lock.withLock { _ = self.wholeSends.removeValue(forKey: sendId) } }
            // Announce the files as one batch, as the official desktop client
            // does: every packet carries the batch's file count and total size.
            // Without them, KDE Connect on Android treats each file as a
            // separate legacy transfer, and in a multi-file send it kept only
            // the last one.
            var files: [OutgoingFile] = []
            var folders: [URL] = []
            for url in others {
                switch Self.sendCheck(url) {
                case .file(let file, let size): files.append(OutgoingFile(url: url, file: file, name: url.lastPathComponent, size: size))
                case .folder: folders.append(url)
                case .unreadable: PairfoilLog("[SharePlugin] Skipping unreadable file \(url.path)")
                }
            }
            // A package is one document to the person, and the phone has no
            // use for its insides, so it goes as one zip with the other files.
            var zips: [URL] = []
            for package in packages {
                guard let zip = self.zip(package.url, item: package.item, job: package.job) else { continue }
                zips.append(zip)
                let size = (try? FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? NSNumber)?.int64Value ?? 0
                files.append(OutgoingFile(url: package.url, file: zip, name: zip.lastPathComponent, size: size,
                                          listed: (package.item.id, package.job)))
            }
            let batch = ShareBatch(numberOfFiles: files.count, totalPayloadSize: files.reduce(0) { $0 + $1.size })
            // Set once the phone has gone or stopped answering: each file
            // after that would wait a minute to find out the same.
            var ended: Error?
            for file in files where !target.whole.isCancelled {
                if let ended {
                    self.listUnsent(file.url, name: file.name, size: file.size, row: file.listed?.row, error: ended, target: target)
                } else if let error = self.sendSingleFileSynchronously(file, batch: batch, target: target), Self.endsSend(error) {
                    ended = error
                }
            }
            for zip in zips { try? FileManager.default.removeItem(at: zip.deletingLastPathComponent()) }
            for folder in folders where !target.whole.isCancelled {
                if let ended {
                    self.listUnsent(folder, name: folder.lastPathComponent, size: 0, row: nil, error: ended, target: target)
                } else if let error = self.sendFolderSynchronously(folder, target: target), Self.endsSend(error) {
                    ended = error
                }
            }
        }
    }

    /// A file to send.
    nonisolated private struct OutgoingFile {
        /// What the person dropped or picked.
        let url: URL
        /// What to read: the target, if `url` is a symlink, or a package's zip.
        let file: URL
        let name: String
        let size: Int64
        /// A package's row and job, made while it was zipped; other files
        /// get theirs when their turn comes.
        var listed: (row: UUID, job: SendJob)?
    }

    /// Why a file wasn't offered to the phone at all.
    nonisolated enum SendProblem: LocalizedError {
        /// It didn't come back in time.
        case phoneGone(name: String)

        var errorDescription: String? {
            switch self {
            case .phoneGone(let name): ShareRefusal.disconnected(name: name).title
            }
        }
    }

    /// Whether what stopped one file would stop the ones after it too: the
    /// phone has gone, or didn't answer two announcements. Anything else (a
    /// file that can't be read, a connection reset as the phone changes
    /// networks) says nothing about the next file.
    nonisolated static func endsSend(_ error: Error) -> Bool {
        switch error {
        case SendProblem.phoneGone, PayloadError.connectionTimeout: true
        default: false
        }
    }

    /// Lists a file that wasn't tried, so nobody takes it for sent.
    nonisolated private func listUnsent(_ url: URL, name: String, size: Int64, row: UUID?, error: Error, target: SendTarget) {
        let status = TransferStatus(failure: error)
        if let row {
            unregister(row)
            updateTransfer(row) { $0.end(status) }
            return
        }
        let item = TransferItem(deviceId: target.deviceId, deviceName: target.deviceName, filename: name, totalBytes: size,
                                direction: .outgoing, status: status, localURL: url)
        DispatchQueue.main.async { if !target.whole.isCancelled { self.addTransfer(item) } }
    }

    /// Lists a row for something about to be sent, whose job can stop it.
    /// Nil when the device has been unpaired.
    nonisolated func begin(_ item: TransferItem, target: SendTarget) -> SendJob? {
        let job = SendJob()
        lock.withLock { activeJobs[item.id] = ActiveSend(deviceId: target.deviceId, job: job) }
        // Checked after it's filed: `forget` stops the whole send first, then
        // the jobs, so one of the two always catches this.
        guard !target.whole.isCancelled else {
            unregister(item.id)
            return nil
        }
        // Both run on the main thread, so a row never lands after `forget`.
        DispatchQueue.main.async { if !target.whole.isCancelled { self.addTransfer(item) } }
        return job
    }

    /// The row's send has finished.
    nonisolated func unregister(_ id: UUID) {
        lock.withLock { _ = activeJobs.removeValue(forKey: id) }
    }

    /// Zips a package for sending, or nil, with its row saying why, if it
    /// couldn't be or was cancelled.
    nonisolated private func zip(_ package: URL, item: TransferItem, job: SendJob) -> URL? {
        do {
            let zip = try PackageZip.zip(package.resolvingSymlinksInPath(), into: OutgoingStaging.newFolder()) { process in
                job.onCancel { if process.isRunning { process.terminate() } }
            }
            guard !job.isCancelled else {
                try? FileManager.default.removeItem(at: zip.deletingLastPathComponent())
                throw PackageZip.Failure.cancelled
            }
            return zip
        } catch {
            unregister(item.id)
            PairfoilLog("[SharePlugin] Couldn't zip \(package.lastPathComponent): \(error)")
            let status = job.isCancelled ? .cancelled : TransferStatus(failure: error)
            updateTransfer(item.id) { $0.end(status) }
            return nil
        }
    }

    /// What a URL handed to Send Files turns out to be.
    nonisolated enum SendCheck: Equatable {
        /// A regular file: the file itself (a symlink's target) and its size.
        case file(URL, size: Int64)
        /// A folder or a package (an app, a Pages document): a share packet
        /// carries one file, so these are walked or zipped first.
        case folder
        case unreadable
    }

    /// Follows symlinks, so a link sends its target's bytes and size; the
    /// link's own size is just the length of the path it holds, and sending
    /// that many bytes of the target cut the file short.
    nonisolated static func sendCheck(_ url: URL) -> SendCheck {
        let file = url.resolvingSymlinksInPath()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let type = attributes[.type] as? FileAttributeType else { return .unreadable }
        switch type {
        case .typeDirectory:
            return .folder
        case .typeRegular:
            guard let size = (attributes[.size] as? NSNumber)?.int64Value else { return .unreadable }
            return .file(file, size: size)
        default:
            // A broken link, a socket, a device: nothing to read as a file.
            return .unreadable
        }
    }

    /// Where a send goes, looked up again for each file where it can change.
    nonisolated struct SendTarget: Sendable {
        let deviceId: String
        let deviceName: String
        let currentConnection: @Sendable (String) -> DeviceConnection?
        /// The phone's file server, when it's turned on for the device.
        let phoneStorage: @Sendable () -> (any PhoneFileTransport)?
        /// How long a phone that dropped has to come back before the send is
        /// given up: one changing networks is back well within this.
        var reconnectWait: TimeInterval = 30
        /// Stops everything in the send, files without a row included.
        let whole = SendJob()
    }

    /// Sends one file, with a row of its own, and returns what went wrong.
    nonisolated private func sendSingleFileSynchronously(_ outgoing: OutgoingFile, batch: ShareBatch, target: SendTarget) -> Error? {
        let file = outgoing.file, filename = outgoing.name
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value else {
            PairfoilLog("[SharePlugin] Failed to read attributes for file \(outgoing.url.path)")
            if let row = outgoing.listed?.row {
                unregister(row)
                updateTransfer(row) { $0.end(.failed(String(localized: "The file can't be read."))) }
            }
            return PayloadError.fileUnreadable(file)
        }

        let itemId: UUID, job: SendJob
        if let listed = outgoing.listed {
            (itemId, job) = listed
            updateTransfer(itemId) {
                $0.totalBytes = size
                $0.isPreparing = false
            }
        } else {
            let item = TransferItem(deviceId: target.deviceId, deviceName: target.deviceName, filename: filename,
                                    totalBytes: size, direction: .outgoing, status: .transferring, localURL: outgoing.url)
            guard let begun = begin(item, target: target) else { return PayloadError.cancelled }
            (itemId, job) = (item.id, begun)
        }
        defer { unregister(itemId) }

        let result = uploadAnnouncingAgain(file: file, name: filename, attributes: attributes, batch: batch, job: job,
                                           target: target) { [weak self] progress in
            self?.updateTransfer(itemId) {
                $0.progress = progress
                $0.transferredBytes = Int64(Double(size) * progress)
            }
        }

        switch result {
        case .success:
            PairfoilLog("[SharePlugin] Finished sending \(filename) successfully.")
            updateTransfer(itemId) { $0.complete(bytes: size) }
            return nil
        case .failure(let error):
            PairfoilLog("[SharePlugin] Failed sending \(filename): \(error)")
            let status = TransferStatus(failure: error)
            updateTransfer(itemId) { $0.end(status) }
            return error
        }
    }

    /// Announced on the device's current connection, and once more if the
    /// phone never picked it up: when it reconnects mid-send (switching
    /// from Wi-Fi to Tailscale, say), an announcement on the old connection
    /// is lost. A phone that has dropped is waited for a while first.
    nonisolated func uploadAnnouncingAgain(file: URL, name filename: String, attributes: [FileAttributeKey: Any], batch: ShareBatch,
                                           job: SendJob, target: SendTarget,
                                           onProgress: @escaping @Sendable (Double) -> Void) -> Result<Void, Error> {
        var result: Result<Void, Error> = .failure(PayloadError.connectionTimeout)
        for attempt in 1...2 {
            guard let current = liveConnection(of: target, job: job) else {
                return .failure(job.isCancelled ? PayloadError.cancelled : SendProblem.phoneGone(name: target.deviceName))
            }
            result = upload(file: file, name: filename, attributes: attributes, batch: batch, job: job,
                            connection: current, onProgress: onProgress)
            guard case .failure(PayloadError.connectionTimeout) = result, attempt == 1 else { break }
            PairfoilLog("[SharePlugin] \(target.deviceName) didn't pick up \(filename); announcing it again")
        }
        return result
    }

    /// The device's connection, waited for if it has dropped. Nil when it
    /// didn't come back in time, or the send was cancelled.
    nonisolated func liveConnection(of target: SendTarget, job: SendJob) -> DeviceConnection? {
        let deadline = Date().addingTimeInterval(target.reconnectWait)
        while !job.isCancelled {
            if let connection = target.currentConnection(target.deviceId), !connection.isDisconnected { return connection }
            guard Date() < deadline else { return nil }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return nil
    }

    /// Offers one file on a payload port, announces it, and waits until the
    /// phone has fetched it or gave up.
    nonisolated private func upload(file: URL, name filename: String, attributes: [FileAttributeKey: Any], batch: ShareBatch,
                                    job: SendJob, connection: DeviceConnection,
                                    onProgress: @escaping @Sendable (Double) -> Void) -> Result<Void, Error> {
        guard !job.isCancelled else { return .failure(PayloadError.cancelled) }
        let uploader = PayloadUploader()
        let semaphore = DispatchSemaphore(value: 0)
        // Safe unsynchronised: onComplete writes it once, before it signals
        // the semaphore, and it is read only after the wait below.
        nonisolated(unsafe) var outcome: Result<Void, Error> = .failure(PayloadError.connectionTimeout)
        // Read before the offer, so only the dates cross into its closure.
        let creationDate = (attributes[.creationDate] as? Date) ?? Date()
        let modDate = (attributes[.modificationDate] as? Date) ?? Date()

        uploader.start(
            fileURL: file,
            expectedPeerFingerprint: connection.peerCertificateFingerprint,
            onReady: { offer in
                let packet = NetworkPacket(
                    type: Self.shareRequestType,
                    body: Self.fileShareBody(filename: filename, created: creationDate, modified: modDate, batch: batch),
                    payloadSize: offer.size,
                    payloadTransferInfo: ["port": Int(offer.port)]
                )

                connection.send(packet: packet)
                PairfoilLog("[SharePlugin] Sent share request announcement for \(filename) on port \(offer.port)")
            },
            onProgress: onProgress,
            onComplete: { result in
                outcome = result
                semaphore.signal()
            }
        )
        // After the start: an uploader cancelled before it has nobody to
        // tell, and the wait below would never end. A cancel that came in
        // between runs this at once.
        job.onCancel { uploader.cancel() }

        semaphore.wait()
        return outcome
    }

    /// The device was unpaired: files still on their way to or from it stop,
    /// and its transfers leave the list. Files already saved are the
    /// user's and stay.
    func forget(deviceId: String) {
        // Whole sends first, then their files: see `begin`.
        lock.withLock { wholeSends.values.filter { $0.deviceId == deviceId } }.forEach { $0.job.cancel() }
        lock.withLock { activeJobs.values.filter { $0.deviceId == deviceId } }.forEach { $0.job.cancel() }
        for item in transfers where item.deviceId == deviceId && item.status == .transferring {
            cancelTransfer(id: item.id)
        }
        lock.withLock {
            pendingIncomingItems = pendingIncomingItems.filter { $0.value.deviceId != deviceId }
            saving = saving.filter { $0.value != deviceId }
            sendQueues[deviceId] = nil
        }
        incomingBatches[deviceId] = nil
        transfers.removeAll { $0.deviceId == deviceId }
    }

    /// Stops a file being sent or received.
    nonisolated func cancelTransfer(id: UUID) {
        let (job, download) = lock.withLock { () -> (SendJob?, PayloadDownloader.Handle?) in
            saving[id] = nil
            let packetId = pendingIncomingItems.first { $0.value.id == id }?.key
            return (activeJobs[id]?.job, packetId.flatMap { activeDownloads[$0] })
        }
        // Outside the lock: a cancel reports back on this thread, to code
        // that takes the lock too.
        job?.cancel()
        download?.cancel()
        updateTransfer(id) { $0.end(.cancelled) }
    }

    func sendText(_ text: String, to connection: DeviceConnection) {
        send("text", text, to: connection)
    }

    func sendURL(_ url: URL, to connection: DeviceConnection) {
        send("url", url.absoluteString, to: connection)
    }

    private func send(_ key: String, _ value: String, to connection: DeviceConnection) {
        connection.send(packet: NetworkPacket(type: Self.shareRequestType, body: [key: value]))
        PairfoilLog("[SharePlugin] Sent \(key) to \(connection.peerDeviceInfo?.deviceName ?? "Device")")
    }

    // MARK: - Helpers
    private func handleReceivedText(_ text: String, from deviceName: String, deviceId: String) {
        // Through the clipboard plugin, so it isn't sent straight back to
        // the phone as a clipboard change, and joins the phone's recent copies.
        PairfoilService.shared.clipboardPlugin.acceptShared(text, from: deviceId)
        PairfoilLog("[SharePlugin] Received shared text (\(text.count) characters) from \(deviceName)")
        notify(title: String(localized: "Text Received from \(deviceName)"), body: text, userInfo: ["deviceId": deviceId])
    }

    /// Links a phone may open on this Mac, as KDE Connect desktop allows.
    /// Anything else (a file: URL, or a scheme that starts an app doing
    /// something) is only shown in the notification.
    nonisolated static let openableSchemes: Set<String> = ["http", "https", "mailto"]

    /// Whether a link from the device opens by itself: one of the schemes
    /// above, and the device's "Open links automatically" on.
    nonisolated static func opensAutomatically(_ url: URL, from device: PairedDevice?) -> Bool {
        guard let scheme = url.scheme?.lowercased(), openableSchemes.contains(scheme) else { return false }
        return device?.opensLinksAutomatically ?? true
    }

    private func handleReceivedURL(_ url: URL, from deviceName: String, deviceId: String) {
        if Self.opensAutomatically(url, from: TrustStore.shared.pairedDevice(for: deviceId)) {
            NSWorkspace.shared.open(url)
        } else {
            PairfoilLog("[SharePlugin] Not opening a \(url.scheme ?? "schemeless") link from \(deviceName)")
        }
        PairfoilLog("[SharePlugin] Received a \(url.scheme ?? "schemeless") link from \(deviceName)")
        notify(title: String(localized: "Link Received from \(deviceName)"), body: url.absoluteString, userInfo: ["deviceId": deviceId])
    }

    /// A banner about something from a device names it in `userInfo`
    /// ("deviceId"), so unpairing the device can take the banner down.
    /// `preview` is a received file whose picture the banner shows.
    func notify(title: String, body: String, userInfo: [AnyHashable: Any] = [:], category: String? = nil, preview: URL? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = userInfo
        if let category { content.categoryIdentifier = category }
        let request = { UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil) }
        guard let preview else {
            post(request())
            return
        }
        Task {
            if let attachment = await ReceivedFilePreview.attachment(for: preview) {
                content.attachments = [attachment]
            }
            post(request())
        }
    }
}
