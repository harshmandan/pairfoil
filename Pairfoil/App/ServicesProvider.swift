//
//  ServicesProvider.swift
//  Pairfoil
//
//  "Send to Phone with Pairfoil" in the Services menu (right-click › Services
//  in Finder, or App › Services anywhere text is selected). Works where the
//  Share menu doesn't reach: selected text in most apps. Declared under
//  NSServices in Info.plist; the message name there must match the method.
//

import AppKit
import UserNotifications

final class ServicesProvider: NSObject {
    static let shared = ServicesProvider()

    /// Makes this the object the system calls for Pairfoil's services.
    func register() {
        NSApplication.shared.servicesProvider = self
        // Picks up a changed NSServices entry without logging out.
        NSUpdateDynamicServices()
    }

    /// What a service call hands over.
    nonisolated enum Payload: Equatable, Sendable {
        case files([URL])
        case text(String)
    }

    /// Files win over text: Finder puts the names of selected files on the
    /// pasteboard as text too, and the person meant the files.
    static func payload(from pasteboard: NSPasteboard) -> Payload? {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty { return .files(urls) }
        if let text = pasteboard.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .text(text)
        }
        return nil
    }

    /// Who to send to.
    nonisolated enum Target: Equatable, Sendable {
        case device(String)
        /// Several phones, none of them the one picked in the main window.
        case ask([String])
        case noneConnected
    }

    /// The only phone connected, else the one picked in the main window if
    /// it's connected, else the person chooses. Not simply the first: with
    /// two phones, guessing sends a private text to the wrong one.
    nonisolated static func target(connected: [String], selected: String?) -> Target {
        switch connected.count {
        case 0: return .noneConnected
        case 1: return .device(connected[0])
        default:
            if let selected, connected.contains(selected) { return .device(selected) }
            return .ask(connected)
        }
    }

    /// Called by the system for the NSServices entry (NSMessage "sendToPhone").
    @objc func sendToPhone(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        // The pasteboard is only good during this call, so read it now and
        // do the rest after returning: the app that asked waits until then.
        guard let payload = Self.payload(from: pasteboard) else {
            error.pointee = String(localized: "There's nothing to send.") as NSString
            return
        }
        Task { @MainActor in self.send(payload) }
    }

    private func send(_ payload: Payload) {
        let model = PairfoilAppModel.shared
        let connected = model.connectedDevices
        let device: DeviceViewModel?
        switch Self.target(connected: connected.map(\.id), selected: model.selectedDeviceId) {
        case .noneConnected:
            notify(title: String(localized: "No phone connected"), body: String(localized: "Open KDE Connect on your phone, then try again."))
            return
        case .device(let id):
            device = connected.first { $0.id == id }
        case .ask:
            device = ask(among: connected)
        }
        guard let device else { return }

        switch payload {
        case .files(let urls):
            device.sendFiles(urls)
            let what = urls.count == 1 ? urls[0].lastPathComponent : String(localized: "\(urls.count) files")
            notify(title: String(localized: "Sending to \(device.name)"), body: what)
        case .text(let text):
            PairfoilService.shared.sendText(text, to: device.id)
            notify(title: String(localized: "Sent to \(device.name)"), body: text)
        }
        PairfoilLog("[Services] Sent \(payload.kind) to \(device.name)")
    }

    /// Asks which phone, in a small alert; nil if cancelled. The person just
    /// picked the service, so bringing Pairfoil forward for it is expected.
    private func ask(among devices: [DeviceViewModel]) -> DeviceViewModel? {
        let alert = NSAlert()
        alert.messageText = String(localized: "Send to which phone?")
        let popUp = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 26), pullsDown: false)
        // Item by item: addItems(withTitles:) drops repeated titles, and two
        // phones can have the same name.
        for device in devices { popUp.menu?.addItem(NSMenuItem(title: device.name, action: nil, keyEquivalent: "")) }
        alert.accessoryView = popUp
        alert.addButton(withTitle: String(localized: "Send"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        NSApplication.shared.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let index = popUp.indexOfSelectedItem
        return devices.indices.contains(index) ? devices[index] : nil
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

private extension ServicesProvider.Payload {
    /// For the log, which mustn't hold what was sent.
    var kind: String {
        switch self {
        case .files(let urls): "\(urls.count) file(s)"
        case .text: "text"
        }
    }
}
