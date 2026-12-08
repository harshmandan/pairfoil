//
//  TypeOnPhonePanel.swift
//  Pairfoil
//
//  The Type on Phone popover: keys pressed here go to the phone's KDE
//  Connect keyboard, as in KDE's own remote keyboard field
//  (declarativeplugin/qml/RemoteKeyboard.qml).
//

import AppKit
import SwiftUI

struct TypeOnPhonePanel: View {
    let device: DeviceViewModel
    @State private var isFocused = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Type on \(device.name)")
                .font(.headline)

            if device.phoneKeyboardActive {
                keyField
                HStack {
                    Text("Return, Delete, the arrows and ⌘A, ⌘C, ⌘X, ⌘Z work too. Press Esc to stop.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Paste", systemImage: "doc.on.clipboard") { device.pasteOnPhone() }
                        .help("Type this Mac's clipboard on \(device.name)")
                }
            } else {
                // The phone only takes keys while its KDE Connect keyboard
                // is up; it says so on its own, so this updates by itself.
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "keyboard.badge.ellipsis")
                        .font(.title2)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Tap a text box on \(device.name) and switch to the KDE Connect keyboard. Typing starts here as soon as it's up.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
    }

    /// A box that looks like a text field but sends each key on: it shows
    /// what the phone echoed, not what was pressed.
    private var keyField: some View {
        ZStack(alignment: .leading) {
            Group {
                if device.phoneKeyboardEcho.isEmpty {
                    Text("Type here")
                        .foregroundStyle(.tertiary)
                } else {
                    Text(device.phoneKeyboardEcho)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .padding(.horizontal, 8)
            .accessibilityHidden(true)

            KeyCatcher(onKey: { device.typeOnPhone($0) },
                       onPaste: { device.pasteOnPhone() },
                       isFocused: $isFocused)
                .accessibilityLabel(Text("Keys for \(device.name)"))
                .accessibilityValue(Text(device.phoneKeyboardEcho))
        }
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .background(.background, in: .rect(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: isFocused ? 2 : 1)
        }
    }
}

/// Takes key presses while it has focus and hands them on, translated for
/// the phone. An AppKit view because SwiftUI's key handling doesn't see ⌘
/// shortcuts before the menus do, nor the special keys a text field eats.
private struct KeyCatcher: NSViewRepresentable {
    let onKey: (RemoteKey) -> Void
    let onPaste: () -> Void
    @Binding var isFocused: Bool

    func makeNSView(context: Context) -> KeyCatcherView {
        let view = KeyCatcherView()
        update(view)
        return view
    }

    func updateNSView(_ view: KeyCatcherView, context: Context) {
        update(view)
    }

    private func update(_ view: KeyCatcherView) {
        view.onKey = onKey
        view.onPaste = onPaste
        let focus = $isFocused
        view.onFocusChange = { focus.wrappedValue = $0 }
    }
}

final class KeyCatcherView: NSView {
    var onKey: (RemoteKey) -> Void = { _ in }
    var onPaste: () -> Void = {}
    var onFocusChange: (Bool) -> Void = { _ in }

    override var acceptsFirstResponder: Bool { true }

    /// Takes focus as the popover opens, so typing works without a click.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window === window else { return }
            window.makeFirstResponder(self)
        }
    }

    override func becomeFirstResponder() -> Bool {
        onFocusChange(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        onFocusChange(false)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        if !handle(event) { super.keyDown(with: event) }
    }

    /// ⌘ shortcuts come here first. Only while this view has focus: AppKit
    /// offers them to every view in the window.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        return handle(event) || super.performKeyEquivalent(with: event)
    }

    /// Edit › Paste, when the menu has it.
    @objc func paste(_ sender: Any?) {
        onPaste()
    }

    private func handle(_ event: NSEvent) -> Bool {
        switch RemoteKey.input(characters: event.characters,
                               charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                               specialKey: event.specialKey, keyCode: event.keyCode,
                               modifiers: event.modifierFlags) {
        case .send(let key):
            onKey(key)
            return true
        case .paste:
            onPaste()
            return true
        case .ignore:
            return false
        }
    }
}

#if DEBUG
#Preview {
    TypeOnPhonePanel(device: .mockConnectedPhone())
}
#endif
