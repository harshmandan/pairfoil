//
//  NotificationsSettings.swift
//  Pairfoil
//
//  Settings › Notifications: the sound phone notifications make, the apps
//  muted on this Mac, to unmute them, the word filters, and how the
//  phone's Do Not Disturb follows Focus.
//

import AppKit
import SwiftUI

struct NotificationsSettings: View {
    /// A phone to add a filter for, as the sheet needs it.
    struct FilterTarget: Identifiable {
        let id: String
        let name: String
    }

    @Bindable var viewModel: SettingsViewModel
    @Bindable private var preferences = NotificationPreferences.shared
    /// Read once: the system's sounds don't change while Settings is open.
    @State private var systemSounds = NotificationPreferences.systemSounds()
    /// The device a new filter is being added for.
    @State private var addingFilterFor: FilterTarget?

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

            filtersSection
            doNotDisturbSection
        }
        .formStyle(.grouped)
        .sheet(item: $addingFilterFor) { device in
            let listed = PairfoilAppModel.shared.pairedDevices.first { $0.id == device.id }?.notifications ?? []
            let ruleApps = (preferences.filters[device.id] ?? []).compactMap { rule in
                rule.appKey.map { NotificationFilterEditor.App(key: $0, name: rule.appName ?? $0) }
            }
            let apps = Array(Set(NotificationFilterEditor.App.of(listed) + ruleApps))
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            NotificationFilterEditor(deviceName: device.name, apps: apps, notifications: listed) { rule in
                PairfoilService.shared.addNotificationFilter(rule, deviceId: device.id)
            }
        }
    }

    // MARK: Filters

    private var filtersSection: some View {
        Section {
            let devices = viewModel.pairedDevices
            if filterDevices.isEmpty {
                Text("No filters.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(filterDevices, id: \.deviceId) { entry in
                    ForEach(entry.rules) { rule in
                        LabeledContent {
                            Button("Remove") { preferences.removeFilter(id: rule.id, deviceId: entry.deviceId) }
                                .accessibilityLabel("Remove the filter for \(rule.phrase)")
                        } label: {
                            Text(verbatim: "“\(rule.phrase)”")
                            Text(filterScope(rule, deviceName: entry.name, showsDevice: devices.count > 1))
                        }
                    }
                }
            }
            if devices.count == 1, let only = devices.first {
                Button("Add Filter…") { addingFilterFor = .init(id: only.deviceId, name: only.deviceName) }
            } else if devices.count > 1 {
                Menu("Add Filter…") {
                    ForEach(devices, id: \.deviceId) { device in
                        Button(device.deviceName) { addingFilterFor = .init(id: device.deviceId, name: device.deviceName) }
                    }
                }
                .fixedSize()
            }
        } header: {
            Text("Filters")
        } footer: {
            Text("A notification whose title or text contains a filter's words doesn't show a banner or play a sound on this Mac. Capitals and accents don't matter. It's still listed, marked Filtered, so nothing is lost. To make a filter from a notification, Control-click it.")
                .foregroundStyle(.secondary)
        }
    }

    private func filterScope(_ rule: NotificationFilterRule, deviceName: String, showsDevice: Bool) -> String {
        let app = rule.appKey == nil
            ? String(localized: "Any app")
            : String(localized: "Only \(rule.appName ?? rule.appKey ?? "")")
        return showsDevice ? "\(app) · \(deviceName)" : app
    }

    /// Each paired phone with filters, in the order the Devices tab lists them.
    private var filterDevices: [(deviceId: String, name: String, rules: [NotificationFilterRule])] {
        viewModel.pairedDevices.compactMap { device in
            guard let rules = preferences.filters[device.deviceId], !rules.isEmpty else { return nil }
            return (device.deviceId, device.deviceName, rules)
        }
    }

    // MARK: Do Not Disturb

    /// How to make a Focus turn on the phone's Do Not Disturb. There's no
    /// switch here: macOS tells Pairfoil a Focus has started or ended only
    /// through Pairfoil's Focus filter, so the choice lives in that filter,
    /// one Focus at a time.
    private var doNotDisturbSection: some View {
        Section {
            LabeledContent("Follow Focus") {
                Button("Open Focus Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Focus-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        } header: {
            Text("Phone's Do Not Disturb")
        } footer: {
            Text("To turn on your phone's Do Not Disturb while a Focus is on, choose the Focus in System Settings › Focus, add the Pairfoil filter under Focus Filters, and turn on “Turn On Phone's Do Not Disturb”. It's turned off again when the Focus ends, unless it was already on. Your phone needs a KDE Connect version with Do Not Disturb, which isn't released yet, and KDE Connect needs access to Do Not Disturb on the phone.")
                .foregroundStyle(.secondary)
        }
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
