//
//  PairRequestWindow.swift
//  Pairfoil
//
//  A phone asking to pair, in a small floating panel of its own, as macOS
//  shows a Bluetooth pairing request: it appears whether or not Pairfoil's
//  window is open, and without taking focus from the app in use. The
//  notification banner may be off, and a request only in the menu bar went
//  unseen.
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
            // Non-activating: it floats above the app in use, which keeps
            // focus until the panel is clicked.
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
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
        panel.orderFrontRegardless()
        self.panel = panel
        shownID = request.id
    }

    private func close() {
        panel?.close()
        panel = nil
        shownID = nil
    }
}
