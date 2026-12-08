//
//  NetworkPacket.swift
//  Pairfoil
//

import Foundation

/// A KDE Connect packet. Bodies are plain JSON objects, read and written with
/// JSONSerialization so a number stays a number and a Bool stays a Bool when
/// a received body is sent on: a typed Codable wrapper read NSNumber 1 as
/// `true`. `@unchecked Sendable` because the bodies hold only JSON values
/// (strings, NSNumbers, arrays, dictionaries, NSNull), which are immutable.
nonisolated struct NetworkPacket: @unchecked Sendable {
    static let protocolVersion: Int = 8

    var id: Int64
    var type: String
    var body: [String: Any]
    var payloadSize: Int64?
    var payloadTransferInfo: [String: Any]?

    init(type: String, body: [String: Any] = [:], payloadSize: Int64? = nil, payloadTransferInfo: [String: Any]? = nil) {
        self.id = Int64(Date().timeIntervalSince1970 * 1000)
        self.type = type
        self.body = body
        self.payloadSize = payloadSize
        self.payloadTransferInfo = payloadTransferInfo
    }

    func string(for key: String) -> String? {
        body[key] as? String
    }

    /// Also reads "true" and "false" as strings, which some peers send:
    /// KDE Connect Android marks a call as over with `"isCancel": "true"`.
    func bool(for key: String, default defaultValue: Bool = false) -> Bool {
        let raw = body[key]
        if let boolVal = raw as? Bool {
            return boolVal
        }
        if let string = raw as? String {
            switch string.lowercased() {
            case "true": return true
            case "false": return false
            default: return defaultValue
            }
        }
        return defaultValue
    }

    func int(for key: String, default defaultValue: Int = 0) -> Int {
        let raw = body[key]
        // Any number boxed in Any casts to NSNumber, whatever its Swift type.
        if let num = raw as? NSNumber {
            return num.intValue
        }
        // KDE Connect for Android sends some numbers as strings.
        if let string = raw as? String, let parsed = Int(string.trimmingCharacters(in: .whitespaces)) {
            return parsed
        }
        return defaultValue
    }

    func int64(for key: String, default defaultValue: Int64 = 0) -> Int64 {
        let raw = body[key]
        if let num = raw as? NSNumber {
            return num.int64Value
        }
        // KDE Connect for Android sends a notification's time as a string.
        if let string = raw as? String, let parsed = Int64(string.trimmingCharacters(in: .whitespaces)) {
            return parsed
        }
        return defaultValue
    }

    func double(for key: String, default defaultValue: Double = 0.0) -> Double {
        (body[key] as? NSNumber)?.doubleValue ?? defaultValue
    }

    /// The port a payload is offered on, or nil when there's no usable one.
    /// Sent as a number, but tolerated as a string.
    var payloadPort: UInt16? {
        let port: UInt16?
        switch payloadTransferInfo?["port"] {
        case let number as NSNumber: port = UInt16(exactly: number.intValue)
        case let string as String: port = UInt16(string)
        default: port = nil
        }
        return port == 0 ? nil : port
    }

    func has(_ key: String) -> Bool {
        body[key] != nil
    }

    func stringArray(for key: String) -> [String] {
        (body[key] as? [Any])?.compactMap { $0 as? String } ?? []
    }

    func object(for key: String) -> [String: Any]? {
        body[key] as? [String: Any]
    }

    /// Reads an array of nested JSON objects.
    func objectArray(for key: String) -> [[String: Any]] {
        if let array = body[key] as? [Any] {
            return array.compactMap { $0 as? [String: Any] }
        }
        // Some peers send the array as a JSON-encoded string.
        if let encoded = body[key] as? String,
           let data = encoded.data(using: .utf8),
           let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            return array
        }
        return []
    }

    struct MalformedPacket: Error {}
    struct UnencodableValue: Error {}

    /// One line of JSON, as KDE Connect frames packets. `payloadSize` and
    /// `payloadTransferInfo` are left out when absent: KDE reads a present
    /// `payloadSize` as an offered payload.
    func serialize() throws -> Data {
        var object: [String: Any] = ["id": NSNumber(value: id), "type": type, "body": try Self.json(body)]
        if let payloadSize { object["payloadSize"] = NSNumber(value: payloadSize) }
        if let payloadTransferInfo { object["payloadTransferInfo"] = try Self.json(payloadTransferInfo) }
        // JSONSerialization raises an Objective-C exception, which can't be
        // caught, on anything it can't write; json(_:) should leave nothing
        // like that, so this is the last guard against a crash.
        guard JSONSerialization.isValidJSONObject(object) else { throw UnencodableValue() }
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(UInt8(ascii: "\n"))
        return data
    }

    /// Turns a value built in Swift into one JSONSerialization accepts. A
    /// Swift Bool bridges to the CFBoolean NSNumber, which is written as
    /// true/false, and any other number to a plain NSNumber, so the two never
    /// mix. Values JSON has no form for (nil, dates, URLs) become null, as
    /// they did before; NaN and infinity throw rather than crash.
    private static func json(_ value: Any) throws -> Any {
        switch value {
        case let string as String:
            return string
        case let number as NSNumber:
            if let double = value as? Double, !double.isFinite { throw UnencodableValue() }
            return number
        case let dictionary as [String: Any]:
            return try dictionary.mapValues(json)
        case let array as [Any]:
            return try array.map(json)
        default:
            return NSNull()
        }
    }

    /// Reads a packet with JSONSerialization, which parses each value once
    /// at its real type. Decoding through Codable tried every value as each
    /// type in turn, throwing on each miss, at every level: the costliest
    /// thing Pairfoil did while a phone synced its messages.
    static func unserialize(from data: Data) throws -> NetworkPacket {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String,
              let body = object["body"] as? [String: Any],
              let id = integer(object["id"]) else { throw MalformedPacket() }
        var packet = NetworkPacket(type: type, body: body,
                                   payloadSize: integer(object["payloadSize"]),
                                   payloadTransferInfo: object["payloadTransferInfo"] as? [String: Any])
        packet.id = id
        return packet
    }

    private static func integer(_ value: Any?) -> Int64? {
        switch value {
        case let number as NSNumber: number.int64Value
        case let string as String: Int64(string)
        default: nil
        }
    }
}
