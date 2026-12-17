//
//  PhonePicker.swift
//  Pairfoil
//

import AppKit

/// Asks which of several phones is meant, in a small alert.
enum PhonePicker {
    /// Nil if cancelled. Brings Pairfoil forward, so only for something the
    /// person just asked for.
    static func ask(_ question: String, detail: String = "", button: String, among devices: [DeviceViewModel]) -> DeviceViewModel? {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = question
        alert.informativeText = detail
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 26), pullsDown: false)
        // Item by item: addItems(withTitles:) drops repeated titles, and two
        // phones can have the same name.
        for device in devices { picker.menu?.addItem(NSMenuItem(title: device.name, action: nil, keyEquivalent: "")) }
        alert.accessoryView = picker
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn, devices.indices.contains(picker.indexOfSelectedItem) else { return nil }
        return devices[picker.indexOfSelectedItem]
    }
}
