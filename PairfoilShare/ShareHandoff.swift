//
//  ShareHandoff.swift
//  PairfoilShare
//
//  Writing side of the Share-menu hand-off. The reading side is the app's
//  Plugins/Share/ShareInbox.swift.
//

import AppKit

enum ShareHandoff {
    private typealias Names = ShareHandoffNames
    private typealias Kind = ShareHandoffNames.Kind
    private typealias Key = ShareHandoffNames.Key

    static let appBundleIdentifier = "com.harshmandan.Pairfoil"

    struct Device: Identifiable, Hashable {
        let id: String
        let name: String
        let symbol: String
        /// Share is on for it in Pairfoil's Settings. Pairfoil would drop
        /// what it was handed for a device with Share off.
        var canShare = true

        var refusal: ShareRefusal? {
            ShareRefusal.reason(for: .init(name: name, isConnected: true, isShareOn: canShare))
        }
    }

    static var isAppRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: appBundleIdentifier).isEmpty
    }

    /// Devices connected to a running Pairfoil, as it last published them.
    /// Empty when Pairfoil isn't running, since the list could be stale.
    static func connectedDevices() -> [Device] {
        guard isAppRunning,
              let data = NSPasteboard(name: Names.devicesPasteboard).data(forType: Key.devices),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else { return [] }
        return list.compactMap { entry in
            guard let id = entry[Names.DeviceField.id], let name = entry[Names.DeviceField.name] else { return nil }
            // Missing means on, as in a Pairfoil from before it was published.
            return Device(id: id, name: name, symbol: entry[Names.DeviceField.symbol] ?? "iphone",
                          canShare: entry[Names.DeviceField.share] != "off")
        }
    }

    enum Entry {
        case file(path: String)
        case data(Data, name: String)
        case url(String)
        case text(String)
    }

    /// - Parameter deviceId: the device chosen in the extension, or nil to let
    ///   Pairfoil use its current device.
    static func write(_ entries: [Entry], deviceId: String?) {
        let created = String(Date().timeIntervalSince1970)
        let items = entries.map { entry -> NSPasteboardItem in
            let item = NSPasteboardItem()
            item.setString(created, forType: Key.created)
            if let deviceId { item.setString(deviceId, forType: Key.device) }
            switch entry {
            case .file(let path):
                item.setString(Kind.file.rawValue, forType: Key.kind)
                item.setString(path, forType: Key.path)
            case .data(let data, let name):
                item.setString(Kind.data.rawValue, forType: Key.kind)
                item.setData(data, forType: Key.data)
                item.setString(name, forType: Key.name)
            case .url(let url):
                item.setString(Kind.url.rawValue, forType: Key.kind)
                item.setString(url, forType: Key.value)
            case .text(let text):
                item.setString(Kind.text.rawValue, forType: Key.kind)
                item.setString(text, forType: Key.value)
            }
            return item
        }

        let pasteboard = NSPasteboard(name: Names.itemsPasteboard)
        pasteboard.clearContents()
        pasteboard.writeObjects(items)
    }

    /// Tells a running Pairfoil to pick up the items, or launches it to do so.
    static func deliver(appURL: URL) {
        if NSRunningApplication.runningApplications(withBundleIdentifier: appBundleIdentifier).isEmpty {
            // Pairfoil reads the pasteboard when it finishes launching.
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
        } else {
            DistributedNotificationCenter.default().postNotificationName(
                Names.notification, object: nil, userInfo: nil, deliverImmediately: true
            )
        }
    }
}
