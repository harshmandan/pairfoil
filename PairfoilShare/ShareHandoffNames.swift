//
//  ShareHandoffNames.swift
//  PairfoilShare, and Pairfoil
//
//  What the Share-menu extension and the app call the things they pass each
//  other. Built into both, so the two can't drift apart: ShareHandoff
//  writes, the app's ShareInbox reads.
//

import AppKit

nonisolated enum ShareHandoffNames {
    /// Carries the shared items from the extension to the app.
    static let itemsPasteboard = NSPasteboard.Name("com.harshmandan.Pairfoil.share")
    /// The connected devices, published by the app for the extension's "Send
    /// to" chooser.
    static let devicesPasteboard = NSPasteboard.Name("com.harshmandan.Pairfoil.devices")
    /// Tells a running app that items are waiting.
    static let notification = Notification.Name("com.harshmandan.Pairfoil.shareRequest")

    /// What an item is.
    enum Kind: String { case file, data, url, text }

    enum Key {
        static let kind = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.kind")
        static let created = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.created")
        static let path = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.path")
        static let data = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.data")
        static let name = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.name")
        static let value = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.value")
        static let device = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.device")
        static let devices = NSPasteboard.PasteboardType("com.harshmandan.pairfoil.devices")
    }

    /// The fields of a published device.
    enum DeviceField {
        static let id = "id", name = "name", symbol = "symbol", share = "share"
    }
}
