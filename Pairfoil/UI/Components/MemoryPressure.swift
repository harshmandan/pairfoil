//
//  MemoryPressure.swift
//  Pairfoil
//
//  When macOS says memory is short, the decoded pictures go: they're all
//  copies of something on disk or in the model, decoded again when drawn.
//

import Foundation

enum MemoryPressure {
    /// Kept for the app's life; nil until `start`.
    @MainActor private static var source: DispatchSourceMemoryPressure?

    @MainActor static func start() {
        guard source == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                ImageCache.removeAll()
                ThumbnailImages.removeAll()
            }
        }
        source.resume()
        self.source = source
    }
}

/// Pictures written for banners (a caller's photo, a received file's
/// thumbnail) normally move into Notification Center's store. One left
/// behind by a banner that failed or a crash is removed at the next launch.
enum TemporaryFiles {
    static func sweep() {
        DispatchQueue.global(qos: .utility).async {
            let fileManager = FileManager.default
            let folder = fileManager.temporaryDirectory
            let hourAgo = Date().addingTimeInterval(-3600)
            guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return }
            for name in names where name.hasPrefix("pairfoil-") || name == "PairfoilADBReads" {
                let url = folder.appendingPathComponent(name)
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, modified < hourAgo { try? fileManager.removeItem(at: url) }
            }
        }
    }
}
