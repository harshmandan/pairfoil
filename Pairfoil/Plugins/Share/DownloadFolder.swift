//
//  DownloadFolder.swift
//  Pairfoil
//
//  Where files from phones are saved: Downloads unless the person chose a
//  folder in Settings › Files. A phone can have its own folder instead, and
//  can save into a folder named after it, as KDE Connect's per-device
//  "incoming_path" with "%1" does (Settings › Devices › the phone › Share).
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
    @ObservationIgnored private let trustStore: TrustStore
    /// The folder chosen in Settings; nil means Downloads.
    private(set) var chosen: URL?
    /// The chosen folder, when it couldn't be used the last time it was
    /// looked at and files went to Downloads instead.
    private(set) var unavailable: URL?
    /// Folders already told about in a notification this run, so a missing
    /// folder doesn't post a banner for every file.
    @ObservationIgnored private var announcedUnavailable: Set<URL> = []

    /// Tests pass their own stores.
    init(defaults: UserDefaults = .standard, trustStore: TrustStore = .shared) {
        self.defaults = defaults
        self.trustStore = trustStore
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

    // MARK: - Per phone

    /// A phone's own folder, named after it so unpairing removes it.
    nonisolated static func bookmarkKey(for deviceId: String) -> String { "pairfoil_received_folder_bookmark_\(deviceId)" }
    nonisolated static func pathKey(for deviceId: String) -> String { "pairfoil_received_folder_path_\(deviceId)" }

    /// The folder chosen for one phone, nil when it uses the folder for all.
    func chosen(for deviceId: String) -> URL? {
        Self.loadChosen(from: defaults, bookmarkKey: Self.bookmarkKey(for: deviceId), pathKey: Self.pathKey(for: deviceId))
    }

    func choose(_ url: URL, for deviceId: String) {
        let folder = url.standardizedFileURL
        defaults.set(try? folder.bookmarkData(), forKey: Self.bookmarkKey(for: deviceId))
        defaults.set(folder.path, forKey: Self.pathKey(for: deviceId))
        changes += 1
    }

    /// The phone goes back to the folder for all phones.
    func useSharedFolder(for deviceId: String) {
        defaults.removeObject(forKey: Self.bookmarkKey(for: deviceId))
        defaults.removeObject(forKey: Self.pathKey(for: deviceId))
        changes += 1
    }

    /// Bumped when a phone's folder changes, so views showing it redraw.
    private(set) var changes = 0

    /// Asks for a phone's folder; cancelling keeps the one there is.
    func chooseWithPanel(for deviceId: String, deviceName: String) {
        let message = String(localized: "Choose where to save files from \(deviceName)")
        if let url = Self.askForFolder(message: message, startingAt: chosen(for: deviceId) ?? refresh()) { choose(url, for: deviceId) }
    }

    private static func askForFolder(message: String, startingAt folder: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.prompt = String(localized: "Choose")
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Where this phone's files go now: its own folder if it has one that
    /// can be used, else the folder for all phones (or Downloads), and
    /// inside that a folder named after the phone when it's set to.
    /// `unavailable` is the chosen folder that's being done without.
    ///
    /// Only looks: nothing is made, announced or remembered, so a view can
    /// ask, and redraws when a choice changes. A folder named after the phone
    /// may not exist until its first file arrives; `showInFinder(for:)`
    /// copes with that.
    func destination(for deviceId: String, deviceName: String) -> Resolution {
        // Read so that a view asking is redrawn when either is changed.
        _ = (changes, chosen)
        let base = baseFolder(for: deviceId)
        let isNamed = trustStore.pairedDevice(for: deviceId)?.savesInDeviceFolder ?? false
        return Resolution(folder: Self.receivedFolder(base: base.folder, deviceName: isNamed ? deviceName : nil),
                          unavailable: base.unavailable)
    }

    /// `destination`, before any folder named after the phone.
    private func baseFolder(for deviceId: String) -> Resolution {
        let shared = Self.resolve(chosen: Self.loadChosen(from: defaults), downloads: downloads)
        guard let own = chosen(for: deviceId) else { return shared }
        return Self.resolve(chosen: own, downloads: shared.folder)
    }

    /// Opens the folder this phone's files go to, or the one it will be
    /// made in.
    func showInFinder(for deviceId: String, deviceName: String) {
        let folder = destination(for: deviceId, deviceName: deviceName).folder
        let exists = FileManager.default.fileExists(atPath: folder.path)
        NSWorkspace.shared.open(exists ? folder : folder.deletingLastPathComponent())
    }

    /// `destination`, ready for a file: a folder named after the phone is
    /// made, and a missing folder for all phones is told about.
    func folderForReceivedFile(deviceId: String, deviceName: String) -> URL {
        let base = baseFolder(for: deviceId)
        // Only when it's the one that would have been used.
        if base.unavailable != nil || chosen(for: deviceId) == nil { _ = folderForReceivedFile() }
        let folder = destination(for: deviceId, deviceName: deviceName).folder
        guard folder != base.folder else { return folder }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        } catch {
            PairfoilLog("[DownloadFolder] Couldn't make the phone's folder; saving beside it: \(error.localizedDescription)")
            return base.folder
        }
    }

    /// `base`, or the folder named after the device inside it.
    nonisolated static func receivedFolder(base: URL, deviceName: String?) -> URL {
        guard let deviceName else { return base }
        // A slash or colon in a phone's name mustn't pick another folder.
        let name = deviceName.map { $0 == "/" || $0 == ":" || $0 == "\\" ? "-" : $0 }
        return base.appendingPathComponent(SafeFilename.sanitize(String(name), fallback: "Phone"), isDirectory: true)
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
        let message = String(localized: "Choose where to save files from your phones")
        if let url = Self.askForFolder(message: message, startingAt: refresh()) { choose(url) }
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
    nonisolated static func loadChosen(from defaults: UserDefaults, bookmarkKey: String = bookmarkKey,
                                       pathKey: String = pathKey) -> URL? {
        if let bookmark = defaults.data(forKey: bookmarkKey) {
            var isStale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &isStale) {
                return url.standardizedFileURL
            }
        }
        return defaults.string(forKey: pathKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
}
