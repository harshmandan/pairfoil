//
//  FolderUpload.swift
//  Pairfoil
//
//  Copies a walked folder into the phone's download folder through its file
//  server (SFTP), keeping the folders inside. See FolderSend.swift for why.
//

import Foundation

/// A send that can be stopped from its row: a folder, or a package while
/// it's being zipped. Whatever is running at the moment registers how to
/// stop it.
nonisolated final class SendJob: @unchecked Sendable {
    // @unchecked: both vars are only touched while holding `lock`.
    private let lock = NSLock()
    private var cancelled = false
    private var handler: (@Sendable () -> Void)?

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        let stop = lock.withLock { () -> (@Sendable () -> Void)? in
            cancelled = true
            defer { handler = nil }
            return handler
        }
        stop?()
    }

    /// What stops the step now running, replacing the last one. Runs at
    /// once if the job was already cancelled, so a cancel that lands
    /// between two steps isn't lost.
    func onCancel(_ stop: @escaping @Sendable () -> Void) {
        let now = lock.withLock { () -> Bool in
            if cancelled { return true }
            handler = stop
            return false
        }
        if now { stop() }
    }
}

nonisolated enum FolderUpload {
    enum Outcome: Sendable {
        /// Everything copied, into this folder on the phone.
        case done(String)
        /// The phone's storage couldn't be reached or has no download
        /// folder. Nothing was copied, so sending another way is safe.
        case unavailable(Error)
        /// Stopped part way: `filesDone` files are on the phone.
        case failed(Error, filesDone: Int)
        case cancelled
    }

    enum Problem: LocalizedError {
        case noDownloadFolder

        var errorDescription: String? {
            String(localized: "The phone doesn't share a Download folder.")
        }
    }

    /// How much to read and hand to the phone at a time.
    static let chunkSize = 1 << 20

    /// Copies `walk` into the phone's download folder, under the folder's
    /// own name, or "name (2)" if the phone has that already. `progress`
    /// gets the files done and the bytes sent so far.
    static func run(_ walk: FolderWalk, over transport: any PhoneFileTransport,
                    progress: @escaping @Sendable (_ files: Int, _ bytes: Int64) -> Void) async -> Outcome {
        let top: String
        do {
            let download = try await downloadFolder(on: transport)
            try Task.checkCancellation()
            let existing = try await transport.list(download).map(\.name)
            let name = PhoneFolderNames.unique(PhoneFolderNames.safe(walk.name), among: existing)
            top = try await transport.makeDirectory(folder: download, name: name).path
        } catch is CancellationError {
            return .cancelled
        } catch {
            return Task.isCancelled ? .cancelled : .unavailable(error)
        }

        var filesDone = 0
        var bytesDone: Int64 = 0
        do {
            for folder in walk.folders {
                try Task.checkCancellation()
                let parent = PhoneFolderNames.path(of: Array(folder.dropLast()), under: top)
                _ = try await transport.makeDirectory(folder: parent, name: PhoneFolderNames.safe(folder.last ?? ""))
            }
            for file in walk.files {
                try Task.checkCancellation()
                let parent = PhoneFolderNames.path(of: Array(file.path.dropLast()), under: top)
                let base = bytesDone, done = filesDone
                try await upload(file, to: parent, over: transport) { sent in progress(done, base + sent) }
                filesDone += 1
                bytesDone += file.size
                progress(filesDone, bytesDone)
            }
        } catch {
            if error is CancellationError || Task.isCancelled { return .cancelled }
            return .failed(error, filesDone: filesDone)
        }
        return .done(top)
    }

    /// The folder KDE Connect saves shared files to: Download, on the first
    /// storage volume that has one. The top of the phone's storage is one
    /// volume's contents, or a folder per volume when it shares several.
    static func downloadFolder(on transport: any PhoneFileTransport) async throws -> String {
        let top = try await transport.list(PhoneFiles.rootPath)
        if let download = PhoneFolderNames.downloadFolder(in: top) { return download.path }
        let folders = top.filter(\.isDirectory)
        // A volume that is the download folder itself, when the phone shares
        // only chosen folders.
        if let volume = folders.first(where: { PhoneFolderNames.isDownloadFolder($0.path) }) { return volume.path }
        // Several volumes: look one level in. Capped, since on one volume
        // without a Download folder these are just its folders.
        for folder in folders.prefix(4) {
            try Task.checkCancellation()
            guard let entries = try? await transport.list(folder.path) else { continue }
            if let download = PhoneFolderNames.downloadFolder(in: entries) { return download.path }
        }
        throw Problem.noDownloadFolder
    }

    /// Sends one file into `folder` on the phone. It's written under a
    /// hidden name and renamed when complete (see PhoneFileWriter), so a
    /// cancel leaves no partial file.
    static func upload(_ file: FolderWalk.File, to folder: String, over transport: any PhoneFileTransport,
                       sent: @Sendable (Int64) -> Void) async throws {
        let name = PhoneFolderNames.safe(file.name)
        let handle = try FileHandle(forReadingFrom: file.source)
        defer { try? handle.close() }
        let writer = try await transport.beginUpload(folder: folder, name: name)
        do {
            var offset: Int64 = 0
            if writer.writesAsItGoes {
                while true {
                    try Task.checkCancellation()
                    guard let data = try handle.read(upToCount: chunkSize), !data.isEmpty else { break }
                    try await writer.write(data, at: offset)
                    offset += Int64(data.count)
                    sent(offset)
                }
            }
            // The size read, not the size walked: a file that changed since
            // is sent as it is now, and the writer checks the phone got all of it.
            let size = writer.writesAsItGoes ? offset : file.size
            _ = try await writer.finish(from: handle.fileDescriptor, size: size, folder: folder, name: name,
                                        modified: file.modified)
        } catch {
            await writer.abort()
            throw error
        }
    }
}
