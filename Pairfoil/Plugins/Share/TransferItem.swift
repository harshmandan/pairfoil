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
    let totalBytes: Int64
    var transferredBytes: Int64 = 0
    let direction: TransferDirection
    var status: TransferStatus
    var progress = 0.0
    var timestamp = Date()
    var localURL: URL?

    /// The file to preview: a finished transfer's. Not checked on disk:
    /// this is read for every row on every progress tick, and Quick Look
    /// copes with a file that has since been moved.
    var previewableFile: URL? {
        status == .completed ? localURL : nil
    }
}
