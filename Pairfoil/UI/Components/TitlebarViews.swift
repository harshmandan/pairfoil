//
//  TitlebarViews.swift
//  Pairfoil
//
//  For pages under the window's toolbar. The toolbar lies over the page,
//  with a backing of its own, and takes the pointer before SwiftUI's views
//  see it.
//

import AppKit
import SwiftUI

extension View {
    /// No system backing under the toolbar while this view is in the
    /// window; as it was once the view goes. Pages draw their own once
    /// scrolled (`pageScrollEdge`). macOS shows its backing over a page with
    /// nothing to scroll, such as an empty one, and cuts Messages off at the
    /// toolbar's height.
    func clearTitlebar() -> some View {
        background(ClearTitlebar().accessibilityHidden(true))
    }

    /// Whether the pointer is over the view, under the toolbar or not.
    /// SwiftUI's `onHover` isn't told about the part the toolbar covers.
    /// `inAnyApp` also reports it while another app is in front, for a
    /// floating card.
    func onHoverUnderToolbar(inAnyApp: Bool = false, _ action: @escaping (Bool) -> Void) -> some View {
        background(HoverArea(inAnyApp: inAnyApp, action: action).accessibilityHidden(true))
    }
}

private struct ClearTitlebar: NSViewRepresentable {
    final class Marker: NSView {
        private weak var cleared: NSWindow?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            guard newWindow !== cleared else { return }
            cleared?.titlebarAppearsTransparent = false
            cleared = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Only undone if this is what cleared it.
            guard let window, !window.titlebarAppearsTransparent else { return }
            window.titlebarAppearsTransparent = true
            cleared = window
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {}
}

private struct HoverArea: NSViewRepresentable {
    let inAnyApp: Bool
    let action: (Bool) -> Void

    final class Area: NSView {
        var action: (Bool) -> Void = { _ in }
        var inAnyApp = false

        /// The view's own bounds, not its visible rect: a view hosted in
        /// SwiftUI doesn't clip, and its visible rect ran the pane's height.
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, inAnyApp ? .activeAlways : .activeInActiveApp], owner: self))
        }

        override func layout() {
            super.layout()
            updateTrackingAreas()
        }

        override func mouseEntered(with event: NSEvent) { action(true) }
        override func mouseExited(with event: NSEvent) { action(false) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Area {
        let area = Area()
        area.inAnyApp = inAnyApp
        return area
    }
    func updateNSView(_ view: Area, context: Context) { view.action = action }
}
