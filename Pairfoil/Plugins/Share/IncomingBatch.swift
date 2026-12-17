//
//  IncomingBatch.swift
//  Pairfoil
//
//  Several files the phone shares in one go. The phone announces them one
//  at a time, each packet carrying the whole batch's file count and size
//  ("numberOfFiles", "totalPayloadSize"), so the person can see how far
//  the whole lot has got and not only the file on the wire.
//

import Foundation

nonisolated struct IncomingBatch: Equatable, Sendable {
    let id = UUID()
    /// Files in the batch, as the phone last said. It can grow mid-batch:
    /// sharing more while a share is running sends a share.request.update.
    private(set) var numberOfFiles: Int
    /// Bytes in the whole batch, as the phone last said.
    private(set) var totalPayloadSize: Int64
    /// Bytes received so far of each file announced, by transfer.
    private var received: [UUID: Int64] = [:]
    /// Files that have finished, saved or not.
    private var finished: Set<UUID> = []
    /// Where the saved ones went, in the order they arrived.
    private(set) var savedFiles: [URL] = []

    init(numberOfFiles: Int, totalPayloadSize: Int64) {
        self.numberOfFiles = max(numberOfFiles, 1)
        self.totalPayloadSize = max(totalPayloadSize, 0)
    }

    /// The batch a share packet describes, or nil for a single file, which
    /// needs nothing beyond its own row.
    static func announced(numberOfFiles: Int?, totalPayloadSize: Int64?) -> IncomingBatch? {
        guard let numberOfFiles, numberOfFiles > 1 else { return nil }
        return IncomingBatch(numberOfFiles: numberOfFiles, totalPayloadSize: totalPayloadSize ?? 0)
    }

    /// Whether another file belongs to this batch rather than starting one.
    var isOpen: Bool { finished.count < numberOfFiles }

    /// Whether a file announced so far is still on its way.
    var hasFileInProgress: Bool { received.count > finished.count }

    /// The file being received is the one after those already done.
    var currentFile: Int { min(finishedFiles + 1, numberOfFiles) }
    var finishedFiles: Int { finished.count }
    var receivedBytes: Int64 { received.values.reduce(0, +) }

    /// 0 to 1 by bytes, which is what the wait depends on; by count a batch
    /// of one video and nine photos would jump to 90% in seconds.
    var fraction: Double {
        guard totalPayloadSize > 0 else { return Double(finishedFiles) / Double(numberOfFiles) }
        return min(Double(receivedBytes) / Double(totalPayloadSize), 1)
    }

    /// The phone's newer figures, from a later file's packet or an update.
    /// Never shrinks below what has already arrived.
    mutating func update(numberOfFiles: Int?, totalPayloadSize: Int64?) {
        if let numberOfFiles { self.numberOfFiles = max(numberOfFiles, finished.count, 1) }
        if let totalPayloadSize { self.totalPayloadSize = max(totalPayloadSize, receivedBytes) }
    }

    mutating func add(_ transfer: UUID) {
        if received[transfer] == nil { received[transfer] = 0 }
    }

    mutating func progress(_ transfer: UUID, bytes: Int64) {
        guard received[transfer] != nil else { return }
        received[transfer] = max(bytes, 0)
    }

    /// A file finished: saved to `url`, or failed or cancelled when nil.
    mutating func finish(_ transfer: UUID, bytes: Int64, savedTo url: URL?) {
        guard received[transfer] != nil, !finished.contains(transfer) else { return }
        received[transfer] = max(bytes, 0)
        finished.insert(transfer)
        if let url { savedFiles.append(url) }
    }

    /// "3 of 10, 40 MB of 120 MB" while it runs.
    var summary: String {
        let done = receivedBytes.formatted(.byteCount(style: .file))
        let total = totalPayloadSize.formatted(.byteCount(style: .file))
        return String(localized: "\(currentFile) of \(numberOfFiles), \(done) of \(total)",
                      comment: "Progress of several files received together: file number, file count, bytes received, total bytes")
    }
}

extension IncomingBatch {
    func contains(_ transfer: UUID) -> Bool { received[transfer] != nil }

    /// The same for every update of one batch, so each replaces the last.
    var notificationIdentifier: String { "PairfoilIncomingBatch-\(id.uuidString)" }
}
