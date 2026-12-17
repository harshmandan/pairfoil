//
//  ReceivedFilePreview.swift
//  Pairfoil
//
//  A received photo, video or document shows its picture in the "File
//  Received" banner, and the banner can open it as well as show it in Finder.
//

import AppKit
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers
import UserNotifications

enum ReceivedFilePreview {
    /// How long a banner waits for its picture before showing without it,
    /// as phone notifications do.
    static let wait: Duration = .seconds(1)

    /// The file's thumbnail as a notification attachment, or nil when Quick
    /// Look can't draw one (or not in time). Only a real thumbnail: a
    /// generic file icon adds nothing to the banner.
    static func attachment(for file: URL) async -> UNNotificationAttachment? {
        let thumbnail = await first(within: wait, discarding: { try? FileManager.default.removeItem(at: $0) }) {
            await thumbnailFile(for: file)
        }
        guard let thumbnail else { return nil }
        // The notification centre moves the file into its own store.
        return try? UNNotificationAttachment(identifier: "preview", url: thumbnail, options: nil)
    }

    /// What `work` returns, or nil once `limit` has passed. Not a task
    /// group: that waits for all its tasks, and Quick Look doesn't stop when
    /// its task is cancelled, so a slow file held the banner back for as long
    /// as it took. A result that comes too late goes to `discarding`.
    nonisolated static func first<Value: Sendable>(within limit: Duration, discarding: @escaping @Sendable (Value) -> Void,
                                                   of work: @escaping @Sendable () async -> Value?) async -> Value? {
        let answered = OnceFlag()
        return await withCheckedContinuation { continuation in
            let working = Task.detached {
                let value = await work()
                if answered.take() {
                    continuation.resume(returning: value)
                } else if let value {
                    discarding(value)
                }
            }
            Task.detached {
                try? await Task.sleep(for: limit)
                guard answered.take() else { return }
                continuation.resume(returning: nil)
                working.cancel()
            }
        }
    }

    /// Draws the thumbnail into a temporary PNG, off the main thread.
    @concurrent
    nonisolated private static func thumbnailFile(for file: URL) async -> URL? {
        let request = QLThumbnailGenerator.Request(
            fileAt: file, size: CGSize(width: 360, height: 360), scale: 2, representationTypes: .thumbnail)
        guard let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request),
              !Task.isCancelled else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pairfoil-received-\(UUID().uuidString).png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, representation.cgImage, nil)
        return CGImageDestinationFinalize(destination) ? url : nil
    }

    /// Opens received files in their apps, one call per app so a batch of
    /// photos opens as one Preview window rather than forty.
    @MainActor
    static func open(_ files: [URL]) {
        let byApp = Dictionary(grouping: files) { NSWorkspace.shared.urlForApplication(toOpen: $0) }
        for (app, files) in byApp {
            guard let app else { continue }
            NSWorkspace.shared.open(files, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
