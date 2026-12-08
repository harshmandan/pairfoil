//
//  SettingsView.swift
//  Pairfoil
//
//  The Settings window: what's for the whole Mac in General, Notifications,
//  Files and Network; each phone's plugins and their options in Devices,
//  as KDE Connect's per-device plugin list.
//

import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Bindable var viewModel: SettingsViewModel
    @State private var navigation: SettingsNavigation

    init(viewModel: SettingsViewModel, initialTab: SettingsTab = .general, initialDevice: String? = nil) {
        self.viewModel = viewModel
        _navigation = State(initialValue: SettingsNavigation(tab: initialTab, devicePage: initialDevice))
    }

    var body: some View {
        @Bindable var navigation = navigation
        TabView(selection: $navigation.tab) {
            Tab("General", systemImage: "gear", value: SettingsTab.general) {
                GeneralSettings(viewModel: viewModel)
            }
            Tab("Devices", systemImage: "iphone.gen3", value: SettingsTab.devices) {
                DevicesSettings(viewModel: viewModel, page: $navigation.devicePage)
            }
            Tab("Notifications", systemImage: "bell.badge", value: SettingsTab.notifications) {
                NotificationsSettings(viewModel: viewModel)
            }
            Tab("Files", systemImage: "folder", value: SettingsTab.files) {
                FilesSettings(viewModel: viewModel)
            }
            Tab("Network", systemImage: "network", value: SettingsTab.network) {
                NetworkSettings(viewModel: viewModel)
            }
            Tab("Permissions", systemImage: "hand.raised", value: SettingsTab.permissions) {
                PermissionsSettings(viewModel: viewModel)
            }
            Tab("About", systemImage: "info.circle", value: SettingsTab.about) {
                AboutSettings()
            }
        }
        .environment(navigation)
        .frame(width: 600, height: 540)
        .onAppear {
            viewModel.refresh()
            DockPresence.windowOpened()
        }
        .onDisappear { DockPresence.windowClosed() }
    }
}

/// Which tab Settings shows, and which phone's page in Devices, so a
/// "see over there" button can go there. Tabs shown alone (previews,
/// snapshots) have none, and their buttons do nothing.
@Observable
final class SettingsNavigation {
    var tab: SettingsTab
    /// The phone whose page Devices shows; nil for the list.
    var devicePage: String?

    init(tab: SettingsTab = .general, devicePage: String? = nil) {
        self.tab = tab
        self.devicePage = devicePage
    }

    func show(_ tab: SettingsTab) { self.tab = tab }
}

/// "Restore Defaults…" at the foot of a tab, asking first. It never touches
/// pairings, this Mac's name or identity, or what's kept from phones.
struct RestoreDefaultsSection: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let restore: () -> Void
    @State private var isAsking = false

    init(_ title: LocalizedStringKey = "Restore the defaults of this tab?",
         message: LocalizedStringKey, restore: @escaping () -> Void) {
        self.title = title
        self.message = message
        self.restore = restore
    }

    var body: some View {
        // In a footer, not a section of its own: a plain button at the
        // foot of the tab, without a card around it.
        Section {} footer: {
            HStack {
                Spacer()
                Button("Restore Defaults…") { isAsking = true }
            }
        }
        .confirmationDialog(title, isPresented: $isAsking) {
            Button("Restore Defaults", role: .destructive, action: restore)
        } message: {
            Text(message)
        }
    }
}

/// A switch with a short line under its title, as the other Settings rows.
/// When `disabledReason` is set, the switch is off-limits and says why.
struct SettingToggle: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey?
    @Binding var isOn: Bool
    var disabledReason: String?

    init(_ title: LocalizedStringKey, detail: LocalizedStringKey? = nil, isOn: Binding<Bool>, disabledReason: String? = nil) {
        self.title = title
        self.detail = detail
        _isOn = isOn
        self.disabledReason = disabledReason
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
            if let disabledReason {
                Text(verbatim: disabledReason)
            } else if let detail {
                Text(detail)
            }
        }
        .disabled(disabledReason != nil)
    }
}

#if DEBUG
#Preview("Settings") {
    SettingsView(viewModel: .mock())
}

#Preview("About") {
    AboutSettings()
        .frame(width: 600, height: 540)
}
#endif
