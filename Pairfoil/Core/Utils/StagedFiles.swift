//
//  StagedFiles.swift
//  Pairfoil
//
//  Copies made so a file being sent outlives whoever handed it over. Nothing
//  says when the last of them has gone out, so old ones are removed later.
//

import Foundation

nonisolated enum StagedFiles {
    /// Long enough for any send still going.
    static let lifetime: TimeInterval = 24 * 3600

    /// Files a shortcut gave to Send File to Phone.
    static let shortcutSends = FileManager.default.temporaryDirectory
        .appendingPathComponent("Shortcut Sends", isDirectory: true)

    /// Removes what was put in `root` longer ago than `lifetime`. Each send
    /// has a folder of its own there.
    static func removeOld(in root: URL, now: Date = .now) {
        let cutoff = now.addingTimeInterval(-lifetime)
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in contents {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if (modified ?? .distantPast) < cutoff { try? FileManager.default.removeItem(at: url) }
        }
    }
}
