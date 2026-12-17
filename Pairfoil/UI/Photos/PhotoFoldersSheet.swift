//
//  PhotoFoldersSheet.swift
//  Pairfoil
//
//  Which of a phone's folders Photos reads, for the menu bar strip and the
//  Photos page alike. Camera and Screenshots to start with; the phone's
//  other picture folders as switches once it's reachable; any other folder
//  by browsing the phone.
//

import SwiftUI

struct PhotoFoldersSheet: View {
    let deviceId: String
    let deviceName: String
    var photos = RecentPhotos.shared
    @Environment(\.dismiss) private var dismiss

    /// The folders found on the phone; nil until looked for.
    @State private var found: [String]?
    @State private var isLooking = false
    @State private var problem: String?
    @State private var isBrowsing = false

    private var choice: PhotoFolderChoice { photos.folders(for: deviceId) }

    /// The phone, if it can be read now: connected, its Filesystem plugin
    /// on, and on the local network or allowed over Tailscale.
    private var reachableDevice: DeviceViewModel? {
        guard let device = PairfoilAppModel.shared.connectedDevices.first(where: { $0.id == deviceId }),
              photos.isAvailable(on: device), !photos.waitsForLocalNetwork(device) else { return nil }
        return device
    }

    /// Camera and Screenshots, then what the phone has, then folders added
    /// by hand that weren't among those found.
    private var rows: [String] {
        // Made as a choice so repeats (any case, either screenshot path) merge.
        PhotoFolderChoice(folders: PhotoFolderChoice.defaultFolders + (found ?? []) + choice.folders).folders
    }

    var body: some View {
        VStack(spacing: 0) {
            if isBrowsing {
                PhoneFolderBrowser(library: photos.library(for: deviceId)) { folder in
                    var updated = choice
                    updated.add(folder)
                    photos.setFolders(updated, for: deviceId)
                    isBrowsing = false
                } cancel: {
                    isBrowsing = false
                }
            } else {
                list
            }
        }
        .frame(width: 480, height: 520)
        .task { await look() }
    }

    private var list: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ForEach(rows, id: \.self) { folder in
                        Toggle(isOn: Binding(
                            get: { choice.contains(folder) },
                            set: { on in
                                var updated = choice
                                updated.set(folder, chosen: on)
                                photos.setFolders(updated, for: deviceId)
                            }
                        )) {
                            Text(PhotoFolderChoice.displayName(folder))
                            Text(PhotoFolderChoice.paths(for: folder).formatted(.list(type: .or)))
                        }
                    }
                } header: {
                    Text("Folders on \(deviceName)")
                } footer: {
                    footer
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Button("Add Folder…") { isBrowsing = true }
                    .disabled(reachableDevice == nil)
                    .help(reachableDevice == nil ? Text("Connect \(deviceName) to browse its folders") : Text("Choose any folder on \(deviceName)"))
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
    }

    @ViewBuilder
    private var footer: some View {
        if isLooking {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Looking for folders on \(deviceName)…")
            }
            .foregroundStyle(.secondary)
        } else if let problem {
            Text(problem).foregroundStyle(.secondary)
        } else if found == nil {
            Text("Connect \(deviceName) on this Mac's network to see its other picture folders.")
                .foregroundStyle(.secondary)
        } else {
            Text("The menu bar shows the newest photos from these folders, and the Photos page has an album for each. Messaging apps' folders hold pictures others sent you.")
                .foregroundStyle(.secondary)
        }
    }

    private func look() async {
        guard found == nil, reachableDevice != nil else { return }
        isLooking = true
        defer { isLooking = false }
        do {
            found = try await photos.library(for: deviceId).foundFolders()
        } catch is CancellationError {
        } catch {
            problem = String(localized: "Couldn't look at \(deviceName)'s folders. \(error.localizedDescription)")
        }
    }
}

/// The phone's folders, one level at a time, to pick one Photos reads.
private struct PhoneFolderBrowser: View {
    let library: PhotoLibrary
    let choose: (String) -> Void
    let cancel: () -> Void

    @State private var roots: [String] = []
    /// The folders opened, deepest last; empty at the storage volumes.
    @State private var trail: [String] = []
    @State private var folders: [String]?
    @State private var problem: String?

    private var current: String? { trail.last }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button("Back", systemImage: "chevron.left") { trail.removeLast() }
                    .labelStyle(.iconOnly)
                    .disabled(trail.isEmpty)
                Text(current.map { relative($0) ?? $0 } ?? String(localized: "Storage"))
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
            }
            .padding()
            Divider()

            Group {
                if let folders {
                    if folders.isEmpty {
                        ContentUnavailableView("No Folders", systemImage: "folder",
                                               description: Text(problem ?? String(localized: "This folder has no folders in it.")))
                    } else {
                        List(folders, id: \.self) { folder in
                            Button {
                                trail.append(folder)
                            } label: {
                                Label(name(of: folder), systemImage: trail.isEmpty ? "internaldrive" : "folder")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxHeight: .infinity)

            Divider()
            HStack {
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    if let current, let folder = relative(current) { choose(folder) }
                } label: {
                    if let current {
                        Text("Choose “\((current as NSString).lastPathComponent)”")
                    } else {
                        Text("Choose")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(current.flatMap(relative) == nil)
            }
            .padding()
        }
        .task(id: trail) { await load() }
    }

    /// A folder's name; a volume's says which it is, as its path ends in a
    /// number ("/storage/emulated/0") or a card's ID.
    private func name(of folder: String) -> String {
        guard trail.isEmpty else { return (folder as NSString).lastPathComponent }
        return folder.hasPrefix("/storage/emulated/") ? String(localized: "Internal Storage") : folder
    }

    private func relative(_ path: String) -> String? {
        PhotoFolderChoice.relative(path, roots: roots)
    }

    private func load() async {
        folders = nil
        problem = nil
        do {
            if roots.isEmpty { roots = try await library.roots() }
            if let current {
                folders = try await library.subfolders(of: current)
            } else {
                folders = roots
            }
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
            folders = []
        }
    }
}
