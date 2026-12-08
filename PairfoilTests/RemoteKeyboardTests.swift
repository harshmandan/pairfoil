//
//  RemoteKeyboardTests.swift
//  PairfoilTests
//
//  Typing on the phone: the key packets match KDE's remotekeyboard, keys
//  pressed on the Mac become the phone's, nothing goes while the phone's
//  KDE Connect keyboard is down, and its echoes rebuild what it typed.
//

import AppKit
import Foundation
import Testing
@testable import Pairfoil

@MainActor
struct RemoteKeyboardTests {
    private let phone = "a1b2c3d4e5f60718293a4b5c6d7e8f90"

    private func press(_ characters: String, ignoringModifiers: String? = nil, special: NSEvent.SpecialKey? = nil,
                       keyCode: UInt16 = 0, _ modifiers: NSEvent.ModifierFlags = []) -> RemoteKey.Input {
        RemoteKey.input(characters: characters, charactersIgnoringModifiers: ignoringModifiers ?? characters,
                        specialKey: special, keyCode: keyCode, modifiers: modifiers)
    }

    // MARK: - Packets

    @Test func keyPacketCarriesEveryFieldAsKDESendsIt() {
        let packet = RemoteKey(key: "a", shift: true).packet()
        #expect(packet.type == "kdeconnect.mousepad.request")
        #expect(packet.string(for: "key") == "a")
        #expect(packet.int(for: "specialKey") == 0)
        #expect(packet.bool(for: "shift"))
        #expect(!packet.bool(for: "ctrl", default: true))
        #expect(!packet.bool(for: "alt", default: true))
        #expect(!packet.bool(for: "super", default: true))
        #expect(packet.bool(for: "sendAck"))
        #expect(Set(packet.body.keys) == ["key", "specialKey", "shift", "ctrl", "alt", "super", "sendAck"])
    }

    @Test func specialKeysUseKDEsCodes() {
        #expect(RemoteKey(.backspace).packet().int(for: "specialKey") == 1)
        #expect(RemoteKey(.return).packet().int(for: "specialKey") == 12)
        #expect(RemoteKey(.left).packet().int(for: "specialKey") == 4)
        #expect(RemoteKey(.f5).packet().int(for: "specialKey") == 25)
        #expect(RemoteKey(.f12).packet().int(for: "specialKey") == 32)
        #expect(RemoteKey(.return).packet().string(for: "key") == "")
    }

    @Test func unicodeTravelsAsItIs() throws {
        let packet = try #require(RemoteKey.text("héllo 👋🏽 世界")).packet()
        let decoded = try NetworkPacket.unserialize(from: packet.serialize())
        #expect(decoded.string(for: "key") == "héllo 👋🏽 世界")
    }

    @Test func pasteIsOnePacketWithThePhonesLineEndings() {
        #expect(RemoteKey.text("one\r\ntwo\rthree") == RemoteKey(key: "one\ntwo\nthree"))
        #expect(RemoteKey.text("") == nil)
    }

    // MARK: - From the Mac's keyboard

    @Test func lettersAndShiftedLetters() {
        #expect(press("a") == .send(RemoteKey(key: "a")))
        #expect(press("A", ignoringModifiers: "A", .shift) == .send(RemoteKey(key: "A", shift: true)))
        #expect(press("é") == .send(RemoteKey(key: "é")))
    }

    @Test func optionTypesItsCharacterRatherThanAlt() {
        // ⌥E then E is é on a US layout; ⌥G is ©.
        #expect(press("©", ignoringModifiers: "g", .option) == .send(RemoteKey(key: "©")))
    }

    @Test func specialKeysFromTheMac() {
        #expect(press("\u{7F}", special: .delete, keyCode: 51) == .send(RemoteKey(.backspace)))
        #expect(press("\u{F728}", special: .deleteForward, keyCode: 117) == .send(RemoteKey(.delete)))
        #expect(press("\r", special: .carriageReturn, keyCode: 36) == .send(RemoteKey(.return)))
        #expect(press("\u{3}", special: .enter, keyCode: 76) == .send(RemoteKey(.return)))
        #expect(press("\u{F702}", special: .leftArrow, keyCode: 123, [.function, .numericPad])
                == .send(RemoteKey(.left)))
        #expect(press("\u{F703}", special: .rightArrow, keyCode: 124, .shift) == .send(RemoteKey(.right, shift: true)))
        #expect(press("\u{19}", special: .backTab, keyCode: 48, .shift) == .send(RemoteKey(.tab, shift: true)))
        #expect(press("\u{F708}", special: .f5, keyCode: 96) == .send(RemoteKey(.f5)))
    }

    @Test func macHabitsBecomeThePhones() {
        #expect(press("a", .command) == .send(RemoteKey(key: "a", ctrl: true)))
        #expect(press("c", .command) == .send(RemoteKey(key: "c", ctrl: true)))
        #expect(press("z", ignoringModifiers: "Z", [.command, .shift]) == .send(RemoteKey(key: "z", shift: true, ctrl: true)))
        #expect(press("\u{F702}", special: .leftArrow, keyCode: 123, .command) == .send(RemoteKey(.home)))
        #expect(press("\u{F703}", special: .rightArrow, keyCode: 124, [.command, .shift]) == .send(RemoteKey(.end, shift: true)))
        #expect(press("\u{F702}", special: .leftArrow, keyCode: 123, .option) == .send(RemoteKey(.left, ctrl: true)))
        #expect(press("\u{7F}", special: .delete, keyCode: 51, .option) == .send(RemoteKey(.backspace, ctrl: true)))
    }

    @Test func controlSendsTheKeysLetter() {
        #expect(press("\u{1}", ignoringModifiers: "a", .control) == .send(RemoteKey(key: "a", ctrl: true)))
    }

    @Test func pasteAndMenuShortcutsStayOnTheMac() {
        #expect(press("v", .command) == .paste)
        #expect(press("w", .command) == .ignore)
        #expect(press("q", .command) == .ignore)
        #expect(press("\u{1B}", keyCode: 53) == .ignore)
        #expect(press("\u{F704}", keyCode: 0) == .ignore)
    }

    // MARK: - The phone's keyboard state

    @Test func typingWaitsForThePhonesKeyboard() {
        let plugin = RemoteKeyboardPlugin()
        let keys = [RemoteKey(key: "a")]
        #expect(plugin.packets(for: keys, to: phone).isEmpty)

        plugin.receive(NetworkPacket(type: PacketType.mousepadKeyboardstate, body: ["state": true]), from: phone)
        #expect(plugin.isKeyboardActive(on: phone))
        #expect(plugin.packets(for: keys, to: phone).count == 1)
        // Only that phone.
        #expect(plugin.packets(for: keys, to: "another").isEmpty)

        plugin.receive(NetworkPacket(type: PacketType.mousepadKeyboardstate, body: ["state": false]), from: phone)
        #expect(plugin.packets(for: keys, to: phone).isEmpty)
    }

    @Test func forgettingTheDeviceDropsItsState() {
        let plugin = RemoteKeyboardPlugin()
        plugin.receive(NetworkPacket(type: PacketType.mousepadKeyboardstate, body: ["state": true]), from: phone)
        plugin.forget(deviceId: phone)
        #expect(!plugin.isKeyboardActive(on: phone))
    }

    // MARK: - Echoes

    private func echo(_ key: RemoteKey) -> NetworkPacket {
        var body = key.packet().body
        body["sendAck"] = nil
        body["isAck"] = true
        return NetworkPacket(type: PacketType.mousepadEcho, body: body)
    }

    @Test func echoesRebuildWhatThePhoneTyped() {
        let plugin = RemoteKeyboardPlugin()
        plugin.receive(NetworkPacket(type: PacketType.mousepadKeyboardstate, body: ["state": true]), from: phone)
        for key in [RemoteKey(key: "h"), RemoteKey(key: "i"), RemoteKey(key: "!"), RemoteKey(.backspace),
                    RemoteKey(.left), RemoteKey(key: "é")] {
            plugin.receive(echo(key), from: phone)
        }
        #expect(plugin.echoes[phone]?.text == "héi")
        plugin.receive(echo(RemoteKey(.return)), from: phone)
        #expect(plugin.echoes[phone]?.text == "")
    }

    @Test func shortcutEchoesLeaveTheTextAlone() {
        var echo = RemoteKeyboardEcho()
        echo.apply(RemoteKey(key: "ab"))
        echo.apply(RemoteKey(key: "a", ctrl: true))
        echo.apply(RemoteKey(.home))
        echo.apply(RemoteKey(.delete))
        #expect(echo.text == "b")
    }

    @Test func malformedEchoesAreDropped() {
        #expect(RemoteKey(echo: NetworkPacket(type: PacketType.mousepadEcho, body: ["isAck": true])) == nil)
        #expect(RemoteKey(echo: NetworkPacket(type: PacketType.mousepadEcho, body: ["key": "a"])) == nil)
        #expect(RemoteKey(echo: echo(RemoteKey(key: "a", shift: true))) == RemoteKey(key: "a", shift: true))
    }

    @Test func echoKeepsOnlyTheLastFewWords() {
        var echo = RemoteKeyboardEcho()
        echo.apply(RemoteKey(key: String(repeating: "x", count: RemoteKeyboardEcho.limit + 50)))
        #expect(echo.text.count == RemoteKeyboardEcho.limit)
    }

    // MARK: - Switches

    @Test func typingOnThePhoneHasItsOwnSwitch() {
        var device = PairedDevice(deviceId: phone, deviceName: "Pixel", deviceType: .phone, certificateFingerprint: "AA")
        device[plugin: .remotekeyboard] = false
        let caps = PluginCatalog.capabilities(for: device)
        #expect(!caps.outgoing.contains(PacketType.mousepadRequest))
        #expect(!caps.incoming.contains(PacketType.mousepadKeyboardstate))
        #expect(!caps.incoming.contains(PacketType.mousepadEcho))
        // The phone still drives this Mac.
        #expect(caps.incoming.contains(PacketType.mousepadRequest))
        #expect(caps.outgoing.contains(PacketType.mousepadKeyboardstate))
    }
}
