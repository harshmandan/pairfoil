//
//  AndroidUSB.swift
//  Pairfoil
//
//  Whether an Android phone is plugged in, from the Mac's own list of USB
//  devices. adb lists a phone only once USB debugging is on, so without
//  this, "not plugged in" and "debugging is off" look the same.
//

import Foundation
import IOKit

nonisolated enum AndroidUSB {
    struct Phone: Equatable, Sendable {
        let name: String
        /// Its USB debugging is on: it offers adb's own connection.
        let hasDebugging: Bool
    }

    struct Interface: Equatable, Sendable {
        var name = ""
        var number = (deviceClass: 0, subclass: 0, proto: 0)

        static func == (a: Interface, b: Interface) -> Bool { a.name == b.name && a.number == b.number }

        /// What adb looks for on a phone.
        var isADB: Bool { number == (0xFF, 0x42, 0x01) }
        /// Android's file transfer, there even when the phone only charges.
        /// Its class varies between phones; its name doesn't.
        var isMTP: Bool { name.uppercased().contains("MTP") }
    }

    /// The phone in a USB device, if it's one. An iPhone or a camera offers
    /// neither of these.
    static func phone(product: String, interfaces: [Interface]) -> Phone? {
        let hasDebugging = interfaces.contains(where: \.isADB)
        guard hasDebugging || interfaces.contains(where: \.isMTP) else { return nil }
        let name = product.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        return Phone(name: name.isEmpty ? String(localized: "your phone") : name, hasDebugging: hasDebugging)
    }

    /// The first Android phone plugged in. Reads what macOS already knows;
    /// it doesn't open or talk to the device.
    static func connectedPhone() -> Phone? {
        var devices: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &devices) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(devices) }
        while case let device = IOIteratorNext(devices), device != 0 {
            defer { IOObjectRelease(device) }
            let product = property("USB Product Name", of: device) as? String ?? ""
            if let phone = phone(product: product, interfaces: interfaces(of: device)) { return phone }
        }
        return nil
    }

    private static func interfaces(of device: io_registry_entry_t) -> [Interface] {
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(children) }
        var found: [Interface] = []
        while case let child = IOIteratorNext(children), child != 0 {
            defer { IOObjectRelease(child) }
            guard IOObjectConformsTo(child, "IOUSBHostInterface") != 0 else { continue }
            func number(_ key: String) -> Int { (property(key, of: child) as? NSNumber)?.intValue ?? 0 }
            // The entry is named after the interface.
            var buffer = [CChar](repeating: 0, count: 128) // io_name_t
            let name = IORegistryEntryGetName(child, &buffer) == KERN_SUCCESS 
                ? String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
            found.append(Interface(name: name, number: (number("bInterfaceClass"), number("bInterfaceSubClass"),
                                                        number("bInterfaceProtocol"))))
        }
        return found
    }

    private static func property(_ key: String, of entry: io_registry_entry_t) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}
