//
//  MenuBarDropTarget.swift
//  Pairfoil
//
//  Files dropped on the menu bar icon go to the phone, as they do when
//  dropped on the open popover.
//

import AppKit
import Observation

/// What the menu bar label shows while files are dragged over the icon.
@MainActor @Observable
final class MenuBarDropState {
    static let shared = MenuBarDropState()
    /// The phone's name while a drop would go to it; nil otherwise.
    var targetName: String?
}

/// Pure so tests can reach it: which file URLs a drop sends.
enum MenuBarDrop {
    static func files(in urls: [URL]) -> [URL] { urls.filter(\.isFileURL) }
}

/// A clear view laid over the status item's button. `MenuBarExtra` keeps its
/// `NSStatusItem` to itself, so the view finds the button among the app's
/// windows and covers it. Clicks pass straight to the button underneath.
@MainActor
final class MenuBarDropView: NSView {
    private weak var button: NSStatusBarButton?
    private let appModel: PairfoilAppModel

    private init(button: NSStatusBarButton, appModel: PairfoilAppModel) {
        self.button = button
        self.appModel = appModel
        super.init(frame: button.bounds)
        autoresizingMask = [.width, .height]
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    /// Covers the status item's button once it exists. Safe to call again:
    /// a button that already has the view is left alone.
    static func install(appModel: PairfoilAppModel) -> Bool {
        guard let button = NSApp.windows.lazy.compactMap({ statusButton(in: $0.contentView) }).first else {
            return false
        }
        if !button.subviews.contains(where: { $0 is MenuBarDropView }) {
            button.addSubview(MenuBarDropView(button: button, appModel: appModel))
        }
        return true
    }

    private static func statusButton(in view: NSView?) -> NSStatusBarButton? {
        guard let view else { return nil }
        if let button = view as? NSStatusBarButton { return button }
        for subview in view.subviews {
            if let button = statusButton(in: subview) { return button }
        }
        return nil
    }

    // The button runs its own tracking loop from mouseDown, so forwarding
    // the down event is enough for the popover to open as before.
    override func mouseDown(with event: NSEvent) { button?.mouseDown(with: event) }
    override func rightMouseDown(with event: NSEvent) { button?.rightMouseDown(with: event) }
    override func otherMouseDown(with event: NSEvent) { button?.otherMouseDown(with: event) }

    private var target: DeviceViewModel? {
        guard let device = appModel.primaryDevice, device.isConnected else { return nil }
        return device
    }

    private func operation(for sender: NSDraggingInfo) -> NSDragOperation {
        guard let target, !files(from: sender).isEmpty else {
            MenuBarDropState.shared.targetName = nil
            return []
        }
        MenuBarDropState.shared.targetName = target.name
        return .copy
    }

    private func files(from sender: NSDraggingInfo) -> [URL] {
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        return MenuBarDrop.files(in: urls)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { operation(for: sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation(for: sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { MenuBarDropState.shared.targetName = nil }
    override func draggingEnded(_ sender: NSDraggingInfo) { MenuBarDropState.shared.targetName = nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        MenuBarDropState.shared.targetName = nil
        let files = files(from: sender)
        guard let target, !files.isEmpty else { return false }
        target.sendFiles(files)
        return true
    }
}
