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
        PhoneFilesController.shared.shouldTerminate()
    }
}
