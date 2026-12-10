//
//  GeneralSettings.swift
//  Pairfoil
//
//  Settings › General: what Pairfoil does for all your phones, in headed
//  sections. Each phone's own switches are in Devices; this Mac's name and
//  identity are in Network.
//

import AppKit
import SwiftUI

struct GeneralSettings: View {
    @Bindable var viewModel: SettingsViewModel
    @AppStorage(MotionPreference.key) private var reduceMotion = false
    @AppStorage(MenuBarIcon.batterySettingKey) private var showsBatteryInMenuBar = false
    @AppStorage(MenuBarMessages.settingKey) private var showsUnreadMessages = true
    @AppStorage(MenuBarMessages.hidePreviewsKey) private var hidesMessagePreviews = false
    @AppStorage(RecentPhotos.settingKey) private var showsRecentPhotos = false
    @AppStorage(BatteryPlugin.lowBatteryAlertsKey) private var warnsLowBattery = true
    @AppStorage(BatteryPlugin.chargeAlertKey) private var alertsWhenCharged = false
    @AppStorage(BatteryPlugin.chargeAlertLevelKey) private var chargeAlertLevel = BatteryPlugin.defaultChargeAlertLevel
    @AppStorage(PhoneNowPlaying.settingKey) private var showPhoneNowPlaying = true
    @AppStorage(CallCard.settingKey) private var showCallCard = true
    @AppStorage(CallRinger.settingKey) private var ringsForCalls = false
    @AppStorage(CallMediaPauser.settingKey) private var pauseMediaDuringCalls = true
    @AppStorage(CallMediaPauser.whenRingingKey) private var pausesWhenRinging = true
    @AppStorage(CallMediaPauser.mutesKey) private var mutesForCalls = false
    @AppStorage(CallMediaPauser.resumesKey) private var resumesAfterCalls = true
    @AppStorage(AwayLock.settingKey) private var lockWhenPhoneLeaves = false
    @AppStorage(AwayMedia.settingKey) private var pauseMediaWhenPhoneLeaves = false
    @AppStorage(AwayMedia.resumeWithinKey) private var resumeMediaWithin = AwayMedia.defaultResumeWithin

    var body: some View {
        Form {
            Section("Startup") {
                LaunchAtLoginRow(viewModel: viewModel)
                SettingToggle("Reduce motion", detail: "Turns off Pairfoil's animations, such as the drop highlight and list changes.",
                              isOn: $reduceMotion)
            }

            menuBarSection
            batterySection
            callsAndMediaSection
            awaySection
            PauseSection(hasPairedPhone: !viewModel.pairedDevices.isEmpty)

            RestoreDefaultsSection(message: "Every setting in General goes back to how it came. Open at login, your phones' pairings and their own settings stay as they are.") {
                SettingsReset.restore(.general)
            }
        }
        .formStyle(.grouped)
        // Coming back from System Settings makes Pairfoil active again; the
        // Login Items switch may have changed meanwhile.
        .onAppear { viewModel.checkLaunchAtLoginStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            viewModel.checkLaunchAtLoginStatus()
        }
    }

    // MARK: Menu bar

    private var menuBarSection: some View {
        Section("Menu Bar") {
            SettingToggle("Show your phone's battery in the menu bar",
                          detail: "Puts your phone's charge next to Pairfoil's icon while it's connected.",
                          isOn: $showsBatteryInMenuBar, disabledReason: viewModel.offEverywhereReason(.battery))
            SettingToggle("Show unread texts in the menu bar",
                          detail: "Lists the newest unread conversations in the menu bar, where you can answer them without opening the window.",
                          isOn: $showsUnreadMessages, disabledReason: viewModel.offEverywhereReason(.sms))
            SettingToggle("Hide who texted and what they said",
                          detail: "The menu bar shows only how many texts are waiting in each conversation.",
                          isOn: $hidesMessagePreviews,
                          disabledReason: showsUnreadMessages ? nil : String(localized: "Turn on unread texts in the menu bar first."))
            SettingToggle("Show your phone's photos in the menu bar and window",
                          detail: "Shows your phone's newest photos in the menu bar, and all of them on a Photos page for each phone. Pairfoil reads them with Phone Files and keeps small previews on this Mac until you turn this off. Choose each phone's folders in Settings › Devices.",
                          isOn: $showsRecentPhotos, disabledReason: photosOffReason)
                .onChange(of: showsRecentPhotos) {
                    // Nothing from the camera roll stays on the Mac once it's off.
                    if !showsRecentPhotos { RecentPhotos.shared.turnOff() }
                }
        }
    }

    /// Photos are read with Phone Files, so with it off for every phone the
    /// switch can't do anything. Already on, it stays changeable, to turn off.
    private var photosOffReason: String? {
        showsRecentPhotos ? nil : viewModel.offEverywhereReason(.sftp)
    }

    // MARK: Battery

    private var batterySection: some View {
        Section {
            let reason = viewModel.offEverywhereReason(.battery)
            SettingToggle("Warn when your phone's battery is low",
                          detail: "Shows a notification when your phone says its battery is running low.",
                          isOn: $warnsLowBattery, disabledReason: reason)
            SettingToggle("Alert when your phone reaches \(MenuBarIcon.batteryText(chargeAlertLevel)) while charging",
                          detail: "Shows one notification each time your charging phone gets there, for example to unplug it at 80% and spare the battery. At 100%, it says your phone is fully charged.",
                          isOn: $alertsWhenCharged, disabledReason: reason)
            Stepper(value: $chargeAlertLevel, in: BatteryPlugin.chargeAlertLevels, step: BatteryPlugin.chargeAlertStep) {
                HStack {
                    Text("Charge level")
                    Spacer()
                    Text(MenuBarIcon.batteryText(chargeAlertLevel))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!alertsWhenCharged || reason != nil)
        } header: {
            Text("Battery Alerts")
        }
    }

    // MARK: Calls and media

    private var callsAndMediaSection: some View {
        Section {
            let callsReason = viewModel.offEverywhereReason(.telephony)
            SettingToggle("Show calls in a floating card",
                          detail: "Incoming calls appear in a card at the top right that stays until your phone stops ringing, then becomes a small pill while you're on the call. Off, calls show as notifications.",
                          isOn: $showCallCard, disabledReason: callsReason)
            SettingToggle("Ring this Mac for calls",
                          detail: "Plays the ringtone below, at this Mac's volume, until you answer, the caller hangs up or you silence it.",
                          isOn: $ringsForCalls, disabledReason: callsReason)
            SettingToggle("Pause media during calls",
                          detail: "Pauses what's playing on this Mac for your phone's calls.",
                          isOn: $pauseMediaDuringCalls, disabledReason: callsReason)
            Group {
                Picker("Start", selection: $pausesWhenRinging) {
                    Text("When your phone rings").tag(true)
                    Text("Once a call is answered").tag(false)
                }
                Picker("Action", selection: $mutesForCalls) {
                    Text("Pause what's playing").tag(false)
                    Text("Mute this Mac").tag(true)
                }
                Toggle("Resume after the call", isOn: $resumesAfterCalls)
            }
            .padding(.leading, 20)
            .disabled(!pauseMediaDuringCalls || callsReason != nil)

            SettingToggle("Show your phone's media in Now Playing",
                          detail: "What's playing on your phone appears in Control Center and the menu bar's Now Playing, and this Mac's media keys control it.",
                          isOn: $showPhoneNowPlaying, disabledReason: viewModel.offEverywhereReason(.mprisremote))
            // Calls use the ringtone too, so it stays choosable for them.
            RingtoneRow(disabledReason: ringsForCalls ? nil : viewModel.offEverywhereReason(.findthisdevice))
        } header: {
            Text("Calls & Media")
        }
    }

    // MARK: Away

    private var awaySection: some View {
        Section {
            SettingToggle("Lock this Mac when your phone leaves",
                          detail: "Locks the screen when your phone has been disconnected for half a minute, such as when you walk away with it.",
                          isOn: $lockWhenPhoneLeaves)
            SettingToggle("Pause media when your phone leaves",
                          detail: "Pauses what's playing on this Mac when your phone has been disconnected for half a minute. Not when this Mac changed networks, or while another of your phones is still connected.",
                          isOn: $pauseMediaWhenPhoneLeaves)
            Picker("Play it again when your phone is back", selection: $resumeMediaWithin) {
                ForEach(AwayMedia.resumeChoices, id: \.self) { minutes in
                    if minutes == 0 {
                        Text("Never")
                    } else {
                        Text("Within \(Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide)))")
                    }
                }
            }
            .padding(.leading, 20)
            .disabled(!pauseMediaWhenPhoneLeaves)
        } header: {
            Text("When Your Phone Leaves")
        }
    }
}

// MARK: - Ringtone

/// Ring This Mac's sound, KDE's findthisdevice ringtone, with Play to hear
/// it. Calls ring with it too when that's on.
private struct RingtoneRow: View {
    let disabledReason: String?
    @AppStorage(MacRinger.soundKey) private var path = ""
    @State private var isPlaying = false
    /// Read once: the Mac's sounds don't change while Settings is open.
    @State private var choices = MacRinger.choices()

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                Picker("Ringtone", selection: $path) {
                    Text("Default").tag("")
                    Divider()
                    ForEach(choices.ringtones) { Text(verbatim: $0.name).tag($0.path) }
                    Divider()
                    ForEach(choices.sounds) { Text(verbatim: $0.name).tag($0.path) }
                }
                .labelsHidden()
                .fixedSize()
                Button(isPlaying ? "Stop" : "Play") {
                    if isPlaying {
                        MacRinger.shared.stopPreview()
                        isPlaying = false
                    } else {
                        MacRinger.shared.playPreview()
                        isPlaying = true
                        Task {
                            try? await Task.sleep(for: .seconds(4))
                            isPlaying = false
                        }
                    }
                }
                .accessibilityLabel(isPlaying ? "Stop the ringtone" : "Play the ringtone")
            }
        } label: {
            Text("Ringtone")
            Text(verbatim: disabledReason ?? String(localized: "For Ring This Mac, at full volume, and for calls when they ring this Mac."))
        }
        .disabled(disabledReason != nil)
        .onChange(of: path) {
            if isPlaying { MacRinger.shared.playPreview() }
        }
        .onDisappear { MacRinger.shared.stopPreview() }
    }
}

// MARK: - Pause

/// Pause Pairfoil, also in the menu bar: what it holds back, and the
/// buttons to start or end it.
private struct PauseSection: View {
    /// With no phone paired there's nothing to pause, so the buttons are
    /// off and say why. A pause already running can still be ended.
    let hasPairedPhone: Bool
    private let pause = PairfoilPause.shared

    var body: some View {
        Section {
            if let until = pause.until {
                LabeledContent("Paused until") {
                    Text(until.formatted(date: Calendar.current.isDateInToday(until) ? .omitted : .abbreviated, time: .shortened))
                }
                HStack {
                    Spacer()
                    Button("Resume Now") { pause.resume() }
                }
            } else {
                HStack {
                    if hasPairedPhone {
                        Text("Not paused")
                    } else {
                        Text("Pair a phone first. There's nothing to pause yet.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Pause for 1 Hour") { pause.pause(for: 3600) }
                    Button("Pause Until Tomorrow") { pause.pauseUntilTomorrow() }
                }
                .disabled(!hasPairedPhone)
            }
        } header: {
            Text("Pause Pairfoil")
        } footer: {
            Text("While paused, Pairfoil shows no banners and plays no sounds for your phones' notifications, calls, texts and battery, shows no call card, doesn't pause media for calls, and doesn't send your clipboard. Your phones stay connected, notifications and texts still fill their lists, and files still arrive. Also in the menu bar.")
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Open at login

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
            Text("Open at login")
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
