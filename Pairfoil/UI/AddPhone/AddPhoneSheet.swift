//
//  AddPhoneSheet.swift
//  Pairfoil
//
//  Add Phone: the one place pairing starts on this Mac, as a sheet of a
//  few steps the way macOS sets up a device. Get KDE Connect, choose the
//  phone, compare the key, done. The window's + button, the first-run page
//  and anything else that starts pairing open it through
//  PairfoilAppModel.isShowingAddPhone.
//

import SwiftUI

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

struct AddPhoneSheet: View {
    let appModel: PairfoilAppModel
    /// Demo data and snapshots start on a given step's state.
    var initialFlow: AddPhoneFlow?

    @State private var flow: AddPhoneFlow?
    @State private var store = KDEConnectStore.googlePlay
    @State private var isShowingDiagnostics = false
    @State private var isConnectingByAddress = false
    @State private var connectAfterDiagnostics = false

    static let width: CGFloat = 500

    private var step: AddPhoneStep {
        guard let flow else { return .getApp }
        return flow.step(
            awaitingIds: appModel.availableDevices.filter(\.isAwaitingPairing).map(\.id),
            pairedIds: appModel.pairedDevices.map(\.id)
        )
    }

    private func device(_ id: String) -> DeviceViewModel? {
        appModel.allDevices.first { $0.id == id }
    }

    var body: some View {
        VStack(spacing: 0) {
            // No scroll view: each step fits, and the window takes its
            // height, so a short step leaves no empty space.
            page
                .padding(.horizontal, 32)
                .padding(.top, 14)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity)
            footer
                .padding(20)
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            if flow == nil {
                flow = initialFlow ?? AddPhoneFlow(
                    pairedIds: appModel.pairedDevices.map(\.id),
                    nearbyCount: appModel.pairablePhones.count
                )
            }
            // Searching while the first step is read means the phone is
            // usually listed by the time Continue is clicked.
            appModel.lookForPhones()
        }
        .onChange(of: step) { flow?.entered(step) }
        // Nested here: the window's own sheets can't show over this one.
        .sheet(isPresented: $isShowingDiagnostics, onDismiss: {
            if connectAfterDiagnostics {
                connectAfterDiagnostics = false
                isConnectingByAddress = true
            }
        }) {
            DiagnosticsView {
                connectAfterDiagnostics = true
                isShowingDiagnostics = false
            }
        }
        .sheet(isPresented: $isConnectingByAddress) {
            ConnectByIPSheet { await appModel.addManualPeer(address: $0) }
        }
    }

    // MARK: Pages

    @ViewBuilder
    private var page: some View {
        switch step {
        case .getApp: getAppPage
        case .choosePhone: choosePhonePage
        case .confirm(let id): confirmPage(id)
        case .done(let id): donePage(id)
        }
    }

    private func header(_ title: Text, _ line: Text, @ViewBuilder image: () -> some View) -> some View {
        VStack(spacing: 10) {
            image()
                .frame(height: 64)
                .accessibilityHidden(true)
            title
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            line
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 400)
    }

    private var getAppPage: some View {
        VStack(spacing: 20) {
            header(
                Text("Get KDE Connect on Your Phone"),
                Text("Pairfoil works with the free KDE Connect app. Scan the code with your phone’s camera to install it, or click Continue if it’s already installed.")
            ) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
            }
            VStack(spacing: 12) {
                QRCodeImage(url: store.url, size: 136)
                Picker("Store", selection: $store) {
                    ForEach(KDEConnectStore.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Link("Open in Browser", destination: store.url)
                    .font(.callout)
            }
        }
    }

    private var choosePhonePage: some View {
        VStack(spacing: 20) {
            header(
                Text("Choose Your Phone"),
                Text("Open KDE Connect on your phone, on the same Wi-Fi as this Mac. Then click Pair next to its name.")
            ) {
                Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                    .font(.system(size: 48))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
            }
            VStack(alignment: .leading, spacing: 8) {
                if let id = flow?.unansweredPhone(at: step) {
                    let name = device(id)?.name ?? String(localized: "The phone")
                    Label("\(name) didn’t pair. Try again, then tap Accept in KDE Connect’s notification on the phone.", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .symbolRenderingMode(.multicolor)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
                NearbyPhonesSection(appModel: appModel)
            }
        }
    }

    private func confirmPage(_ id: String) -> some View {
        let phone = device(id)
        let name = phone?.name ?? String(localized: "your phone")
        return VStack(spacing: 20) {
            header(
                Text("Confirm on \(name)"),
                Text("KDE Connect on \(name) asks to pair with \(PairingHelp.macName). Tap Accept there if it shows the same key.")
            ) {
                DeviceHero(type: phone?.deviceType ?? .phone, isActive: true)
            }
            if let key = phone?.pairingVerificationKey {
                VerificationKeyTile(key: key, deviceName: name, maxWidth: 360)
            }
            HStack(spacing: 8) {
                // The text beside it says what's being waited for.
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
                Text("Waiting for \(name)")
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func donePage(_ id: String) -> some View {
        let name = device(id)?.name ?? String(localized: "Your phone")
        return VStack(spacing: 24) {
            header(
                Text("\(name) Is Paired"),
                Text("Its notifications, texts and files now come to this Mac whenever it’s nearby.")
            ) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 56))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .green)
            }
            // Offered here, before the first code comes through hidden.
            GroupBox {
                HStack(spacing: 12) {
                    Image(systemName: "eye.slash")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Want sign-in codes on this Mac?")
                        Text("Android 15 and later hide them. Pairfoil can change that. You need a USB cable.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button("Set Up") {
                        finish(showing: id)
                        HiddenTextWindow.shared.show(deviceId: id)
                    }
                }
                .padding(6)
            }
        }
        .padding(.top, 24)
    }

    // MARK: Footer

    /// Help at the leading edge, as a macOS assistant keeps it; Cancel,
    /// Back and Continue at the trailing edge.
    private var footer: some View {
        HStack(spacing: 12) {
            if step == .choosePhone {
                // Connect by Address is one step inside, with the checks
                // that say whether it's needed.
                Button("Can't Find Your Phone?") { isShowingDiagnostics = true }
                    .buttonStyle(.link)
            }
            Spacer(minLength: 8)
            switch step {
            case .getApp:
                cancelButton
                Button("Continue") { flow?.hasContinued = true }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            case .choosePhone:
                cancelButton
                Button("Back") {
                    flow?.hasContinued = false
                    flow?.lastChosen = nil
                }
            case .confirm(let id):
                cancelButton
                Button("Back") {
                    // The request stays with the phone until it times out;
                    // accepting it there still pairs, and this moves on.
                    device(id)?.isAwaitingPairing = false
                    flow?.lastChosen = nil
                }
            case .done(let id):
                Button("Done") { finish(showing: id) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var cancelButton: some View {
        Button("Cancel", role: .cancel) { appModel.isShowingAddPhone = false }
            .keyboardShortcut(.cancelAction)
    }

    /// Closes the sheet on the new phone, so the window shows it.
    private func finish(showing id: String) {
        appModel.selectedDeviceId = id
        appModel.isShowingAddPhone = false
    }
}

#if DEBUG
#Preview("Get KDE Connect") {
    AddPhoneSheet(appModel: .mockEmpty())
}

#Preview("Choose Your Phone") {
    AddPhoneSheet(appModel: .mock())
}
#endif
