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
    @AppStorage(GlassStatusStyle.settingKey) private var statusStyle = GlassStatusStyle.details
    @AppStorage(MenuStyle.settingKey) private var menuStyle = MenuStyle.glass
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
                SettingSwitchRow("Reduce Motion", icon: "figure.walk.motion", color: .blue,
                                 description: "Turns off Pairfoil's own animations",
                                 info: "Turns off Pairfoil's animations, such as the drop highlight and list changes.",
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
            SettingSwitchRow("Show Phone Battery", icon: "battery.75percent", color: .green,
                             description: "Next to Pairfoil's icon while connected",
                             isOn: $showsBatteryInMenuBar, disabledReason: viewModel.offEverywhereReason(.battery))
            SettingControlRow(icon: "menubar.rectangle", color: .blue,
                              text: SettingRowText(title: Text("Menu Style"),
                                                   description: Text("Glass cards, or the classic menu"))) {
                Picker("Menu Style", selection: $menuStyle) {
                    Text("Glass").tag(MenuStyle.glass)
                    Text("Classic").tag(MenuStyle.classic)
                }
                .labelsHidden()
                .fixedSize()
            }
            // The ring is the glass menu's; the classic menu has its own line.
            if menuStyle == .glass {
                SettingControlRow(icon: "circle.dashed", color: .blue,
                                  text: SettingRowText(title: Text("Phone Status"),
                                                       description: Text("Battery, Wi-Fi and signal in the menu"))) {
                    Picker("Phone Status", selection: $statusStyle) {
                        Text("Details").tag(GlassStatusStyle.details)
                        Text("Ring").tag(GlassStatusStyle.ring)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            SettingSwitchRow("Show Unread Texts", icon: "message.fill", color: .green,
                             description: "Answer them without opening the window",
                             info: "Lists the newest unread conversations in the menu bar, where you can answer them without opening the window.",
                             isOn: $showsUnreadMessages, disabledReason: viewModel.offEverywhereReason(.sms))
            // Sub-settings show only while their parent is on.
            if showsUnreadMessages {
                SettingSubSwitch("Hide Sender and Message",
                                 info: "The menu bar shows only how many texts are waiting in each conversation.",
                                 isOn: $hidesMessagePreviews)
            }
            SettingSwitchRow("Show Recent Photos", icon: "photo.on.rectangle", color: .orange,
                             description: "Also adds a Photos page for each phone",
                             info: "Shows your phone's newest photos in the menu bar, and all of them on a Photos page for each phone. Pairfoil reads them with Phone Files and keeps small previews on this Mac until you turn this off. Choose each phone's folders in Settings › Devices.",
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
        Section("Battery Alerts") {
            let reason = viewModel.offEverywhereReason(.battery)
            SettingSwitchRow("Low Battery Warning", icon: "battery.25percent", color: .red,
                             info: "Shows a notification when your phone says its battery is running low.",
                             isOn: $warnsLowBattery, disabledReason: reason)
            SettingSwitchRow("Charge Limit Alert", icon: "battery.100percent.bolt", color: .green,
                             description: "One alert when the phone reaches the level",
                             info: "Shows one notification each time your charging phone gets there, for example to unplug it at 80% and spare the battery. At 100%, it says your phone is fully charged.",
                             isOn: $alertsWhenCharged, disabledReason: reason)
            if alertsWhenCharged {
                Picker("Alert At", selection: $chargeAlertLevel) {
                    ForEach(Self.chargeAlertChoices, id: \.self) { level in
                        Text(verbatim: MenuBarIcon.batteryText(level)).tag(level)
                    }
                }
                .settingSubRow()
                .disabled(reason != nil)
            }
        }
    }

    /// The levels Alert At offers: the stepper's old stops.
    static let chargeAlertChoices = Array(stride(from: BatteryPlugin.chargeAlertLevels.lowerBound,
                                                 through: BatteryPlugin.chargeAlertLevels.upperBound,
                                                 by: BatteryPlugin.chargeAlertStep))

    // MARK: Calls and media

    private var callsAndMediaSection: some View {
        Section("Calls and Media") {
            let callsReason = viewModel.offEverywhereReason(.telephony)
            SettingSwitchRow("Floating Call Card", icon: "phone.fill", color: .green,
                             description: "Instead of a notification",
                             info: "Incoming calls appear in a card at the top right that stays until your phone stops ringing, then becomes a small pill while you're on the call. Off, calls show as notifications.",
                             isOn: $showCallCard, disabledReason: callsReason)
            SettingSwitchRow("Ring This Mac for Calls", icon: "bell.and.waves.left.and.right.fill", color: .green,
                             description: "Plays the Ring This Mac sound",
                             info: "Plays the ringtone below, at this Mac's volume, until you answer, the caller hangs up or you silence it.",
                             isOn: $ringsForCalls, disabledReason: callsReason)
            SettingSwitchRow("Pause Media During Calls", icon: "pause.fill", color: .pink,
                             info: "Pauses what's playing on this Mac for your phone's calls.",
                             isOn: $pauseMediaDuringCalls, disabledReason: callsReason)
            if pauseMediaDuringCalls {
                Group {
                    Picker("Start", selection: $pausesWhenRinging) {
                        Text("When the Phone Rings").tag(true)
                        Text("Once a Call Is Answered").tag(false)
                    }
                    Picker("Action", selection: $mutesForCalls) {
                        Text("Pause What's Playing").tag(false)
                        Text("Mute This Mac").tag(true)
                    }
                    Toggle("Resume After the Call", isOn: $resumesAfterCalls)
                        .toggleStyle(.switch)
                }
                .settingSubRow()
                .disabled(callsReason != nil)
            }

            SettingSwitchRow("Phone Media in Now Playing", icon: "play.fill", color: .pink,
                             description: "Media keys control the phone",
                             info: "What's playing on your phone appears in Control Center and the menu bar's Now Playing, and this Mac's media keys control it.",
                             isOn: $showPhoneNowPlaying, disabledReason: viewModel.offEverywhereReason(.mprisremote))
            // Calls use the ringtone too, so it stays choosable for them.
            RingtoneRow(disabledReason: ringsForCalls ? nil : viewModel.offEverywhereReason(.findthisdevice))
        }
    }

    // MARK: Away

    private var awaySection: some View {
        Section("When Your Phone Leaves") {
            SettingSwitchRow("Lock This Mac", icon: "lock.fill", color: .gray,
                             description: "After 30 seconds away",
                             info: "Locks the screen when your phone has been disconnected for half a minute, such as when you walk away with it.",
                             isOn: $lockWhenPhoneLeaves)
            SettingSwitchRow("Pause Media", icon: "pause.fill", color: .pink,
                             description: "After 30 seconds away",
                             info: "Pauses what's playing on this Mac when your phone has been disconnected for half a minute. Not when this Mac changed networks, or while another of your phones is still connected.",
                             isOn: $pauseMediaWhenPhoneLeaves)
            if pauseMediaWhenPhoneLeaves {
                Picker("Resume When It's Back", selection: $resumeMediaWithin) {
                    ForEach(AwayMedia.resumeChoices, id: \.self) { minutes in
                        if minutes == 0 {
                            Text("Never")
                        } else {
                            Text("Within \(Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide)))")
                        }
                    }
                }
                .settingSubRow()
            }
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
        SettingControlRow(icon: "speaker.wave.3.fill", color: .orange,
                          text: SettingRowText(title: Text("Ring This Mac Sound"),
                                               description: Text("Plays at full volume"),
                                               info: Text("For Ring This Mac, at full volume, and for calls when they ring this Mac."),
                                               disabledReason: disabledReason)) {
            HStack(spacing: 12) {
                Picker("Ringtone", selection: $path) {
                    Text("Default").tag("")
                    Divider()
                    ForEach(choices.ringtones) { Text(verbatim: $0.name).tag($0.path) }
                    Divider()
                    ForEach(choices.sounds) { Text(verbatim: $0.name).tag($0.path) }
                }
                .labelsHidden()
                .fixedSize()
                Button {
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
                } label: {
                    Label(isPlaying ? "Stop" : "Play", systemImage: isPlaying ? "stop.fill" : "play.fill")
                }
                .accessibilityLabel(isPlaying ? "Stop the ringtone" : "Play the ringtone")
            }
            .disabled(disabledReason != nil)
        }
        .onChange(of: path) {
            if isPlaying { MacRinger.shared.playPreview() }
        }
        .onDisappear { MacRinger.shared.stopPreview() }
    }
}

// MARK: - Pause

/// Pause Notifications, also in the menu bar: one pop-up with the menu
/// bar's choices, and Off to resume.
private struct PauseSection: View {
    /// With no phone paired there's nothing to pause, so the pop-up is off
    /// and says why. A pause already running can still be ended.
    let hasPairedPhone: Bool
    private let pause = PairfoilPause.shared

    /// What the pop-up shows: off, the running pause, or a choice to start.
    private enum Selection: Hashable {
        case off
        case running
        case choice(PauseChoice)
    }

    private var selection: Binding<Selection> {
        Binding {
            guard let until = pause.until else { return .off }
            return PauseChoice.isUntilResumed(until) ? .choice(.untilResumed) : .running
        } set: { chosen in
            switch chosen {
            case .off: pause.resume()
            case .running: break
            case .choice(let choice):
                if let end = choice.end(after: .now) { pause.pause(until: end) }
            }
        }
    }

    var body: some View {
        Section {
            SettingControlRow(icon: "moon.fill", color: .indigo,
                              text: SettingRowText(
                                title: Text("Pause Notifications"),
                                description: Text("Banners, sounds and the call card stop. Lists still fill."),
                                info: Text("While paused, Pairfoil shows no banners and plays no sounds for your phones' notifications, calls, texts and battery, shows no call card, doesn't pause media for calls, and doesn't send your clipboard. Your phones stay connected, notifications and texts still fill their lists, and files still arrive. Also in the menu bar."),
                                disabledReason: hasPairedPhone || pause.isPaused
                                    ? nil : String(localized: "Pair a phone first. There's nothing to pause yet."))) {
                Picker("Pause Notifications", selection: selection) {
                    Text("Off").tag(Selection.off)
                    if let until = pause.until, !PauseChoice.isUntilResumed(until) {
                        Text("Until \(until.formatted(date: Calendar.current.isDateInToday(until) ? .omitted : .abbreviated, time: .shortened))")
                            .tag(Selection.running)
                    }
                    Divider()
                    ForEach(PauseChoice.available(at: .now)) { choice in
                        Text(verbatim: choice.title).tag(Selection.choice(choice))
                    }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(!hasPairedPhone && !pause.isPaused)
            }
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
        let needsApproval = viewModel.launchAtLogin == .needsApproval
        SettingSwitchRow(icon: "power", color: .gray,
                         text: SettingRowText(
                            title: Text("Open at Login"),
                            description: needsApproval ? Text("Turned off in System Settings › General › Login Items") : nil,
                            info: needsApproval ? Text("Turn Pairfoil on in System Settings › General › Login Items to open it at login.") : nil,
                            infoAction: needsApproval ? ("Open Login Items…", { viewModel.openLoginItemsSettings() }) : nil),
                         isOn: Binding(
                            get: { viewModel.launchAtLogin.isOn },
                            set: { viewModel.setLaunchAtLogin($0) }
                         ))
        if needsApproval {
            HStack {
                Spacer()
                Button("Open Login Items…") { viewModel.openLoginItemsSettings() }
            }
        }
    }
}
