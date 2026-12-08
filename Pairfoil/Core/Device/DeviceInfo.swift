//
//  DeviceInfo.swift
//  Pairfoil
//

import Foundation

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

nonisolated struct DeviceInfo: Codable, Sendable, Identifiable {
    var id: String { deviceId }
    let deviceId: String
    var deviceName: String
    var deviceType: DeviceType = .laptop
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
