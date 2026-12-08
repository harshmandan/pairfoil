//
//  ShareRefusal.swift
//  PairfoilShare, and Pairfoil
//
//  Why something shared from the Share menu can't go to a device, and the
//  words for it. Built into both the extension, which says it in the share
//  sheet, and the app, which says it in a notification when the extension
//  couldn't know (Pairfoil wasn't running yet), so the two never disagree.
//

import Foundation

nonisolated enum ShareRefusal: Equatable, Sendable {
    /// No device is connected at all.
    case noDevice
    /// The device chosen in the share sheet has gone since.
    case disconnected(name: String)
    /// Share is turned off for the device in Settings › Devices, so the app
    /// would drop what it was handed.
    case shareOff(name: String)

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
        }
    }

    var message: String {
        switch self {
        case .noDevice:
            String(localized: "Open KDE Connect on your phone, then share again.")
        case .disconnected:
            String(localized: "Open KDE Connect on the phone, or share again and pick another device.")
        case .shareOff:
            String(localized: "Turn on Share for it in Pairfoil's Settings, under Devices, then share again.")
        }
    }
}
