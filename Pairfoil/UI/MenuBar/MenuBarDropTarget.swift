//
//  MenuBarDropTarget.swift
//  Pairfoil
//
//  Files dropped on the menu bar icon go to the phone, as they do when
//  dropped on the open popover.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What the menu bar label shows while files are dragged over the icon.
@MainActor @Observable
final class MenuBarDropState {
    static let shared = MenuBarDropState()
    /// The phone's name while a drop would go to it; nil otherwise.
    var targetName: String?
}

/// What a drop on the icon or on either menu sends, and to which phone.
enum MenuBarDrop {
    /// The phone, unless it can't take files: away, or with Share off. The
    /// drop is then refused, where it used to be taken and go nowhere.
    static func target(_ device: DeviceViewModel?) -> DeviceViewModel? {
        device.flatMap { DeviceAction.sendFiles.isAvailable(on: $0) ? $0 : nil }
    }

    /// The files on a drag's pasteboard; links and text aren't sent.
    static func files(on pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}

extension View {
    /// Takes files dropped on an open menu, and sends them to `target`.
    func takesFileDrops(to target: DeviceViewModel?, isTargeted: Binding<Bool>) -> some View {
        onDrop(of: [.fileURL], delegate: MenuFileDrop(target: target, isTargeted: isTargeted))
    }
}

/// Files dropped on an open menu. A delegate, not `dropDestination`, which
/// can't refuse a drag before it's dropped.
private struct MenuFileDrop: DropDelegate {
    let target: DeviceViewModel?
    @Binding var isTargeted: Bool

    private var files: [URL] { MenuBarDrop.files(on: NSPasteboard(name: .drag)) }

    func validateDrop(info: DropInfo) -> Bool { target != nil && !files.isEmpty }
    func dropEntered(info: DropInfo) { isTargeted = true }
    func dropExited(info: DropInfo) { isTargeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: target == nil ? .forbidden : .copy) }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        let files = files
        guard let target, !files.isEmpty else { return false }
        RefusalNotice.post(target.sendFiles(files))
        return true
    }
}

/// A clear view laid over the status item's button, which takes the drops.
/// Clicks pass straight to the button underneath.
@MainActor
final class MenuBarDropView: NSView {
    private weak var button: NSStatusBarButton?
    private let appModel: PairfoilAppModel

    init(button: NSStatusBarButton, appModel: PairfoilAppModel) {
        self.button = button
        self.appModel = appModel
        super.init(frame: button.bounds)
        autoresizingMask = [.width, .height]
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    // The button runs its own tracking loop from mouseDown, so forwarding
    // the down event is enough for the popover to open as before.
    override func mouseDown(with event: NSEvent) { button?.mouseDown(with: event) }
    override func rightMouseDown(with event: NSEvent) { button?.rightMouseDown(with: event) }
    override func otherMouseDown(with event: NSEvent) { button?.otherMouseDown(with: event) }

    private var target: DeviceViewModel? { MenuBarDrop.target(appModel.primaryDevice) }

    private func operation(for sender: NSDraggingInfo) -> NSDragOperation {
        guard let target, !files(from: sender).isEmpty else {
            MenuBarDropState.shared.targetName = nil
            return []
        }
        MenuBarDropState.shared.targetName = target.name
        return .copy
    }

    private func files(from sender: NSDraggingInfo) -> [URL] { MenuBarDrop.files(on: sender.draggingPasteboard) }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { operation(for: sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation(for: sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { MenuBarDropState.shared.targetName = nil }
    override func draggingEnded(_ sender: NSDraggingInfo) { MenuBarDropState.shared.targetName = nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        MenuBarDropState.shared.targetName = nil
        let files = files(from: sender)
        guard let target, !files.isEmpty else { return false }
        RefusalNotice.post(target.sendFiles(files))
        return true
    }
}
