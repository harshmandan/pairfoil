//
//  OutgoingStaging.swift
//  Pairfoil
//
//  Copies made only to be sent: what the Share menu hands over as data, files
//  from a shortcut, and zips of packages. Each send deletes its own where it
//  can; what else is left is cleared here once it's a day old.
//

import Foundation

nonisolated enum OutgoingStaging {
    static var root: URL {
        URL.cachesDirectory.appendingPathComponent("PairfoilOutgoing", isDirectory: true)
    }

    /// Files a shortcut gave to Send File to Phone.
    static var shortcutSends: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Shortcut Sends", isDirectory: true)
    }

    /// Long enough for any send to have finished with its copy.
    static let maximumAge: TimeInterval = 24 * 3600

    /// A folder of its own for one copy; the caller makes it.
    static func newFolder(in root: URL = root) -> URL {
        root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    static func removeOld(in root: URL = root, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-maximumAge)
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for url in contents {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < cutoff { try? FileManager.default.removeItem(at: url) }
        }
    }
}
