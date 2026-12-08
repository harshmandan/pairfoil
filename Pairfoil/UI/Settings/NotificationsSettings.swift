//
//  NotificationsSettings.swift
//  Pairfoil
//
//  Settings › Notifications: the sound phone notifications make, and the
//  apps muted on this Mac, to unmute them.
//

import SwiftUI

struct NotificationsSettings: View {
    @Bindable var viewModel: SettingsViewModel
    @Bindable private var preferences = NotificationPreferences.shared
    /// Read once: the system's sounds don't change while Settings is open.
    @State private var systemSounds = NotificationPreferences.systemSounds()

    var body: some View {
        Form {
            Section {
                Picker("Sound", selection: $preferences.sound) {
                    Text("Default").tag(NotificationPreferences.Sound.standard)
                    Text("None").tag(NotificationPreferences.Sound.none)
                    Divider()
                    ForEach(systemSounds, id: \.self) { file in
                        Text(verbatim: NotificationPreferences.displayName(of: file))
                            .tag(NotificationPreferences.Sound.named(file))
                    }
                }
                // Picking a sound plays it, as in System Settings.
                .onChange(of: preferences.sound) { _, sound in NotificationPreferences.preview(sound) }
            } footer: {
                Text("For phone notifications shown on this Mac. Focus and the settings for Pairfoil in System Settings › Notifications still apply.")
                    .foregroundStyle(.secondary)
            }

            Section {
                if mutedDevices.isEmpty {
                    Text("No apps are muted.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(mutedDevices, id: \.deviceId) { entry in
                        ForEach(entry.apps) { app in
                            LabeledContent {
                                Button("Unmute") { preferences.unmute(key: app.key, deviceId: entry.deviceId) }
                                    .accessibilityLabel("Unmute \(app.name)")
                            } label: {
                                Text(verbatim: app.name)
                                // Which phone, when more than one has muted apps.
                                if mutedDevices.count > 1 {
                                    Text(verbatim: entry.name)
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Muted Apps")
            } footer: {
                Text("Notifications from a muted app still show in the Notifications list, without a banner or sound. To mute an app, Control-click one of its notifications. To stop an app's notifications on every computer, turn it off in KDE Connect on the phone.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// Each paired phone with muted apps, in the order the Devices tab lists them.
    private var mutedDevices: [(deviceId: String, name: String, apps: [NotificationPreferences.MutedApp])] {
        viewModel.pairedDevices.compactMap { device in
            guard let apps = preferences.muted[device.deviceId], !apps.isEmpty else { return nil }
            return (device.deviceId, device.deviceName, apps)
        }
    }
}

#if DEBUG
#Preview {
    NotificationsSettings(viewModel: .mock())
        .frame(width: 560, height: 460)
}
#endif
