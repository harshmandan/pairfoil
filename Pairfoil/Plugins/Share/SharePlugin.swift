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
    // nonisolated(unsafe) is safe for these four: every access holds `lock`.
    nonisolated(unsafe) private var pendingIncomingItems: [Int64: TransferItem] = [:]
    nonisolated(unsafe) var activeUploaders: [UUID: PayloadUploader] = [:]
    /// Downloads in progress, by the packet that announced them.
    nonisolated(unsafe) private var activeDownloads: [Int64: PayloadDownloader.Handle] = [:]
    /// Folders and packages being sent, by their row.
    nonisolated(unsafe) var activeJobs: [UUID: SendJob] = [:]
    nonisolated let sendQueue = DispatchQueue(label: "com.harshmandan.pairfoil.share.send", qos: .userInitiated)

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
        updateTransfer(item.id) {
            if case PayloadError.cancelled = error {
                $0.status = .cancelled
            } else {
                $0.status = .failed(error.localizedDescription)
            }
        }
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
            UNUserNotificationCenter.current().add(request())
            return
        }
        Task {
            if let attachment = await ReceivedFilePreview.attachment(for: first) {
                content.attachments = [attachment]
            }
            try? await UNUserNotificationCenter.current().add(request())
        }
    }

    /// Remembers a download so it can be cancelled.
    nonisolated func track(_ handle: PayloadDownloader.Handle, forPacket packetId: Int64) {
        lock.withLock { activeDownloads[packetId] = handle }
    }

    func handlePayload(connection: DeviceConnection, packet: NetworkPacket, fileURL payloadURL: URL) {
        let deviceName = connection.peerDeviceInfo?.deviceName ?? "Device"
        let matchingItem = lock.withLock { () -> TransferItem? in
            activeDownloads[packet.id] = nil
            return pendingIncomingItems.removeValue(forKey: packet.id)
        }

        let filename = matchingItem?.filename ?? SafeFilename.sanitize(packet.string(for: "filename"))
        // The phone's own folder, else Settings › Files, or Downloads when
        // that folder is gone.
        let downloadsDir = DownloadFolder.shared.folderForReceivedFile(
            deviceId: connection.peerDeviceInfo?.deviceId ?? "", deviceName: deviceName)
        let itemId = matchingItem?.id

        // The caller deletes the download once this returns, so it is claimed
        // first: a rename beside it, instant whatever the file's size.
        let claimedURL: URL
        do {
            claimedURL = try Self.claim(payloadURL)
        } catch {
            PairfoilLog("[SharePlugin] Couldn't claim incoming file \(filename): \(error)")
            if let matchingItem { endBatch(after: matchingItem, savedTo: nil, bytes: 0, deviceName: deviceName, failed: true) }
            updateTransfer(itemId) { $0.status = .failed(error.localizedDescription) }
            return
        }

        // The move, quarantine and dates are file IO: off the main thread,
        // so a batch of photos doesn't stall the UI between files.
        Task {
            let saved = await Self.save(claimedURL, as: filename, in: downloadsDir, deviceName: deviceName, packet: packet)
            switch saved {
            case .success(let (destinationURL, size)):
                PairfoilLog("[SharePlugin] Saved \(size) bytes to \(destinationURL.path)")
                updateTransfer(itemId) {
                    $0.status = .completed
                    $0.progress = 1.0
                    $0.transferredBytes = size
                    $0.localURL = destinationURL
                }

                // A file of a batch is told about in the batch's notification.
                if let matchingItem, incomingBatches[matchingItem.deviceId]?.contains(matchingItem.id) == true {
                    endBatch(after: matchingItem, savedTo: destinationURL, bytes: size, deviceName: deviceName, failed: false)
                } else {
                    notify(title: String(localized: "File Received"), body: String(localized: "\(destinationURL.lastPathComponent) from \(deviceName)"),
                           userInfo: ["filePath": destinationURL.path, "deviceId": connection.peerDeviceInfo?.deviceId ?? ""],
                           category: Self.receivedCategory, preview: destinationURL)
                }
            case .failure(let error):
                PairfoilLog("[SharePlugin] Failed to move incoming file \(filename) to \(downloadsDir.path): \(error)")
                if let matchingItem { endBatch(after: matchingItem, savedTo: nil, bytes: 0, deviceName: deviceName, failed: true) }
                updateTransfer(itemId) { $0.status = .failed(error.localizedDescription) }
            }
        }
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
        let target = SendTarget(deviceId: deviceId, deviceName: deviceName, connection: connection,
                                currentConnection: currentConnection,
                                phoneStorage: {
                                    // The per-device switch for the phone's file server.
                                    guard service.isPluginEnabled(.sftp, for: deviceId) else { return nil }
                                    return SFTPTransport(deviceId: deviceId, plugin: sftp)
                                })
        // Rows for packages, made now so a slow zip shows at once.
        var packages: [(url: URL, item: TransferItem, job: SendJob)] = []
        var others: [URL] = []
        for url in urls {
            if case .folder = Self.sendCheck(url), FolderWalk.isPackage(url.resolvingSymlinksInPath()) {
                let item = TransferItem(deviceId: deviceId, deviceName: deviceName, filename: PackageZip.zipName(for: url),
                                        totalBytes: 0, direction: .outgoing, status: .transferring, localURL: url,
                                        isPreparing: true)
                packages.append((url, item, register(item)))
            } else {
                others.append(url)
            }
        }
        sendQueue.async { [weak self, packages, others] in
            guard let self else { return }
            // Announce the files as one batch, as the official desktop client
            // does: every packet carries the batch's file count and total size.
            // Without them, KDE Connect on Android treats each file as a
            // separate legacy transfer, and in a multi-file send it kept only
            // the last one.
            var files: [(url: URL, file: URL, name: String, size: Int64, row: UUID?)] = []
            var folders: [URL] = []
            for url in others {
                switch Self.sendCheck(url) {
                case .file(let file, let size): files.append((url, file, url.lastPathComponent, size, nil))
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
                files.append((package.url, zip, zip.lastPathComponent, size, package.item.id))
            }
            let batch = ShareBatch(numberOfFiles: files.count, totalPayloadSize: files.reduce(0) { $0 + $1.size })
            for file in files {
                self.sendSingleFileSynchronously(url: file.url, file: file.file, name: file.name, existingRow: file.row,
                                                 batch: batch, target: target)
            }
            for zip in zips { try? FileManager.default.removeItem(at: zip.deletingLastPathComponent()) }
            for folder in folders {
                self.sendFolderSynchronously(folder, target: target)
            }
        }
    }

    /// Lists a row whose send can be cancelled as a whole.
    func register(_ item: TransferItem) -> SendJob {
        let job = SendJob()
        lock.withLock { activeJobs[item.id] = job }
        addTransfer(item)
        return job
    }

    /// The row's send has finished, or moved on to a step that cancels another way.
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
            // From here the file send's own uploader is what a cancel stops.
            unregister(item.id)
            return zip
        } catch {
            unregister(item.id)
            PairfoilLog("[SharePlugin] Couldn't zip \(package.lastPathComponent): \(error)")
            let cancelled = job.isCancelled
            updateTransfer(item.id) {
                $0.isPreparing = false
                $0.status = cancelled ? .cancelled : .failed(error.localizedDescription)
            }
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
        let connection: DeviceConnection
        let currentConnection: @Sendable (String) -> DeviceConnection?
        /// The phone's file server, when it's turned on for the device.
        let phoneStorage: @Sendable () -> (any PhoneFileTransport)?
    }

    /// Sends `file` (the target, if `url` is a symlink) as `name`, the name
    /// the person dropped or picked. `existingRow` is a package's row, made
    /// while it was zipped; other files get their row here.
    nonisolated private func sendSingleFileSynchronously(url: URL, file: URL, name filename: String, existingRow: UUID?,
                                                         batch: ShareBatch, target: SendTarget) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value else {
            PairfoilLog("[SharePlugin] Failed to read attributes for file \(url.path)")
            if let existingRow { updateTransfer(existingRow) { $0.status = .failed(String(localized: "The file can't be read.")) } }
            return
        }

        let itemId = existingRow ?? UUID()
        if let existingRow {
            updateTransfer(existingRow) {
                $0.totalBytes = size
                $0.isPreparing = false
            }
        } else {
            let item = TransferItem(
                id: itemId,
                deviceId: target.deviceId,
                deviceName: target.deviceName,
                filename: filename,
                totalBytes: size,
                direction: .outgoing,
                status: .transferring,
                localURL: url
            )
            DispatchQueue.main.async {
                self.addTransfer(item)
            }
        }

        let result = uploadAnnouncingAgain(file: file, name: filename, attributes: attributes, batch: batch, uploaderId: itemId,
                                           target: target) { [weak self] progress in
            self?.updateTransfer(itemId) {
                $0.progress = progress
                $0.transferredBytes = Int64(Double(size) * progress)
            }
        }

        updateTransfer(itemId) { [result] in
            switch result {
            case .success:
                $0.status = .completed
                $0.progress = 1.0
                $0.transferredBytes = size
                PairfoilLog("[SharePlugin] Finished sending \(filename) successfully.")
            case .failure(let error):
                $0.status = .failed(error.localizedDescription)
                PairfoilLog("[SharePlugin] Failed sending \(filename): \(error)")
            }
        }
    }

    /// Announced on the device's current connection, and once more if the
    /// phone never picked it up: when it reconnects mid-send (switching
    /// from Wi-Fi to Tailscale, say), an announcement on the old connection
    /// is lost.
    nonisolated func uploadAnnouncingAgain(file: URL, name filename: String, attributes: [FileAttributeKey: Any], batch: ShareBatch,
                                           uploaderId: UUID, target: SendTarget,
                                           onProgress: @escaping @Sendable (Double) -> Void) -> Result<Void, Error> {
        var result: Result<Void, Error> = .failure(PayloadError.connectionTimeout)
        for attempt in 1...2 {
            let current = target.currentConnection(target.deviceId) ?? target.connection
            result = upload(file: file, name: filename, attributes: attributes, batch: batch, itemId: uploaderId,
                            connection: current, onProgress: onProgress)
            guard case .failure(PayloadError.connectionTimeout) = result, attempt == 1 else { break }
            PairfoilLog("[SharePlugin] \(target.deviceName) didn't pick up \(filename); announcing it again")
        }
        return result
    }

    /// Offers one file on a payload port, announces it, and waits until the
    /// phone has fetched it or gave up.
    nonisolated private func upload(file: URL, name filename: String, attributes: [FileAttributeKey: Any], batch: ShareBatch,
                                    itemId: UUID, connection: DeviceConnection,
                                    onProgress: @escaping @Sendable (Double) -> Void) -> Result<Void, Error> {
        let uploader = PayloadUploader()
        lock.withLock {
            self.activeUploaders[itemId] = uploader
        }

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
            onComplete: { [weak self] result in
                self?.lock.withLock {
                    _ = self?.activeUploaders.removeValue(forKey: itemId)
                }
                outcome = result.map { _ in () }
                semaphore.signal()
            }
        )

        _ = semaphore.wait(timeout: .distantFuture)
        return outcome
    }

    /// The device was unpaired: files still on their way to or from it stop,
    /// and its transfers leave the list. Files already saved are the
    /// user's and stay.
    func forget(deviceId: String) {
        for item in transfers where item.deviceId == deviceId && item.status == .transferring {
            cancelTransfer(id: item.id)
        }
        lock.withLock {
            pendingIncomingItems = pendingIncomingItems.filter { $0.value.deviceId != deviceId }
        }
        incomingBatches[deviceId] = nil
        transfers.removeAll { $0.deviceId == deviceId }
    }

    /// Stops a file being sent or received.
    func cancelTransfer(id: UUID) {
        let job = lock.withLock { activeJobs.removeValue(forKey: id) }
        job?.cancel()
        lock.withLock {
            if let uploader = activeUploaders.removeValue(forKey: id) {
                uploader.cancel()
            }
            if let packetId = pendingIncomingItems.first(where: { $0.value.id == id })?.key {
                activeDownloads.removeValue(forKey: packetId)?.cancel()
            }
        }
        updateTransfer(id) { $0.status = .cancelled }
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
            UNUserNotificationCenter.current().add(request())
            return
        }
        Task {
            if let attachment = await ReceivedFilePreview.attachment(for: preview) {
                content.attachments = [attachment]
            }
            try? await UNUserNotificationCenter.current().add(request())
        }
    }
}
