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
            if let phone = PairfoilAppModel.mock().connectedDevices.first(where: { $0.id == "mock_phone" }) {
                try await render(MessagesPane(device: phone, startsComposing: true), size: CGSize(width: 820, height: 560),
                                 dark: dark, to: dir.appendingPathComponent("messages-compose-\(suffix).png"))
            }
            try await render(MenuBarView(appModel: .mock()), size: CGSize(width: 340, height: 700), dark: dark,
                             titled: false, to: dir.appendingPathComponent("menubar-\(suffix).png"))
        }

        UserDefaults.standard.set("mock_phone", forKey: "pairfoil_folded_devices")
        let folded = PairfoilAppModel.mock()
        folded.selectedDeviceId = "mock_tablet"
        try await render(MainWindowView(appModel: folded, initialSection: .notifications), size: windowSize, dark: true,
                         to: dir.appendingPathComponent("main-folded-dark.png"))
        UserDefaults.standard.removeObject(forKey: "pairfoil_folded_devices")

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
        try await render(MenuBarView(appModel: .mockPairRequest()), size: CGSize(width: 320, height: 560), dark: false,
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
        try await render(OnboardingView(appModel: .mock(), onConnectByIP: {}), size: CGSize(width: 760, height: 640), dark: false,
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
                try await render(MenuBarView(appModel: appModel), size: CGSize(width: 340, height: height), dark: dark,
                                 titled: false, to: dir.appendingPathComponent("empty-menubar-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
        try await render(MainWindowView(appModel: model(nearby: [.mockAvailablePhone()])), size: CGSize(width: 1100, height: 760),
                         dark: false, to: dir.appendingPathComponent("empty-main-nearby-light.png"))
        try await render(DevicesSettings(viewModel: SettingsViewModel(isMock: true), page: .constant(nil), appModel: model()),
                         size: CGSize(width: 600, height: 400), dark: false,
                         to: dir.appendingPathComponent("empty-settings-devices-light.png"))
        try await render(PairPhoneSheet(appModel: model(nearby: [.mockAvailablePhone(), pairing])),
                         size: CGSize(width: 460, height: 420), dark: false, titled: false,
                         to: dir.appendingPathComponent("empty-settings-pair-sheet-light.png"))
        try await render(GeneralSettings(viewModel: SettingsViewModel(isMock: true)), size: CGSize(width: 600, height: 1900),
                         dark: false, to: dir.appendingPathComponent("empty-settings-general-light.png"))
    }

    /// Hosts `view` in a real window and snapshots the window frame, so toolbars
    /// and other window chrome are included.
    private func render<V: View>(_ view: V, size: CGSize, dark: Bool, titled: Bool = true, to url: URL) async throws {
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
