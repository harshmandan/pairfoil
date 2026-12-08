//
//  DownloadFolder.swift
//  Pairfoil
//
//  Where files from phones are saved: Downloads unless the person chose a
//  folder in Settings › Files. One folder for the whole Mac, as in KDE
//  Connect; a per-phone choice would be one more thing to set per pairing
//  for little gain.
//

import AppKit
import UserNotifications

@MainActor
@Observable
final class DownloadFolder {
    static let shared = DownloadFolder()

    /// A bookmark rather than a path, so a chosen folder that's renamed or
    /// moved is still found.
    nonisolated static let bookmarkKey = "receivedFilesFolderBookmark"
    /// The path as chosen, to name the folder when the bookmark no longer
    /// resolves (its drive is ejected, say).
    nonisolated static let pathKey = "receivedFilesFolderPath"

    @ObservationIgnored private let defaults: UserDefaults
    /// The folder chosen in Settings; nil means Downloads.
    private(set) var chosen: URL?
    /// The chosen folder, when it couldn't be used the last time it was
    /// looked at and files went to Downloads instead.
    private(set) var unavailable: URL?
    /// Folders already told about in a notification this run, so a missing
    /// folder doesn't post a banner for every file.
    @ObservationIgnored private var announcedUnavailable: Set<URL> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        chosen = Self.loadChosen(from: defaults)
        unavailable = Self.resolve(chosen: chosen, downloads: .downloadsDirectory).unavailable
    }

    var downloads: URL { .downloadsDirectory }

    /// Where the next file goes. Checked afresh each time, since the folder
    /// can be renamed, disappear or come back at any moment. Not for a view
    /// body: it updates the state views read.
    @discardableResult
    func refresh() -> URL {
        let saved = Self.loadChosen(from: defaults)
        if chosen != saved { chosen = saved }
        let resolution = Self.resolve(chosen: saved, downloads: downloads)
        if unavailable != resolution.unavailable { unavailable = resolution.unavailable }
        return resolution.folder
    }

    /// Where files go, as last checked; for views.
    var folder: URL { unavailable == nil ? (chosen ?? downloads) : downloads }

    /// The name of the folder files go to, as Finder shows it.
    var displayName: String {
        FileManager.default.displayName(atPath: folder.path)
    }

    /// Where a received file is to be saved. If the chosen folder is gone,
    /// that's Downloads, and a notification says so once per folder per run.
    func folderForReceivedFile() -> URL {
        let folder = refresh()
        if let missing = unavailable, !announcedUnavailable.contains(missing) {
            announcedUnavailable.insert(missing)
            PairfoilLog("[DownloadFolder] \(missing.path) isn't available; saving to Downloads")
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Saving to Downloads")
            content.body = String(localized: "The folder \(missing.lastPathComponent) can't be found, so received files go to Downloads. You can choose another folder in Settings › Files.")
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
        return folder
    }

    func choose(_ url: URL) {
        let folder = url.standardizedFileURL
        if folder == downloads.standardizedFileURL {
            useDownloads()
            return
        }
        defaults.set(try? folder.bookmarkData(), forKey: Self.bookmarkKey)
        defaults.set(folder.path, forKey: Self.pathKey)
        announcedUnavailable.remove(folder)
        refresh()
    }

    func useDownloads() {
        defaults.removeObject(forKey: Self.bookmarkKey)
        defaults.removeObject(forKey: Self.pathKey)
        chosen = nil
        unavailable = nil
    }

    /// Opens the folder files are going to now.
    func showInFinder() {
        NSWorkspace.shared.open(refresh())
    }

    /// Asks for a folder; cancelling keeps the one there is.
    func chooseWithPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = refresh()
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose where to save files from your phones")
        if panel.runModal() == .OK, let url = panel.url { choose(url) }
    }

    // MARK: - Resolving

    nonisolated struct Resolution: Equatable, Sendable {
        /// Where files go.
        let folder: URL
        /// The chosen folder, when it couldn't be used.
        let unavailable: URL?
    }

    /// The chosen folder if files can be saved in it, else Downloads.
    /// A folder in the Trash counts as gone: the bookmark follows it there,
    /// and files saved into the Trash are lost when it's emptied.
    nonisolated static func resolve(chosen: URL?, downloads: URL, fileManager: FileManager = .default) -> Resolution {
        guard let chosen else { return Resolution(folder: downloads, unavailable: nil) }
        var isDirectory: ObjCBool = false
        let usable = fileManager.fileExists(atPath: chosen.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
            && fileManager.isWritableFile(atPath: chosen.path)
            && !isInTrash(chosen)
        return usable ? Resolution(folder: chosen, unavailable: nil) : Resolution(folder: downloads, unavailable: chosen)
    }

    nonisolated static func isInTrash(_ url: URL) -> Bool {
        url.standardizedFileURL.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    /// The saved folder: where its bookmark leads now, or the saved path
    /// when the bookmark can't be resolved.
    nonisolated static func loadChosen(from defaults: UserDefaults) -> URL? {
        if let bookmark = defaults.data(forKey: bookmarkKey) {
            var isStale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &isStale) {
                return url.standardizedFileURL
            }
        }
        return defaults.string(forKey: pathKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
}
