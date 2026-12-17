//
//  SharePlugin+Folders.swift
//  Pairfoil
//
//  Sending a folder: over the phone's file server when it can be reached,
//  keeping the folder's structure, else as one batch of ordinary shares.
//  See FolderSend.swift for why.
//

import Foundation

extension SharePlugin {
    /// The figures every file's packet in a multi-file send carries.
    nonisolated struct ShareBatch: Equatable, Sendable {
        let numberOfFiles: Int
        let totalPayloadSize: Int64

        /// A folder's files sent one by one are one batch, so the phone shows
        /// "3 of 40" for the lot instead of starting over for each file.
        static func forFolder(_ walk: FolderWalk) -> ShareBatch {
            ShareBatch(numberOfFiles: walk.files.count, totalPayloadSize: walk.totalBytes)
        }
    }

    /// The body of a file's share packet, as KDE Connect desktop sends it,
    /// plus the batch figures it sends for several files at once.
    nonisolated static func fileShareBody(filename: String, created: Date, modified: Date, batch: ShareBatch) -> [String: Any] {
        [
            "filename": filename,
            "creationTime": Int64(created.timeIntervalSince1970 * 1000),
            "lastModified": Int64(modified.timeIntervalSince1970 * 1000),
            "open": false,
            "numberOfFiles": batch.numberOfFiles,
            "totalPayloadSize": batch.totalPayloadSize
        ]
    }

    /// Sends a folder, with one row for all of it. Runs on the send queue
    /// and returns when the folder is done, so sends stay in order, with
    /// what went wrong if it wasn't sent whole.
    nonisolated func sendFolderSynchronously(_ folder: URL, target: SendTarget) -> Error? {
        let rowId = UUID()
        let item = TransferItem(id: rowId, deviceId: target.deviceId, deviceName: target.deviceName,
                                filename: folder.lastPathComponent, totalBytes: 0, direction: .outgoing,
                                status: .transferring, localURL: folder, folder: FolderProgress(), isPreparing: true)
        guard let job = begin(item, target: target) else { return PayloadError.cancelled }
        defer { unregister(rowId) }

        let staging = OutgoingStaging.newFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let walk = Self.prepare(FolderWalk.walk(folder), zippingInto: staging, job: job)
        guard !job.isCancelled else { return cancelled(rowId) }
        guard !walk.files.isEmpty else {
            finish(rowId, .failed(String(localized: "There are no files in it to send.")))
            return nil
        }
        PairfoilLog("[SharePlugin] Sending a folder of \(walk.files.count) file(s), \(walk.totalBytes) bytes, \(walk.skipped.count) left out")
        updateTransfer(rowId) {
            $0.totalBytes = walk.totalBytes
            $0.folder?.filesTotal = walk.files.count
            $0.folder?.filesSkipped = walk.skipped.count
        }

        // A phone that has gone has no storage to reach either.
        guard liveConnection(of: target, job: job) != nil else {
            if job.isCancelled { return cancelled(rowId) }
            let error = SendProblem.phoneGone(name: target.deviceName)
            finish(rowId, .failed(error.localizedDescription))
            return error
        }
        if let storage = target.phoneStorage() {
            switch uploadOverSFTP(walk, storage: storage, rowId: rowId, job: job) {
            case .done(let path):
                PairfoilLog("[SharePlugin] Folder copied to the phone's storage")
                updateTransfer(rowId) {
                    $0.folder?.route = .phoneFolder(path)
                    $0.folder?.filesDone = walk.files.count
                }
                finish(rowId, .completed)
                return nil
            case .cancelled:
                return cancelled(rowId)
            case .failed(let error, let filesDone):
                PairfoilLog("[SharePlugin] Folder copy stopped after \(filesDone) file(s): \(error)")
                finish(rowId, .failed(String(localized: "\(filesDone) of \(walk.files.count) files were copied. \(error.localizedDescription)")))
                return error
            case .unavailable(let error):
                // Nothing reached the phone, so sending the files another way
                // can't leave two copies.
                PairfoilLog("[SharePlugin] Phone storage unavailable for a folder (\(error)); sending its files one by one")
            }
        }
        guard !job.isCancelled else { return cancelled(rowId) }
        return sendFlat(walk, rowId: rowId, job: job, target: target)
    }

    /// Ends a folder's row.
    nonisolated private func finish(_ rowId: UUID, _ status: TransferStatus) {
        updateTransfer(rowId) {
            if status == .completed { $0.complete(bytes: $0.totalBytes) } else { $0.end(status) }
        }
    }

    nonisolated private func cancelled(_ rowId: UUID) -> Error {
        finish(rowId, .cancelled)
        return PayloadError.cancelled
    }

    /// Zips the packages in a walked folder, each to be sent as one file in
    /// its place. One that can't be zipped is left out, like a broken link.
    nonisolated static func prepare(_ walk: FolderWalk, zippingInto staging: URL, job: SendJob) -> FolderWalk {
        var prepared = walk
        prepared.files = []
        for var file in walk.files {
            guard file.isPackage else {
                prepared.files.append(file)
                continue
            }
            guard !job.isCancelled else { break }
            do {
                // A folder each: two packages of the same name in different
                // folders would otherwise make the same zip.
                let zip = try PackageZip.zip(file.source, into: staging.appendingPathComponent(UUID().uuidString, isDirectory: true)) { process in
                    job.onCancel { if process.isRunning { process.terminate() } }
                }
                file.source = zip
                file.path[file.path.count - 1] = zip.lastPathComponent
                file.size = (try? FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? NSNumber)?.int64Value ?? 0
                prepared.files.append(file)
            } catch {
                prepared.skipped.append(file.path)
            }
        }
        return prepared
    }

    /// Copies the folder over SFTP, waiting for it on the send queue.
    nonisolated private func uploadOverSFTP(_ walk: FolderWalk, storage: any PhoneFileTransport, rowId: UUID,
                                            job: SendJob) -> FolderUpload.Outcome {
        let total = walk.totalBytes
        let semaphore = DispatchSemaphore(value: 0)
        // Safe unsynchronised: the task writes it once, before it signals
        // the semaphore, and it is read only after the wait below.
        nonisolated(unsafe) var outcome: FolderUpload.Outcome = .cancelled
        let task = Task.detached { [weak self] in
            let result = await FolderUpload.run(walk, over: storage) { [weak self] files, bytes in
                self?.updateTransfer(rowId) {
                    $0.isPreparing = false
                    $0.folder?.filesDone = files
                    $0.transferredBytes = bytes
                    $0.progress = total > 0 ? min(Double(bytes) / Double(total), 1) : 0
                }
            }
            await storage.close()
            outcome = result
            semaphore.signal()
        }
        job.onCancel { task.cancel() }
        semaphore.wait()
        return outcome
    }

    /// Sends the folder's files as ordinary shares in one batch. The phone
    /// saves each in its download folder, so they land side by side; the
    /// row and a notification say the folders weren't kept.
    nonisolated private func sendFlat(_ walk: FolderWalk, rowId: UUID, job: SendJob, target: SendTarget) -> Error? {
        // Read up front: a file that can't be read must not be counted in
        // the batch, or the phone waits for a file that never comes.
        var files: [(file: FolderWalk.File, attributes: [FileAttributeKey: Any])] = []
        var skipped = walk.skipped.count
        for file in walk.files {
            if let attributes = try? FileManager.default.attributesOfItem(atPath: file.source.path) {
                files.append((file, attributes))
            } else {
                skipped += 1
            }
        }
        var flat = walk
        flat.files = files.map(\.file)
        let batch = ShareBatch.forFolder(flat)
        let name = walk.name, count = files.count, left = skipped
        updateTransfer(rowId) {
            $0.isPreparing = false
            $0.folder?.route = .flat
            $0.folder?.filesTotal = count
            $0.folder?.filesSkipped = left
            $0.totalBytes = batch.totalPayloadSize
        }
        DispatchQueue.main.async {
            guard !job.isCancelled else { return }
            self.notify(title: String(localized: "Sending \(name) without its folders"),
                        body: String(localized: "\(target.deviceName)'s file server can't be reached, so its \(count) files arrive side by side in the phone's download folder. To keep the folders, turn on Filesystem expose in KDE Connect on the phone."),
                        userInfo: ["deviceId": target.deviceId])
        }

        var bytesDone: Int64 = 0
        for (index, entry) in files.enumerated() {
            guard !job.isCancelled else { return cancelled(rowId) }
            let size = entry.file.size, base = bytesDone, total = batch.totalPayloadSize
            let result = uploadAnnouncingAgain(file: entry.file.source, name: entry.file.name, attributes: entry.attributes,
                                               batch: batch, job: job, target: target) { [weak self] fraction in
                let bytes = base + Int64(Double(size) * fraction)
                self?.updateTransfer(rowId) {
                    $0.transferredBytes = bytes
                    $0.progress = total > 0 ? min(Double(bytes) / Double(total), 1) : 0
                }
            }
            if case .failure(let error) = result {
                if job.isCancelled { return cancelled(rowId) }
                // The phone gives up on the rest of a batch when one file of
                // it fails, so carrying on would send files it drops.
                PairfoilLog("[SharePlugin] Folder send stopped after \(index) file(s): \(error)")
                finish(rowId, .failed(String(localized: "\(index) of \(count) files were sent. \(error.localizedDescription)")))
                return error
            }
            bytesDone += size
            updateTransfer(rowId) { $0.folder?.filesDone = index + 1 }
        }
        finish(rowId, .completed)
        return nil
    }
}
