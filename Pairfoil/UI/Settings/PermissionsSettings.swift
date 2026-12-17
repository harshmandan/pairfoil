//
//  PermissionsSettings.swift
//  Pairfoil
//
//  Settings › Permissions: what this Mac and each phone allow.
//

import SwiftUI

struct PermissionsSettings: View {
    @Bindable var viewModel: SettingsViewModel
    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?

    var body: some View {
        Form {
            Section {
                MacPermissionRows()
                // Turned on and off in Files only; here it's one more thing
                // macOS may ask about, so its state shows with a way there.
                PermissionRow(
                    title: "Show phones in Finder",
                    detail: "Mounts each connected phone with Phone Files on as a drive. macOS may ask whether Pairfoil can access files on a network volume; that's the drive.",
                    systemImage: "externaldrive",
                    status: PhoneFilesController.shared.isEnabled ? .allowed : .unknown
                ) {
                    Button("Files…") { navigation?.show(.files) }
                }
            } header: {
                Text("This Mac")
            } footer: {
                Text("Pairfoil talks to your devices directly, over your local network or Tailscale. Nothing is sent to a server.")
                    .foregroundStyle(.secondary)
            }

            ForEach(viewModel.pairedDevices) { device in
                Section("On \(device.deviceName)") {
                    PhoneFileAccessRow(deviceId: device.deviceId, deviceName: device.deviceName)
                }
            }

        }
        .formStyle(.grouped)
    }
}

/// Whether KDE Connect on the phone lets Pairfoil see its storage. Android
/// asks for this on the phone, so all Pairfoil can do is say where.
private struct PhoneFileAccessRow: View {
    let deviceId: String
    let deviceName: String

    var body: some View {
        let state = PhoneFilesController.shared.driveState(for: deviceId)
        let answer = PhoneFileAccess.shared.answers[deviceId]
        // Turned on and off once for every phone, in Settings › Files.
        PermissionRow(title: "Files", detail: detail(state, answer), systemImage: "folder", status: status(state, answer)) {
            EmptyView()
        }
    }

    /// What the phone last answered decides; a drive can be mounted while
    /// the phone refuses every listing.
    private func status(_ state: PhoneFilesController.DriveState, _ answer: PhoneFileAccess.Answer?) -> Permissions.Status {
        if state == .turnedOff || state == .phoneFilesOff || state == .hiddenFromFinder { return .unknown }
        switch answer {
        case .shared: return .allowed
        case .refused, .noAnswer: return .off
        case nil:
            if case .failed(let message) = state, Self.isPermissionError(message) { return .off }
            return .unknown
        }
    }

    private func detail(_ state: PhoneFilesController.DriveState, _ answer: PhoneFileAccess.Answer?) -> LocalizedStringKey {
        if state != .turnedOff, state != .phoneFilesOff, state != .hiddenFromFinder {
            switch answer {
            case .refused(let message) where Self.isPermissionError(message):
                return Self.allFilesAccessHelp(deviceName)
            case .refused(let message):
                return "KDE Connect on \(deviceName) won't share its storage: \(message)"
            case .noAnswer:
                return "KDE Connect on \(deviceName) didn't start its file server. On the phone, open KDE Connect, choose this Mac, and turn on Filesystem expose in Plugin settings."
            default: break
            }
        }
        switch state {
        case .failed(let message) where Self.isPermissionError(message):
            return Self.allFilesAccessHelp(deviceName)
        case .failed(let message):
            return "The phone drive couldn't start: \(message)"
        case .turnedOff:
            return "Checked when Show phones in Finder is on and \(deviceName) is connected."
        case .phoneFilesOff:
            return "Phone Files is off for \(deviceName) in Settings › Devices, so its storage isn't used."
        case .hiddenFromFinder:
            return "Show in Finder is off for \(deviceName) in Settings › Devices."
        case .notConnected, .ejected:
            return "Shows \(deviceName) in Finder as a drive. Checked when the phone connects."
        case .mounting:
            return "Checking…"
        case .mounted:
            return "\(deviceName) shares its storage, and shows in Finder as a drive."
        }
    }

    private static func allFilesAccessHelp(_ deviceName: String) -> LocalizedStringKey {
        "KDE Connect on \(deviceName) isn't allowed to share its storage. On the phone, open Settings › Apps › Special app access › All files access, and turn on KDE Connect."
    }

    static func isPermissionError(_ message: String) -> Bool {
        message.localizedCaseInsensitiveContains("permission")
    }
}
