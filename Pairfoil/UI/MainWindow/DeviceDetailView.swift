//
//  DeviceDetailView.swift
//  Pairfoil
//
//  Right-hand side of the main window for one device, plus the states shown
//  when that device is nearby-but-unpaired, offline, or when there are none.
//

import SwiftUI

struct DeviceDetailView: View {
    @Bindable var device: DeviceViewModel
    let appModel: PairfoilAppModel
    let section: DeviceSection
    let onSelectSection: (DeviceSection) -> Void

    @State private var isDropTargeted = false
    /// The notifications banner was closed. It stays closed; Settings ›
    /// Permissions still shows the switch.
    @AppStorage("pairfoil_notifications_banner_dismissed") private var isNotificationsBannerDismissed = false

    var body: some View {
        Group {
            switch device.status {
            case .connected:
                connectedContent
            case .available:
                NearbyDeviceView(device: device)
            case .offline:
                OfflineDeviceView(device: device, appModel: appModel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.pageBackground)
        .navigationTitle(device.isConnected ? section.title : device.name)
        // Every page's title is a PageHeader, so all look alike: the
        // window's own title is never shown. Overview's has the phone and
        // how it's doing, Notifications its count; the rest come from here.
        .toolbar(removing: .title)
        .toolbar {
            if device.isConnected, let title = sharedHeaderTitle {
                PageHeader(title, subtitle: device.name)
            }
        }
    }

    /// The page's name for the shared header, for pages with nothing
    /// more to say under it. Messages lays out its own toolbar.
    private var sharedHeaderTitle: String? {
        switch section {
        case .files, .commands: section.title
        case .overview, .notifications, .messages, .photos: nil
        }
    }

    /// Whether files dropped on the page are sent to the phone. Not on
    /// Photos: photos dragged out of the grid pass over the page, and letting
    /// go too early would send the phone its own photos. Nor with Share off
    /// for the phone, when nothing would be sent.
    static func takesDrops(_ device: DeviceViewModel, on section: DeviceSection) -> Bool {
        section != .photos && DeviceAction.sendFiles.isAvailable(on: device)
    }

    private var showsNotificationsBanner: Bool {
        Permissions.shared.notifications == .off && !isNotificationsBannerDismissed
    }

    /// Where hidden notifications are listed, not over Files or Photos.
    private var showsHiddenTextWarning: Bool {
        [.overview, .notifications, .messages].contains(section) && device.showsHiddenTextWarning
    }

    private var connectedContent: some View {
        Group {
            switch section {
            case .overview: OverviewPane(device: device, onSelectSection: onSelectSection)
            case .messages: MessagesPane(device: device)
            case .notifications: NotificationsPane(device: device, onSelectSection: onSelectSection)
            case .files: FilesPane(device: device)
            case .photos: PhotosPane(device: device)
            case .commands: CommandsPane(device: device)
            }
        }
        // The page fills the window, so a short one (an empty state) can't
        // pull the banner down to its own middle.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Under the toolbar. A safe-area bar, not an inset: the toolbar's
        // scroll edge blur then still reaches the page's scroll view.
        // One at a time, the Mac's own first.
        .modifier(TopBar(isShown: showsNotificationsBanner || showsHiddenTextWarning) {
            if showsNotificationsBanner {
                PermissionBanner(
                    systemImage: "bell.slash.fill",
                    message: "Notifications are turned off for Pairfoil, so phone alerts and replies won't appear on this Mac.",
                    action: Permissions.shared.turnOnNotifications,
                    onDismiss: { isNotificationsBannerDismissed = true }
                )
            } else {
                PermissionBanner(
                    systemImage: "eye.slash.fill",
                    message: "Android is hiding sign-in codes and other sensitive text from this Mac.",
                    actionTitle: "Set Up",
                    action: { HiddenTextWindow.shared.show(deviceId: device.id) },
                    onNeverAgain: { NotificationPreferences.shared.setWarnsOfHiddenText(false, deviceId: device.id) },
                    onDismiss: { NotificationPreferences.shared.dismissHiddenTextWarning(device.id) }
                )
            }
        })
        // Files dropped anywhere on a connected device's page are sent to it.
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty, Self.takesDrops(device, on: section) else { return false }
            RefusalNotice.post(device.sendFiles(files))
            onSelectSection(.files)
            return true
        } isTargeted: { isDropTargeted = $0 && Self.takesDrops(device, on: section) }
        .overlay {
            if isDropTargeted {
                DropOverlay(deviceName: device.name)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: isDropTargeted)
    }
}

/// Shown while files are dragged over a connected device's page: the page
/// blurs from edge to edge and says, in the middle, what dropping will do.
private struct DropOverlay: View {
    let deviceName: String

    var body: some View {
        ZStack {
            // The blur runs to every edge, under the toolbar and the sidebar.
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            // The prompt stays inside the safe area, so it's centred in the
            // part of the pane you can see, wherever the sidebar is.
            VStack(spacing: 14) {
                Image(systemName: "arrow.up.doc.fill")
                    .font(.system(size: 52, weight: .light))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("Drop to send to \(deviceName)")
                    .font(.title2.weight(.semibold))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Says what's missing and why, with the one button that turns it on.
struct PermissionBanner: View {
    let systemImage: String
    let message: LocalizedStringKey
    var actionTitle: LocalizedStringKey = "Turn On…"
    let action: () -> Void
    /// Shows Don't Show Again, for one that comes back after it's closed.
    var onNeverAgain: (() -> Void)?
    /// Shows a close button; nil for a banner that can't be put away.
    var onDismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(message)
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onNeverAgain {
                Button("Don't Show Again", action: onNeverAgain)
                    .controlSize(.small)
            }
            Button(actionTitle, action: action)
                .controlSize(.small)
            if let onDismiss {
                Button("Hide", systemImage: "xmark", action: onDismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Hide this message")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.1))
        .overlay(alignment: .bottom) { Divider() }
    }
}

// MARK: - Nearby (unpaired)

struct NearbyDeviceView: View {
    @Bindable var device: DeviceViewModel

    var body: some View {
        VStack(spacing: 18) {
            DeviceHero(type: device.deviceType, isActive: device.status != .offline)

            VStack(spacing: 6) {
                Text(device.name)
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Nearby on your network")
                    .foregroundStyle(.secondary)
            }

            if device.isAwaitingPairing {
                VStack(spacing: 10) {
                    // The line under it says what's being waited for.
                    ProgressView()
                        .accessibilityHidden(true)
                    Text("Accept the request on \(device.name) to finish pairing.")
                        .foregroundStyle(.secondary)
                    if let key = device.pairingVerificationKey {
                        VerificationKeyTile(key: key, deviceName: device.name)
                    }
                }
                .frame(minHeight: 64)
            } else {
                Button {
                    device.pair()
                } label: {
                    Text("Pair")
                        .frame(minWidth: 120)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(height: 64)
            }

            Text("Pairing lets this Mac and \(device.name) share notifications, messages, files and the clipboard. Data stays on your local network and is encrypted.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 380)
        .padding(32)
    }
}

// MARK: - Offline (paired, not reachable)

struct OfflineDeviceView: View {
    let device: DeviceViewModel
    let appModel: PairfoilAppModel

    @State private var deviceToUnpair: DeviceViewModel?

    var body: some View {
        // Drawn here rather than as ContentUnavailableView: that set the
        // phone far above its name and the buttons in one crowded row.
        VStack(spacing: 22) {
            VStack(spacing: 10) {
                Image(systemName: device.deviceType.systemImageName)
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(device.name)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("\(device.name) isn't nearby. Open KDE Connect on it, on the same Wi-Fi as this Mac or on Tailscale; it reconnects by itself.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // One action a row: the main one first, help under it, and
            // Unpair quietly last.
            VStack(spacing: 12) {
                PhoneSearchButton(appModel: appModel, title: "Look Again", size: .large)
                    .frame(minHeight: 32)
                // Connect by Address is one step inside Can't Find Your
                // Phone, with the checks that say whether it's needed.
                Button("Can't Find Your Phone?") { appModel.isShowingDiagnostics = true }
                    .buttonStyle(.link)
                Button("Unpair…", role: .destructive) { deviceToUnpair = device }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: 420)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .unpairConfirmation(for: $deviceToUnpair, name: \.name) { $0.unpair() }
    }
}

// MARK: - First run

/// A welcome, not a second pairing screen: Add Phone… opens the same sheet
/// as the window's + button, so pairing has one place and one way.
struct OnboardingView: View {
    let appModel: PairfoilAppModel

    /// Held by the page itself, which draws no ring, so the window doesn't
    /// open with Can't Find Your Phone? ringed as if chosen.
    @FocusState private var isPageFocused: Bool

    var body: some View {
        // Centred when it fits; scrolls in a short window.
        GeometryReader { proxy in
            ScrollView {
                content
                    .padding(32)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .navigationTitle("Pairfoil")
    }

    private var content: some View {
        VStack(spacing: 28) {
            VStack(spacing: 10) {
                // The app icon carries its own shape and shadow.
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 88, height: 88)
                    .accessibilityHidden(true)
                Text("Connect Your Android Phone")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Pairfoil works with the free KDE Connect app.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 12) {
                Button {
                    appModel.isShowingAddPhone = true
                } label: {
                    Text("Add Phone…")
                        .frame(minWidth: 120)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                // Connect by Address is one step inside, with the checks
                // that say whether it's needed.
                Button("Can't Find Your Phone?") { appModel.isShowingDiagnostics = true }
                    .buttonStyle(.link)
            }

            // macOS asks for Local Network on its own as Pairfoil starts
            // looking; this says why, and what's on.
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    MacPermissionRows()
                    PhoneDriveRow()
                }
                .padding(6)
            } label: {
                Text("What Pairfoil Uses on This Mac")
                    .font(.headline)
            }
            .frame(width: 460)
        }
        .focusable()
        .focused($isPageFocused)
        .focusEffectDisabled()
        .defaultFocus($isPageFocused, true)
    }
}

// MARK: - Sheets

struct PairRequestSheet: View {
    let request: PairRequestViewModel
    let onAccept: () -> Void
    let onDecline: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            // The app's icon, as a macOS alert shows.
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("Pair with \(request.deviceName)?")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Only accept if you just started pairing on \(request.deviceName).")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if let key = request.verificationKey {
                VerificationKeyTile(key: key, deviceName: request.deviceName)
            }

            HStack(spacing: 12) {
                Button(role: .cancel, action: onDecline) {
                    Text("Decline").frame(maxWidth: .infinity)
                }
                .keyboardShortcut(.cancelAction)

                Button(action: onAccept) {
                    Text("Pair").frame(maxWidth: .infinity)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding(28)
        .frame(width: 420)
        .interactiveDismissDisabled()
    }
}

struct ConnectByIPSheet: View {
    /// Resolves and adds the address; false if it couldn't be resolved.
    let onConnect: (String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var isResolving = false
    @State private var failedAddress: String?
    @FocusState private var isFocused: Bool

    private var trimmed: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// An IPv4 address or a host name such as a Tailscale MagicDNS name.
    private var isPlausible: Bool {
        guard !trimmed.isEmpty, trimmed.count <= 253, !trimmed.hasPrefix("."), !trimmed.hasSuffix("..") else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-"))
        return trimmed.unicodeScalars.allSatisfy(allowed.contains)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Connect by Address")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Use your phone's Wi-Fi IP address (Settings › About phone › Status), or its Tailscale address or name to connect from anywhere.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                TextField("Address", text: $address, prompt: Text("192.168.1.45 or phone.tailnet.ts.net"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
                    .focused($isFocused)
                    .onSubmit(connect)
                    .onChange(of: address) { failedAddress = nil }

                if let failedAddress {
                    Text("Couldn't find “\(failedAddress)”. Check the address, and that Tailscale is connected if you're using it.")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                if isResolving {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Connecting")
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Connect", action: connect)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!isPlausible || isResolving)
            }
        }
        .padding(24)
        .frame(width: 420)
        .onAppear { isFocused = true }
    }

    private func connect() {
        guard isPlausible, !isResolving else { return }
        let target = trimmed
        isResolving = true
        Task {
            let added = await onConnect(target)
            isResolving = false
            if added {
                dismiss()
            } else {
                failedAddress = target
            }
        }
    }
}

/// A bar at the top of a page. Only there while it's shown: an empty inset
/// still stood between the toolbar and the page's scroll view, and macOS
/// then drew no blur under the toolbar as content scrolled beneath it.
private struct TopBar<Bar: View>: ViewModifier {
    let isShown: Bool
    @ViewBuilder let bar: () -> Bar

    func body(content: Content) -> some View {
        if !isShown {
            content
        } else if #available(macOS 26.0, *) {
            content.safeAreaBar(edge: .top, spacing: 0) { bar() }
        } else {
            content.safeAreaInset(edge: .top, spacing: 0) { bar() }
        }
    }
}
