//
//  SettingsView.swift
//  Pairfoil
//
//  The Settings window: what's for the whole Mac in General, Notifications,
//  Files and Network; each phone's plugins and their options in Devices,
//  as KDE Connect's per-device plugin list.
//

import AppKit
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
            Tab(value: SettingsTab.general) {
                GeneralSettings(viewModel: viewModel)
            } label: { SettingsPaneLabel("General", systemImage: "gear", color: .systemGray) }
            Tab(value: SettingsTab.devices) {
                DevicesSettings(viewModel: viewModel, page: $navigation.devicePage)
            } label: { SettingsPaneLabel("Devices", systemImage: "iphone.gen3", color: .systemBlue) }
            Tab(value: SettingsTab.notifications) {
                NotificationsSettings(viewModel: viewModel)
            } label: { SettingsPaneLabel("Notifications", systemImage: "bell.badge.fill", color: .systemRed) }
            Tab(value: SettingsTab.files) {
                FilesSettings(viewModel: viewModel)
            } label: { SettingsPaneLabel("Files", systemImage: "folder.fill", color: .systemBlue) }
            Tab(value: SettingsTab.network) {
                NetworkSettings(viewModel: viewModel)
            } label: { SettingsPaneLabel("Network", systemImage: "network", color: .systemBlue) }
            Tab(value: SettingsTab.permissions) {
                PermissionsSettings(viewModel: viewModel)
            } label: { SettingsPaneLabel("Permissions", systemImage: "hand.raised.fill", color: .systemBlue) }
            Tab(value: SettingsTab.about) {
                AboutSettings()
            } label: { SettingsPaneLabel("About", systemImage: "info.circle", color: .systemGray) }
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

/// A pane's tab in the toolbar, its symbol in colour as System Settings'
/// panes are. The toolbar draws a SwiftUI symbol as a template, in the
/// text colour, so the colour is baked into a non-template image.
private struct SettingsPaneLabel: View {
    let title: LocalizedStringKey
    let image: NSImage?

    init(_ title: LocalizedStringKey, systemImage: String, color: NSColor) {
        self.title = title
        let configuration = NSImage.SymbolConfiguration(paletteColors: [color])
        let image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = false
        self.image = image
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            if let image { Image(nsImage: image) }
        }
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
/// `leading` goes at the other end of the same line, such as Unpair.
struct RestoreDefaultsSection<Leading: View>: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let restore: () -> Void
    let leading: Leading
    @State private var isAsking = false

    init(_ title: LocalizedStringKey = "Restore the defaults of this tab?",
         message: LocalizedStringKey, restore: @escaping () -> Void,
         @ViewBuilder leading: () -> Leading) {
        self.title = title
        self.message = message
        self.restore = restore
        self.leading = leading()
    }

    var body: some View {
        // In a footer, not a section of its own: plain buttons at the
        // foot of the tab, without a card around them.
        Section {} footer: {
            HStack {
                leading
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

extension RestoreDefaultsSection where Leading == EmptyView {
    init(_ title: LocalizedStringKey = "Restore the defaults of this tab?",
         message: LocalizedStringKey, restore: @escaping () -> Void) {
        self.init(title, message: message, restore: restore) { EmptyView() }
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
