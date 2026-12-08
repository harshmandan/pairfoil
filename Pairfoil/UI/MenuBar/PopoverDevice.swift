//
//  PopoverDevice.swift
//  Pairfoil
//
//  The popover's top, after Control Center's Display module: the phone as
//  a header (bold name, its state under it, ">" to open it), the phone's
//  media volume as a slider, and a row of round buttons for what's done
//  most, each with its name and state under it.
//

import SwiftUI

/// The phone the menu acts on, or a paired phone that's away.
struct PopoverDeviceHeader: View {
    let device: DeviceViewModel
    @Bindable var appModel: PairfoilAppModel
    /// Opens the phone in the window.
    let open: () -> Void

    var body: some View {
        MenuRow(title: device.name,
                subtitle: subtitle,
                icon: .round(device.deviceType.systemImageName, isOn: device.isConnected),
                isHeader: true,
                focusID: "header",
                action: open) {
            if appModel.pairedDevices.count > 1 {
                deviceSwitcher
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .help(String(localized: "Open \(device.name) in Pairfoil"))
    }

    /// "Connected · 82% · 5G", or when it was last seen.
    private var subtitle: String {
        let items = device.statusItems
        guard device.isConnected else {
            return ([String(localized: "Not Connected")] + items.map(\.text)).joined(separator: " · ")
        }
        return ([String(localized: "Connected")] + items.compactMap { item in
            // The connection is said once, as "Connected".
            if case .connection = item { return nil }
            return item.text
        }).joined(separator: " · ")
    }

    /// Every paired phone; the ones away can't be chosen, and say why.
    private var deviceSwitcher: some View {
        Menu {
            Picker("Phone", selection: $appModel.selectedDeviceId) {
                ForEach(appModel.connectedDevices) { Text($0.name).tag(Optional($0.id)) }
            }
            .pickerStyle(.inline)
            if !appModel.offlineDevices.isEmpty {
                Section("Not Connected") {
                    ForEach(appModel.offlineDevices) { Text($0.name) }
                }
                .disabled(true)
            }
            Divider()
            Button("Open \(device.name) in Pairfoil", action: open)
        } label: {
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.borderless)
        .fixedSize()
        .accessibilityLabel("Choose phone")
        .help("Choose which phone the menu acts on")
    }
}

/// The phone's media volume, as Control Center's Sound slider: a speaker
/// at each end. Only while a media app on the phone has a session, which
/// is what Android lets KDE Connect set.
struct PopoverVolume: View {
    let device: DeviceViewModel
    @State private var draft: Float = 0.5
    @State private var isEditing = false
    @State private var lastSent = Date.distantPast

    var body: some View {
        if device.canSetVolume {
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill")
                    .accessibilityHidden(true)
                Slider(value: $draft, in: 0...1) { Text("Volume on \(device.name)") } onEditingChanged: { editing in
                    isEditing = editing
                    // Where the drag ended, whatever was sent on the way.
                    if !editing { send() }
                }
                .labelsHidden()
                .controlSize(.small)
                Image(systemName: "speaker.wave.3.fill")
                    .accessibilityHidden(true)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, PopoverMetrics.textInset)
            .padding(.vertical, 4)
            .onAppear { draft = device.volume }
            .onChange(of: device.volume) {
                if !isEditing { draft = device.volume }
            }
            // Arrow keys and VoiceOver move it without a drag; a drag is
            // sent as it goes, at most every so often.
            .onChange(of: draft) {
                if !isEditing || Date.now.timeIntervalSince(lastSent) >= 0.15 { send() }
            }
        }
    }

    private func send() {
        guard abs(draft - device.volume) > 0.005 else { return }
        lastSent = .now
        device.setVolume(draft)
    }
}

/// What's done to the phone most, as Control Center's round buttons: grey
/// when off, coloured when on, the name and state under each. Ring and the
/// sends are momentary and only light up while pressed.
struct PopoverActions: View {
    let device: DeviceViewModel
    /// What Send Clipboard would send; nil or empty when nothing is copied.
    let clipboardPreview: String?
    let closePopover: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach([DeviceAction.findPhone, .sendFiles, .sendClipboard], id: \.self) { action in
                if action.isAvailable(on: device) {
                    Button {
                        closePopover()
                        action.perform(on: device)
                    } label: {
                        RoundControlLabel(title: title(for: action), state: state(for: action))
                    }
                    .buttonStyle(RoundControlStyle(systemImage: action.systemImage))
                    .help(help(for: action))
                    .disabled(action == .sendClipboard && (clipboardPreview?.isEmpty ?? true))
                }
            }
            if let state = device.shownDoNotDisturb {
                // No local "pending" state: the phone reports the change once
                // it has made it, and that's what the toggle shows.
                Toggle(isOn: Binding(get: { state.isEnabled }, set: { device.setPhoneDoNotDisturb($0) })) {
                    RoundControlLabel(title: String(localized: "Do Not Disturb"),
                                      state: state.isEnabled ? String(localized: "On") : String(localized: "Off"))
                }
                .toggleStyle(RoundToggleStyle(systemImage: state.isEnabled ? "moon.fill" : "moon", tint: .indigo))
                .disabled(!state.canControl)
                .help(device.doNotDisturbHelp(state))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, PopoverMetrics.textInset - 4)
        .padding(.vertical, 2)
    }

    private func title(for action: DeviceAction) -> String {
        switch action {
        case .findPhone: String(localized: "Ring Phone")
        default: action.title
        }
    }

    private func state(for action: DeviceAction) -> String {
        switch action {
        case .findPhone: String(localized: "Full volume")
        case .sendFiles: String(localized: "Choose…")
        case .sendClipboard:
            (clipboardPreview?.isEmpty ?? true) ? String(localized: "Nothing copied") : String(localized: "Text copied")
        case .ping: ""
        }
    }

    /// Send Clipboard says what it would send, so there's no guessing
    /// which way it goes.
    private func help(for action: DeviceAction) -> String {
        guard action == .sendClipboard else { return action.help(for: device) }
        return clipboardPreview.flatMap { $0.isEmpty ? nil : String(localized: "Send “\($0)” to \(device.name)") }
            ?? String(localized: "Nothing copied on this Mac")
    }
}

// MARK: - Round controls

/// The name and state under a round control, two short lines.
struct RoundControlLabel: View {
    let title: String
    let state: String

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
            Text(state)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .multilineTextAlignment(.center)
    }
}

/// The circle itself: grey, or filled with `tint` when on. Brighter under
/// the pointer and darker while pressed, as system controls are.
private struct RoundControlCircle: View {
    let systemImage: String
    let isOn: Bool
    let tint: Color
    let isPressed: Bool
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    static let size: CGFloat = 38

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(width: Self.size, height: Self.size)
            .background {
                Circle().fill(isOn ? AnyShapeStyle(tint) : AnyShapeStyle(.primary.opacity(isHovering && isEnabled ? 0.16 : 0.1)))
            }
            .overlay {
                // Pressed: darker, whatever the colour under it.
                Circle().fill(.black.opacity(isPressed ? 0.18 : 0))
            }
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: isOn)
    }
}

/// A momentary round button, as Control Center's: it lights only while
/// pressed.
struct RoundControlStyle: ButtonStyle {
    let systemImage: String
    var tint: Color = .accentColor

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 5) {
            RoundControlCircle(systemImage: systemImage, isOn: configuration.isPressed, tint: tint, isPressed: false)
            configuration.label
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
    }
}

/// A switch drawn as a round button: coloured while on.
struct RoundToggleStyle: ToggleStyle {
    let systemImage: String
    var tint: Color = .accentColor

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            configuration.label
        }
        .buttonStyle(RoundToggleButtonStyle(systemImage: systemImage, tint: tint, isOn: configuration.isOn))
        .accessibilityValue(configuration.isOn ? Text("On") : Text("Off"))
        .accessibilityAddTraits(.isToggle)
    }
}

private struct RoundToggleButtonStyle: ButtonStyle {
    let systemImage: String
    let tint: Color
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 5) {
            RoundControlCircle(systemImage: systemImage, isOn: isOn, tint: tint, isPressed: configuration.isPressed)
            configuration.label
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
    }
}
