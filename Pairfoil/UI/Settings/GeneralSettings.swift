//
//  GeneralSettings.swift
//  Pairfoil
//
//  Settings › General, with its Tailscale section.
//

import AppKit
import SwiftUI

struct GeneralSettings: View {
    @Bindable var viewModel: SettingsViewModel
    /// The name as typed; saved when the field loses focus, on Return, and
    /// when the tab or Settings closes, as a Mac settings field is.
    @State private var name: String
    @FocusState private var isNameFocused: Bool
    @AppStorage(MotionPreference.key) private var reduceMotion = false
    @AppStorage(OneTimeCode.autoCopyKey) private var copyCodes = false
    @AppStorage(NativeNotificationFilter.deferToWhatsAppKey) private var deferToWhatsApp = true
    @AppStorage(CallMediaPauser.settingKey) private var pauseMediaDuringCalls = true
    @AppStorage(CallCard.settingKey) private var showCallCard = true
    @AppStorage(PhoneNowPlaying.settingKey) private var showPhoneNowPlaying = true
    @AppStorage(AwayLock.settingKey) private var lockWhenPhoneLeaves = false
    @AppStorage(AwayMedia.settingKey) private var pauseMediaWhenPhoneLeaves = false
    @AppStorage(AwayMedia.resumeWithinKey) private var resumeMediaWithin = AwayMedia.defaultResumeWithin
    @AppStorage(BatteryPlugin.lowBatteryAlertsKey) private var warnsLowBattery = true
    @AppStorage(BatteryPlugin.chargeAlertKey) private var alertsWhenCharged = false
    @AppStorage(BatteryPlugin.chargeAlertLevelKey) private var chargeAlertLevel = BatteryPlugin.defaultChargeAlertLevel
    @AppStorage(MenuBarIcon.batterySettingKey) private var showsBatteryInMenuBar = false
    @AppStorage(LockDevicePlugin.settingKey) private var phoneCanLock = true
    @AppStorage(MenuBarMessages.settingKey) private var showsUnreadMessages = false
    @AppStorage(MenuBarMessages.hidePreviewsKey) private var hidesMessagePreviews = false
    @AppStorage(RecentPhotos.settingKey) private var showsRecentPhotos = false

    init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
        // Seeded once: seeding on appear wrote over an edit in progress
        // whenever the row was made again.
        _name = State(initialValue: viewModel.deviceName)
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                    .focused($isNameFocused)
                    .onSubmit(saveName)
                    .onChange(of: isNameFocused) { if !isNameFocused { saveName() } }
            } header: {
                Text("This Mac")
            } footer: {
                Text("Shown on your phone in KDE Connect.")
                    .foregroundStyle(.secondary)
            }

            Section {
                LaunchAtLoginRow(viewModel: viewModel)
                Toggle(isOn: $reduceMotion) {
                    Text("Reduce motion")
                    Text("Turns off Pairfoil's animations, such as the drop highlight and list changes.")
                }
                Toggle(isOn: $copyCodes) {
                    Text("Copy verification codes automatically")
                    Text("When a notification from your phone contains a sign-in code, Pairfoil puts it on the clipboard.")
                }
                Toggle(isOn: $deferToWhatsApp) {
                    Text("Let WhatsApp for Mac show its own alerts")
                    Text("While WhatsApp is open on this Mac, Pairfoil doesn't show a second banner for the same message. WhatsApp messages still appear in Pairfoil's list.")
                }
                Toggle(isOn: $showsUnreadMessages) {
                    Text("Show unread texts in the menu bar")
                    Text("Lists the newest unread conversations in the menu bar, where you can answer them without opening the window.")
                }
                Toggle(isOn: $hidesMessagePreviews) {
                    Text("Hide who texted and what they said")
                    Text("The menu bar shows only how many texts are waiting in each conversation.")
                }
                .disabled(!showsUnreadMessages)
                Toggle(isOn: $showsRecentPhotos) {
                    Text("Show phone photos")
                    Text("Shows your phone's newest photos in the menu bar, and all of them on a Photos page for each phone. Pairfoil reads them over KDE Connect's file sharing and keeps small previews on this Mac until you turn this off. Choose each phone's folders in Settings › Devices.")
                }
                .onChange(of: showsRecentPhotos) {
                    // Nothing from the camera roll stays on the Mac once it's off.
                    if !showsRecentPhotos { RecentPhotos.shared.turnOff() }
                }
                Toggle(isOn: $showsBatteryInMenuBar) {
                    Text("Show your phone's battery in the menu bar")
                    Text("Puts your phone's charge next to Pairfoil's icon while it's connected.")
                }
                Toggle(isOn: $showPhoneNowPlaying) {
                    Text("Show the phone's music in Now Playing")
                    Text("What's playing on your phone appears in Control Center and the menu bar's Now Playing, and your Mac's media keys control it.")
                }
                Toggle(isOn: $showCallCard) {
                    Text("Show calls in a floating card")
                    Text("Incoming calls appear in a card at the top right that stays until the phone stops ringing, then becomes a small pill while you're on the call.")
                }
                Toggle(isOn: $pauseMediaDuringCalls) {
                    Text("Pause media during calls")
                    Text("Pauses what's playing on this Mac while your phone rings or you're on a call, and resumes it afterwards.")
                }
                Toggle(isOn: $warnsLowBattery) {
                    Text("Warn when your phone's battery is low")
                    Text("Shows a notification when your phone says its battery is running low.")
                }
                Toggle(isOn: $alertsWhenCharged) {
                    Text("Alert me when my phone reaches \(MenuBarIcon.batteryText(chargeAlertLevel)) while charging")
                    Text("Shows one notification each time a charging phone gets there, for example to unplug it at 80% and spare the battery. At 100%, it says the phone is fully charged.")
                }
                Stepper(value: $chargeAlertLevel, in: BatteryPlugin.chargeAlertLevels, step: BatteryPlugin.chargeAlertStep) {
                    HStack {
                        Text("Charge level")
                        Spacer()
                        Text(MenuBarIcon.batteryText(chargeAlertLevel))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!alertsWhenCharged)
                Toggle(isOn: $lockWhenPhoneLeaves) {
                    Text("Lock this Mac when your phone leaves")
                    Text("Locks the screen when your phone has been disconnected for half a minute, such as when you walk away with it.")
                }
                Toggle(isOn: $pauseMediaWhenPhoneLeaves) {
                    Text("Pause media when your phone leaves")
                    Text("Pauses what's playing on this Mac when your phone has been disconnected for half a minute. Not when this Mac changed networks, or while another of your phones is still connected.")
                }
                Picker("Play it again when your phone is back", selection: $resumeMediaWithin) {
                    ForEach(AwayMedia.resumeChoices, id: \.self) { minutes in
                        if minutes == 0 {
                            Text("Never")
                        } else {
                            Text("Within \(Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide)))")
                        }
                    }
                }
                .disabled(!pauseMediaWhenPhoneLeaves)
                Toggle(isOn: $phoneCanLock) {
                    Text("Let your phone lock this Mac")
                    Text("KDE Connect on your phone can lock the screen. Unlocking still needs your password.")
                }
            }

            TailscaleSection(viewModel: viewModel)

            Section("Identity") {
                LabeledContent("Device ID") {
                    Text(viewModel.deviceId)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                }
                LabeledContent("Certificate") {
                    VStack(alignment: .trailing, spacing: 1) {
                        ForEach(FingerprintFormat.rows(viewModel.certificateFingerprint), id: \.self) { Text($0) }
                    }
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                }
                LabeledContent("Listening on", value: String(localized: "Port \(viewModel.listeningPort)"))
            }
        }
        .formStyle(.grouped)
        // Switching tab or closing Settings doesn't take focus from the
        // field first, so the name is saved here too.
        .onDisappear(perform: saveName)
        // Coming back from System Settings makes Pairfoil active again; the
        // Login Items switch may have changed meanwhile.
        .onAppear { viewModel.checkLaunchAtLoginStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            viewModel.checkLaunchAtLoginStatus()
        }
    }
}

// MARK: - Name

extension GeneralSettings {
    /// Shows the name as saved, cleaned or put back when nothing was left.
    private func saveName() {
        let saved = viewModel.saveDeviceName(name)
        if name != saved { name = saved }
    }
}

// MARK: - Open at Login

/// The switch shows what macOS will really do at login. When the user has
/// turned Pairfoil off in System Settings › General › Login Items, only they
/// can turn it back on there, so the row says so and offers the way.
private struct LaunchAtLoginRow: View {
    @Bindable var viewModel: SettingsViewModel

    var body: some View {
        Toggle(isOn: Binding(
            get: { viewModel.launchAtLogin.isOn },
            set: { viewModel.setLaunchAtLogin($0) }
        )) {
            Text("Open at Login")
            if viewModel.launchAtLogin == .needsApproval {
                Text("Turned off in System Settings › General › Login Items. Turn Pairfoil on there to open it at login.")
            }
        }
        if viewModel.launchAtLogin == .needsApproval {
            HStack {
                Spacer()
                Button("Open Login Items…") { viewModel.openLoginItemsSettings() }
            }
        }
    }
}

// MARK: - Tailscale

private struct TailscaleSection: View {
    @Bindable var viewModel: SettingsViewModel

    var body: some View {
        Section {
            Toggle("Find devices over Tailscale", isOn: $viewModel.isTailscaleDiscoveryEnabled)
                .disabled(!isRunning)
            LabeledContent("Status") {
                Text(statusText)
                    .multilineTextAlignment(.trailing)
            }
        } header: {
            Text("Tailscale")
        } footer: {
            Text("Connects to your phone from anywhere when both devices are on your Tailscale network. Pairfoil only contacts Android and iOS devices signed in to your own Tailscale account.")
                .foregroundStyle(.secondary)
        }
    }

    private var isRunning: Bool {
        if case .running = viewModel.tailscaleStatus { return true }
        return false
    }

    private var statusText: String {
        switch viewModel.tailscaleStatus {
        case .notInstalled:
            return String(localized: "Not installed")
        case .notRunning:
            return String(localized: "Not connected")
        case .running(let selfIP, let phones):
            if phones.isEmpty { return String(localized: "Connected as \(selfIP), no phones online") }
            return String(localized: "Connected as \(selfIP) · \(phones.map(\.name).formatted(.list(type: .and)))")
        }
    }
}
