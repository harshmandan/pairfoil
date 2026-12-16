//
//  PluginCatalog.swift
//  Pairfoil
//
//  Every plugin a device can have turned on or off, as KDE Connect lists them
//  per device (core/pluginloader, the plugin's .json metadata), and the rules
//  that follow from a device's choices: which packets come in, which go out,
//  and what this Mac advertises to it.
//

import Foundation

/// A plugin's stable ID. Stored per device (`PairedDevice.pluginStates`), so
/// a raw value must never change. They are KDE's plugin names, without the
/// "kdeconnect_" prefix, so a setting means the same thing on both sides.
nonisolated enum PluginID: String, CaseIterable, Codable, Sendable, Identifiable {
    case ping
    case battery
    case clipboard
    case notifications
    case connectivityReport = "connectivity-report"
    case telephony
    case sms
    case contacts
    case share
    case sftp
    case mprisremote
    case mpriscontrol
    case systemvolume
    case findmyphone
    case findthisdevice
    case remotekeyboard
    case remotecontrol
    case mousepad
    case presenter
    case runcommand
    case lockdevice
    case dnd

    var id: Self { self }

    var info: PluginInfo { PluginCatalog.info(self) }
}

/// What the user sees for a plugin and the packet types it owns, KDE's
/// X-KdeConnect-SupportedPacketType and X-KdeConnect-OutgoingPacketType.
nonisolated struct PluginInfo: Sendable, Identifiable {
    let id: PluginID
    let name: LocalizedStringResource
    /// One line under the switch in Settings, nil when the name says it all.
    let summary: LocalizedStringResource?
    /// The longer story, behind the row's ⓘ, when one line isn't enough.
    var detail: LocalizedStringResource?
    /// Can't be turned off. Ping is what tells the user the link works;
    /// identity and pairing aren't plugins at all and are never gated.
    var isCore = false
    /// KDE's EnabledByDefault. Everything is on unless the user says
    /// otherwise, as before these switches existed.
    var isEnabledByDefault = true
    /// Types this plugin receives.
    var incoming: Set<String> = []
    /// Types this plugin sends.
    var outgoing: Set<String> = []
}

nonisolated enum PluginCatalog {
    /// In the order Settings lists them: what the phone shows here first,
    /// then what the phone may do to this Mac.
    static let all: [PluginInfo] = [
        PluginInfo(id: .ping, name: "Ping",
                   summary: "Always on, checks the connection",
                   isCore: true, incoming: [PacketType.ping], outgoing: [PacketType.ping]),
        PluginInfo(id: .battery, name: "Battery",
                   summary: "Also tells the phone this Mac's battery",
                   incoming: [PacketType.battery], outgoing: [PacketType.battery]),
        PluginInfo(id: .clipboard, name: "Clipboard",
                   summary: "Share copied text both ways",
                   incoming: [PacketType.clipboard, PacketType.clipboardConnect],
                   outgoing: [PacketType.clipboard, PacketType.clipboardConnect]),
        PluginInfo(id: .notifications, name: "Notifications",
                   summary: "Show and reply to the phone's notifications",
                   incoming: [PacketType.notification],
                   outgoing: [PacketType.notificationRequest, PacketType.notificationReply, PacketType.notificationAction]),
        PluginInfo(id: .dnd, name: "Do Not Disturb",
                   summary: "Needs a newer KDE Connect",
                   detail: "Shows the phone's Do Not Disturb and switches it from this Mac. Needs a KDE Connect for Android with Do Not Disturb, which isn't released yet.",
                   incoming: [PacketType.dnd], outgoing: [PacketType.dndRequest]),
        PluginInfo(id: .connectivityReport, name: "Cellular Signal",
                   summary: nil, detail: "Shows the phone's network type and signal.",
                   incoming: [PacketType.connectivityReport]),
        PluginInfo(id: .telephony, name: "Calls",
                   summary: "Announce calls and silence the ringer",
                   incoming: [PacketType.telephony], outgoing: [PacketType.telephonyRequestMute]),
        PluginInfo(id: .sms, name: "Messages",
                   summary: "Read and send texts",
                   incoming: [PacketType.smsMessages, PacketType.smsAttachmentFile],
                   outgoing: [PacketType.smsRequest, PacketType.smsRequestConversations,
                              PacketType.smsRequestConversation, PacketType.smsRequestAttachment]),
        PluginInfo(id: .contacts, name: "Contacts",
                   summary: "Names and photos from the phone",
                   incoming: [PacketType.contactsResponseUidsTimestamps, PacketType.contactsResponseVcards],
                   outgoing: [PacketType.contactsRequestAllUidsTimestamps, PacketType.contactsRequestVcardsByUid]),
        PluginInfo(id: .share, name: "Share",
                   summary: "Send files, text and links",
                   incoming: [PacketType.shareRequest, PacketType.shareRequestUpdate],
                   outgoing: [PacketType.shareRequest]),
        PluginInfo(id: .sftp, name: "Phone Files",
                   summary: "Browse storage in Finder",
                   detail: "Reads the phone's storage, for its drive in Finder and its photos.",
                   incoming: [PacketType.sftp], outgoing: [PacketType.sftpRequest]),
        PluginInfo(id: .mprisremote, name: "Phone Media",
                   summary: "Show and control what plays on the phone",
                   incoming: [PacketType.mpris], outgoing: [PacketType.mprisRequest]),
        PluginInfo(id: .findmyphone, name: "Find My Phone",
                   summary: "Ring the phone from this Mac",
                   outgoing: [PacketType.findmyphoneRequest]),
        PluginInfo(id: .remotekeyboard, name: "Type on Phone",
                   summary: "Uses KDE Connect's keyboard",
                   detail: "Type on the phone from this Mac's keyboard, with KDE Connect's keyboard chosen on the phone.",
                   incoming: [PacketType.mousepadKeyboardstate, PacketType.mousepadEcho],
                   outgoing: [PacketType.mousepadRequest]),
        PluginInfo(id: .remotecontrol, name: "Phone Pointer",
                   summary: "Uses KDE Connect's mouse receiver",
                   detail: "Move the phone's pointer and tap from this Mac, with KDE Connect's mouse receiver turned on on the phone.",
                   outgoing: [PacketType.mousepadRequest]),
        PluginInfo(id: .mpriscontrol, name: "Media on This Mac",
                   summary: "See and control what plays here",
                   detail: "Play/pause in Run Command follows this switch.",
                   incoming: [PacketType.mprisRequest], outgoing: [PacketType.mpris]),
        PluginInfo(id: .systemvolume, name: "Volume on This Mac",
                   summary: "Set this Mac's volume",
                   detail: "The volume and mute commands in Run Command follow this switch.",
                   incoming: [PacketType.systemvolumeRequest], outgoing: [PacketType.systemvolume]),
        PluginInfo(id: .findthisdevice, name: "Ring This Mac",
                   summary: "Ring this Mac to find it",
                   incoming: [PacketType.findmyphoneRequest]),
        PluginInfo(id: .mousepad, name: "Remote Input",
                   summary: "Move the pointer and type here",
                   incoming: [PacketType.mousepadRequest], outgoing: [PacketType.mousepadKeyboardstate]),
        PluginInfo(id: .presenter, name: "Presenter",
                   summary: "Point at slides on this Mac",
                   incoming: [PacketType.presenter]),
        PluginInfo(id: .runcommand, name: "Run Commands",
                   summary: "Run the commands you set up",
                   incoming: [PacketType.runcommandRequest],
                   outgoing: [PacketType.runcommand, PacketType.runcommandOutput]),
        PluginInfo(id: .lockdevice, name: "Lock This Mac",
                   summary: "Lock this Mac's screen",
                   detail: "Locks at once, as Control-Command-Q does. Unlocking still needs your password. Lock Mac in Run Command follows this switch.",
                   incoming: [PacketType.lockRequest], outgoing: [PacketType.lock]),
    ]

    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    static func info(_ id: PluginID) -> PluginInfo {
        // Every case has an entry; a test checks it.
        byID[id] ?? PluginInfo(id: id, name: "", summary: nil)
    }

    /// The plugins that receive a type, or send it.
    static func owners(ofIncoming type: String) -> [PluginInfo] { all.filter { $0.incoming.contains(type) } }
    static func owners(ofOutgoing type: String) -> [PluginInfo] { all.filter { $0.outgoing.contains(type) } }

    // MARK: - What a device's choices mean

    // The rules below take the stored device rather than reading a store, so
    // they run on any thread (the connection queues call them) and tests can
    // ask them directly. `nil` is a device that isn't paired: it gets
    // everything, as today, since pairing itself still gates plugin traffic.

    /// Whether a packet from the device reaches its plugins. Types no plugin
    /// owns are left to the dispatcher, which finds no handler for them.
    static func accepts(incoming type: String, from device: PairedDevice?) -> Bool {
        let owners = owners(ofIncoming: type)
        guard let device, !owners.isEmpty else { return true }
        return owners.contains { device.isPluginEnabled($0.id) }
    }

    /// Whether this Mac may send a packet of this type to the device.
    /// Identity and pairing are owned by no plugin and always pass.
    static func allowsSending(_ type: String, to device: PairedDevice?) -> Bool {
        let owners = owners(ofOutgoing: type)
        guard let device, !owners.isEmpty else { return true }
        return owners.contains { device.isPluginEnabled($0.id) }
    }

    /// The capabilities to advertise to a device: the defaults, less every
    /// type whose only owners are turned off for it, so the phone doesn't
    /// load its side of a plugin that would be ignored here. A type no
    /// plugin claims stays, so a capability added without a catalog entry
    /// still goes out (the catalog test then fails, which is the reminder).
    static func capabilities(for device: PairedDevice?) -> (incoming: Set<String>, outgoing: Set<String>) {
        let incoming = DeviceInfo.defaultIncomingCapabilities.filter { accepts(incoming: $0, from: device) }
        let outgoing = DeviceInfo.defaultOutgoingCapabilities.filter { allowsSending($0, to: device) }
        return (incoming, outgoing)
    }
}

nonisolated extension DeviceInfo {
    /// This Mac's identity as one device should get it, after TLS: the
    /// capabilities it has turned off are left out. KDE Connect sends the
    /// identity once per connection, so a change reaches the phone the next
    /// time it connects.
    ///
    /// Meant for DeviceConnection.startTLS, which today sends
    /// `toFullIdentityPacket()` with every capability. It knows the peer's ID
    /// there: the device it dialled, or the one the plaintext identity named.
    func fullIdentityPacket(for peerDeviceId: String?, trustStore: TrustStore = .shared) -> NetworkPacket {
        var info = self
        let device = peerDeviceId.flatMap { trustStore.pairedDevice(for: $0) }
        (info.incomingCapabilities, info.outgoingCapabilities) = PluginCatalog.capabilities(for: device)
        return info.toFullIdentityPacket()
    }
}
