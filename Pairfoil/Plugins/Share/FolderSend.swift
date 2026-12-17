//
//  FolderSend.swift
//  Pairfoil
//
//  Sending a folder to the phone. KDE Connect's share packet carries one
//  file, and KDE Connect desktop has no folder support at all (its
//  shareUrl opens the path as a QFile, which fails for a folder). The phone
//  saves every shared file flat in its download folder.
//
//  So a folder goes over the phone's SFTP server when it's available,
//  which keeps its structure: the tree is copied into the phone's Download
//  folder. Otherwise its files go one by one as ordinary shares, in one
//  batch, and land side by side. A package (an app, a Pages document) is
//  one document to the person, so it's zipped and sent as one file.
//
//  This file holds the parts that don't touch the network: walking the
//  folder, naming things on the phone, zipping.
//

import Foundation

// MARK: - Walking the folder

nonisolated struct FolderWalk: Equatable, Sendable {
    /// A file to send, at its place in the folder.
    struct File: Equatable, Sendable {
        /// What to read: the file itself, or a symlink's target.
        var source: URL
        /// Folder names from the top folder down, then the file's name.
        /// Always the names as they are in the folder, a symlink's own name
        /// rather than its target's, as for a single dropped file.
        var path: [String]
        var size: Int64
        var modified: Date?
        /// A package inside the folder: zipped before sending, and `source`
        /// then points at the zip.
        var isPackage = false

        var name: String { path.last ?? "" }
    }

    /// The folder's own name, which becomes the top folder on the phone.
    var name: String
    var files: [File] = []
    /// Every folder inside, as paths from the top, parents first, so they
    /// can be made in order. Empty ones are kept: they're part of the tree.
    var folders: [[String]] = []
    /// What was left out because it can't be sent: links to folders that
    /// would loop, broken links, sockets. Hidden files aren't counted; they
    /// are left out on purpose, as Finder hides them.
    var skipped: [[String]] = []

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    /// Walks `root`, following symlinks as a single dropped file does: a
    /// link sends its target. A link to a folder is followed too, unless
    /// that folder is one the walk is already inside, which would never
    /// end. Hidden files and folders (".DS_Store", ".git") are skipped.
    /// Packages inside are listed as one file each, to be zipped.
    static func walk(_ root: URL, fileManager: FileManager = .default) -> FolderWalk {
        var walk = FolderWalk(name: root.lastPathComponent)
        let top = root.resolvingSymlinksInPath()
        visit(top, at: [], ancestors: [top.standardizedFileURL.path], into: &walk, fileManager: fileManager)
        return walk
    }

    private static let keys: [URLResourceKey] = [.isHiddenKey]

    private static func visit(_ folder: URL, at path: [String], ancestors: Set<String>,
                              into walk: inout FolderWalk, fileManager: FileManager) {
        guard let children = try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: []) else {
            if !path.isEmpty { walk.skipped.append(path) }
            return
        }
        // Sorted, so the files go in the order Finder lists them and a
        // second send of the same folder goes the same way.
        let sorted = children.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        for child in sorted {
            let name = child.lastPathComponent
            if isHidden(child) { continue }
            let childPath = path + [name]
            let target = child.resolvingSymlinksInPath()
            guard let attributes = try? fileManager.attributesOfItem(atPath: target.path),
                  let type = attributes[.type] as? FileAttributeType else {
                walk.skipped.append(childPath)
                continue
            }
            let modified = attributes[.modificationDate] as? Date
            switch type {
            case .typeDirectory:
                if isPackage(target) {
                    walk.files.append(File(source: target, path: childPath, size: 0, modified: modified, isPackage: true))
                    continue
                }
                let real = target.standardizedFileURL.path
                // A link back to a folder the walk is inside would repeat
                // the same files forever.
                guard !ancestors.contains(real) else {
                    walk.skipped.append(childPath)
                    continue
                }
                walk.folders.append(childPath)
                visit(target, at: childPath, ancestors: ancestors.union([real]), into: &walk, fileManager: fileManager)
            case .typeRegular:
                let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                walk.files.append(File(source: target, path: childPath, size: size, modified: modified))
            default:
                walk.skipped.append(childPath)
            }
        }
    }

    /// Dot files, and files Finder hides by their flag ("Icon\r").
    static func isHidden(_ url: URL) -> Bool {
        if url.lastPathComponent.hasPrefix(".") { return true }
        return (try? url.resourceValues(forKeys: [.isHiddenKey]))?.isHidden ?? false
    }

    static func isPackage(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
    }
}

// MARK: - Zipping packages

nonisolated enum PackageZip {
    enum Failure: LocalizedError {
        case dittoFailed(Int32)
        case cancelled

        var errorDescription: String? {
            switch self {
            case .dittoFailed: String(localized: "Couldn't make a zip of it to send.")
            case .cancelled: String(localized: "Cancelled")
            }
        }
    }

    /// The zip's name: Finder's Compress names it the same way.
    static func zipName(for package: URL) -> String {
        package.lastPathComponent + ".zip"
    }

    /// Zips `package` into `folder` with ditto, as Finder's Compress does:
    /// --keepParent puts the package itself in the zip, not only its
    /// contents, and --sequesterRsrc keeps resource forks and extended
    /// attributes in __MACOSX, where unzipping on the Mac finds them again.
    /// `started` gets the process, so a cancel can stop it.
    static func zip(_ package: URL, into folder: URL, started: (Process) -> Void = { _ in }) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(zipName(for: package), isDirectory: false)
        try? FileManager.default.removeItem(at: destination)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", package.path, destination.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        started(process)
        process.waitUntilExit()
        if process.terminationReason == .uncaughtSignal { throw Failure.cancelled }
        guard process.terminationStatus == 0 else { throw Failure.dittoFailed(process.terminationStatus) }
        return destination
    }

    /// Where zips are made before sending: the folder the Share menu
    /// stages its data in, which is cleared of anything a day old, so a
    /// zip left by a crash doesn't stay for good.
    static func stagingFolder() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PairfoilOutgoing", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }
}

// MARK: - Names on the phone

nonisolated enum PhoneFolderNames {
    /// The phone's download folder among the entries of a storage volume:
    /// "Download", where KDE Connect saves shared files by default, or
    /// "Downloads" on a phone that has that instead.
    static func downloadFolder(in entries: [RemoteFile]) -> RemoteFile? {
        let folders = entries.filter(\.isDirectory)
        for wanted in ["Download", "Downloads"] {
            if let match = folders.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) {
                return match
            }
        }
        return nil
    }

    /// Whether a storage volume is itself the download folder: KDE Connect
    /// can be set to share only some folders, each its own volume.
    static func isDownloadFolder(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return ["Download", "Downloads"].contains { name.caseInsensitiveCompare($0) == .orderedSame }
    }

    /// `name`, or "name (2)", "name (3)"… when the folder already has it.
    /// Compared without case: the phone's shared storage ignores case, so
    /// "photos" would land inside an existing "Photos".
    static func unique(_ name: String, among existing: [String]) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        var counter = 2
        while taken.contains("\(name) (\(counter))".lowercased()) { counter += 1 }
        return "\(name) (\(counter))"
    }

    /// Characters Android's shared storage refuses in a name (it follows
    /// FAT's rules) become "_". A Mac name may hold ":" or "?", and the
    /// phone would refuse the whole file over one of them.
    static func safe(_ name: String) -> String {
        let refused = Set("\"*/:<>?\\|".unicodeScalars)
        var scalars = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            scalars.append(refused.contains(scalar) || scalar.properties.generalCategory == .control ? "_" : scalar)
        }
        let cleaned = String(scalars)
        return cleaned.isEmpty ? "_" : cleaned
    }

    /// Where each folder of the walk goes on the phone, under `top` (the
    /// folder made for the walk), as phone paths. Parents come first.
    static func folderPaths(for walk: FolderWalk, under top: String) -> [String] {
        walk.folders.map { path(of: $0, under: top) }
    }

    /// The phone path of something at `path` in the walk.
    static func path(of path: [String], under top: String) -> String {
        path.reduce(top) { joinPath($0, safe($1)) }
    }
}
