//
//  TransferItem.swift
//  Pairfoil
//

import Foundation

nonisolated enum TransferDirection: Sendable {
    case incoming
    case outgoing
}

nonisolated enum TransferStatus: Equatable, Sendable {
    case transferring
    case completed
    case failed(String)
    case cancelled
}

nonisolated struct TransferItem: Identifiable, Equatable, Sendable {
    var id = UUID()
    let deviceId: String
    let deviceName: String
    let filename: String
    /// Not known for a folder or a package until it has been walked or zipped.
    var totalBytes: Int64
    var transferredBytes: Int64 = 0
    let direction: TransferDirection
    var status: TransferStatus
    var progress = 0.0
    var timestamp = Date()
    var localURL: URL?
    /// Set for a folder sent as a whole: one row for all its files.
    var folder: FolderProgress?
    /// Walking a folder, zipping a package, or reaching the phone's
    /// storage: nothing is moving yet.
    var isPreparing = false

    /// The file to preview: a finished transfer's. Not checked on disk:
    /// this is read for every row on every progress tick, and Quick Look
    /// copes with a file that has since been moved.
    var previewableFile: URL? {
        status == .completed && folder == nil ? localURL : nil
    }
}

/// How far a folder send has got, beyond the bytes every row shows.
nonisolated struct FolderProgress: Equatable, Sendable {
    enum Route: Equatable, Sendable {
        /// Copied over SFTP into this folder on the phone, structure kept.
        case phoneFolder(String)
        /// Sent as separate shares: the files land side by side.
        case flat
    }

    var filesDone = 0
    var filesTotal = 0
    /// Nil until it's known.
    var route: Route?
    /// Files left out (loops, broken links) or that failed.
    var filesSkipped = 0
}
