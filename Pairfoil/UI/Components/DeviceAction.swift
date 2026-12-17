//
//  DeviceAction.swift
//  Pairfoil
//
//  What you can do to a connected device, defined once so the popover,
//  the Home page, the sidebar's menu and the Device menu name and draw
//  each the same way.
//

import AppKit

enum DeviceAction: CaseIterable {
    case findPhone, sendFiles, sendClipboard, ping

    /// The short name, for a button or tile.
    var title: String {
        switch self {
        case .findPhone: String(localized: "Find Phone")
        case .sendFiles: String(localized: "Send Files")
        case .sendClipboard: String(localized: "Send Clipboard")
        case .ping: String(localized: "Ping")
        }
    }

    /// The name in a menu, which says which device it reaches, and ends in
    /// "…" when it asks for more first.
    func menuTitle(for device: DeviceViewModel) -> String {
        switch self {
        case .findPhone: String(localized: "Ring \(device.name)")
        case .sendFiles: String(localized: "Send Files to \(device.name)…")
        case .sendClipboard: String(localized: "Send Clipboard to \(device.name)")
        case .ping: String(localized: "Ping \(device.name)")
        }
    }

    var systemImage: String {
        switch self {
        case .findPhone: "speaker.wave.3"
        case .sendFiles: "arrow.up.doc"
        case .sendClipboard: "doc.on.clipboard"
        case .ping: "bell"
        }
    }

    func help(for device: DeviceViewModel) -> String {
        switch self {
        case .findPhone: String(localized: "Ring \(device.name) at full volume")
        case .sendFiles: String(localized: "Choose files to send to \(device.name)")
        case .sendClipboard: String(localized: "Send this Mac's clipboard to \(device.name)")
        case .ping: String(localized: "Send a ping to \(device.name)")
        }
    }

    /// The plugin behind the action, which can be turned off per device.
    var plugin: PluginID {
        switch self {
        case .findPhone: .findmyphone
        case .sendFiles: .share
        case .sendClipboard: .clipboard
        case .ping: .ping
        }
    }

    func isAvailable(on device: DeviceViewModel) -> Bool {
        device.isConnected && device.isPluginEnabled(plugin)
    }

    func perform(on device: DeviceViewModel) {
        switch self {
        case .findPhone: RefusalNotice.post(device.findMyPhone())
        case .sendFiles:
            // The file panel needs Pairfoil in front, from the popover too.
            NSApp.activate()
            let files = FilePicker.chooseFiles(sendingTo: device.name)
            if !files.isEmpty { RefusalNotice.post(device.sendFiles(files)) }
        case .sendClipboard: RefusalNotice.post(device.sendClipboard())
        case .ping: device.ping()
        }
    }
}
