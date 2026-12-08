//
//  MenuBarView.swift
//  Pairfoil
//
//  Menu bar popover: what's new on the phone without opening the window.
//  The phone and its state, its latest notifications and anything else
//  waiting, what it's playing, then actions and app rows as menu items. One
//  surface, as system menus are, with dividers between sections.
//

import SwiftUI
import AppKit

struct MenuBarView: View {
    @Bindable var appModel: PairfoilAppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss
    @State private var isDropTargeted = false
    /// What Send Clipboard would send, read when the popover opens.
    @State var clipboardPreview: String?
    @AppStorage(MenuBarMessages.settingKey) var showsUnreadMessages = false
    @AppStorage(MenuBarMessages.hidePreviewsKey) var hidesMessagePreviews = false
    /// The conversation whose reply field is open, if any.
    @State var replyingThreadId: Int64?

    init(appModel: PairfoilAppModel) {
        self.appModel = appModel
    }

    var body: some View {
        // Spacing groups the sections. The one divider sets the app's own rows
        // apart, as a menu does, and sits as close to its neighbours as a
        // menu's separator: the rows either side have padding of their own.
        VStack(alignment: .leading, spacing: 4) {
          VStack(alignment: .leading, spacing: 12) {
            if let request = appModel.incomingPairRequest {
                pairRequestCard(request)
                    .staggeredEntrance(0)
            }

            if let device = appModel.primaryDevice {
                deviceCard(device)
                    .staggeredEntrance(1)
                actions(device)
                    .staggeredEntrance(1)
                activity(device)
                    .staggeredEntrance(2)
                if device.hasNowPlaying {
                    nowPlayingCard(device)
                        .staggeredEntrance(2)
                }
            } else if let problem = appModel.identityProblem {
                identityProblemCard(problem)
                    .staggeredEntrance(1)
            } else {
                emptyCard
                    .staggeredEntrance(1)
            }

            if !appModel.availableDevices.isEmpty {
                nearbyCard
                    .staggeredEntrance(3)
            }
          }

            Divider()

            VStack(spacing: 0) {
                if let release = UpdateController.shared.availableRelease {
                    MenuRow(title: "Update to Pairfoil \(release.version)…", systemImage: "arrow.down.circle") {
                        closePopover()
                        UpdateController.shared.showWindow()
                    }
                }
                MenuRow(title: "Open Pairfoil", systemImage: "macwindow") { openMainWindow() }
                MenuRow(title: "Settings…", systemImage: "gearshape", shortcut: ",") {
                    closePopover()
                    openSettings()
                    NSApp.activate()
                }
                MenuRow(title: "Quit Pairfoil", systemImage: "power", shortcut: "q") { NSApp.terminate(nil) }
            }
        }
        .padding(12)
        .frame(width: 340)
        .dropDestination(for: URL.self) { urls, _ in
            guard let device = appModel.primaryDevice else { return false }
            let files = urls.filter(\.isFileURL)
            device.sendFiles(files)
            return !files.isEmpty
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted, let device = appModel.primaryDevice {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .overlay {
                        Label("Send to \(device.name)", systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.regularMaterial, in: .capsule)
                    }
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        // Just the routine announcement: a thorough one makes a connected phone reconnect.
        .onAppear {
            appModel.refreshDiscovery(thorough: false)
            readClipboard()
        }
        // The popover is kept between openings, so onAppear runs only once;
        // the clipboard is read again each time it's shown.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            readClipboard()
        }
    }

    private func readClipboard() {
        let preview = NSPasteboard.general.string(forType: .string).map { $0.firstLine(limit: 120) }
        if preview != clipboardPreview { clipboardPreview = preview }
    }

    /// Send Clipboard says what it would send, so there's no guessing which
    /// way it goes.
    func help(for action: DeviceAction, on device: DeviceViewModel) -> String {
        guard action == .sendClipboard else { return action.help(for: device) }
        return clipboardPreview.flatMap { $0.isEmpty ? nil : "Send “\($0)” to \(device.name)" } ?? "Nothing copied on this Mac"
    }

    func replyingThreadBinding(_ threadId: Int64) -> Binding<Bool> {
        Binding(get: { replyingThreadId == threadId },
                set: { replyingThreadId = $0 ? threadId : (replyingThreadId == threadId ? nil : replyingThreadId) })
    }

    func draftBinding(device: DeviceViewModel, threadId: Int64) -> Binding<String> {
        Binding(get: { appModel.quickReplyDraft(deviceId: device.id, threadId: threadId) },
                set: { appModel.setQuickReplyDraft($0, deviceId: device.id, threadId: threadId) })
    }

    func open(_ section: DeviceSection, on device: DeviceViewModel) {
        appModel.sectionRequest = SectionRequest(deviceId: device.id, section: section)
        openMainWindow()
    }

    private func openMainWindow() {
        closePopover()
        openWindow(id: "main")
        NSApp.activate()
    }

    /// A menu closes when you choose from it. The popover is the key window
    /// at the moment of the click, so it's closed directly if the dismiss
    /// action leaves it up.
    func closePopover() {
        let popover = NSApp.keyWindow
        dismiss()
        DispatchQueue.main.async {
            if popover?.isVisible == true { popover?.close() }
        }
    }
}

#if DEBUG
#Preview("Connected") {
    MenuBarView(appModel: .mock())
}

#Preview("Pair request") {
    MenuBarView(appModel: .mockPairRequest())
}

#Preview("Empty") {
    MenuBarView(appModel: .mockEmpty())
}
#endif
