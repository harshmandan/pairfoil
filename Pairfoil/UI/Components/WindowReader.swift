//
//  WindowReader.swift
//  Pairfoil
//
//  The AppKit window a SwiftUI view is in, for the few things only the
//  window can say: whether it's the one that became key, or is closing.
//

import SwiftUI
import AppKit

/// Holds a window without keeping it alive, and without being observed:
/// knowing the window never needs to redraw anything.
final class WindowReference {
    weak var window: NSWindow?

    /// Whether a window notification is about this window.
    func isSender(of notification: Notification) -> Bool {
        guard let window else { return false }
        return (notification.object as? NSWindow) === window
    }
}

extension View {
    /// Keeps `reference` pointing at the window this view is in.
    func readingWindow(into reference: WindowReference) -> some View {
        background(WindowReader(reference: reference))
    }
}

private struct WindowReader: NSViewRepresentable {
    let reference: WindowReference

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.reference = reference
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.reference = reference
        reference.window = view.window
    }

    final class ReaderView: NSView {
        var reference: WindowReference?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reference?.window = window
        }
    }
}
