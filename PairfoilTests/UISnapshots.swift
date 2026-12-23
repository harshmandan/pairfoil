//
//  UISnapshots.swift
//  PairfoilTests
//
//  Renders the main screens to PNG for design review. Skipped unless the
//  PAIRFOIL_SNAPSHOT_DIR environment variable is set, e.g.
//
//    TEST_RUNNER_PAIRFOIL_SNAPSHOT_DIR=/tmp/shots xcodebuild test ... -only-testing:PairfoilTests/UISnapshots
//

import Testing
import SwiftUI
import AppKit
import ScreenCaptureKit
@testable import Pairfoil

@MainActor
@Suite struct UISnapshots {
    // nonisolated: the @Test trait reads it outside the suite's main actor.
    nonisolated static let outputDirectory = ProcessInfo.processInfo.environment["PAIRFOIL_SNAPSHOT_DIR"]

    @Test(.enabled(if: outputDirectory != nil))
    func renderScreens() async throws {
        let dir = URL(fileURLWithPath: Self.outputDirectory!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let windowSize = CGSize(width: 1100, height: 720)
        PhoneFilesController.shared.showDemoDrive(for: "mock_phone")

        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            for section in DeviceSection.allCases {
                try await render(MainWindowView(appModel: .mock(), initialSection: section),
                                 size: windowSize, dark: dark, to: dir.appendingPathComponent("main-\(section.rawValue)-\(suffix).png"))
            }
            // Notifications asked for and not in yet, as the menus show it.
            let loading = PairfoilAppModel.mock()
            if let phone = loading.connectedDevices.first(where: { $0.id == "mock_phone" }) {
                phone.notifications = []
                phone.isLoadingNotifications = true
                try await render(NotificationsPane(device: phone, onSelectSection: { _ in }),
                                 size: CGSize(width: 820, height: 500), dark: dark,
                                 to: dir.appendingPathComponent("main-notifications-loading-\(suffix).png"))
            }
            // A photo shown large, the third of the demo album.
            RecentPhotos.shared.showDemo(for: "mock_phone", count: 8)
            let demo = RecentPhotos.shared.gallery(for: "mock_phone").photos
            if demo.count > 2 {
                try await render(PhotoViewer(photos: demo, photo: demo[2], deviceId: "mock_phone", select: { _ in },
                                             close: {}),
                                 size: CGSize(width: 900, height: 600), dark: dark,
                                 to: dir.appendingPathComponent("main-viewer-\(suffix).png"))
            }
            // The toolbar's backing once a page is scrolled.
            try await render(MainWindowView(appModel: .mock(), initialSection: .overview)
                                .environment(\.showsScrolledEdge, true),
                             size: windowSize, dark: dark, to: dir.appendingPathComponent("main-scrolled-\(suffix).png"))
            if let phone = PairfoilAppModel.mock().connectedDevices.first(where: { $0.id == "mock_phone" }) {
                try await render(MessagesPane(device: phone, startsComposing: true), size: CGSize(width: 820, height: 560),
                                 dark: dark, to: dir.appendingPathComponent("messages-compose-\(suffix).png"))
            }
            try await render(MenuBarView(menu: .shown(.mock())), size: CGSize(width: 340, height: 700), dark: dark,
                             titled: false, to: dir.appendingPathComponent("menubar-\(suffix).png"))
        }

        // The tests run in the app's own settings: keep the person's value.
        let foldedBefore = UserDefaults.standard.object(forKey: "pairfoil_folded_devices")
        UserDefaults.standard.set("mock_phone", forKey: "pairfoil_folded_devices")
        let folded = PairfoilAppModel.mock()
        folded.selectedDeviceId = "mock_tablet"
        try await render(MainWindowView(appModel: folded, initialSection: .notifications), size: windowSize, dark: true,
                         to: dir.appendingPathComponent("main-folded-dark.png"))
        UserDefaults.standard.set(foldedBefore, forKey: "pairfoil_folded_devices")

        try await render(MainWindowView(appModel: .mockEmpty()), size: windowSize, dark: false,
                         to: dir.appendingPathComponent("main-onboarding-light.png"))

        let nearby = PairfoilAppModel.mock()
        nearby.selectedDeviceId = "mock_available"
        try await render(MainWindowView(appModel: nearby), size: windowSize, dark: false,
                         to: dir.appendingPathComponent("main-nearby-light.png"))

        let offline = PairfoilAppModel.mock()
        offline.selectedDeviceId = "mock_offline"
        try await render(MainWindowView(appModel: offline), size: windowSize, dark: true,
                         to: dir.appendingPathComponent("main-offline-dark.png"))

        let request = PairfoilAppModel.mockPairRequest().incomingPairRequest!
        try await render(PairRequestSheet(request: request, onAccept: {}, onDecline: {}), size: CGSize(width: 420, height: 440),
                         dark: false, titled: false, to: dir.appendingPathComponent("pair-request-light.png"))
        try await render(ConnectByIPSheet { _ in true }, size: CGSize(width: 400, height: 200),
                         dark: false, titled: false, to: dir.appendingPathComponent("connect-ip-light.png"))
        try await render(MenuBarView(menu: .shown(.mockPairRequest())), size: CGSize(width: 320, height: 560), dark: false,
                         titled: false, to: dir.appendingPathComponent("menubar-pair-light.png"))
        try await render(SettingsView(viewModel: .mock()), size: CGSize(width: 600, height: 540), dark: false,
                         to: dir.appendingPathComponent("settings-light.png"))
        let release = AvailableRelease(
            version: AppVersion("1.6")!, tag: "v1.6",
            // Release notes are written into dist/ only while releasing.
            notes: (try? String(contentsOfFile: #filePath.replacingOccurrences(
                of: "PairfoilTests/UISnapshots.swift", with: "dist/notes-1.5.md"), encoding: .utf8)) ?? "",
            pageURL: ReleaseFeed.releasesPage, archiveURL: ReleaseFeed.releasesPage,
            archiveSize: 2_900_000, archiveSHA256: nil)
        let updateStates: [(String, UpdateController.State)] = [
            ("available", .available(release)),
            ("installing", .installing(release, .downloading(received: 1_200_000, expected: 2_900_000))),
            ("installed", .installed(release)),
            ("uptodate", .upToDate),
            ("failed", .failed("Couldn't check for updates. The Internet connection appears to be offline.")),
        ]
        for (name, state) in updateStates {
            UpdateController.shared.setPreviewState(state)
            try await render(UpdateWindowView(controller: .shared), size: CGSize(width: 480, height: name == "available" || name == "installing" ? 400 : 160),
                             dark: name == "installing", to: dir.appendingPathComponent("update-\(name).png"))
        }

        try await render(FilesSettings(viewModel: .mock()), size: CGSize(width: 600, height: 540), dark: false,
                         to: dir.appendingPathComponent("files-settings-light.png"))

        // This Mac's real permissions: give the system a moment to answer.
        _ = Permissions.shared
        try await Task.sleep(for: .seconds(2))
        for dark in [false, true] {
            try await render(PermissionsSettings(viewModel: .mock()), size: CGSize(width: 600, height: 560), dark: dark,
                             to: dir.appendingPathComponent("permissions-\(dark ? "dark" : "light").png"))
        }
        try await render(OnboardingView(appModel: .mock()), size: CGSize(width: 760, height: 640), dark: false,
                         to: dir.appendingPathComponent("first-run-light.png"))

        for dark in [false, true] {
            try await render(RingingView(deviceName: "Pixel 9 Pro") {}, size: CGSize(width: 340, height: 230), dark: dark,
                             titled: false, to: dir.appendingPathComponent("ringing-\(dark ? "dark" : "light").png"))
        }

        for dark in [false, true] {
            try await render(AboutSettings(), size: CGSize(width: 600, height: 540), dark: dark,
                             to: dir.appendingPathComponent("about-\(dark ? "dark" : "light").png"))
        }
    }

    /// Every Settings tab at full length, so a review sees all of each one
    /// without scrolling. Run alone with
    /// -only-testing:PairfoilTests/UISnapshots/renderSettings().
    @Test(.enabled(if: outputDirectory != nil))
    func renderSettings() async throws {
        let dir = URL(fileURLWithPath: Self.outputDirectory!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tabs: [(String, AnyView, CGFloat)] = [
            ("general", AnyView(GeneralSettings(viewModel: .mock())), 1900),
            ("devices", AnyView(DevicesSettings(viewModel: .mock(), page: .constant(nil))), 500),
            ("device-page", AnyView(DevicesSettings(viewModel: .mock(), page: .constant("mock_phone"))), 2700),
            ("notifications", AnyView(NotificationsSettings(viewModel: .mock())), 1100),
            ("files", AnyView(FilesSettings(viewModel: .mock())), 600),
            ("network", AnyView(NetworkSettings(viewModel: .mock())), 1000),
            ("permissions", AnyView(PermissionsSettings(viewModel: .mock())), 800),
            ("about", AnyView(AboutSettings()), 700),
        ]
        for (name, view, height) in tabs {
            try await render(view, size: CGSize(width: 600, height: height), dark: false,
                             to: dir.appendingPathComponent("settings-tab-\(name).png"))
        }
        // The window as it opens, light and dark.
        for dark in [false, true] {
            try await render(SettingsView(viewModel: .mock(), initialTab: .devices, initialDevice: "mock_phone"),
                             size: CGSize(width: 600, height: 540), dark: dark,
                             to: dir.appendingPathComponent("settings-window-device-\(dark ? "dark" : "light").png"))
        }
    }

    /// The states with no phone to show: none paired, nearby only, pairing,
    /// paired but away. Run alone with
    /// -only-testing:PairfoilTests/UISnapshots/renderEmptyStates().
    @Test(.enabled(if: outputDirectory != nil))
    func renderEmptyStates() async throws {
        let dir = URL(fileURLWithPath: Self.outputDirectory!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // A demo model that has searched and stopped, so no spinner shows.
        func model(nearby: [DeviceViewModel] = [], away: [DeviceViewModel] = []) -> PairfoilAppModel {
            let model = PairfoilAppModel.mockEmpty()
            model.availableDevices = nearby
            model.offlineDevices = away
            model.lookingDuration = .zero
            return model
        }
        let pairing = DeviceViewModel.mockAvailablePhone()
        pairing.isAwaitingPairing = true
        pairing.pairingVerificationKey = "54DC916E"

        let looking = model()
        looking.lookingDuration = .seconds(60)
        let single = PairfoilAppModel.mockEmpty()
        single.connectedDevices = [.mockConnectedPhone()]
        single.devicesChanged()
        single.recountWaiting()
        let request = PairfoilAppModel.mockPairRequest()
        request.availableDevices = [pairing]
        request.lookingDuration = .zero

        let popovers: [(String, PairfoilAppModel, CGFloat)] = [
            ("none", model(), 360),
            ("looking", looking, 360),
            ("nearby", model(nearby: [.mockAvailablePhone()]), 420),
            ("pairing", model(nearby: [pairing]), 420),
            ("away", model(away: [.mockOfflinePhone()]), 360),
            ("connected", single, 900),
            ("several", PairfoilAppModel.mock(), 980),
            ("request", request, 1100),
        ]
        for dark in [false, true] {
            for (name, appModel, height) in popovers {
                try await render(MenuBarView(menu: .shown(appModel)), size: CGSize(width: 340, height: height), dark: dark,
                                 titled: false, to: dir.appendingPathComponent("empty-menubar-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
        try await render(MainWindowView(appModel: model(nearby: [.mockAvailablePhone()])), size: CGSize(width: 1100, height: 760),
                         dark: false, to: dir.appendingPathComponent("empty-main-nearby-light.png"))
        try await render(DevicesSettings(viewModel: SettingsViewModel(isMock: true), page: .constant(nil), appModel: model()),
                         size: CGSize(width: 600, height: 400), dark: false,
                         to: dir.appendingPathComponent("empty-settings-devices-light.png"))
        try await render(GeneralSettings(viewModel: SettingsViewModel(isMock: true)), size: CGSize(width: 600, height: 1900),
                         dark: false, to: dir.appendingPathComponent("empty-settings-general-light.png"))
    }

    /// Every pairing and menu bar state, with hover drawn where it matters,
    /// for the design canvas (scripts/ui-catalogue.sh). Files are named
    /// catalogue-<group>-<state>-<appearance>.png. Run alone with
    /// -only-testing:PairfoilTests/UISnapshots/renderCatalogue().
    @Test(.enabled(if: outputDirectory != nil))
    func renderCatalogue() async throws {
        let dir = URL(fileURLWithPath: Self.outputDirectory!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        func connected(_ devices: [DeviceViewModel]) -> PairfoilAppModel {
            let model = PairfoilAppModel.mockEmpty()
            model.connectedDevices = devices
            model.devicesChanged()
            model.recountWaiting()
            return model
        }
        func onePhone() -> PairfoilAppModel { connected([.mockConnectedPhone()]) }
        func fourPhones() -> PairfoilAppModel {
            let extra = [("mock_pixel8", "Pixel 8a"), ("mock_nothing", "Nothing Phone (2)")].map { id, name in
                let phone = DeviceViewModel(id: id, name: name, deviceType: .phone)
                phone.batteryPercent = 64
                phone.networkType = "Wi-Fi"
                return phone
            }
            return connected([.mockConnectedPhone(), .mockConnectedTablet()] + extra)
        }
        func paused() -> PairfoilAppModel {
            PairfoilPause.shared.showForScreenshot(pausedFor: 48 * 60)
            return onePhone()
        }
        func identityProblem() -> PairfoilAppModel {
            let model = PairfoilAppModel.mockEmpty()
            model.identityProblem = "Pairfoil couldn't read its identity from the keychain."
            return model
        }
        func away() -> PairfoilAppModel {
            let model = PairfoilAppModel.mockEmpty()
            model.offlineDevices = [.mockOfflinePhone()]
            return model
        }
        defer { PairfoilPause.shared.showForScreenshot(pausedFor: nil) }

        // (state, model, tab, row drawn as hovered)
        let popovers: [(String, () -> PairfoilAppModel, PopoverTab, String?)] = [
            ("1-no-phone", { .mockEmpty() }, .all, nil),
            ("2-one-phone", onePhone, .all, nil),
            ("3-hover-row", onePhone, .all, "header"),
            ("3b-hover-message", onePhone, .all, "message-mock_phone|thread|101"),
            ("3c-hover-notification-reply", onePhone, .all, "notification-n1"),
            ("3d-hover-notification-plain", onePhone, .all, "notification-n2"),
            ("4-paused", paused, .all, nil),
            ("5-away", away, .all, nil),
            ("6-two-phones-all", { .mock() }, .all, nil),
            ("7-two-phones-phone-tab", { .mock() }, .phone("mock_phone"), nil),
            ("8-four-phones", fourPhones, .all, nil),
            ("9-keychain-problem", identityProblem, .all, nil),
        ]
        for dark in [false, true] {
            let look = dark ? "dark" : "light"
            for (name, make, tab, hovered) in popovers {
                // The test's own settings, never the person's.
                let menu = MenuBarView(menu: .shown(make(), tab: tab)).environment(\.forcedHighlight, hovered)
                    .defaultAppStorage(GlassMenuCapture<EmptyView>.store)
                let size = MenuCapture.size(of: menu, dark: dark)
                try await render(MenuCapture(menu: menu, dark: dark), size: size, dark: dark, titled: false,
                                 to: dir.appendingPathComponent("catalogue-menubar-\(name)-\(look).png"))
                PairfoilPause.shared.showForScreenshot(pausedFor: nil)
            }

            try await renderGlassMenu(dark: dark, to: dir)

            // Add Phone: each step.
            let nearby = PairfoilAppModel.mock()
            let awaiting = PairfoilAppModel.mock()
            awaiting.availableDevices[0].isAwaitingPairing = true
            awaiting.availableDevices[0].pairingVerificationKey = "54DC916E"
            let steps: [(String, PairfoilAppModel, AddPhoneFlow?)] = [
                ("1-get-app", .mockEmpty(), nil),
                ("2-choose", nearby, AddPhoneFlow(pairedIds: nearby.pairedDevices.map(\.id), nearbyCount: 1)),
                ("3-confirm", awaiting, AddPhoneFlow(pairedIds: awaiting.pairedDevices.map(\.id), nearbyCount: 1)),
                ("4-done", .mock(), AddPhoneFlow(pairedIds: [], nearbyCount: 1)),
            ]
            for (name, model, flow) in steps {
                try await render(AddPhoneSheet(appModel: model, initialFlow: flow), size: CGSize(width: 500, height: 480),
                                 dark: dark, titled: false, to: dir.appendingPathComponent("catalogue-addphone-\(name)-\(look).png"))
            }
            try await renderHiddenText(dark: dark, to: dir)
            try await render(MainWindowView(appModel: .mockEmpty()), size: CGSize(width: 1100, height: 760), dark: dark,
                             to: dir.appendingPathComponent("catalogue-addphone-5-first-run-\(look).png"))
        }
    }

    /// Only the captures about notifications Android hides.
    @Test(.enabled(if: outputDirectory != nil))
    func renderHiddenTextScreens() async throws {
        let dir = URL(fileURLWithPath: Self.outputDirectory!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for dark in [false, true] {
            try await renderHiddenText(dark: dark, to: dir)
            let phone = PairedDevice(deviceId: "mock_phone", deviceName: "Pixel 9 Pro", deviceType: .phone, certificateFingerprint: "")
            try await render(DeviceSettingsPage(viewModel: .mock(), device: phone, back: {}), size: CGSize(width: 600, height: 1100),
                             dark: dark, to: dir.appendingPathComponent("catalogue-hidden-settings-\(dark ? "dark" : "light").png"))
            try await render(AddPhoneSheet(appModel: .mock(), initialFlow: AddPhoneFlow(pairedIds: [], nearbyCount: 1)),
                             size: CGSize(width: 500, height: 480), dark: dark, titled: false,
                             to: dir.appendingPathComponent("catalogue-addphone-4-done-\(dark ? "dark" : "light").png"))
        }
    }

    /// The setup window at each step, and a hidden notification and text in
    /// the window and both menus, under the warning.
    private func renderHiddenText(dark: Bool, to dir: URL) async throws {
        let look = dark ? "dark" : "light"
        let pixel = HiddenTextAccess.Phone(serial: "demo", name: "Pixel 9 Pro")
        let stages: [(String, HiddenTextFixer.Stage)] = [
            ("1-needs-adb", .needsADB),
            ("2-needs-phone", .needsPhone),
            ("3-needs-debugging", .needsDebugging(name: pixel.name)),
            ("4-needs-approval", .needsApproval(pixel)),
            ("4b-needs-reconnect", .needsReconnect(name: pixel.name)),
            ("5-ready", .ready(pixel, isAllowed: false)),
            ("5b-already-allowed", .ready(pixel, isAllowed: true)),
            ("6-working", .working(pixel)),
            ("7-failed", .failed(pixel, HiddenTextError.blockedByPhone.localizedDescription)),
            ("8-done", .done(pixel, isAllowed: true)),
        ]
        for (name, stage) in stages {
            let view = HiddenTextSetupView(fixer: HiddenTextFixer(showing: stage)) {}
            try await render(view, size: NSHostingView(rootView: view).fittingSize, dark: dark, titled: false,
                             to: dir.appendingPathComponent("catalogue-hidden-\(name)-\(look).png"))
        }

        func model() -> PairfoilAppModel {
            let phone = DeviceViewModel.mockConnectedPhone()
            for (id, app) in [("h1", "Bank"), ("h2", "Messages")] {
                var note = PhoneNotification(id: id, deviceId: phone.id, appName: app, title: "Northwind",
                                             text: "Sensitive notification content hidden", date: .now,
                                             replyId: nil, isDismissable: true)
                note.isRedacted = true
                phone.notifications.insert(note, at: 0)
            }
            let model = PairfoilAppModel.mockEmpty()
            model.connectedDevices = [phone]
            model.devicesChanged()
            model.recountWaiting()
            return model
        }
        for section in [DeviceSection.overview, .notifications] {
            let window = model()
            window.selectedDeviceId = "mock_phone"
            try await render(MainWindowView(appModel: window, initialSection: section), size: CGSize(width: 1100, height: 720),
                             dark: dark, to: dir.appendingPathComponent("catalogue-hidden-window-\(section.rawValue)-\(look).png"))
        }
        do {
            let glass = GlassMenuRoot(menu: .shown(model()), state: GlassMenuState(), scrolls: false)
            try await render(GlassMenuCapture(menu: glass, dark: dark), size: GlassMenuCapture.size(of: glass, dark: dark),
                             dark: dark, titled: false,
                             to: dir.appendingPathComponent("catalogue-hidden-glass-\(look).png"))
            let classic = MenuBarView(menu: .shown(model()))
                .defaultAppStorage(GlassMenuCapture<EmptyView>.store)
            try await render(MenuCapture(menu: classic, dark: dark), size: MenuCapture.size(of: classic, dark: dark),
                             dark: dark, titled: false,
                             to: dir.appendingPathComponent("catalogue-hidden-classic-\(look).png"))
        }
    }

    /// The glass menu (Notification Center's look) in each state, over a
    /// busy desktop, with hover and an expanded card drawn where it
    /// matters. Files are named catalogue-glass-<state>-<appearance>.png.
    private func renderGlassMenu(dark: Bool, to dir: URL) async throws {
        let look = dark ? "dark" : "light"
        // The menu's own settings store, not the app's: the tests run inside
        // Pairfoil's settings, and switching Recent Photos there switched it
        // in the copy of Pairfoil the person was using.
        let defaults = GlassMenuCapture<EmptyView>.store

        func connected(_ devices: [DeviceViewModel]) -> PairfoilAppModel {
            let model = PairfoilAppModel.mockEmpty()
            model.connectedDevices = devices
            model.devicesChanged()
            model.recountWaiting()
            return model
        }
        func onePhone() -> PairfoilAppModel { connected([.mockConnectedPhone()]) }
        /// A chat with two actions on the phone: Reply and Mark as read.
        func twoActions() -> PairfoilAppModel {
            let phone = DeviceViewModel.mockConnectedPhone()
            if let index = phone.notifications.firstIndex(where: { $0.id == "n1" }) {
                phone.notifications[index].actions = ["Mark as read"]
            }
            return connected([phone])
        }
        func paused() -> PairfoilAppModel {
            PairfoilPause.shared.showForScreenshot(pausedFor: 48 * 60)
            return onePhone()
        }
        func away() -> PairfoilAppModel {
            let model = PairfoilAppModel.mockEmpty()
            model.offlineDevices = [.mockOfflinePhone()]
            return model
        }
        func identityProblem() -> PairfoilAppModel {
            let model = PairfoilAppModel.mockEmpty()
            model.identityProblem = "Pairfoil couldn't read its identity from the keychain."
            return model
        }
        let code = "message-mock_phone|thread|104"
        // (state, model, tab, card drawn hovered, card drawn expanded, photos)
        let states: [(String, () -> PairfoilAppModel, PopoverTab, String?, String?, Bool)] = [
            ("1-one-phone", onePhone, .all, nil, nil, false),
            ("2-hover-notification", twoActions, .all, "notification-n1", nil, false),
            ("3-hover-code", onePhone, .all, code, nil, false),
            ("4-expanded-reply", onePhone, .all, code, code, false),
            ("4b-expanded-notification", twoActions, .all, "notification-n1", "notification-n1", false),
            ("5-hover-three-actions", onePhone, .all, "notification-n1", nil, false),
            ("6-paused", paused, .all, nil, nil, false),
            ("7-all-phones", { .mock() }, .all, nil, nil, false),
            ("8-phone-tab", { .mock() }, .phone("mock_phone"), nil, nil, false),
            ("9-no-phone", { .mockEmpty() }, .all, nil, nil, false),
            ("10-away", away, .all, nil, nil, false),
            ("11-recent-photos", onePhone, .all, nil, nil, true),
            ("12-keychain-problem", identityProblem, .all, nil, nil, false),
        ]
        // A stack taller than its window: the pinned buttons over the fade.
        do {
            let state = GlassMenuState()
            state.maxHeight = 600
            let menu = GlassMenuRoot(menu: .shown(onePhone()), state: state, scrolls: true)
            let size = CGSize(width: GlassMenuRoot.width + GlassMenuCapture<GlassMenuRoot>.margin * 2,
                              height: 600 + GlassMenuCapture<GlassMenuRoot>.menuBar)
            try await render(GlassMenuCapture(menu: menu, dark: dark), size: size, dark: dark, titled: false,
                             to: dir.appendingPathComponent("catalogue-glass-13-scrolling-\(look).png"))
        }
        // A call from an unknown number, ringing.
        do {
            let caller = CallCard.Caller(name: "+918952815902", isContact: false, number: nil, photo: nil,
                                         deviceName: "Pixel 9")
            let card = CallCardView(caller: caller, phase: .ringing(silenced: false), silence: {}, dismiss: {})
                .background(Color(white: dark ? 0.18 : 0.85))
            try await render(card, size: CGSize(width: 440, height: 170), dark: dark, titled: false,
                             to: dir.appendingPathComponent("catalogue-glass-18-call-\(look).png"))
        }
        // The empty states: photos off, looking, failed and none, on a
        // phone with no notifications.
        let quietPhone = {
            let phone = DeviceViewModel.mockConnectedPhone()
            phone.notifications = []
            return connected([phone])
        }
        let photoStates: [(String, Bool, RecentPhotos.Feed)] = [
            ("14-photos-off", false, RecentPhotos.Feed()),
            ("15-photos-loading", true, RecentPhotos.Feed(isRefreshing: true, lastRefresh: .now)),
            ("16-photos-problem", true, RecentPhotos.Feed(lastRefresh: .now, problem: String(localized: "The phone didn't start its file server. Check that KDE Connect's Filesystem expose plugin is on."))),
            ("17-no-photos", true, RecentPhotos.Feed(lastRefresh: .now)),
        ]
        for (name, on, feed) in photoStates {
            defaults.set(on, forKey: RecentPhotos.settingKey)
            RecentPhotos.shared.showFeed(feed, for: "mock_phone")
            let menu = GlassMenuRoot(menu: .shown(quietPhone()), state: GlassMenuState(), scrolls: false)
            let size = GlassMenuCapture.size(of: menu, dark: dark)
            try await render(GlassMenuCapture(menu: menu, dark: dark), size: size, dark: dark, titled: false,
                             to: dir.appendingPathComponent("catalogue-glass-\(name)-\(look).png"))
            // The classic menu shows the same states, without glass.
            let classic = MenuBarView(menu: .shown(quietPhone())).defaultAppStorage(defaults)
            let classicSize = MenuCapture.size(of: classic, dark: dark)
            try await render(MenuCapture(menu: classic, dark: dark), size: classicSize, dark: dark, titled: false,
                             to: dir.appendingPathComponent("catalogue-menubar-\(name)-\(look).png"))
        }
        for (name, make, tab, hovered, expanded, photos) in states {
            defaults.set(photos, forKey: RecentPhotos.settingKey)
            if photos { RecentPhotos.shared.showDemo(for: "mock_phone") }
            let menu = GlassMenuRoot(menu: .shown(make(), tab: tab), state: GlassMenuState(), scrolls: false)
                .environment(\.forcedHighlight, hovered)
                .environment(\.forcedExpansion, expanded)
            let size = GlassMenuCapture.size(of: menu, dark: dark)
            try await render(GlassMenuCapture(menu: menu, dark: dark), size: size, dark: dark, titled: false,
                             to: dir.appendingPathComponent("catalogue-glass-\(name)-\(look).png"))
            PairfoilPause.shared.showForScreenshot(pausedFor: nil)
        }

        // Two fingers to the right on a card: just begun, about to dismiss,
        // and nearly gone.
        defaults.set(false, forKey: RecentPhotos.settingKey)
        for (name, offset) in [("25-swipe-begun", 40.0), ("25b-swipe-halfway", 75), ("26-swipe-ready", 110), ("27-swipe-far", 260)] {
            let menu = GlassMenuRoot(menu: .shown(onePhone()), state: GlassMenuState(), scrolls: false)
                .environment(\.forcedHighlight, "notification-n1")
                .environment(\.forcedSwipe, ForcedSwipe(id: "notification-n1", offset: offset))
            try await render(GlassMenuCapture(menu: menu, dark: dark), size: GlassMenuCapture.size(of: menu, dark: dark),
                             dark: dark, titled: false, to: dir.appendingPathComponent("catalogue-glass-\(name)-\(look).png"))
        }

        // Both styles: the status ring on Wi-Fi and over Tailscale, a
        // battery at 20 %, files held over the menu, and two phones
        // transferring. Files: catalogue-glass-… and catalogue-menubar-….
        defaults.set(false, forKey: RecentPhotos.settingKey)
        defer { defaults.removeObject(forKey: GlassStatusStyle.settingKey) }
        func tailscale() -> PairfoilAppModel {
            let phone = DeviceViewModel.mockConnectedPhone()
            phone.isViaTailscale = true
            return connected([phone])
        }
        func lowBattery() -> PairfoilAppModel {
            let phone = DeviceViewModel.mockConnectedPhone()
            phone.batteryPercent = LowBattery.threshold
            phone.isCharging = false
            return connected([phone])
        }
        func twoTransfers() -> PairfoilAppModel {
            let phones = [DeviceViewModel.mockConnectedPhone(), .mockConnectedTablet()]
            for (index, phone) in phones.enumerated() {
                phone.transfers = [TransferItem(deviceId: phone.id, deviceName: phone.name, filename: "Holiday \(index + 1).mov",
                                                totalBytes: 80_000_000, transferredBytes: 30_000_000, direction: .incoming,
                                                status: .transferring, progress: 0.375)]
            }
            return connected(phones)
        }
        let shared: [(String, () -> PairfoilAppModel, GlassStatusStyle, Bool)] = [
            ("19-ring", onePhone, .ring, false),
            ("20-ring-tailscale", tailscale, .ring, false),
            ("21-ring-low-battery", lowBattery, .ring, false),
            ("22-low-battery", lowBattery, .details, false),
            ("23-files-over-menu", onePhone, .details, true),
            ("24-two-transfers", twoTransfers, .details, false),
        ]
        for (name, make, status, isDropping) in shared {
            defaults.set(status.rawValue, forKey: GlassStatusStyle.settingKey)
            let model = MenuModel.shown(make())
            model.isDropTargeted = isDropping
            let glass = GlassMenuRoot(menu: model, state: GlassMenuState(), scrolls: false)
            try await render(GlassMenuCapture(menu: glass, dark: dark), size: GlassMenuCapture.size(of: glass, dark: dark),
                             dark: dark, titled: false, to: dir.appendingPathComponent("catalogue-glass-\(name)-\(look).png"))
            let classic = MenuBarView(menu: model).defaultAppStorage(defaults)
            try await render(MenuCapture(menu: classic, dark: dark), size: MenuCapture.size(of: classic, dark: dark),
                             dark: dark, titled: false, to: dir.appendingPathComponent("catalogue-menubar-\(name)-\(look).png"))
        }
    }

    /// Every other screen for the design canvas: each page of a phone,
    /// writing a message, the menu bar with Recent Photos, every Settings
    /// tab, the sheets and the small windows. Light and dark. Run alone
    /// with -only-testing:PairfoilTests/UISnapshots/renderCatalogueScreens().
    @Test(.enabled(if: outputDirectory != nil))
    func renderCatalogueScreens() async throws {
        let dir = URL(fileURLWithPath: Self.outputDirectory!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let defaults = UserDefaults.standard
        let photosWereOn = defaults.bool(forKey: RecentPhotos.settingKey)
        defaults.set(true, forKey: RecentPhotos.settingKey)
        defer { defaults.set(photosWereOn, forKey: RecentPhotos.settingKey) }
        PhoneFilesController.shared.showDemoDrive(for: "mock_phone")
        RecentPhotos.shared.showDemo(for: "mock_phone")
        func file(_ name: String, _ look: String) -> URL { dir.appendingPathComponent("catalogue-\(name)-\(look).png") }

        for dark in [false, true] {
            let look = dark ? "dark" : "light"
            for (index, section) in DeviceSection.allCases.enumerated() {
                // As tall as the design's overview frame, which scrolls.
                try await render(MainWindowView(appModel: .mock(), initialSection: section),
                                 size: CGSize(width: 1100, height: 860), dark: dark,
                                 to: file("phone-\(index + 1)-\(section.rawValue)", look))
            }
            // Photos selected one above the other: their rings mustn't touch.
            let gallery = RecentPhotos.shared.gallery(for: "mock_phone")
            gallery.selection.selectAll(gallery.photos)
            try await render(MainWindowView(appModel: .mock(), initialSection: .photos),
                             size: CGSize(width: 1100, height: 860), dark: dark, to: file("phone-photos-selected", look))
            gallery.selection.clear()
            // Refreshing: the spinner where the arrow was.
            gallery.showDemo(gallery.photos, isRefreshing: true)
            try await render(MainWindowView(appModel: .mock(), initialSection: .photos),
                             size: CGSize(width: 1100, height: 860), dark: dark, to: file("phone-photos-refreshing", look))
            gallery.showDemo(gallery.photos)
            if let phone = PairfoilAppModel.mock().connectedDevices.first(where: { $0.id == "mock_phone" }) {
                // On its own, as with the sidebar hidden: the list has the search row.
                try await render(MessagesPane(device: phone, startsComposing: true).environment(\.isSidebarCollapsed, true),
                                 size: CGSize(width: 820, height: 560), dark: dark, to: file("phone-7-new-message", look))
            }
            // A long conversation, its messages under the header: nothing
            // behind the header at rest, its backing under the pointer. The
            // pointer is at the header's far end, not on the name.
            // Then the list filtered to businesses.
            // And the list's own bar: under the pointer, and scrolled.
            let states: [(String, CGPoint?, ThreadFilter)] = [
                ("phone-9d-list-hover", CGPoint(x: 400, y: 84), .all),
                ("phone-9e-list-scrolled", nil, .all),
                ("phone-9-conversation", nil, .all),
                ("phone-9b-conversation-hover", CGPoint(x: 1070, y: 30), .all),
                ("phone-9c-filter-businesses", nil, .businesses),
            ]
            for (name, pointer, filter) in states {
                let model = PairfoilAppModel.mock()
                let messages = model.connectedDevices.first { $0.id == "mock_phone" }?.messages
                messages?.filter = filter
                let isScrolled = name.hasSuffix("list-scrolled")
                if isScrolled, let phone = model.connectedDevices.first(where: { $0.id == "mock_phone" }) {
                    // More conversations than fit, so there's somewhere to scroll.
                    phone.smsThreads += (1...3).flatMap { copy in
                        phone.smsThreads.map {
                            SMSConversation(threadId: $0.threadId + Int64(copy) * 1000, addresses: $0.addresses, messages: $0.messages)
                        }
                    }
                }
                messages?.choose(filter == .all ? 101 : 104)
                try await render(MainWindowView(appModel: model, initialSection: .messages),
                                 size: CGSize(width: 1100, height: 520), dark: dark, pointer: pointer,
                                 scroll: isScrolled ? 60 : nil, to: file(name, look))
            }
            let offline = PairfoilAppModel.mock()
            offline.selectedDeviceId = "mock_offline"
            try await render(MainWindowView(appModel: offline), size: CGSize(width: 1100, height: 720), dark: dark,
                             to: file("phone-8-away", look))

            let photosModel = PairfoilAppModel.mockEmpty()
            photosModel.connectedDevices = [.mockConnectedPhone()]
            photosModel.devicesChanged()
            let withPhotos = MenuBarView(menu: .shown(photosModel))
            try await render(MenuCapture(menu: withPhotos, dark: dark), size: MenuCapture.size(of: withPhotos, dark: dark),
                             dark: dark, titled: false, to: file("menubar-10-recent-photos", look))

            let tabs: [(String, AnyView, CGFloat)] = [
                ("1-general", AnyView(GeneralSettings(viewModel: .mock())), 1500),
                ("2-devices", AnyView(DevicesSettings(viewModel: .mock(), page: .constant(nil))), 500),
                ("3-device-page", AnyView(DevicesSettings(viewModel: .mock(), page: .constant("mock_phone"))), 1800),
                ("3b-device-page-on-mac", AnyView(DevicesSettings(viewModel: .mock(), page: .constant("mock_phone"),
                                                                  initialSide: .onThisMac)), 1000),
                ("4-notifications", AnyView(NotificationsSettings(viewModel: .mock())), 1100),
                ("5-files", AnyView(FilesSettings(viewModel: .mock())), 600),
                ("6-network", AnyView(NetworkSettings(viewModel: .mock())), 1000),
                ("7-permissions", AnyView(PermissionsSettings(viewModel: .mock())), 800),
                ("8-about", AnyView(AboutSettings()), 700),
            ]
            for (name, view, height) in tabs {
                try await render(view, size: CGSize(width: 600, height: height), dark: dark, to: file("settings-\(name)", look))
            }
            try await render(SettingsView(viewModel: .mock(), initialTab: .devices, initialDevice: "mock_phone"),
                             size: CGSize(width: 600, height: 540), dark: dark, to: file("settings-9-window", look))

            let request = PairfoilAppModel.mockPairRequest().incomingPairRequest!
            // Each at the size it takes on screen, so nothing is cut off.
            let pairRequest = PairRequestSheet(request: request, onAccept: {}, onDecline: {})
            try await render(pairRequest, size: fittingSize(of: pairRequest), dark: dark, titled: false,
                             to: file("sheet-1-pair-request", look))
            let connect = ConnectByIPSheet { _ in true }
            try await render(connect, size: fittingSize(of: connect), dark: dark, titled: false,
                             to: file("sheet-2-connect-by-address", look))
            let diagnostics = DiagnosticsView {}
            try await render(diagnostics, size: fittingSize(of: diagnostics), dark: dark, titled: false,
                             to: file("sheet-3-cant-find-phone", look))
            let ringing = RingingView(deviceName: "Pixel 9 Pro") {}
            try await render(ringing, size: fittingSize(of: ringing), dark: dark, titled: false,
                             to: file("sheet-4-ringing", look))
        }
    }

    /// The toolbar over pages with nothing to scroll: no backing, opened
    /// first or after Messages, which changes the window's title bar.
    @Test(.enabled(if: outputDirectory != nil))
    func renderEmptyPageToolbar() async throws {
        let dir = URL(fileURLWithPath: Self.outputDirectory!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for dark in [false, true] {
            for afterMessages in [false, true] {
                let model = PairfoilAppModel.mock()
                model.connectedDevices.first { $0.id == "mock_phone" }?.notifications = []
                try await render(MainWindowView(appModel: model, initialSection: afterMessages ? .messages : .notifications),
                                 size: CGSize(width: 1000, height: 560), dark: dark,
                                 before: { model.show(.notifications, of: "mock_phone") },
                                 to: dir.appendingPathComponent("toolbar-empty-\(afterMessages ? "after-messages" : "first")-\(dark ? "dark" : "light").png"))
            }
        }
    }

    /// The size `view` takes when nothing constrains it, as a sheet sizes
    /// itself, so a capture neither cuts it off nor pads it.
    private func fittingSize<V: View>(of view: V) -> CGSize {
        let size = NSHostingView(rootView: view).fittingSize
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    /// Hosts `view` in a real window and snapshots the window frame, so toolbars
    /// and other window chrome are included.
    private func render<V: View>(_ view: V, size: CGSize, dark: Bool, titled: Bool = true, pointer: CGPoint? = nil,
                                 scroll: CGFloat? = nil, before change: (() -> Void)? = nil,
                                 to url: URL) async throws {
        let environment = ProcessInfo.processInfo.environment
        // PAIRFOIL_SNAPSHOT_ONLY=main-messages,menubar renders just those files.
        if let only = environment["PAIRFOIL_SNAPSHOT_ONLY"],
           !only.split(separator: ",").contains(where: { url.lastPathComponent.hasPrefix($0) }) {
            return
        }
        let style: NSWindow.StyleMask = titled
            ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            : [.borderless]
        let window = SnapshotWindow(contentRect: CGRect(origin: CGPoint(x: 80, y: 80), size: size), styleMask: style, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.backgroundColor = .windowBackgroundColor
        window.contentViewController = NSHostingController(rootView: view.frame(width: size.width, height: size.height))
        window.setContentSize(size)
        // Behind everything and without taking focus; SnapshotWindow still
        // draws as the active window.
        SnapshotDrawing.present(window)
        defer { window.close() }

        try await Task.sleep(for: .milliseconds(900))
        if let change {
            change()
            try await Task.sleep(for: .milliseconds(700))
        }
        if let pointer {
            Self.movePointer(to: pointer, in: window)
            try await Task.sleep(for: .milliseconds(500))
        }
        if let scroll {
            Self.scrollList(by: scroll, in: window)
            try await Task.sleep(for: .milliseconds(500))
        }

        // PAIRFOIL_SNAPSHOT_SCALE=2 draws at that scale, for crisp marketing
        // images on a 1x display, at the cost of Liquid Glass.
        if let scale = ProcessInfo.processInfo.environment["PAIRFOIL_SNAPSHOT_SCALE"].flatMap(Double.init), scale > 1,
           let frameView = window.contentView?.superview ?? window.contentView {
            try SnapshotDrawing.write(frameView, scale: scale, to: url)
            return
        }

        // Capture through the window server, so Liquid Glass and materials
        // appear as they do on screen; cacheDisplay can't draw them.
        if let image = try? await Self.captureWindow(window) {
            let rep = NSBitmapImageRep(cgImage: image)
            try rep.representation(using: .png, properties: [:])?.write(to: url)
            return
        }
        guard let frameView = window.contentView?.superview ?? window.contentView else { return }
        try SnapshotDrawing.write(frameView, scale: window.backingScaleFactor, to: url)
    }

    /// Scrolls the window's first list right of the sidebar.
    private static func scrollList(by distance: CGFloat, in window: NSWindow) {
        func lists(in view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView, scroll.documentView is NSTableView { return [scroll] }
            return view.subviews.flatMap(lists)
        }
        let found = window.contentView.map(lists) ?? []
        guard let scroll = found.first(where: { $0.convert($0.bounds, to: nil).minX > 100 }) else {
            Issue.record("No list to scroll")
            return
        }
        let top = scroll.contentView.bounds.minY
        scroll.contentView.scroll(to: CGPoint(x: 0, y: top + distance))
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(scroll.contentView.bounds.minY == top + distance)
    }

    /// Tells the views tracking `point`, from the window's top left, that
    /// the pointer came in, without moving the person's own pointer.
    private static func movePointer(to point: CGPoint, in window: NSWindow) {
        guard let root = window.contentView?.superview ?? window.contentView else { return }
        let location = CGPoint(x: point.x, y: window.frame.height - point.y)
        func tell(_ view: NSView) {
            for area in view.trackingAreas where area.options.contains(.mouseEnteredAndExited) {
                let rect = area.options.contains(.inVisibleRect) ? view.visibleRect : area.rect
                guard rect.contains(view.convert(location, from: nil)), let owner = area.owner as? NSResponder,
                      let event = NSEvent.enterExitEvent(with: .mouseEntered, location: location, modifierFlags: [],
                                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: window.windowNumber, context: nil,
                                                         eventNumber: 0, trackingNumber: 0, userData: nil) else { continue }
                owner.mouseEntered(with: event)
            }
            view.subviews.forEach(tell)
        }
        tell(root)
    }

    private static func captureWindow(_ window: NSWindow) async throws -> CGImage? {
        let content = try await SCShareableContent.currentProcess
        guard let scWindow = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
        configuration.height = Int(filter.contentRect.height * CGFloat(filter.pointPixelScale))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}

/// A menu bar menu as it shows on screen: the menu's own material over a
/// desktop, with the rounded corners and hairline edge macOS draws. The
/// app gets these from MenuBarExtra's window, which a capture lacks, so
/// without them a light menu came out flat white.
private struct MenuCapture<Menu: View>: View {
    let menu: Menu
    let dark: Bool
    static var inset: CGFloat { 40 }

    @MainActor static func size(of menu: Menu, dark: Bool) -> CGSize {
        let host = NSHostingView(rootView: menu.frame(width: Metrics.popoverWidth))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let fitting = host.fittingSize
        return CGSize(width: Metrics.popoverWidth + inset * 2, height: fitting.height + inset * 2)
    }

    var body: some View {
        ZStack {
            // Stands in for the desktop the menu blurs.
            if let path = ProcessInfo.processInfo.environment["PAIRFOIL_WALLPAPER"],
               let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image).resizable().scaledToFill()
            } else if ProcessInfo.processInfo.environment["PAIRFOIL_SOFT_WALLPAPER"] != nil {
                SoftWallpaper(dark: dark)
            } else {
                LinearGradient(colors: dark
                               ? [Color(red: 0.10, green: 0.14, blue: 0.30), Color(red: 0.28, green: 0.12, blue: 0.32)]
                               : [Color(red: 0.62, green: 0.78, blue: 0.95), Color(red: 0.93, green: 0.76, blue: 0.84)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            menu
                .frame(width: Metrics.popoverWidth)
                .background(MenuMaterial())
                .clipShape(.rect(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
        }
    }
}

private struct MenuMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .menu
        // Within the window: the backdrop above is what it blurs, as the
        // real menu blurs the desktop.
        view.blendingMode = .withinWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// The glass menu as it shows on screen: under a strip of menu bar, over a
/// busy desktop with a white window on it, which the halo blurs and tints.
private struct GlassMenuCapture<Menu: View>: View {
    let menu: Menu
    let dark: Bool
    static var margin: CGFloat { 60 }
    static var menuBar: CGFloat { 24 }

    /// Settings for the captured menus, apart from the app's own.
    static var store: UserDefaults { UserDefaults(suiteName: "PairfoilCatalogue")! }

    @MainActor static func size(of menu: Menu, dark: Bool) -> CGSize {
        let host = NSHostingView(rootView: menu.defaultAppStorage(store))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let fitting = host.fittingSize
        return CGSize(width: ceil(fitting.width) + margin * 2, height: ceil(fitting.height) + menuBar)
    }

    var body: some View {
        ZStack(alignment: .top) {
            // PAIRFOIL_WALLPAPER: a real wallpaper, to compare against a
            // screenshot of Notification Center over the same one.
            if let path = ProcessInfo.processInfo.environment["PAIRFOIL_WALLPAPER"],
               let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image).resizable().scaledToFill()
            } else if ProcessInfo.processInfo.environment["PAIRFOIL_SOFT_WALLPAPER"] != nil {
                SoftWallpaper(dark: dark)
            } else {
                BusyDesktop(dark: dark)
            }
            VStack(spacing: 0) {
                // PAIRFOIL_NO_MENU_BAR: the wallpaper shows there instead,
                // for the pictures in Settings › Menu Style.
                Rectangle()
                    .fill(ProcessInfo.processInfo.environment["PAIRFOIL_NO_MENU_BAR"] == nil
                          ? AnyShapeStyle(.bar) : AnyShapeStyle(.clear))
                    .frame(height: Self.menuBar)
                menu.defaultAppStorage(Self.store)
            }
        }
    }
}

/// Stands in for a desktop: a vivid wallpaper and, over half of it, a
/// white (or dark) window full of photos, the hardest thing for glass.
private struct BusyDesktop: View {
    let dark: Bool

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: dark
                               ? [Color(red: 0.08, green: 0.12, blue: 0.28), Color(red: 0.30, green: 0.10, blue: 0.30)]
                               : [Color(red: 0.55, green: 0.75, blue: 0.97), Color(red: 0.97, green: 0.72, blue: 0.80)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Circle().fill(Color.orange.opacity(0.8)).frame(width: 260).blur(radius: 50)
                    .offset(x: -60, y: proxy.size.height * 0.55)
                Circle().fill(Color.teal.opacity(0.8)).frame(width: 300).blur(radius: 60)
                    .offset(x: proxy.size.width * 0.6, y: proxy.size.height * 0.2)
                // A window across the middle, with a grid of photos.
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(dark ? Color(white: 0.12) : .white)
                    .overlay(alignment: .topLeading) {
                        let colors: [Color] = [.red, .yellow, .green, .blue, .purple, .orange, .pink, .mint, .indigo, .brown]
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(78), spacing: 4), count: 6), spacing: 4) {
                            ForEach(0..<60, id: \.self) { index in
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(colors[(index * 7) % colors.count].gradient)
                                    .frame(height: 78)
                                    .opacity(index % 3 == 0 ? 1 : 0.75)
                            }
                        }
                        .padding(.top, 50)
                        .padding(.leading, 12)
                    }
                    .clipShape(.rect(cornerRadius: 14, style: .continuous))
                    .frame(width: proxy.size.width * 0.62, height: proxy.size.height * 0.7)
                    .offset(x: proxy.size.width * 0.42, y: proxy.size.height * 0.08)
            }
        }
    }
}

/// An original wallpaper in the spirit of macOS's own: soft blue and violet
/// waves. Apple's wallpapers can't ship in a GPL app, and the pictures in
/// Settings › Menu Style are captured over this
/// (PAIRFOIL_SOFT_WALLPAPER=1 with the catalogue).
private struct SoftWallpaper: View {
    let dark: Bool

    var body: some View {
        ZStack {
            LinearGradient(colors: dark
                           ? [Color(red: 0.05, green: 0.09, blue: 0.24), Color(red: 0.16, green: 0.12, blue: 0.38),
                              Color(red: 0.30, green: 0.14, blue: 0.42)]
                           : [Color(red: 0.55, green: 0.74, blue: 0.98), Color(red: 0.70, green: 0.70, blue: 0.97),
                              Color(red: 0.88, green: 0.76, blue: 0.95)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            GeometryReader { proxy in
                let w = proxy.size.width, h = proxy.size.height
                ZStack {
                    Ellipse()
                        .fill(dark ? Color(red: 0.15, green: 0.35, blue: 0.85) : Color(red: 0.35, green: 0.60, blue: 1.0))
                        .frame(width: w * 1.3, height: h * 0.55)
                        .rotationEffect(.degrees(-18))
                        .offset(x: -w * 0.2, y: h * 0.05)
                    Ellipse()
                        .fill(dark ? Color(red: 0.55, green: 0.25, blue: 0.75) : Color(red: 0.85, green: 0.62, blue: 0.98))
                        .frame(width: w * 1.1, height: h * 0.45)
                        .rotationEffect(.degrees(-24))
                        .offset(x: w * 0.3, y: h * 0.38)
                    Ellipse()
                        .fill(dark ? Color(red: 0.25, green: 0.55, blue: 0.95).opacity(0.7) : Color.white.opacity(0.6))
                        .frame(width: w * 0.9, height: h * 0.22)
                        .rotationEffect(.degrees(-14))
                        .offset(x: w * 0.1, y: -h * 0.28)
                }
                .frame(width: w, height: h)
                .blur(radius: min(w, h) * 0.12)
            }
        }
        .clipped()
    }
}
