//
//  PairfoilShortcuts.swift
//  Pairfoil
//
//  Ready-made shortcuts: they appear under Pairfoil in the Shortcuts app and
//  in Spotlight without the user building anything. Every phrase has to
//  name the app; that's how the system tells apps' phrases apart.
//

import AppIntents

nonisolated struct PairfoilShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RingPhoneIntent(),
            phrases: [
                "Ring my phone with \(.applicationName)",
                "Find my phone with \(.applicationName)",
            ],
            shortTitle: "Ring Phone",
            systemImageName: "bell.and.waves.left.and.right")
        AppShortcut(
            intent: GetPhoneBatteryIntent(),
            phrases: [
                "Get my phone's battery with \(.applicationName)",
                "How much battery does my phone have in \(.applicationName)",
            ],
            shortTitle: "Phone Battery",
            systemImageName: "battery.75percent")
        AppShortcut(
            intent: ControlPhoneMediaIntent(),
            phrases: [
                "\(\.$action) on my phone with \(.applicationName)",
                "Control my phone's media with \(.applicationName)",
            ],
            shortTitle: "Phone Media",
            systemImageName: "playpause")
        AppShortcut(
            intent: SendClipboardToPhoneIntent(),
            phrases: [
                "Send my clipboard to my phone with \(.applicationName)",
                "Copy to my phone with \(.applicationName)",
            ],
            shortTitle: "Send Clipboard",
            systemImageName: "doc.on.clipboard")
        AppShortcut(
            intent: SendTextToPhoneIntent(),
            phrases: [
                "Send text to my phone with \(.applicationName)",
                "Send a link to my phone with \(.applicationName)",
            ],
            shortTitle: "Send Text or Link",
            systemImageName: "text.bubble")
        AppShortcut(
            intent: SendFileToPhoneIntent(),
            phrases: ["Send a file to my phone with \(.applicationName)"],
            shortTitle: "Send File",
            systemImageName: "arrow.up.doc")
        AppShortcut(
            intent: SendSMSIntent(),
            phrases: ["Send an SMS with \(.applicationName)"],
            shortTitle: "Send SMS",
            systemImageName: "message")
        AppShortcut(
            intent: OpenPhoneDriveIntent(),
            phrases: ["Open my phone's drive with \(.applicationName)"],
            shortTitle: "Open Phone Drive",
            systemImageName: "externaldrive")
    }
}
