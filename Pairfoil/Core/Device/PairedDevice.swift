//
//  PairedDevice.swift
//  Pairfoil
//

import Foundation

nonisolated struct PairedDevice: Codable, Sendable, Identifiable {
    var id: String { deviceId }
    let deviceId: String
    var deviceName: String
    var deviceType: DeviceType
    var certificateFingerprint: String
    var pairedDate = Date()
    var lastSeenDate: Date?
    /// The Clipboard plugin's own option, KDE's "autoShare": this Mac's
    /// copies go to the device as they're made. Separate from the plugin's
    /// switch because turning it off never stopped what the phone sends, nor
    /// Send Clipboard, and an existing user's choice must keep meaning that.
    var sendsClipboardAutomatically = true
    /// Each plugin the user has switched, by `PluginID` raw value. Missing
    /// means the plugin's default, so a plugin added later starts as KDE
    /// would start it. Keyed by string, so a stored choice for a plugin this
    /// version doesn't know survives being read and saved again.
    var pluginStates: [String: Bool] = [:]

    /// Whether the plugin runs for this device. A core plugin always does.
    /// A subscript, so a switch can be bound through
    /// `TrustStore.updateSetting(deviceId:_:to:)` like any other setting.
    subscript(plugin id: PluginID) -> Bool {
        get { isPluginEnabled(id) }
        set {
            guard !id.info.isCore else { return }
            pluginStates[id.rawValue] = newValue
        }
    }

    func isPluginEnabled(_ id: PluginID) -> Bool {
        let info = id.info
        return info.isCore || (pluginStates[id.rawValue] ?? info.isEnabledByDefault)
    }

    /// The plugins turned off for this device.
    var disabledPlugins: Set<PluginID> {
        Set(PluginID.allCases.filter { !isPluginEnabled($0) })
    }

    /// What the clipboard plugin reads to decide whether to send copies by
    /// itself: only while the plugin is on, so switching it off stops that
    /// without the plugin knowing about switches.
    var isClipboardSyncEnabled: Bool {
        sendsClipboardAutomatically && isPluginEnabled(.clipboard)
    }

    /// The notifications plugin's old per-device switch is now the plugin's
    /// own switch: off meant ignoring everything the phone showed, which is
    /// what turning the plugin off does.
    var isNotificationSyncEnabled: Bool {
        isPluginEnabled(.notifications)
    }
}

// In an extension, so the memberwise initializer stays.
nonisolated extension PairedDevice {
    private enum CodingKeys: String, CodingKey {
        case deviceId, deviceName, deviceType, certificateFingerprint, pairedDate, lastSeenDate
        // The stored names from before plugin switches, kept so a device
        // saved by this version still reads right in an older one.
        case sendsClipboardAutomatically = "isClipboardSyncEnabled"
        case isNotificationSyncEnabled
        case pluginStates
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceId = try container.decode(String.self, forKey: .deviceId)
        deviceName = try container.decode(String.self, forKey: .deviceName)
        deviceType = try container.decode(DeviceType.self, forKey: .deviceType)
        certificateFingerprint = try container.decode(String.self, forKey: .certificateFingerprint)
        pairedDate = try container.decodeIfPresent(Date.self, forKey: .pairedDate) ?? Date()
        lastSeenDate = try container.decodeIfPresent(Date.self, forKey: .lastSeenDate)
        sendsClipboardAutomatically = try container.decodeIfPresent(Bool.self, forKey: .sendsClipboardAutomatically) ?? true
        if let states = try container.decodeIfPresent([String: Bool].self, forKey: .pluginStates) {
            pluginStates = states
        } else if try container.decodeIfPresent(Bool.self, forKey: .isNotificationSyncEnabled) == false {
            // Saved before plugin switches: "Show phone notifications" off
            // becomes the notifications plugin off, which does the same.
            pluginStates = [PluginID.notifications.rawValue: false]
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(deviceId, forKey: .deviceId)
        try container.encode(deviceName, forKey: .deviceName)
        try container.encode(deviceType, forKey: .deviceType)
        try container.encode(certificateFingerprint, forKey: .certificateFingerprint)
        try container.encode(pairedDate, forKey: .pairedDate)
        try container.encodeIfPresent(lastSeenDate, forKey: .lastSeenDate)
        try container.encode(sendsClipboardAutomatically, forKey: .sendsClipboardAutomatically)
        try container.encode(isNotificationSyncEnabled, forKey: .isNotificationSyncEnabled)
        try container.encode(pluginStates, forKey: .pluginStates)
    }
}
