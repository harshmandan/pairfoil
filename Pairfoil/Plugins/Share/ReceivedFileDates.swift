//
//  ReceivedFileDates.swift
//  Pairfoil
//
//  A received file keeps the dates it had on the phone. Without this every
//  photo from a phone looks as if it was taken the moment it arrived, and
//  sorting Downloads by date tells you nothing (KDE bug 503297).
//

import Foundation

nonisolated enum ReceivedFileDates {
    /// The dates a share packet carries, ready for `FileManager.setAttributes`.
    /// Both are milliseconds since 1970. A missing, zero or negative value is
    /// left out: some senders put 0 when they don't know, and a file dated
    /// 1970 is worse than one dated today.
    static func attributes(lastModified: Int64?, creationTime: Int64?) -> [FileAttributeKey: Any] {
        var attributes: [FileAttributeKey: Any] = [:]
        if let modified = date(fromMilliseconds: lastModified) {
            attributes[.modificationDate] = modified
        }
        if let created = date(fromMilliseconds: creationTime) {
            attributes[.creationDate] = created
        } else if let modified = attributes[.modificationDate] as? Date {
            // A file can't have been made after it last changed. Android
            // sends no creation time, so without this a phone photo from
            // 2019 would say it was created today and modified in 2019,
            // and Finder sorts "Date Created" by the former.
            attributes[.creationDate] = modified
        }
        return attributes
    }

    static func attributes(from packet: NetworkPacket) -> [FileAttributeKey: Any] {
        attributes(lastModified: packet.has("lastModified") ? packet.int64(for: "lastModified") : nil,
                   creationTime: packet.has("creationTime") ? packet.int64(for: "creationTime") : nil)
    }

    /// Sets the packet's dates on the saved file. A failure is only logged:
    /// the file itself is safe and the person has it, just with today's date.
    static func apply(from packet: NetworkPacket, to fileURL: URL) {
        let attributes = attributes(from: packet)
        guard !attributes.isEmpty else { return }
        do {
            try FileManager.default.setAttributes(attributes, ofItemAtPath: fileURL.path)
        } catch {
            PairfoilLog("[SharePlugin] Couldn't set the phone's dates on \(fileURL.lastPathComponent): \(error)")
        }
    }

    private static func date(fromMilliseconds value: Int64?) -> Date? {
        guard let value, value > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(value) / 1000)
    }
}
