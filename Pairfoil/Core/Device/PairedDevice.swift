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
    var isClipboardSyncEnabled = true
    var isNotificationSyncEnabled = true
}
