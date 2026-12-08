//
//  DERWriter.swift
//  Pairfoil
//
//  Just enough of an ASN.1 DER writer to build our certificate and its
//  PKCS#12 bundle in-process. Every value is built from its parts in order,
//  so the output is DER by construction: definite lengths, minimal integers.
//

import Foundation

nonisolated enum DERWriter {
    static func element(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        [tag] + length(content.count) + content
    }

    static func length(_ count: Int) -> [UInt8] {
        guard count >= 0x80 else { return [UInt8(count)] }
        var bytes: [UInt8] = []
        var rest = count
        while rest > 0 {
            bytes.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func sequence(_ parts: [UInt8]...) -> [UInt8] { element(0x30, parts.flatMap { $0 }) }
    static func sequence(of parts: [[UInt8]]) -> [UInt8] { element(0x30, parts.flatMap { $0 }) }

    /// A SET OF with one member.
    static func set(_ member: [UInt8]) -> [UInt8] { element(0x31, member) }

    /// A SET OF, its members in the order DER requires: by their encodings.
    static func set(of members: [[UInt8]]) -> [UInt8] {
        element(0x31, members.sorted { $0.lexicographicallyPrecedes($1) }.flatMap { $0 })
    }

    /// `[n] EXPLICIT`
    static func explicit(_ number: UInt8, _ content: [UInt8]) -> [UInt8] { element(0xA0 | number, content) }

    static func integer(_ value: Int) -> [UInt8] {
        precondition(value >= 0)
        var bytes: [UInt8] = []
        var rest = value
        repeat {
            bytes.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        } while rest > 0
        return integer(unsigned: bytes)
    }

    /// A non-negative INTEGER from big-endian bytes.
    static func integer(unsigned bytes: [UInt8]) -> [UInt8] {
        var content = Array(bytes.drop { $0 == 0 })
        if content.isEmpty { content = [0] }
        // A set top bit would read as negative.
        if content[0] & 0x80 != 0 { content.insert(0, at: 0) }
        return element(0x02, content)
    }

    static let null: [UInt8] = [0x05, 0x00]

    static func octetString(_ bytes: [UInt8]) -> [UInt8] { element(0x04, bytes) }

    /// A BIT STRING of whole bytes.
    static func bitString(_ bytes: [UInt8]) -> [UInt8] { element(0x03, [0] + bytes) }

    static func utf8String(_ string: String) -> [UInt8] { element(0x0C, Array(string.utf8)) }

    static func bmpString(_ string: String) -> [UInt8] {
        element(0x1E, string.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
    }

    static func objectIdentifier(_ dotted: String) -> [UInt8] {
        let arcs = dotted.split(separator: ".").map { Int($0)! }
        var content = [UInt8(arcs[0] * 40 + arcs[1])]
        for arc in arcs.dropFirst(2) {
            var chunk = [UInt8(arc & 0x7F)]
            var rest = arc >> 7
            while rest > 0 {
                chunk.insert(UInt8(rest & 0x7F) | 0x80, at: 0)
                rest >>= 7
            }
            content += chunk
        }
        return element(0x06, content)
    }

    /// X.509's Time: UTCTime through 2049, GeneralizedTime from 2050
    /// (RFC 5280, 4.1.2.5).
    static func time(_ date: Date) -> [UInt8] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = parts.year!
        let rest = String(format: "%02ld%02ld%02ld%02ld%02ldZ", parts.month!, parts.day!, parts.hour!, parts.minute!, parts.second!)
        if year < 2050 {
            return element(0x17, Array((String(format: "%02ld", year % 100) + rest).utf8))
        }
        return element(0x18, Array((String(format: "%04ld", year) + rest).utf8))
    }
}
