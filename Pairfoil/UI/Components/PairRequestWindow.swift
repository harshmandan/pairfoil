//
//  PairRequestWindow.swift
//  Pairfoil
//
//  A phone asking to pair, in a window of its own on top of everything and
//  focused, as macOS shows a Bluetooth pairing request. It's the one place
//  a request shows: the notification banner may be off, and a request in
//  the menu bar went unseen. The request has to be answered on the phone
//  within seconds, so it takes focus.
//

import AppKit
import SwiftUI

@MainActor
final class PairRequestWindow {
    static let shared = PairRequestWindow()

    private var panel: NSPanel?
    private var shownID: String?

    /// Shows `request`, replaces one already shown, or closes the panel
    /// when it's nil (answered, withdrawn or timed out).
    func show(_ request: PairRequestViewModel?, appModel: PairfoilAppModel) {
        guard let request else { return close() }
        if shownID == request.id, panel != nil { return }
        close()
        let view = PairRequestSheet(
            request: request,
            onAccept: { appModel.acceptIncomingPairRequest(request) },
            onDecline: { appModel.rejectIncomingPairRequest() }
        )
        let hosting = NSHostingView(rootView: view)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = hosting
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        shownID = request.id
    }

    private func close() {
        panel?.close()
        panel = nil
        shownID = nil
    }
}
