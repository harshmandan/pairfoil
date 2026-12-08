//
//  DeviceInfo.swift
//  Pairfoil
//

import Foundation
import IOKit

nonisolated enum DeviceType: String, Codable, Sendable {
    case desktop
    case laptop
    case phone
    case tablet
    case tv
    case unknown

    static func from(string: String) -> DeviceType {
        let lower = string.lowercased()
        return DeviceType(rawValue: lower) ?? (lower == "smartphone" ? .phone : .unknown)
    }

    var systemImageName: String {
        switch self {
        case .phone: return "iphone"
        case .tablet: return "ipad"
        case .laptop: return "laptopcomputer"
        case .desktop: return "desktopcomputer"
        case .tv: return "tv"
        case .unknown: return "display"
        }
    }
}

// MARK: - This Mac

nonisolated extension DeviceType {
    /// What this Mac is, for the identity the phone sees: KDE Connect draws
    /// a laptop or a desktop from it. Read once; it can't change while running.
    static let thisMac: DeviceType = forMac(productName: MacModel.productName(),
                                            model: MacModel.identifier(),
                                            hasInternalBattery: MacBattery.status() != nil)

    /// Every MacBook is a laptop and every other Mac a desktop. Apple
    /// silicon model identifiers are often just "Mac14,3", which doesn't
    /// say which, so the marketing name ("MacBook Air (M2, 2022)") is tried
    /// first, then the identifier ("Macmini9,1"), and failing both, whether
    /// there's a built-in battery, which only laptops have.
    static func forMac(productName: String?, model: String?, hasInternalBattery: Bool) -> DeviceType {
        for name in [productName, model].compactMap({ $0?.lowercased() }) {
            if name.hasPrefix("macbook") { return .laptop }
            if ["imac", "macmini", "mac mini", "macpro", "mac pro", "mac studio", "xserve"].contains(where: name.hasPrefix) {
                return .desktop
            }
        }
        return hasInternalBattery ? .laptop : .desktop
    }
}

/// Where the Mac's model is read from.
nonisolated enum MacModel {
    /// The model identifier, such as "MacBookPro18,3" or "Mac14,3".
    static func identifier() -> String? {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return nil }
        return String(decoding: bytes.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    /// The name Apple sells it under, such as "MacBook Pro (14-inch, 2021)".
    /// Apple silicon Macs keep it in the device tree; Intel Macs don't.
    static func productName() -> String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != MACH_PORT_NULL else { return nil }
        defer { IOObjectRelease(entry) }
        guard let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Data else { return nil }
        let name = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
        return name.isEmpty ? nil : name
    }
}

nonisolated struct DeviceInfo: Codable, Sendable, Identifiable {
    var id: String { deviceId }
    let deviceId: String
    var deviceName: String
    /// A peer's comes from its identity; left out, it's this Mac's own.
    var deviceType: DeviceType = .thisMac
    var protocolVersion = NetworkPacket.protocolVersion
    var incomingCapabilities = DeviceInfo.defaultIncomingCapabilities
    var outgoingCapabilities = DeviceInfo.defaultOutgoingCapabilities
    var tcpPort: Int? = 1716

    /// Packet types we accept. A peer only sends a type that appears here.
    /// It must equal the types the plugins handle (a test checks this).
    static let defaultIncomingCapabilities: Set<String> = [
        PacketType.ping,
        // The phone's notifications. Not notification.request or .reply:
        // those come in only for KDE's sendnotifications, which a Mac can't
        // do because it can't read other apps' notifications.
        PacketType.notification,
        PacketType.clipboard,
        PacketType.clipboardConnect,
        PacketType.battery,
        PacketType.mpris,
        // The phone's Multimedia control driving this Mac
        PacketType.mprisRequest,
        // The phone's volume panel controlling this Mac
        PacketType.systemvolumeRequest,
        PacketType.connectivityReport,
        PacketType.telephony,
        // File, text, and URL sharing
        PacketType.shareRequest,
        PacketType.shareRequestUpdate,
        // Remote input and presenter
        PacketType.mousepadRequest,
        PacketType.presenter,
        // The phone's KDE Connect keyboard: whether it's up, and the keys it
        // typed for this Mac (KDE's remotekeyboard)
        PacketType.mousepadKeyboardstate,
        PacketType.mousepadEcho,
        PacketType.smsMessages,
        PacketType.smsAttachmentFile,
        // Contacts, as vCards
        PacketType.contactsResponseUidsTimestamps,
        PacketType.contactsResponseVcards,
        // Phone storage, for Finder
        PacketType.sftp,
        PacketType.runcommandRequest,
        // The phone ringing this Mac
        PacketType.findmyphoneRequest,
        // The phone locking this Mac, or asking whether it's locked
        PacketType.lockRequest,
        // The phone's Do Not Disturb state (proposed, kdeconnect-android!786)
        PacketType.dnd,
    ]

    /// Packet types we emit. A peer only accepts a type that appears here.
    /// It must equal the types the plugins send (a test checks this).
    static let defaultOutgoingCapabilities: Set<String> = [
        PacketType.ping,
        // Asking for, dismissing, replying to and acting on the phone's
        // notifications. Not kdeconnect.notification itself: advertising it
        // makes Android wait for this Mac's notifications, which never come.
        PacketType.notificationRequest,
        PacketType.notificationReply,
        PacketType.notificationAction,
        PacketType.clipboard,
        PacketType.clipboardConnect,
        PacketType.battery,
        PacketType.mprisRequest,
        // This Mac as a player in the phone's Multimedia control
        PacketType.mpris,
        PacketType.findmyphoneRequest,
        // This Mac's volume, for the phone's volume panel
        PacketType.systemvolume,
        // File, text, and URL sharing
        PacketType.shareRequest,
        // Remote input keyboard state
        PacketType.mousepadKeyboardstate,
        // Keys for the phone's KDE Connect keyboard (KDE's remotekeyboard),
        // and moves and clicks for its mouse receiver (KDE's remotecontrol)
        PacketType.mousepadRequest,
        // SMS requests
        PacketType.smsRequest,
        PacketType.sftpRequest,
        PacketType.smsRequestConversations,
        PacketType.smsRequestConversation,
        PacketType.smsRequestAttachment,
        PacketType.contactsRequestAllUidsTimestamps,
        PacketType.contactsRequestVcardsByUid,
        // Silencing the ringer from an incoming-call notification
        PacketType.telephonyRequestMute,
        PacketType.runcommand,
        PacketType.runcommandOutput,
        // Whether this Mac is locked, answering the phone's lock request.
        // Not lock.request: the Mac doesn't lock the phone.
        PacketType.lock,
        // Turning the phone's Do Not Disturb on and off (proposed,
        // kdeconnect-kde!1062)
        PacketType.dndRequest,
    ]

    /// The keys every identity packet carries.
    private var baseBody: [String: Any] {
        ["deviceId": deviceId, "deviceName": deviceName, "deviceType": deviceType.rawValue, "protocolVersion": protocolVersion]
    }

    func toUdpDiscoveryPacket() -> NetworkPacket {
        var body = baseBody
        if let port = tcpPort {
            body["tcpPort"] = port
        }
        return NetworkPacket(type: PacketType.identity, body: body)
    }

    func toConnectionPacket(targetDeviceId: String, targetProtocolVersion: Int) -> NetworkPacket {
        var body = baseBody
        body["targetDeviceId"] = targetDeviceId
        body["targetProtocolVersion"] = targetProtocolVersion
        return NetworkPacket(type: PacketType.identity, body: body)
    }

    func toFullIdentityPacket() -> NetworkPacket {
        var body = baseBody
        body["incomingCapabilities"] = Array(incomingCapabilities)
        body["outgoingCapabilities"] = Array(outgoingCapabilities)
        return NetworkPacket(type: PacketType.identity, body: body)
    }

    static let validTCPPorts = 1...Int(UInt16.max)
    /// KDE Connect's own rules for an identity, so a malformed one from the
    /// network is turned away here as it is by the other KDE Connect apps.
    static let minimumProtocolVersion = 8

    static func isValidDeviceId(_ id: String) -> Bool {
        (32...38).contains(id.count)
            && id.unicodeScalars.allSatisfy { ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))) || $0 == "_" || $0 == "-" }
    }

    /// The name with the characters KDE Connect leaves out, cut to 32.
    static func cleanName(_ name: String) -> String {
        let removed = Set("\"',;:.!?()[]<>")
        let cleaned = String(name.filter { !removed.contains($0) && !$0.isNewline })
            .trimmingCharacters(in: .whitespaces)
        return String(cleaned.prefix(32))
    }

    static func from(packet: NetworkPacket) -> DeviceInfo? {
        guard packet.type == PacketType.identity,
              let deviceId = packet.string(for: "deviceId"),
              isValidDeviceId(deviceId) else {
            return nil
        }

        let cleaned = cleanName(packet.string(for: "deviceName") ?? "")
        let name = cleaned.isEmpty ? "Unknown Device" : cleaned
        let rawType = packet.string(for: "deviceType") ?? "unknown"
        let type = DeviceType.from(string: rawType)
        let version = packet.int(for: "protocolVersion", default: NetworkPacket.protocolVersion)
        guard version >= minimumProtocolVersion else { return nil }
        let incoming = Set(packet.stringArray(for: "incomingCapabilities"))
        let outgoing = Set(packet.stringArray(for: "outgoingCapabilities"))
        // The identity arrives over UDP before anything is verified, so a port
        // that can't be dialled drops the whole packet rather than reaching connect().
        var port: Int?
        if packet.body["tcpPort"] != nil {
            let claimed = packet.int(for: "tcpPort")
            guard Self.validTCPPorts.contains(claimed) else { return nil }
            port = claimed
        }

        return DeviceInfo(
            deviceId: deviceId,
            deviceName: name,
            deviceType: type,
            protocolVersion: version,
            incomingCapabilities: incoming,
            outgoingCapabilities: outgoing,
            tcpPort: port
        )
    }
}
