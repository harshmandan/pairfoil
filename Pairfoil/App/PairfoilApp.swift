//
//  PairfoilApp.swift
//  Pairfoil
//

import SwiftUI

@main
struct PairfoilApp: App {
    @NSApplicationDelegateAdaptor(PairfoilAppDelegate.self) private var appDelegate
    @State private var appModel: PairfoilAppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    /// `defaults write <bundle id> PairfoilClassicMenu -bool YES` brings
    /// back the popover (MenuBarExtra) in place of the glass menu, to
    /// compare the two while the glass menu is being explored.
    private static let usesClassicMenu = UserDefaults.standard.bool(forKey: "PairfoilClassicMenu")

    init() {
        // AppKit adds Enter Full Screen to the View menu on its own, which
        // is otherwise just the sidebar toggle. The window's green button
        // and Window › Full Screen Tile still do it.
        UserDefaults.standard.register(defaults: ["NSFullScreenMenuItemEverywhere": false])
        #if DEBUG
        // `-PairfoilDemoData` fills the UI with sample devices for screenshots and
        // design work, without touching the network.
        // `-PairfoilDemoRinging` also shows the Ring panel, without sound.
        // `-PairfoilDemoCall` also shows the incoming-call card.
        if ProcessInfo.processInfo.arguments.contains("-PairfoilDemoData") {
            _appModel = State(initialValue: .mock())
            PhoneFilesController.shared.showDemoDrive(for: "mock_phone")
            if ProcessInfo.processInfo.arguments.contains("-PairfoilDemoRinging") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    MacRinger.shared.showDemoPanel(deviceName: "Pixel 9 Pro")
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-PairfoilDemoCall") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    CallCard.shared.showDemo()
                }
            }
            return
        }
        #endif

        _appModel = State(initialValue: .shared)

        // Unit tests run inside a copy of the app. Starting the services there
        // would connect to the phone next to the real Pairfoil and unmount its
        // phone drive as a "leftover".
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }

        QuitOnTerminateSignal.install()
        // Load the identity now, on the main thread, before anything connects.
        // Without one nothing can connect, so say why and start only the
        // updater, which may bring the fix.
        if case .failure(let error) = DeviceIdentity.loaded {
            PairfoilAppModel.shared.identityProblem = error.userMessage
            UpdateController.shared.start()
            return
        }
        PairfoilService.shared.start()
        ShareInbox.shared.start()
        WidgetBridge.shared.start()
        ServicesProvider.shared.register()
        // Look for a newer release once a day
        UpdateController.shared.start()
        // Serve the phone's storage to Finder
        PhoneFilesController.shared.start()
    }

    /// Lets a notification click open the main window, and the glass menu
    /// open the main window and Settings: only a view or the app can call
    /// `openWindow` and `openSettings`. Starts the glass menu too.
    private func installWindowOpener() {
        guard appModel.openMainWindowAction == nil else { return }
        let openWindow = openWindow
        let openSettings = openSettings
        appModel.openMainWindowAction = { openWindow(id: "main") }
        appModel.openSettingsAction = { openSettings() }
        // Unit tests run inside a copy of the app, which needs no menu.
        guard !Self.usesClassicMenu, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }
        // After the body: the status bar is ready once the app has launched.
        let appModel = appModel
        DispatchQueue.main.async { GlassMenuController.install(appModel: appModel) }
    }

    /// Demo data opens the main window at `-PairfoilDemoSection <section>`
    /// (overview when not given).
    private static var demoSection: DeviceSection? {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-PairfoilDemoData") else { return nil }
        return UserDefaults.standard.string(forKey: "PairfoilDemoSection").flatMap(DeviceSection.init) ?? .overview
        #else
        return nil
        #endif
    }

    var body: some Scene {
        // In the body because only the app can capture `openWindow`. It's
        // guarded, and the body reads nothing that changes often.
        let _ = installWindowOpener()

        MenuBarExtra(isInserted: .constant(Self.usesClassicMenu)) {
            MenuBarView(appModel: appModel)
                .pairfoilMotionPreference()
        } label: {
            MenuBarLabel(appModel: appModel)
        }
        .menuBarExtraStyle(.window)

        Window("Pairfoil", id: "main") {
            MainWindowView(appModel: appModel, initialSection: Self.demoSection)
                .pairfoilMotionPreference()
        }
        .defaultSize(width: 1040, height: 700)
        .defaultLaunchBehavior(Self.demoSection == nil ? .automatic : .presented)
        .windowToolbarStyle(.unified)
        .commands {
            PairfoilCommands(appModel: appModel)
        }

        Settings {
            SettingsView(viewModel: .shared)
                .pairfoilMotionPreference()
        }
    }
}
