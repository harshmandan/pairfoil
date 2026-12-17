//
//  KeyStrokes.swift
//  Pairfoil
//
//  Turns a mousepad key packet into the key presses to post. Kept apart from
//  InputSynthesizer, which posts them, so it can be tested without
//  Accessibility access.
//

import CoreGraphics
import Carbon.HIToolbox

nonisolated enum KeyStrokes {
    /// One press, posted as a key-down and a key-up with the same flags.
    enum Stroke: Equatable {
        /// A real key: special keys, and shortcuts such as ⌘C.
        case key(CGKeyCode, CGEventFlags)
        /// Text, typed as a Unicode string on whatever key, so any
        /// character works on any layout.
        case text([UniChar], CGEventFlags)
    }

    struct Modifiers: OptionSet, Equatable {
        let rawValue: Int
        static let control = Modifiers(rawValue: 1 << 0)
        static let option = Modifiers(rawValue: 1 << 1)
        static let shift = Modifiers(rawValue: 1 << 2)
        static let command = Modifiers(rawValue: 1 << 3)

        var flags: CGEventFlags {
            var flags: CGEventFlags = []
            if contains(.control) { flags.insert(.maskControl) }
            if contains(.option) { flags.insert(.maskAlternate) }
            if contains(.shift) { flags.insert(.maskShift) }
            if contains(.command) { flags.insert(.maskCommand) }
            return flags
        }

        /// The modifier keys themselves and their flags, in the order they go down.
        var keys: [(code: CGKeyCode, flag: CGEventFlags)] {
            let all: [(Modifiers, Int, CGEventFlags)] = [
                (.control, kVK_Control, .maskControl), (.option, kVK_Option, .maskAlternate),
                (.shift, kVK_Shift, .maskShift), (.command, kVK_Command, .maskCommand),
            ]
            return all.filter { contains($0.0) }.map { (CGKeyCode($0.1), $0.2) }
        }
    }

    /// CGEventKeyboardSetUnicodeString takes at most 20 UTF-16 units per event.
    static let maximumUnitsPerEvent = 20

    /// The presses for a packet's `key` text or `specialKey` code, with its
    /// modifiers. `layout` maps a character to the key that types it on the
    /// Mac's current keyboard layout.
    static func strokes(key: String, specialKey: CGKeyCode?, modifiers: Modifiers,
                        layout: [String: CGKeyCode]) -> [Stroke] {
        if let specialKey {
            return [.key(specialKey, modifiers.flags)]
        }
        // With ⌃, ⌥ or ⌘ held the phone means a shortcut, and apps match
        // shortcuts by key code: typed as text on key 0, ⌘C would reach them
        // as ⌘A, since key 0 is the A key.
        if !modifiers.isDisjoint(with: [.control, .option, .command]), key.count == 1,
           let code = keyCode(for: key, layout: layout) {
            return [.key(code, modifiers.flags)]
        }
        // Text carries no modifiers of its own: Shift is already in the
        // character, and a stray flag could turn a letter into a shortcut.
        let flags = modifiers.isDisjoint(with: [.control, .option, .command]) ? [] : modifiers.flags
        return graphemeChunks(key).map { .text($0, flags) }
    }

    /// The text as one event per grapheme cluster, so an emoji or a letter
    /// with combining accents arrives whole instead of as halves that apps
    /// show as garbage. A cluster longer than one event allows (rare: a
    /// long run of combining marks) is split at scalar boundaries.
    static func graphemeChunks(_ text: String) -> [[UniChar]] {
        var chunks: [[UniChar]] = []
        for character in text {
            let units = Array(String(character).utf16)
            if units.count <= maximumUnitsPerEvent {
                chunks.append(units)
                continue
            }
            var chunk: [UniChar] = []
            for scalar in character.unicodeScalars {
                let scalarUnits = Array(String(scalar).utf16)
                if chunk.count + scalarUnits.count > maximumUnitsPerEvent {
                    chunks.append(chunk)
                    chunk = []
                }
                chunk += scalarUnits
            }
            if !chunk.isEmpty { chunks.append(chunk) }
        }
        return chunks
    }

    /// The key that types `character`: from the current layout first, so ⌘Z
    /// on a German keyboard is the key labelled Z, then the US ANSI position.
    static func keyCode(for character: String, layout: [String: CGKeyCode]) -> CGKeyCode? {
        let lower = character.lowercased()
        return layout[lower] ?? ansiKeyCodes[lower]
    }

    /// Letters, digits and common punctuation on a US keyboard, for when the
    /// layout can't be read.
    static let ansiKeyCodes: [String: CGKeyCode] = {
        let table: [(String, Int)] = [
            ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D), ("e", kVK_ANSI_E),
            ("f", kVK_ANSI_F), ("g", kVK_ANSI_G), ("h", kVK_ANSI_H), ("i", kVK_ANSI_I), ("j", kVK_ANSI_J),
            ("k", kVK_ANSI_K), ("l", kVK_ANSI_L), ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O),
            ("p", kVK_ANSI_P), ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T),
            ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X), ("y", kVK_ANSI_Y),
            ("z", kVK_ANSI_Z),
            ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3), ("4", kVK_ANSI_4),
            ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8), ("9", kVK_ANSI_9),
            ("-", kVK_ANSI_Minus), ("=", kVK_ANSI_Equal), ("[", kVK_ANSI_LeftBracket), ("]", kVK_ANSI_RightBracket),
            (";", kVK_ANSI_Semicolon), ("'", kVK_ANSI_Quote), (",", kVK_ANSI_Comma), (".", kVK_ANSI_Period),
            ("/", kVK_ANSI_Slash), ("\\", kVK_ANSI_Backslash), ("`", kVK_ANSI_Grave), (" ", kVK_Space),
        ]
        return Dictionary(uniqueKeysWithValues: table.map { ($0.0, CGKeyCode($0.1)) })
    }()
}
