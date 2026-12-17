//
//  ShareInbox.swift
//  Pairfoil
//
//  Receives what the "Pairfoil" Share-menu extension hands over and sends it to
//  the connected phone. The writing side is PairfoilShare/ShareHandoff.swift.
//

import AppKit
import UserNotifications

@MainActor
final class ShareInbox {
    static let shared = ShareInbox()

    /// Held once: AppKit makes a new object for each lookup by name, and
    /// `leaks` reports the ones it lets go of.
    private static let pasteboard = NSPasteboard(name: ShareHandoffNames.itemsPasteboard)
    /// Connected devices, published for the extension's "Send to" chooser.
    private static let devicesPasteboard = NSPasteboard(name: ShareHandoffNames.devicesPasteboard)
    /// Items older than this are ignored, so a stale hand-off is never replayed.
    private static let maximumAge: TimeInterval = 120

    private typealias Key = ShareHandoffNames.Key

    private var observer: NSObjectProtocol?
    private var publishedDevices: [[String: String]]?

    /// Lets the Share extension offer a choice when more than one device is
    /// connected, and say so when Share is off for one. Only names, IDs,
    /// symbols and that switch; nothing sensitive.
    func publishConnectedDevices(_ devices: [DeviceViewModel]) {
        let list = devices.map {
            [ShareHandoffNames.DeviceField.id: $0.id, ShareHandoffNames.DeviceField.name: $0.name,
             ShareHandoffNames.DeviceField.symbol: $0.deviceType.systemImageName,
             ShareHandoffNames.DeviceField.share: $0.isPluginEnabled(.share) ? "on" : "off"]
        }
        guard list != publishedDevices,
              let json = try? JSONSerialization.data(withJSONObject: list) else { return }
        publishedDevices = list
        let pasteboard = Self.devicesPasteboard
        pasteboard.clearContents()
        pasteboard.setData(json, forType: Key.devices)
    }

    func start() {
        guard observer == nil else { return }
        OutgoingStaging.removeOld()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: ShareHandoffNames.notification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in ShareInbox.shared.drain() }
        }
        Task { await sendWhatLaunchedPairfoil() }
    }

    /// The extension launches Pairfoil when it isn't running; this picks up
    /// what it left, once the phone it's for has reconnected. Asking too
    /// early would refuse the items and lose them.
    private func sendWhatLaunchedPairfoil() async {
        let launched = ContinuousClock.now
        // With no phone paired there's none to wait for.
        while !TrustStore.shared.pairedDevices.isEmpty,
              let items = Self.pasteboard.pasteboardItems, !items.isEmpty {
            let chosen = items.lazy.compactMap { $0.string(forType: Key.device) }.first
            let connected = PairfoilAppModel.shared.connectedDevices.map(\.id)
            guard Self.waits(for: chosen, connected: connected, elapsed: ContinuousClock.now - launched) else { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        drain()
    }

    /// Whether to keep waiting, at launch, for the device something was
    /// shared to. With none chosen, the first few seconds are waited out
    /// anyway, so that of several phones the main one has time to connect.
    nonisolated static func waits(for chosen: String?, connected: [String], elapsed: Duration) -> Bool {
        if elapsed >= launchWait { return false }
        if let chosen { return !connected.contains(chosen) }
        return connected.isEmpty || elapsed < .seconds(4)
    }

    /// A phone asleep in a pocket can take this long to answer.
    nonisolated static let launchWait: Duration = .seconds(30)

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
            return
        }
        guard let device = targetDevice(chosen: shared.deviceId) else { return }

        PairfoilLog("[ShareInbox] Sending \(shared.files.count) file(s), \(shared.links.count) link(s), \(shared.texts.count) text(s) to \(device.name)")
        if !shared.files.isEmpty { device.sendFiles(shared.files) }
        for link in shared.links { PairfoilService.shared.sendURL(link, to: device.id) }
        for text in shared.texts { PairfoilService.shared.sendText(text, to: device.id) }

        notify(title: String(localized: "Sending to \(device.name)"), body: summary(files: shared.files, links: shared.links.count, texts: shared.texts.count))
    }

    /// What the share extension handed over, still fresh enough to send.
    private struct Shared {
        var files: [URL] = []
        var links: [URL] = []
        var texts: [String] = []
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
                  let kind = string(Key.kind).flatMap(ShareHandoffNames.Kind.init) else { continue }
            shared.deviceId = shared.deviceId ?? string(Key.device)

            switch kind {
            case .file:
                // Folders too: SharePlugin sends them whole, or zips a package.
                guard let path = string(Key.path), FileManager.default.fileExists(atPath: path) else { continue }
                shared.files.append(URL(fileURLWithPath: path))
            case .data:
                if let data = item[Key.data],
                   let url = writeOutgoing(data, name: string(Key.name) ?? "Shared") {
                    shared.files.append(url)
                }
            case .url:
                if let url = string(Key.value).flatMap(URL.init(string:)),
                   ["http", "https"].contains(url.scheme?.lowercased()) {
                    shared.links.append(url)
                }
            case .text:
                if let text = string(Key.value), !text.isEmpty {
                    shared.texts.append(text)
                }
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

    private func summary(files: [URL], links: Int, texts: Int) -> String {
        var parts: [String] = []
        if files.count == 1 { parts.append(files[0].lastPathComponent) }
        if files.count > 1 { parts.append(String(localized: "\(files.count) files")) }
        if links > 0 { parts.append(links == 1 ? String(localized: "a link") : String(localized: "\(links) links")) }
        if texts > 0 { parts.append(texts == 1 ? String(localized: "some text") : String(localized: "\(texts) texts")) }
        return parts.formatted(.list(type: .and))
    }

    private func writeOutgoing(_ data: Data, name: String) -> URL? {
        // Pairfoil can run for weeks, so not only at launch.
        OutgoingStaging.removeOld()
        let directory = OutgoingStaging.newFolder()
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

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
