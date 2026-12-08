//
//  SettingsView.swift
//  Pairfoil
//

import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Bindable var viewModel: SettingsViewModel

    var body: some View {
        TabView {
            Tab("General", systemImage: "gear") {
                GeneralSettings(viewModel: viewModel)
            }
            Tab("Devices", systemImage: "iphone.gen3") {
                DevicesSettings(viewModel: viewModel)
            }
            Tab("Notifications", systemImage: "bell.badge") {
                NotificationsSettings(viewModel: viewModel)
            }
            Tab("Files", systemImage: "folder") {
                FilesSettings(viewModel: viewModel)
            }
            Tab("Permissions", systemImage: "hand.raised") {
                PermissionsSettings(viewModel: viewModel)
            }
            Tab("About", systemImage: "info.circle") {
                AboutSettings()
            }
        }
        .frame(width: 560, height: 460)
        .onAppear {
            viewModel.refresh()
            DockPresence.windowOpened()
        }
        .onDisappear { DockPresence.windowClosed() }
    }
}

#if DEBUG
#Preview("Settings") {
    SettingsView(viewModel: .mock())
}

#Preview("About") {
    AboutSettings()
        .frame(width: 560, height: 460)
}
#endif
