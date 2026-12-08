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
    let onConnectByIP: () -> Void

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
                OfflineDeviceView(device: device, appModel: appModel, onConnectByIP: onConnectByIP)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(device.isConnected ? section.title : device.name)
        // The sidebar says where you are; a title here only competes with
        // the content, and runs into it now that content passes underneath.
        .toolbar(removing: .title)
        // No band behind the toolbar: content runs up under it on every page.
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }

    private var connectedContent: some View {
        Group {
            switch section {
            case .overview: OverviewPane(device: device, onSelectSection: onSelectSection)
            case .messages: MessagesPane(device: device)
            case .notifications: NotificationsPane(device: device)
            case .files: FilesPane(device: device)
            case .photos: PhotosPane(device: device)
            case .commands: CommandsPane(device: device)
            }
        }
        // The page fills the window, so a short one (an empty state) can't
        // pull the banner down to its own middle.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Under the toolbar, not under the content passing beneath it.
        .safeAreaInset(edge: .top, spacing: 0) {
            if Permissions.shared.notifications == .off, !isNotificationsBannerDismissed {
                PermissionBanner(
                    systemImage: "bell.slash.fill",
                    message: "Notifications are turned off for Pairfoil, so phone alerts and replies won't appear on this Mac.",
                    action: Permissions.shared.turnOnNotifications,
                    onDismiss: { isNotificationsBannerDismissed = true }
                )
            }
        }
        // Files dropped anywhere on a connected device's page are sent to it.
        // Not on Photos: photos dragged out of the grid pass over the page,
        // and letting go too early would send the phone its own photos.
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty, section != .photos else { return false }
            device.sendFiles(files)
            onSelectSection(.files)
            return true
        } isTargeted: { isDropTargeted = $0 && section != .photos }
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
    let action: () -> Void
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
            Button("Turn On…", action: action)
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
                        VerificationKeyView(key: key, deviceName: device.name)
                            .padding(12)
                            .frame(maxWidth: .infinity)
                            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: Metrics.Radius.tile, style: .continuous))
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
    let onConnectByIP: () -> Void

    @State private var deviceToUnpair: DeviceViewModel?

    var body: some View {
        VStack(spacing: 18) {
            DeviceHero(type: device.deviceType, isActive: device.status != .offline)

            VStack(spacing: 6) {
                Text(device.name)
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                DeviceStatusLine(device: device)
                    .foregroundStyle(.secondary)
            }

            Text("Open KDE Connect on \(device.name) and make sure it's on the same Wi-Fi as this Mac, or that both are connected to Tailscale. It reconnects automatically.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                PhoneSearchButton(appModel: appModel, title: "Look Again")
                Button("Connect by Address…", action: onConnectByIP)
                    .controlSize(.small)
                    .glassButton()
            }
            .frame(minHeight: 28)

            Button("Can't Find Your Phone?") { appModel.isShowingDiagnostics = true }
                .buttonStyle(.link)

            Button("Unpair…", role: .destructive) { deviceToUnpair = device }
                .buttonStyle(.link)
                .foregroundStyle(.red)
                .padding(.top, 8)
        }
        .frame(maxWidth: 380)
        .padding(32)
        .unpairConfirmation(for: $deviceToUnpair, name: \.name) { $0.unpair() }
    }
}

// MARK: - First run

/// Where to get KDE Connect for Android.
nonisolated enum KDEConnectStore: String, CaseIterable, Identifiable {
    case googlePlay, fDroid

    var id: Self { self }

    var name: String {
        switch self {
        case .googlePlay: "Google Play"
        case .fDroid: "F-Droid"
        }
    }

    var url: URL {
        switch self {
        case .googlePlay: URL(string: "https://play.google.com/store/apps/details?id=org.kde.kdeconnect_tp")!
        case .fDroid: URL(string: "https://f-droid.org/packages/org.kde.kdeconnect_tp/")!
        }
    }
}

struct OnboardingView: View {
    let appModel: PairfoilAppModel

    @State private var store = KDEConnectStore.googlePlay
    /// Held by the page itself, which draws no ring, so the window doesn't
    /// open with the first control (a store link) ringed as if chosen.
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
        VStack(spacing: 24) {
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

            VStack(alignment: .leading, spacing: 16) {
                step(1, "Install KDE Connect on your phone", detail: {
                    HStack(alignment: .top, spacing: 14) {
                        QRCodeImage(url: store.url)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Scan with your phone’s camera.")
                                .foregroundStyle(.secondary)
                            Picker("Store", selection: $store) {
                                ForEach(KDEConnectStore.allCases) { Text($0.name).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                            Link("Open in Browser", destination: store.url)
                                .font(.callout)
                        }
                        .padding(.top, 4)
                    }
                    .padding(.top, 4)
                })
                step(2, "Join the same Wi-Fi network as this Mac", detail: { EmptyView() })
                step(3, "In KDE Connect, tap “\(DeviceIdentity.current?.deviceName ?? String(localized: "this Mac"))” and request pairing", detail: { EmptyView() })
            }
            .frame(width: 400, alignment: .leading)

            VStack(spacing: 10) {
                NearbyPhonesSection(appModel: appModel)
                // Connect by Address is one step inside, with the checks
                // that say whether it's needed.
                Button("Can't Find Your Phone?") { appModel.isShowingDiagnostics = true }
                    .buttonStyle(.link)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
            .frame(width: 460)

            // macOS asks for Local Network on its own as Pairfoil starts
            // looking; this says why, and what's on. Under the nearby
            // phones, so pairing stays in view without scrolling.
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    MacPermissionRows()
                    PhoneDriveRow()
                }
                .padding(6)
            } label: {
                Text("What Pairfoil uses on this Mac")
            }
            .frame(width: 460)
        }
        .focusable()
        .focused($isPageFocused)
        .focusEffectDisabled()
        .defaultFocus($isPageFocused, true)
    }

    private func step(_ number: Int, _ title: LocalizedStringKey, @ViewBuilder detail: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "\(number).circle.fill")
                .font(.title3)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                // "Step 1, Install KDE Connect…" in one stop; the store
                // links under it stay links.
                Text(title)
                    .accessibilityLabel(Text("Step \(number), \(Text(title))"))
                detail()
            }
        }
    }
}

// MARK: - Sheets

struct PairRequestSheet: View {
    let request: PairRequestViewModel
    let onAccept: () -> Void
    let onDecline: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            DeviceHero(type: request.deviceType, isActive: true)

            VStack(spacing: 6) {
                Text("Pair with \(request.deviceName)?")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Only accept if you just started pairing on \(request.deviceName).")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if let key = request.verificationKey {
                VerificationKeyView(key: key, deviceName: request.deviceName)
                    .padding(12)
                    .frame(maxWidth: .infinity)
                    .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: Metrics.Radius.tile, style: .continuous))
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
