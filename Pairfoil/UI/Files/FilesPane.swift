//
//  FilesPane.swift
//  Pairfoil
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers
import QuickLook

struct FilesPane: View {
    let device: DeviceViewModel
    private let folder = DownloadFolder.shared
    /// Followed for the phone's "Put Them in a Folder Named…" switch.
    @ObservedObject private var trustStore = TrustStore.shared

    /// Where files from this phone are saved.
    struct SavePlace: Equatable {
        /// The folder chosen: the phone's own, or the one for all phones.
        let base: URL
        /// Where files go: `base`, or the folder named after the phone in it.
        let folder: URL
        /// The phone's own folder, when it can't be found.
        let missing: URL?
    }

    /// Worked out as `DownloadFolder.folderForReceivedFile` does for a file
    /// that arrives, but making no folder and posting no notification.
    static func savePlace(shared: URL, own: URL?, phoneFolder: String?) -> SavePlace {
        let resolved = DownloadFolder.resolve(chosen: own, downloads: shared)
        return SavePlace(base: resolved.folder,
                         folder: DownloadFolder.receivedFolder(base: resolved.folder, deviceName: phoneFolder),
                         missing: resolved.unavailable)
    }

    private var savePlace: SavePlace {
        // Read through `changes`, so a new choice redraws the page.
        let own = folder.changes >= 0 ? folder.chosen(for: device.id) : nil
        let usesPhoneFolder = trustStore.pairedDevice(for: device.id)?.savesInDeviceFolder ?? false
        return Self.savePlace(shared: folder.folder, own: own, phoneFolder: usesPhoneFolder ? device.name : nil)
    }

    /// The folder to open: one named after the phone is only made when the
    /// first file arrives.
    private static func openable(_ place: SavePlace) -> URL {
        FileManager.default.fileExists(atPath: place.folder.path) ? place.folder : place.base
    }

    private static func name(of folder: URL) -> String {
        FileManager.default.displayName(atPath: folder.path)
    }

    var body: some View {
        let place = savePlace
        GlassPage {
            PhoneDriveSection(device: device)

            VStack(alignment: .leading, spacing: 10) {
                PanelHeader("Transfers") {
                    Button("Open \(Self.name(of: Self.openable(place)))") {
                        // The folder may have gone since the page was drawn.
                        folder.refresh()
                        NSWorkspace.shared.open(Self.openable(savePlace))
                    }
                    .buttonStyle(.link)
                }
                TransfersCard(device: device)
                Group {
                    if let missing = place.missing {
                        Label("\(missing.lastPathComponent) can't be found, so files from \(device.name) are saved to \(Self.name(of: place.base)). You can choose another folder in Settings › Devices.",
                              systemImage: "exclamationmark.triangle")
                    } else if let missing = folder.unavailable, place.base == folder.folder {
                        Label("\(missing.lastPathComponent) can't be found, so files from \(device.name) are saved to Downloads. You can choose another folder in Settings › Files.",
                              systemImage: "exclamationmark.triangle")
                    } else if place.folder != place.base {
                        Text("Files from \(device.name) are saved to “\(place.folder.lastPathComponent)” in \(Self.name(of: place.base)).")
                    } else if place.base == folder.downloads {
                        Text("Files from \(device.name) are saved to your Downloads folder.")
                    } else {
                        Text("Files from \(device.name) are saved to \(Self.name(of: place.base)).")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            }
        }
        // The folder may have gone, or come back, since this was last shown.
        .onAppear { folder.refresh() }
    }
}

/// Sending files and what has gone back and forth, in one card: the drop
/// hint with a button to choose files, then the transfers.
struct TransfersCard: View {
    let device: DeviceViewModel
    /// The row the space bar previews, as in Finder.
    @FocusState private var focusedItem: UUID?
    /// The file in the Quick Look panel, if it's open.
    @State private var previewURL: URL?

    var body: some View {
        let canSend = DeviceAction.sendFiles.isAvailable(on: device)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.up.doc")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                Group {
                    if canSend {
                        Text("Drop files or folders anywhere in this window to send them to \(device.name).")
                    } else {
                        Text("Sending files needs \(Text(PluginID.share.info.name)), which is off for \(device.name) in Settings › Devices.")
                    }
                }
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Choose Files…") {
                    device.sendFiles(FilePicker.chooseFiles(sendingTo: device.name))
                }
                .disabled(!canSend)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            // The menu bar icon takes files too, shown as it looks. There
            // whenever files can be sent, not a tip to close.
            if canSend {
                Divider().padding(.leading, 16)
                HStack(spacing: 14) {
                    MenuBarDropPicture()
                    Text("Or drop them on Pairfoil in the menu bar, without opening this window.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            if let batch = device.incomingBatch {
                Divider().padding(.leading, 16)
                IncomingBatchRow(batch: batch, deviceName: device.name)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }

            ForEach(device.transfers) { item in
                Divider().padding(.leading, 16)
                let file = item.previewableFile
                TransferRow(item: item, onCancel: { device.cancelTransfer(item.id) },
                            onQuickLook: file.map { file in { previewURL = file } })
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .focusable(file != nil)
                    .focused($focusedItem, equals: item.id)
                    .onKeyPress(.space) {
                        guard let file else { return .ignored }
                        // Space again closes it, as in Finder.
                        previewURL = previewURL == nil ? file : nil
                        return .handled
                    }
            }
        }
        .contentCard()
        .quickLookPreview($previewURL)
    }
}

/// The phone's drive in Finder: whether it's mounted, and eject or mount it.
private struct PhoneDriveSection: View {
    let device: DeviceViewModel
    @Bindable private var files = PhoneFilesController.shared

    var body: some View {
        let state = files.driveState(for: device.id)
        GlassSection("Phone Drive") {
            HStack(spacing: 14) {
                Image(systemName: state == .mounted ? "externaldrive.fill.badge.checkmark" : "externaldrive")
                    .font(.title2)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(state == .mounted ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(for: state))
                        .fontWeight(.semibold)
                    Text(detail(for: state))
                        .font(.callout)
                        .foregroundStyle(.primary.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    switch state {
                    case .mounted:
                        Button("Eject") { files.eject(device.id) }
                            .buttonStyle(.bordered)
                        Button("Open in Finder") { files.showInFinder(device.id) }
                            .buttonStyle(.borderedProminent)
                    case .ejected, .failed:
                        Button("Mount") { files.mountAgain(device.id) }
                            .buttonStyle(.borderedProminent)
                    case .turnedOff:
                        Button("Turn On") { files.isEnabled = true }
                            .buttonStyle(.bordered)
                    case .phoneFilesOff:
                        EmptyView()
                    case .hiddenFromFinder:
                        Button("Show in Finder") { files.setShowsInFinder(true, for: device.id) }
                            .buttonStyle(.bordered)
                    case .mounting:
                        // The title beside it says "Mounting…".
                        ProgressView().controlSize(.small)
                            .accessibilityHidden(true)
                    case .notConnected:
                        EmptyView()
                    }
                }
            }
            .glassRow()
        }
    }

    private func title(for state: PhoneFilesController.DriveState) -> String {
        switch state {
        case .mounted: String(localized: "Mounted in Finder")
        case .mounting: String(localized: "Mounting…")
        case .ejected: String(localized: "Ejected")
        case .failed: String(localized: "Couldn't mount")
        case .turnedOff: String(localized: "Turned off")
        case .phoneFilesOff: String(localized: "Phone Files is off")
        case .hiddenFromFinder: String(localized: "Not in Finder")
        case .notConnected: String(localized: "Not connected")
        }
    }

    private func detail(for state: PhoneFilesController.DriveState) -> String {
        switch state {
        case .mounted: String(localized: "\(device.name)'s storage is a drive in Finder's sidebar. Ejecting stops it until you mount it again.")
        case .mounting: String(localized: "Connecting to \(device.name)'s storage.")
        case .ejected: String(localized: "The drive was ejected. Mount it again, or it comes back the next time \(device.name) connects.")
        case .failed(let reason): reason
        case .turnedOff: String(localized: "Show phones in Finder is off. You can turn it on in Settings › Files.")
        case .phoneFilesOff: String(localized: "\(device.name) has no drive while Phone Files is off for it in Settings › Devices.")
        case .hiddenFromFinder: String(localized: "Show in Finder is off for \(device.name) in Settings › Devices.")
        case .notConnected: String(localized: "The drive appears when \(device.name) connects.")
        }
    }
}

/// How far a share of several files has got, over the rows of its files:
/// each row only knows its own file, and the phone sends them one by one.
struct IncomingBatchRow: View {
    let batch: IncomingBatch
    let deviceName: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "square.stack.3d.down.right")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Receiving files from \(deviceName)")
                    .lineLimit(1)
                ProgressView(value: batch.fraction)
                    .controlSize(.small)
                Text(batch.summary)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.primary.opacity(0.7))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(batch.fraction, format: .percent.precision(.fractionLength(0)))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct TransferRow: View {
    let item: TransferItem
    /// Stops the transfer; nil where it can't be stopped from here.
    var onCancel: (() -> Void)? = nil
    /// Opens the file in Quick Look; nil until there's a file to look at.
    var onQuickLook: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: item.folder != nil ? FileIcon.folder : FileIcon.image(for: item.filename))
                .resizable()
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.filename)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if item.status == .transferring {
                    if item.totalBytes >= 0 && !item.isPreparing {
                        ProgressView(value: item.progress)
                            .controlSize(.small)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                    }
                }

                // Darker than the system's secondary grey, which washes out on glass
                // and reads as an inactive window.
                detail
                    .font(.caption)
                    .foregroundStyle(.primary.opacity(0.7))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            trailing
        }
        .contentShape(.rect)
        .accessibilityElement(children: .contain)
        // A look first, as a double click in Finder's Quick Look would
        // be; Open in the menu starts an app.
        .onTapGesture(count: 2) { onQuickLook?() }
        .accessibilityAction(named: "Quick Look") { onQuickLook?() }
        .contextMenu {
            if let url = item.localURL {
                Button("Open") { NSWorkspace.shared.open(url) }
                if let onQuickLook {
                    Button("Quick Look", action: onQuickLook)
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        let direction = item.direction == .incoming ? String(localized: "From \(item.deviceName)") : String(localized: "To \(item.deviceName)")
        let size = item.totalBytes.formatted(.byteCount(style: .file))
        switch item.status {
        case .transferring where item.isPreparing:
            Text("\(direction) · Preparing…")
        case .transferring where item.folder != nil:
            let folder = item.folder!
            let done = item.transferredBytes.formatted(.byteCount(style: .file))
            Text("\(direction) · \(folder.filesDone) of \(folder.filesTotal) files · \(done) of \(size)")
        case .completed where item.folder != nil:
            let folder = item.folder!
            RelativeTimeText(item.timestamp) { String(localized: "\(direction) · \(Self.folderOutcome(folder)) · \($0)") }
        case .transferring:
            // The phone doesn't always know a file's size.
            if item.totalBytes >= 0 {
                let done = item.transferredBytes.formatted(.byteCount(style: .file))
                Text("\(direction) · \(done) of \(size)")
            } else {
                Text("\(direction) · Receiving")
            }
        case .failed(let reason):
            Text("\(direction) · Failed: \(reason)")
        case .cancelled:
            Text("\(direction) · Cancelled")
        case .completed:
            // When it finished, kept up to date as the list sits open.
            RelativeTimeText(item.timestamp) { String(localized: "\(direction) · \(size) · \($0)") }
        }
    }

    /// Where a sent folder went, for its finished row.
    static func folderOutcome(_ folder: FolderProgress) -> String {
        let files = folder.filesTotal == 1 ? String(localized: "1 file") : String(localized: "\(folder.filesTotal) files")
        var parts = [files]
        switch folder.route {
        case .phoneFolder(let path):
            // The last two parts, "Download/Photos (2)", are what the phone's
            // Files app shows; the volume's path before them means nothing there.
            let shown = (path as NSString).pathComponents.suffix(2).joined(separator: "/")
            parts.append(String(localized: "In \(shown)"))
        case .flat:
            parts.append(String(localized: "Without its folders"))
        case nil:
            break
        }
        if folder.filesSkipped > 0 {
            parts.append(String(localized: "\(folder.filesSkipped) left out"))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var trailing: some View {
        switch item.status {
        case .transferring:
            HStack(spacing: 8) {
                if item.totalBytes >= 0 && !item.isPreparing {
                    Text(item.progress, format: .percent.precision(.fractionLength(0)))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let onCancel {
                    Button("Stop", systemImage: "xmark.circle.fill", action: onCancel)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .imageScale(.large)
                        .foregroundStyle(.secondary)
                        .help(item.direction == .incoming ? "Stop receiving" : "Stop sending")
                        .accessibilityLabel(item.direction == .incoming ? "Stop receiving \(item.filename)" : "Stop sending \(item.filename)")
                }
            }
        case .completed:
            if let url = item.localURL {
                Button("Show in Finder", systemImage: "magnifyingglass.circle.fill") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .imageScale(.large)
                .foregroundStyle(.secondary)
                .help("Show in Finder")
                .accessibilityLabel("Show \(item.filename) in Finder")
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Sent")
            }
        case .failed(let reason):
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .help(reason)
                .accessibilityLabel("Failed: \(reason)")
        case .cancelled:
            EmptyView()
        }
    }
}

#if DEBUG
#Preview {
    FilesPane(device: .mockConnectedPhone())
        .frame(width: 760, height: 600)
}
#endif


/// A strip of the menu bar with Pairfoil's own icon lit as a drop target and
/// a file arriving on it, so the hint shows where to drop.
struct MenuBarDropPicture: View {
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "wifi")
            Image(nsImage: MenuBarIcon.image(count: 0, isConnected: true))
                .renderingMode(.template)
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.accentColor, in: .rect(cornerRadius: 5, style: .continuous))
            Image(systemName: "battery.75percent")
            Text(verbatim: "9:41")
                .monospacedDigit()
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(.bar, in: .rect(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
        // The file being dragged in, under the pointer, below the icon.
        .overlay(alignment: .bottomLeading) {
            // The Mac's own: Finder's document icon, and the closed hand
            // the pointer becomes while dragging.
            ZStack(alignment: .topLeading) {
                Image(nsImage: NSWorkspace.shared.icon(for: .pdf))
                    .resizable()
                    .frame(width: 28, height: 28)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                Image(nsImage: NSCursor.closedHand.image)
                    .resizable()
                    .frame(width: 28, height: 28)
                    .offset(x: 12, y: 10)
            }
            // Over the lower half of Pairfoil's icon, mid-drop.
            .offset(x: 34, y: 14)
        }
        .padding(.bottom, 16)
        .padding(.trailing, 6)
        .accessibilityHidden(true)
    }
}
