//
//  RemoteKey.swift
//  Pairfoil
//
//  One key press for the phone's KDE Connect keyboard, as KDE's
//  remotekeyboard plugin sends it (plugins/remotekeyboard), and how a key
//  pressed on this Mac becomes one. Kept apart from the plugin and the view
//  so it can be tested without a phone or a window.
//

import AppKit

nonisolated struct RemoteKey: Equatable, Sendable {
    /// Text to type. Empty for a special key.
    var key = ""
    /// KDE's special key code, 0 for none (`specialKeysMap` in
    /// remotekeyboardplugin.cpp, the same table the mousepad reads).
    var specialKey = 0
    var shift = false
    var ctrl = false
    var alt = false
    var `super` = false

    /// KDE's special key codes. Only the ones a Mac keyboard has.
    enum Special: Int, CaseIterable {
        case backspace = 1, tab = 2
        case left = 4, up = 5, right = 6, down = 7
        case pageUp = 8, pageDown = 9, home = 10, end = 11
        case `return` = 12, delete = 13, escape = 14
        case f1 = 21, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
    }

    init(key: String = "", specialKey: Int = 0, shift: Bool = false, ctrl: Bool = false,
         alt: Bool = false, super: Bool = false) {
        self.key = key
        self.specialKey = specialKey
        self.shift = shift
        self.ctrl = ctrl
        self.alt = alt
        self.super = `super`
    }

    init(_ special: Special, shift: Bool = false, ctrl: Bool = false, alt: Bool = false) {
        self.init(specialKey: special.rawValue, shift: shift, ctrl: ctrl, alt: alt)
    }

    /// Pasted or dropped text, typed in one go. The phone's keyboard commits
    /// a `key` of any length as it is, so a paste is one packet, not one per
    /// character. Line endings become the phone's.
    static func text(_ text: String) -> RemoteKey? {
        let normalised = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return normalised.isEmpty ? nil : RemoteKey(key: normalised)
    }

    /// The `kdeconnect.mousepad.request` KDE's sendKeyPress builds: every
    /// field, always, so the phone never falls back to a default it reads
    /// differently. `sendAck` asks the phone to echo the key back, which is
    /// how the panel shows what arrived.
    func packet(sendAck: Bool = true) -> NetworkPacket {
        NetworkPacket(type: PacketType.mousepadRequest, body: [
            "key": key,
            "specialKey": specialKey,
            "shift": shift,
            "ctrl": ctrl,
            "alt": alt,
            "super": self.super,
            "sendAck": sendAck,
        ])
    }

    /// The key a `kdeconnect.mousepad.echo` repeats. Nil for an echo without
    /// `isAck` and `key`, which KDE's reader drops as invalid too.
    init?(echo packet: NetworkPacket) {
        guard packet.type == PacketType.mousepadEcho, packet.has("isAck"), let key = packet.string(for: "key") else { return nil }
        self.init(key: key, specialKey: packet.int(for: "specialKey"), shift: packet.bool(for: "shift"),
                  ctrl: packet.bool(for: "ctrl"), alt: packet.bool(for: "alt"), super: packet.bool(for: "super"))
    }
}

// MARK: - From this Mac's keyboard

nonisolated extension RemoteKey {
    /// What a key pressed in the Type on Phone panel does.
    enum Input: Equatable {
        /// Goes to the phone.
        case send(RemoteKey)
        /// ⌘V: this Mac's clipboard goes to the phone as text.
        case paste
        /// Stays on the Mac: Escape closes the panel, and ⌘W, ⌘Q and the
        /// other menu shortcuts keep working.
        case ignore
    }

    private static let escapeKeyCode: UInt16 = 53

    /// Shortcuts the phone's keyboard acts on with Ctrl, which a Mac user
    /// presses with ⌘: select all, copy, cut, undo and redo.
    private static let commandShortcuts: Set<String> = ["a", "c", "x", "z", "y"]

    /// Translates a key press. Takes the pieces of an NSEvent rather than the
    /// event, so tests can make one.
    ///
    /// Mac habits are turned into the phone's: ⌘ shortcuts into Ctrl ones,
    /// ⌥ arrows and ⌥⌫ (by word) into Ctrl ones as on Android and Linux, and
    /// ⌘← ⌘→ into Home and End. ⌥ on its own types a character (é, ü, ©) on
    /// a Mac, so it's sent as that text, not as Alt.
    static func input(characters: String?, charactersIgnoringModifiers: String?,
                      specialKey: NSEvent.SpecialKey?, keyCode: UInt16,
                      modifiers: NSEvent.ModifierFlags) -> Input {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        let shift = flags.contains(.shift)
        let control = flags.contains(.control)
        let option = flags.contains(.option)
        let command = flags.contains(.command)

        if keyCode == escapeKeyCode { return .ignore }

        if let special = specialKey.flatMap(Self.special(for:)) {
            var shift = shift
            if specialKey == .backTab { shift = true }
            if command {
                switch special {
                case .left: return .send(RemoteKey(.home, shift: shift))
                case .right: return .send(RemoteKey(.end, shift: shift))
                case .up: return .send(RemoteKey(.home, shift: shift, ctrl: true))
                case .down: return .send(RemoteKey(.end, shift: shift, ctrl: true))
                default: return .ignore
                }
            }
            if option, [.left, .right, .backspace, .delete].contains(special) {
                return .send(RemoteKey(special, shift: shift, ctrl: true))
            }
            return .send(RemoteKey(special, shift: shift, ctrl: control, alt: option))
        }

        let base = (charactersIgnoringModifiers ?? "").lowercased()
        if command {
            if base == "v", !control, !option { return .paste }
            if commandShortcuts.contains(base), !control, !option {
                return .send(RemoteKey(key: base, shift: shift, ctrl: true))
            }
            return .ignore
        }
        // With Ctrl the characters are control codes; send the key's own
        // letter, as KDE does when Qt gives it something unprintable.
        if control {
            guard !base.isEmpty, !Self.isFunctionKey(base) else { return .ignore }
            return .send(RemoteKey(key: base, shift: shift, ctrl: true))
        }
        let text = String((characters ?? "").unicodeScalars.filter { !Self.isUnprintable($0) }.map(Character.init))
        guard !text.isEmpty else { return .ignore }
        return .send(RemoteKey(key: text, shift: shift))
    }

    private static func special(for key: NSEvent.SpecialKey) -> Special? {
        switch key {
        // The Mac's Delete key is Backspace; its ⌦ is Delete.
        case .delete, .backspace: .backspace
        case .deleteForward: .delete
        case .tab, .backTab: .tab
        case .carriageReturn, .enter, .newline: .return
        case .leftArrow: .left
        case .upArrow: .up
        case .rightArrow: .right
        case .downArrow: .down
        case .pageUp: .pageUp
        case .pageDown: .pageDown
        case .home: .home
        case .end: .end
        case .f1: .f1
        case .f2: .f2
        case .f3: .f3
        case .f4: .f4
        case .f5: .f5
        case .f6: .f6
        case .f7: .f7
        case .f8: .f8
        case .f9: .f9
        case .f10: .f10
        case .f11: .f11
        case .f12: .f12
        default: nil
        }
    }

    /// AppKit's function keys arrive as characters in a private-use range,
    /// which the phone would type as boxes.
    private static func isFunctionKey(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0xF700...0xF8FF).contains($0.value) }
    }

    private static func isUnprintable(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || scalar.value == 0x7F || (0xF700...0xF8FF).contains(scalar.value)
    }
}

// MARK: - What the phone echoed

/// The text the phone says it typed, rebuilt from its echoes the way KDE's
/// RemoteKeyboard field does (declarativeplugin/qml/RemoteKeyboard.qml): the
/// panel shows this rather than what was pressed, so a key that never
/// reached the phone doesn't look typed.
nonisolated struct RemoteKeyboardEcho: Equatable, Sendable {
    private(set) var characters: [Character] = []
    private(set) var cursor = 0

    var text: String { String(characters) }

    /// Kept short: it's a reminder of the last few words, not a copy of the
    /// phone's text box.
    static let limit = 200

    mutating func apply(_ key: RemoteKey) {
        switch RemoteKey.Special(rawValue: key.specialKey) {
        case .return, .escape:
            characters = []
            cursor = 0
        case .left:
            cursor = max(0, cursor - 1)
        case .right:
            cursor = min(characters.count, cursor + 1)
        case .backspace:
            if cursor > 0 {
                characters.remove(at: cursor - 1)
                cursor -= 1
            }
        case .delete:
            if cursor < characters.count { characters.remove(at: cursor) }
        case .home:
            cursor = 0
        case .end:
            cursor = characters.count
        default:
            // Shortcuts change the phone's text in ways this can't follow.
            guard key.specialKey == 0, !key.ctrl, !key.alt, !key.super else { return }
            let typed = key.key.filter { !($0.asciiValue.map { $0 < 0x20 } ?? false) || $0 == "\n" }
            guard !typed.isEmpty else { return }
            characters.insert(contentsOf: typed, at: cursor)
            cursor += typed.count
            if characters.count > Self.limit {
                let excess = characters.count - Self.limit
                characters.removeFirst(excess)
                cursor = max(0, cursor - excess)
            }
        }
    }
}
