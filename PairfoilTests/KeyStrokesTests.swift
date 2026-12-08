//
//  KeyStrokesTests.swift
//  PairfoilTests
//
//  The phone's keyboard, as key presses on the Mac.
//

import Carbon.HIToolbox
import CoreGraphics
import Testing
@testable import Pairfoil

@Suite struct KeyStrokesTests {
    private func units(_ text: String) -> [UniChar] { Array(text.utf16) }

    @Test func sendsWholeGraphemes() {
        // An emoji outside the BMP is a surrogate pair: one event, not two halves.
        #expect(KeyStrokes.graphemeChunks("a😀b") == [units("a"), units("😀"), units("b")])
        // A letter with a combining accent stays together.
        #expect(KeyStrokes.graphemeChunks("e\u{301}") == [units("e\u{301}")])
        // A family emoji joined with ZWJ, and a flag, are single characters.
        #expect(KeyStrokes.graphemeChunks("👨‍👩‍👧‍👦🇫🇷") == [units("👨‍👩‍👧‍👦"), units("🇫🇷")])
        #expect(KeyStrokes.graphemeChunks("").isEmpty)
    }

    @Test func splitsAGraphemeTooLongForOneEvent() {
        let long = "a" + String(repeating: "\u{301}", count: 30)
        let chunks = KeyStrokes.graphemeChunks(long)
        #expect(chunks.count == 2)
        #expect(chunks.allSatisfy { $0.count <= KeyStrokes.maximumUnitsPerEvent })
        #expect(chunks.flatMap { $0 } == units(long))
    }

    @Test func textIsTypedAsUnicodeWithoutModifiers() {
        let strokes = KeyStrokes.strokes(key: "Hé", specialKey: nil, modifiers: [.shift], layout: [:])
        #expect(strokes == [.text(units("H"), []), .text(units("é"), [])])
    }

    @Test func shortcutsUseTheRealKey() {
        // ⌘C must not arrive as key 0, which is the A key.
        #expect(KeyStrokes.strokes(key: "c", specialKey: nil, modifiers: [.command], layout: [:])
                == [.key(CGKeyCode(kVK_ANSI_C), .maskCommand)])
        #expect(KeyStrokes.strokes(key: "V", specialKey: nil, modifiers: [.control, .shift], layout: [:])
                == [.key(CGKeyCode(kVK_ANSI_V), [.maskControl, .maskShift])])
        #expect(KeyStrokes.strokes(key: "1", specialKey: nil, modifiers: [.option], layout: [:])
                == [.key(CGKeyCode(kVK_ANSI_1), .maskAlternate)])
    }

    @Test func shortcutsFollowTheMacsLayout() {
        // On a German layout Z and Y swap places.
        let qwertz: [String: CGKeyCode] = ["z": CGKeyCode(kVK_ANSI_Y), "y": CGKeyCode(kVK_ANSI_Z)]
        #expect(KeyStrokes.strokes(key: "z", specialKey: nil, modifiers: [.command], layout: qwertz)
                == [.key(CGKeyCode(kVK_ANSI_Y), .maskCommand)])
        // A letter the layout lacks (Cyrillic) falls back to the US position.
        #expect(KeyStrokes.keyCode(for: "c", layout: ["с": 8]) == CGKeyCode(kVK_ANSI_C))
    }

    @Test func aShortcutWithNoKeyFallsBackToText() {
        #expect(KeyStrokes.strokes(key: "😀", specialKey: nil, modifiers: [.command], layout: [:])
                == [.text(units("😀"), .maskCommand)])
    }

    @Test func specialKeysKeepTheirCodeAndModifiers() {
        #expect(KeyStrokes.strokes(key: "", specialKey: CGKeyCode(kVK_LeftArrow), modifiers: [.shift, .command], layout: [:])
                == [.key(CGKeyCode(kVK_LeftArrow), [.maskShift, .maskCommand])])
    }

    @Test func modifierKeysGoDownInOrder() {
        let keys = KeyStrokes.Modifiers([.command, .control]).keys
        #expect(keys.map(\.code) == [CGKeyCode(kVK_Control), CGKeyCode(kVK_Command)])
        #expect(keys.map(\.flag) == [.maskControl, .maskCommand])
    }
}
