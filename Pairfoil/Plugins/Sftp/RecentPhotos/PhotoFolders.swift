//
//  PhotoFolders.swift
//  Pairfoil
//
//  Which of the phone's folders Photos reads, chosen per phone since every
//  maker files photos differently, and the folders offered to choose from.
//  Folders are kept relative to a storage volume ("DCIM/Camera"), so the
//  same choice covers internal storage and an SD card.
//

import Foundation

nonisolated struct PhotoFolderChoice: Equatable, Sendable {
    static let camera = "DCIM/Camera"
    /// Stands for both places Android keeps screenshots: Pixels and newer
    /// phones use Pictures/Screenshots, Samsung and older ones
    /// DCIM/Screenshots. One entry, since someone choosing "Screenshots"
    /// means whichever their phone uses.
    static let screenshots = "Pictures/Screenshots"
    static let screenshotPaths = ["Pictures/Screenshots", "DCIM/Screenshots"]
    /// What a phone starts with: the camera and screenshots. Messaging apps
    /// and downloads hold other people's pictures, so they're added only
    /// by choice.
    static let defaultFolders = [camera, screenshots]

    /// Relative paths, in the order chosen.
    private(set) var folders: [String] = []

    init(folders: [String] = defaultFolders) {
        for folder in folders { add(folder) }
    }

    /// The form a folder is kept in: no stray slashes, and either
    /// screenshot path as the one Screenshots entry.
    static func normalize(_ relative: String) -> String {
        let trimmed = relative.split(separator: "/").filter { !$0.isEmpty && $0 != "." }.joined(separator: "/")
        if screenshotPaths.contains(where: { same($0, trimmed) }) { return screenshots }
        return trimmed
    }

    /// Android's storage is case-insensitive.
    static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

    func contains(_ relative: String) -> Bool {
        let folder = Self.normalize(relative)
        return folders.contains { Self.same($0, folder) }
    }

    mutating func add(_ relative: String) {
        let folder = Self.normalize(relative)
        guard !folder.isEmpty, !contains(folder) else { return }
        folders.append(folder)
    }

    mutating func remove(_ relative: String) {
        let folder = Self.normalize(relative)
        folders.removeAll { Self.same($0, folder) }
    }

    mutating func set(_ relative: String, chosen: Bool) {
        if chosen { add(relative) } else { remove(relative) }
    }

    /// The paths on a volume that a chosen folder stands for.
    static func paths(for folder: String) -> [String] {
        same(folder, screenshots) ? screenshotPaths : [folder]
    }

    /// The absolute folders a chosen folder stands for on these volumes. A
    /// volume can be a folder the user picked on the phone (KDE Connect on
    /// older Android shares chosen folders, such as DCIM itself), so a
    /// folder is also looked for under a volume named as its first part.
    static func absolute(_ folder: String, roots: [String]) -> [String] {
        var result: [String] = []
        for root in roots {
            let last = (root as NSString).lastPathComponent
            for path in paths(for: folder) {
                var parts = path.split(separator: "/").map(String.init)
                result.append(joinPath(root, parts.joined(separator: "/")))
                if parts.count > 1, same(parts[0], last) {
                    parts.removeFirst()
                    result.append(joinPath(root, parts.joined(separator: "/")))
                }
            }
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }

    /// The path of `absolute` relative to whichever volume holds it, nil
    /// if none does or it's a volume itself.
    static func relative(_ absolute: String, roots: [String]) -> String? {
        for root in roots.sorted(by: { $0.count > $1.count }) {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if absolute.hasPrefix(prefix) {
                let rest = String(absolute.dropFirst(prefix.count))
                return rest.isEmpty ? nil : normalize(rest)
            }
        }
        return nil
    }

    /// How a folder is named on screen: Camera and Screenshots in the
    /// Mac's language, others by the phone's own folder name.
    static func displayName(_ folder: String) -> String {
        if same(folder, camera) { return String(localized: "Camera") }
        if same(folder, screenshots) { return String(localized: "Screenshots") }
        return (folder as NSString).lastPathComponent
    }

    // MARK: - Stored per phone

    /// Named after the device, so unpairing removes it with the device's
    /// other defaults (`PairfoilService.removeStoredDefaults`).
    static func key(for deviceId: String) -> String { "pairfoil_photos_folders_\(deviceId)" }

    static func load(for deviceId: String, from defaults: UserDefaults) -> PhotoFolderChoice {
        guard let stored = defaults.array(forKey: key(for: deviceId)) as? [String] else { return PhotoFolderChoice() }
        return PhotoFolderChoice(folders: stored)
    }

    func save(for deviceId: String, in defaults: UserDefaults) {
        defaults.set(folders, forKey: Self.key(for: deviceId))
    }
}

/// One folder of the gallery's album list, or All.
nonisolated struct PhotoAlbum: Identifiable, Hashable, Sendable {
    /// The chosen folder it shows; empty for All.
    let id: String
    let name: String

    var isAll: Bool { id.isEmpty }

    static let all = PhotoAlbum(id: "", name: String(localized: "All Photos"))

    /// All, then each chosen folder. Two folders of one name (an "Edited"
    /// in DCIM and in Pictures) say where they are.
    static func albums(for choice: PhotoFolderChoice) -> [PhotoAlbum] {
        let names = choice.folders.map(PhotoFolderChoice.displayName)
        let repeated = Set(Dictionary(grouping: names.map { $0.lowercased() }, by: { $0 }).filter { $0.value.count > 1 }.keys)
        return [all] + zip(choice.folders, names).map { folder, name in
            guard repeated.contains(name.lowercased()) else { return PhotoAlbum(id: folder, name: name) }
            let parent = (folder as NSString).deletingLastPathComponent
            return PhotoAlbum(id: folder, name: parent.isEmpty ? name : "\(name) (\(parent))")
        }
    }
}

/// The folders offered when choosing: what's under DCIM, Pictures and
/// Movies on the phone, and a few well-known places outside them.
nonisolated enum PhotoFolderDiscovery {
    /// Where Android apps keep pictures in folders of their own.
    static let containers = ["DCIM", "Pictures", "Movies"]
    /// Places that hold pictures but sit outside those, offered only if
    /// the phone has them. WhatsApp moved under Android/media in 2021;
    /// older phones still have the top-level folder.
    static let knownFolders = [
        "Download",
        "Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Images",
        "Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Video",
        "WhatsApp/Media/WhatsApp Images",
        "WhatsApp/Media/WhatsApp Video",
    ]

    /// The containers to list on these volumes, absolute, with the relative
    /// path each stands for. A volume that is DCIM or Pictures itself (an
    /// older phone's shared folder) is listed as that container.
    static func containerFolders(roots: [String]) -> [(absolute: String, relative: String)] {
        var result: [(String, String)] = []
        for root in roots {
            let last = (root as NSString).lastPathComponent
            for container in containers {
                result.append((joinPath(root, container), container))
                if PhotoFolderChoice.same(last, container) { result.append((root, container)) }
            }
        }
        return result
    }

    /// The folders found: each visible subfolder of a container, the
    /// container itself if photos sit in it directly, and the known
    /// folders the phone has. Camera and Screenshots first, then by name.
    /// `subfolders` holds each listed container's folder names; `withMedia`
    /// the containers with photos of their own.
    static func found(containers: [(absolute: String, relative: String)], subfolders: [String: [String]],
                      withMedia: Set<String>, knownPresent: [String]) -> [String] {
        var choice = PhotoFolderChoice(folders: [])
        for container in containers {
            if withMedia.contains(container.absolute) { choice.add(container.relative) }
            for name in subfolders[container.absolute] ?? [] where !name.hasPrefix(".") {
                choice.add(joinPath(container.relative, name))
            }
        }
        for folder in knownPresent { choice.add(folder) }
        let first = PhotoFolderChoice.defaultFolders
        return choice.folders.sorted { a, b in
            let ra = first.firstIndex { PhotoFolderChoice.same($0, a) } ?? first.count
            let rb = first.firstIndex { PhotoFolderChoice.same($0, b) } ?? first.count
            if ra != rb { return ra < rb }
            return PhotoFolderChoice.displayName(a).localizedStandardCompare(PhotoFolderChoice.displayName(b)) == .orderedAscending
        }
    }
}
