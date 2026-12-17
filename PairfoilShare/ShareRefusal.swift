//
//  ShareRefusal.swift
//  PairfoilShare, and Pairfoil
//
//  Why something shared from the Share menu can't go to a device, and the
//  words for it. Built into both the extension, which says it in the share
//  sheet, and the app, which says it in a notification when the extension
//  couldn't know (Pairfoil wasn't running yet), so the two never disagree.
//  The app's own actions (ring, text, clipboard) give the same reasons.
//

import Foundation

nonisolated enum ShareRefusal: Error, Equatable, Sendable {
    /// No device is connected at all.
    case noDevice
    /// The device chosen in the share sheet has gone since.
    case disconnected(name: String)
    /// Share is turned off for the device in Settings › Devices, so the app
    /// would drop what it was handed.
    case shareOff(name: String)
    /// Another plugin, by the name Settings › Devices gives it, is turned
    /// off for the device.
    case pluginOff(plugin: String, name: String)
    /// No text to send: an empty message, or a clipboard without any.
    case noText

    /// A device the share could go to, as far as the refusal cares.
    struct Target: Equatable, Sendable {
        var name: String
        var isConnected: Bool
        var isShareOn: Bool
    }

    /// Why the share can't go to `target`, or nil when it can. Nil `target`
    /// means there was no device to pick.
    static func reason(for target: Target?) -> ShareRefusal? {
        guard let target else { return .noDevice }
        if !target.isConnected { return .disconnected(name: target.name) }
        if !target.isShareOn { return .shareOff(name: target.name) }
        return nil
    }

    var title: String {
        switch self {
        case .noDevice: String(localized: "No phone connected")
        case .disconnected(let name): String(localized: "\(name) isn't connected")
        case .shareOff(let name): String(localized: "Sharing is off for \(name)")
        case .pluginOff(let plugin, let name): String(localized: "\(plugin) is off for \(name)")
        case .noText: String(localized: "Nothing to send")
        }
    }

    var message: String {
        switch self {
        case .noDevice:
            String(localized: "Open KDE Connect on your phone, then share again.")
        case .disconnected:
            String(localized: "Open KDE Connect on the phone and try again, or pick another device.")
        case .shareOff:
            String(localized: "Turn on Share for it in Pairfoil's Settings, under Devices, then share again.")
        case .pluginOff(let plugin, _):
            String(localized: "Turn on \(plugin) for it in Pairfoil's Settings, under Devices, then try again.")
        case .noText:
            String(localized: "There's no text to send.")
        }
    }

    /// Both as one line, where there's no title.
    var explanation: String { "\(title). \(message)" }
}
