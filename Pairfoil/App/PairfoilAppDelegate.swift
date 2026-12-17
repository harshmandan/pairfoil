//
//  PairfoilAppDelegate.swift
//  Pairfoil
//
//  The few AppKit callbacks SwiftUI's App doesn't offer.
//

import AppKit

final class PairfoilAppDelegate: NSObject, NSApplicationDelegate {
    /// Quitting waits for copies to the phone's drive that are still going,
    /// or for the user to say not to.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Which way it was asked to quit, for a quit nobody remembers: a
        // key or click names its event type; none is a signal or the system.
        let event = NSApp.currentEvent.map { "\($0.type)" } ?? "no event"
        PairfoilLog("[App] Quitting (\(event))")
        return PhoneFilesController.shared.shouldTerminate()
    }

    /// A menu bar app keeps running with its window closed. SwiftUI quits
    /// an app whose one Window scene closes, and the main window is that
    /// scene now the menu has its own status item.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// `sms:` links, when Pairfoil is the app chosen for them, open in
    /// Messages with the text ready to send.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let link = SMSLink(url: url) else { continue }
            SMSLinkRouter.open(link)
        }
    }
}
