//
//  NotificationFilterEditor.swift
//  Pairfoil
//
//  The sheet that makes a word filter: from a notification's menu, with
//  its words and app filled in, or from Settings › Notifications.
//

import SwiftUI

struct NotificationFilterEditor: View {
    /// An app a filter can be kept to.
    struct App: Hashable, Identifiable {
        let key: String
        let name: String
        var id: String { key }

        /// The apps of these notifications, each once, by name.
        static func of(_ notifications: [PhoneNotification]) -> [App] {
            var seen = Set<String>()
            return notifications
                .compactMap { seen.insert($0.glyphKey).inserted ? App(key: $0.glyphKey, name: $0.appName) : nil }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    let deviceName: String
    let apps: [App]
    /// The notifications listed now, to say how many the filter would catch.
    let notifications: [PhoneNotification]
    let onAdd: (NotificationFilterRule) -> Void

    @State private var phrase: String
    @State private var appKey: String?
    @Environment(\.dismiss) private var dismiss

    init(deviceName: String, apps: [App], notifications: [PhoneNotification],
         phrase: String = "", appKey: String? = nil, onAdd: @escaping (NotificationFilterRule) -> Void) {
        self.deviceName = deviceName
        self.apps = apps
        self.notifications = notifications
        self.onAdd = onAdd
        _phrase = State(initialValue: phrase)
        _appKey = State(initialValue: appKey)
    }

    /// Opened from a notification: its words, kept to its app.
    init(like notification: PhoneNotification, deviceName: String, notifications: [PhoneNotification],
         onAdd: @escaping (NotificationFilterRule) -> Void) {
        var apps = App.of(notifications)
        if !apps.contains(where: { $0.key == notification.glyphKey }) {
            apps.append(App(key: notification.glyphKey, name: notification.appName))
        }
        self.init(deviceName: deviceName, apps: apps, notifications: notifications,
                  phrase: NotificationFilterRule.suggestedPhrase(for: notification),
                  appKey: notification.glyphKey, onAdd: onAdd)
    }

    private var rule: NotificationFilterRule {
        NotificationFilterRule(phrase: phrase, appKey: appKey, appName: apps.first { $0.key == appKey }?.name)
    }

    private var caught: Int { notifications.filter(rule.matches).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField("Words", text: $phrase, prompt: Text("A word or phrase"))
                    Picker("From", selection: $appKey) {
                        Text("Any App").tag(String?.none)
                        if !apps.isEmpty { Divider() }
                        ForEach(apps) { app in
                            Text(verbatim: app.name).tag(Optional(app.key))
                        }
                    }
                } header: {
                    Text("Filter Notifications from \(deviceName)")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notifications whose title or text contains these words don't show a banner or play a sound on this Mac. Capitals and accents don't matter. They're still listed, marked Filtered.")
                        if rule.isUsable, !notifications.isEmpty {
                            Text("Catches \(caught) of the notifications showing now.")
                        }
                    }
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add Filter") {
                    onAdd(rule)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!rule.isUsable)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 440)
    }
}

/// A notification that a filter caught: listed, but it didn't alert.
struct FilteredBadge: View {
    var body: some View {
        Label("Filtered", systemImage: "line.3.horizontal.decrease.circle")
            .font(.caption)
            .foregroundStyle(.secondary)
            .help("A filter in Settings › Notifications kept this from showing a banner or playing a sound")
    }
}
