//
//  SMSLinkRouter.swift
//  Pairfoil
//
//  Opens `sms:` links in Messages, on the phone that should send them.
//

import AppKit

@MainActor
enum SMSLinkRouter {
    /// How long a link waits for a phone to connect. A link that launched
    /// Pairfoil arrives before any phone has had time to.
    static let connectWait: Duration = .seconds(20)

    private static var waiting: Task<Void, Never>?

    /// Shows the link's conversation, or a new message, with its text in the
    /// field, on the phone that should send it: the only one connected, or
    /// the one picked when there are several. Nothing is sent.
    static func open(_ link: SMSLink, appModel: PairfoilAppModel = .shared) {
        waiting?.cancel()
        let candidates = phones(in: appModel.connectedDevices)
        guard candidates.isEmpty else {
            route(link, candidates: candidates, appModel: appModel)
            return
        }
        waiting = Task {
            let deadline = ContinuousClock.now + connectWait
            while ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
                let candidates = phones(in: appModel.connectedDevices)
                if !candidates.isEmpty {
                    route(link, candidates: candidates, appModel: appModel)
                    return
                }
            }
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = String(localized: "No Phone Connected")
            alert.informativeText = String(localized: "Connect a phone with KDE Connect to send this text from it.")
            alert.runModal()
        }
    }

    /// Phones first: a tablet or computer may be paired but can rarely text.
    /// Anything connected when there's no phone, since some tablets can.
    static func phones(in devices: [DeviceViewModel]) -> [DeviceViewModel] {
        let phones = devices.filter { $0.isConnected && $0.deviceType == .phone }
        return phones.isEmpty ? devices.filter(\.isConnected) : phones
    }

    private static func route(_ link: SMSLink, candidates: [DeviceViewModel], appModel: PairfoilAppModel) {
        guard let device = candidates.count == 1 ? candidates[0] : choose(from: candidates) else { return }
        device.messages.open(link)
        appModel.openMessages(deviceId: device.id)
    }

    /// Asks which phone should send it.
    private static func choose(from devices: [DeviceViewModel]) -> DeviceViewModel? {
        PhonePicker.ask(String(localized: "Which phone should send this text?"),
                        detail: String(localized: "The message opens in Messages for you to check and send."),
                        button: String(localized: "Open"), among: devices)
    }
}
