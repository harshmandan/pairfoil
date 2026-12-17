//
//  MenuQuickActions.swift
//  Pairfoil
//
//  Ring, Send Files, Clipboard and Pointer, the same in both menu styles:
//  which a phone has, what each says and does. The styles draw the buttons.
//

import SwiftUI

struct MenuQuickAction: Identifiable {
    enum Kind { case ring, sendFiles, clipboard, pointer }

    let id: Kind
    let title: String
    /// Under the title in the classic menu.
    let state: String
    let systemImage: String
    var isOn = false
    var isEnabled = true
    let help: String
}

extension MenuModel {
    /// What can be done with the phone now, in order.
    func quickActions(on device: DeviceViewModel, isPointerOpen: Bool = false) -> [MenuQuickAction] {
        var actions: [MenuQuickAction] = []
        if DeviceAction.findPhone.isAvailable(on: device) {
            let isRinging = isRinging(device)
            actions.append(MenuQuickAction(
                id: .ring, title: String(localized: "Ring"),
                state: isRinging ? String(localized: "Ringing") : String(localized: "Find Phone"),
                systemImage: DeviceAction.findPhone.systemImage, isOn: isRinging,
                help: DeviceAction.findPhone.help(for: device)))
        }
        if DeviceAction.sendFiles.isAvailable(on: device) {
            actions.append(MenuQuickAction(
                id: .sendFiles, title: DeviceAction.sendFiles.title, state: String(localized: "Choose"),
                systemImage: DeviceAction.sendFiles.systemImage, help: DeviceAction.sendFiles.help(for: device)))
        }
        if DeviceAction.sendClipboard.isAvailable(on: device) {
            let text = clipboardPreview.flatMap { $0.isEmpty ? nil : $0 }
            actions.append(MenuQuickAction(
                id: .clipboard, title: String(localized: "Clipboard"), state: String(localized: "Send to Phone"),
                systemImage: DeviceAction.sendClipboard.systemImage, isEnabled: text != nil,
                // Says what it would send, so there's no guessing which way it goes.
                help: text.map { String(localized: "Send “\($0)” to \(device.name)") }
                    ?? String(localized: "Nothing copied on this Mac")))
        }
        if device.isConnected && device.isPluginEnabled(.remotecontrol) {
            actions.append(MenuQuickAction(
                id: .pointer, title: String(localized: "Pointer"),
                state: isPointerOpen ? String(localized: "On") : String(localized: "Off"),
                systemImage: "cursorarrow.motionlines", isOn: isPointerOpen,
                help: String(localized: "Move the pointer on \(device.name) from this Mac")))
        }
        return actions
    }
}

/// The phone's quick actions, each drawn by `control` with what it does.
/// Goes in the style's own row or grid.
struct MenuQuickActions<Control: View>: View {
    let device: DeviceViewModel
    let menu: MenuModel
    @ViewBuilder let control: (MenuQuickAction, @escaping () -> Void) -> Control
    @State private var isShowingPointer = false

    var body: some View {
        ForEach(menu.quickActions(on: device, isPointerOpen: isShowingPointer)) { action in
            control(action) { perform(action.id) }
                .disabled(!action.isEnabled)
                .popover(isPresented: action.id == .pointer ? $isShowingPointer : .constant(false), arrowEdge: .bottom) {
                    PhonePointerPanel(device: device)
                }
                .help(action.help)
        }
    }

    private func perform(_ action: MenuQuickAction.Kind) {
        switch action {
        case .ring:
            menu.ring(device)
        case .sendFiles:
            menu.actions.close()
            DeviceAction.sendFiles.perform(on: device)
        case .clipboard:
            menu.actions.close()
            DeviceAction.sendClipboard.perform(on: device)
        case .pointer:
            isShowingPointer.toggle()
        }
    }
}
