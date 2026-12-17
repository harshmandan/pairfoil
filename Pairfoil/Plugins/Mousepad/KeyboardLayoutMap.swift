//
//  KeyboardLayoutMap.swift
//  Pairfoil
//
//  Which key types which character on the Mac's current keyboard layout, so
//  a shortcut from the phone presses the right key on AZERTY, QWERTZ or
//  Dvorak. Read on the main thread, because Text Input Sources must be, and
//  read again whenever the user switches layout; the input queue only reads
//  the finished table.
//

import Foundation
import Carbon.HIToolbox

nonisolated final class KeyboardLayoutMap: @unchecked Sendable {
    static let shared = KeyboardLayoutMap()

    private let lock = NSLock()
    private var table: [String: CGKeyCode] = [:]
    private var observer: NSObjectProtocol?

    private init() {}

    /// Character to key code, or empty before `start()` or when the layout
    /// can't be read (KeyStrokes then uses US positions).
    var current: [String: CGKeyCode] { lock.withLock { table } }

    @MainActor func start() {
        guard observer == nil else { return }
        reload()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    @MainActor private func reload() {
        let built = Self.build()
        lock.withLock { table = built }
    }

    /// Asks the layout what each of the 128 keys types with no modifiers.
    /// The lowest key code wins, so digits are the top row, not the keypad.
    @MainActor private static func build() -> [String: CGKeyCode] {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var table: [String: CGKeyCode] = [:]
        data.withUnsafeBytes { raw in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for code in 0..<128 {
                var deadKeys: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), 0,
                                            UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                            &deadKeys, characters.count, &length, &characters)
                guard status == noErr, length > 0 else { continue }
                let string = String(utf16CodeUnits: characters, count: length).lowercased()
                if table[string] == nil { table[string] = CGKeyCode(code) }
            }
        }
        return table
    }
}
