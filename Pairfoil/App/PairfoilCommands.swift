//
//  PairfoilCommands.swift
//  Pairfoil
//
//  The menu bar's commands: the Pairfoil menu's extras and the Device menu.
//

import SwiftUI
import AppKit

struct PairfoilCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    let appModel: PairfoilAppModel

    /// The Photos page on screen, if one is.
    private var visibleGallery: PhotoGallery? {
        guard let route = appModel.route, route.section == .photos else { return nil }
        // Made here if need be, so its visibility is watched from the
        // start; making one fetches nothing.
        let gallery = RecentPhotos.shared.gallery(for: route.deviceId)
        return gallery.isVisible ? gallery : nil
    }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Pairfoil") { PairfoilCredits.showAboutPanel() }
            Button("Check for Updates…") { UpdateController.shared.checkForUpdates() }
        }

        // In the Pairfoil menu, not a File menu: Pairfoil has no documents.
        CommandGroup(after: .appSettings) {
            Button("Connect by Address…") {
                openWindow(id: "main")
                appModel.isShowingConnectByIP = true
            }
            .keyboardShortcut("k")

            // ⌘R refreshes what's in front: the Photos page while it's
            // open, else the device list.
            if let gallery = visibleGallery {
                Button("Refresh Photos") { gallery.refresh() }
                    .keyboardShortcut("r")
                Button("Look for Devices") { appModel.refreshDiscovery() }
            } else {
                Button("Look for Devices") { appModel.refreshDiscovery() }
                    .keyboardShortcut("r")
            }

            Button("Can't Find Your Phone?") {
                openWindow(id: "main")
                appModel.isShowingDiagnostics = true
            }
        }

        // No File menu: emptying its groups removes it.
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .saveItem) {}
        CommandGroup(replacing: .importExport) {}
        CommandGroup(replacing: .printItem) {}
        // A View menu holding only Show Sidebar, as Mail's starts: emptying
        // it took away ⌃⌘S, which people expect of a window with a sidebar.
        SidebarCommands()
        CommandGroup(replacing: .toolbar) {}

        CommandMenu("Device") {
            // Named, so it's clear which phone a command reaches when the
            // selected one is offline and another is used instead.
            let device = appModel.primaryDevice
            command(.sendFiles, on: device, key: "o")
            command(.sendClipboard, on: device, key: "c", modifiers: [.command, .shift])
            Divider()
            command(.findPhone, on: device, key: "f", modifiers: [.command, .shift])
            command(.ping, on: device)
        }
    }

    private func command(_ action: DeviceAction, on device: DeviceViewModel?,
                         key: KeyEquivalent? = nil, modifiers: EventModifiers = .command) -> some View {
        let button = Button(device.map(action.menuTitle(for:)) ?? action.title) {
            if let device { action.perform(on: device) }
        }
        // Also off when the device has the action's plugin turned off.
        .disabled(device.map { !$0.isPluginEnabled(action.plugin) } ?? true)
        return Group {
            if let key { button.keyboardShortcut(key, modifiers: modifiers) } else { button }
        }
    }
}
