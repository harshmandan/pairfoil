//
//  ShareInbox.swift
//  Pairfoil
//
//  Receives what the "Pairfoil" Share-menu extension hands over and sends it to
//  the connected phone. The writing side is PairfoilShare/ShareHandoff.swift;
//  the names below must match it.
//

import AppKit
import UserNotifications

@MainActor
final class ShareInbox {
    static let shared = ShareInbox()

    /// Held once: AppKit makes a new object for each lookup by name, and
    /// `leaks` reports the ones it lets go of.
    private static let pasteboard = NSPasteboard(name: .init("com.harshmandan.Pairfoil.share"))
    /// Connected devices, published for the extension's "Send to" chooser.
    private static let devicesPasteboard = NSPasteboard(name: .init("com.harshmandan.Pairfoil.devices"))
    private static let notificationName = Notification.Name("com.harshmandan.Pairfoil.shareRequest")
    /// Items older than this are ignored, so a stale hand-off is never replayed.
    private static let maximumAge: TimeInterval = 120

    private enum Key {
        static let kind = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.kind")
        static let created = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.created")
        static let path = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.path")
        static let data = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.data")
        static let name = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.name")
        static let value = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.value")
        static let device = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.device")
        static let devices = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.devices")
    }

    private var observer: NSObjectProtocol?
    private var publishedDevices: [[String: String]]?

    /// Lets the Share extension offer a choice when more than one device is
    /// connected, and say so when Share is off for one. Only names, IDs,
    /// symbols and that switch; nothing sensitive.
    func publishConnectedDevices(_ devices: [DeviceViewModel]) {
        let list = devices.map {
            ["id": $0.id, "name": $0.name, "symbol": $0.deviceType.systemImageName,
             "share": $0.isPluginEnabled(.share) ? "on" : "off"]
        }
        guard list != publishedDevices,
              let json = try? JSONSerialization.data(withJSONObject: list) else { return }
        publishedDevices = list
        let pasteboard = Self.devicesPasteboard
        pasteboard.clearContents()
        pasteboard.setData(json, forType: Key.devices)
    }

    /// Shared data (e.g. photos) is written here before sending.
    private var outgoingDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PairfoilOutgoing", isDirectory: true)
    }

    func start() {
        guard observer == nil else { return }
        removeOldOutgoingFiles()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Self.notificationName, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in ShareInbox.shared.drain() }
        }
        // The extension launches Pairfoil when it isn't running; pick up what it left.
        // Give discovery a moment so a known phone has reconnected first.
        Task {
            try? await Task.sleep(for: .seconds(4))
            drain()
        }
    }

    private func drain() {
        let pasteboard = Self.pasteboard
        guard let items = pasteboard.pasteboardItems, !items.isEmpty else { return }
        // Items are read lazily from the pasteboard server, so copy every value
        // out before clearing; after clearContents() they all read as nil.
        let entries = items.map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            })
        }
        pasteboard.clearContents()

        let shared = read(entries)
        let total = shared.files.count + shared.links.count + shared.texts.count
        guard total > 0 else {
            PairfoilLog("[ShareInbox] Nothing sendable in \(entries.count) shared item(s)")
            if shared.skippedFolders > 0 {
                notify(title: String(localized: "Folders can't be sent"), body: String(localized: "Pairfoil sends files, not folders. Select the files inside instead."))
            }
            return
        }
        guard let device = targetDevice(chosen: shared.deviceId) else { return }

        PairfoilLog("[ShareInbox] Sending \(shared.files.count) file(s), \(shared.links.count) link(s), \(shared.texts.count) text(s) to \(device.name)")
        if !shared.files.isEmpty { device.sendFiles(shared.files) }
        for link in shared.links { PairfoilService.shared.sendURL(link, to: device.id) }
        for text in shared.texts { PairfoilService.shared.sendText(text, to: device.id) }

        notify(title: String(localized: "Sending to \(device.name)"), body: summary(files: shared.files, links: shared.links.count, texts: shared.texts.count, skippedFolders: shared.skippedFolders))
    }

    /// What the share extension handed over, still fresh enough to send.
    private struct Shared {
        var files: [URL] = []
        var links: [URL] = []
        var texts: [String] = []
        var skippedFolders = 0
        var deviceId: String?
    }

    private func read(_ entries: [[NSPasteboard.PasteboardType: Data]]) -> Shared {
        var shared = Shared()
        let now = Date().timeIntervalSince1970
        for item in entries {
            func string(_ key: NSPasteboard.PasteboardType) -> String? {
                item[key].flatMap { String(data: $0, encoding: .utf8) }
            }
            guard let created = string(Key.created).flatMap(Double.init),
                  now - created < Self.maximumAge,
                  let kind = string(Key.kind) else { continue }
            shared.deviceId = shared.deviceId ?? string(Key.device)

            switch kind {
            case "file":
                guard let path = string(Key.path) else { continue }
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { continue }
                if isDirectory.boolValue {
                    shared.skippedFolders += 1
                } else {
                    shared.files.append(URL(fileURLWithPath: path))
                }
            case "data":
                if let data = item[Key.data],
                   let url = writeOutgoing(data, name: string(Key.name) ?? "Shared") {
                    shared.files.append(url)
                }
            case "url":
                if let url = string(Key.value).flatMap(URL.init(string:)),
                   ["http", "https"].contains(url.scheme?.lowercased()) {
                    shared.links.append(url)
                }
            case "text":
                if let text = string(Key.value), !text.isEmpty {
                    shared.texts.append(text)
                }
            default:
                continue
            }
        }
        return shared
    }

    /// The device picked in the extension, else the main one; nil, with a
    /// note saying why, when it can't be sent to. The extension says the
    /// same in the share sheet when it can tell; this covers what it can't:
    /// Pairfoil wasn't running, or the device changed since it looked.
    private func targetDevice(chosen deviceId: String?) -> DeviceViewModel? {
        let model = PairfoilAppModel.shared
        let device = deviceId.map { id in model.connectedDevices.first { $0.id == id } } ?? model.primaryDevice
        let target: ShareRefusal.Target?
        if let device {
            target = .init(name: device.name, isConnected: true, isShareOn: device.isPluginEnabled(.share))
        } else if let deviceId {
            // Picked in the extension's chooser, and gone since.
            let name = TrustStore.shared.pairedDevice(for: deviceId)?.deviceName ?? String(localized: "The device")
            target = .init(name: name, isConnected: false, isShareOn: true)
        } else {
            target = nil
        }
        if let refusal = ShareRefusal.reason(for: target) {
            PairfoilLog("[ShareInbox] Not sending: \(refusal)")
            notify(title: refusal.title, body: refusal.message)
            return nil
        }
        return device
    }

    private func summary(files: [URL], links: Int, texts: Int, skippedFolders: Int) -> String {
        var parts: [String] = []
        if files.count == 1 { parts.append(files[0].lastPathComponent) }
        if files.count > 1 { parts.append(String(localized: "\(files.count) files")) }
        if links > 0 { parts.append(links == 1 ? String(localized: "a link") : String(localized: "\(links) links")) }
        if texts > 0 { parts.append(texts == 1 ? String(localized: "some text") : String(localized: "\(texts) texts")) }
        var body = parts.formatted(.list(type: .and))
        if skippedFolders > 0 { body += String(localized: ". Folders were skipped.") }
        return body
    }

    private func writeOutgoing(_ data: Data, name: String) -> URL? {
        let directory = outgoingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = SafeFilename.uniqueURL(in: directory, for: name)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            PairfoilLog("[ShareInbox] Could not stage shared data: \(error)")
            return nil
        }
    }

    /// Staged copies are only needed until they're sent; clear out old ones.
    private func removeOldOutgoingFiles() {
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: outgoingDirectory, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for url in contents {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < cutoff { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
