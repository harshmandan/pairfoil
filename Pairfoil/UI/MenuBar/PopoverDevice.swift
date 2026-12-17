//
//  PopoverDevice.swift
//  Pairfoil
//
//  The popover's top: the phone as a header (its tile, its name, how it's
//  connected, its signal and battery), and a row of round buttons for what's
//  done most, each with its name and state under it, as Control Center's
//  modules have them. On the All tab, a row per paired phone instead.
//

import SwiftUI

/// A phone's symbol in the phone's colour, grey while it's away. No tile
/// behind it: the system's own menus draw device symbols bare.
struct PhoneTile: View {
    let type: DeviceType
    let tint: Color
    var isConnected = true
    var size: CGFloat = 34

    var body: some View {
        Image(systemName: type.systemImageName)
            .font(.system(size: size * 0.62, weight: .regular))
            .foregroundStyle(isConnected ? AnyShapeStyle(tint) : AnyShapeStyle(.secondary))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

extension DeviceViewModel {
    /// "Connected · Wi-Fi", or when it was last seen. Signal and battery
    /// are drawn apart, at the header's trailing edge.
    var popoverStatus: String {
        guard isConnected else {
            return DeviceStatusItem.summary(statusItems)
        }
        return ([String(localized: "Connected")] + statusItems.compactMap { item in
            switch item {
            case .connection, .doNotDisturb: item.text
            default: nil
            }
        }).joined(separator: " · ")
    }

    /// The mobile network, then the battery, for the header's trailing
    /// edge, as the menu bar itself orders them.
    var popoverMeters: [DeviceStatusItem] {
        statusItems.filter { if case .network = $0 { true } else { false } }
            + statusItems.filter { if case .battery = $0 { true } else { false } }
    }
}

/// The signal and the battery as small symbols with their words.
struct PhoneMeters: View {
    let items: [DeviceStatusItem]

    var body: some View {
        HStack(spacing: 9) {
            ForEach(items, id: \.self) { item in
                HStack(spacing: 3) {
                    if let symbol = item.systemImage {
                        Image(systemName: symbol)
                            .foregroundStyle(item.tint == .secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(item.tint))
                    }
                    Text(item.text).monospacedDigit()
                }
            }
        }
        .font(PopoverMetrics.statusFont)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// The phone the popover acts on: its tile, name and state, which open it
/// in the window, and anything else at the trailing edge (the More menu
/// when there are no tabs above).
struct PopoverPhoneHeader<Trailing: View>: View {
    let device: DeviceViewModel
    let tint: Color
    let open: () -> Void
    let trailing: Trailing

    init(device: DeviceViewModel, tint: Color, open: @escaping () -> Void, @ViewBuilder trailing: () -> Trailing) {
        self.device = device
        self.tint = tint
        self.open = open
        self.trailing = trailing()
    }

    @AppStorage(GlassStatusStyle.settingKey) private var statusStyle = GlassStatusStyle.details

    var body: some View {
        PopoverRow(focusID: "header",
                   accessibilityLabel: device.name,
                   accessibilityValue: DeviceStatusItem.spokenSummary(device.statusItems),
                   verticalPadding: 2,
                   action: open) {
            HStack(spacing: 10) {
                let showsRing = statusStyle == .ring && device.isConnected
                PhoneTile(type: device.deviceType, tint: tint, isConnected: device.isConnected)
                VStack(alignment: .leading, spacing: 1) {
                    Text(device.name)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    statusLine
                        .font(PopoverMetrics.statusFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                // At the trailing edge: the stats on their own, or the
                // one ring that holds them.
                if showsRing {
                    GlassStatusRing(battery: device.batteryPercent, isCharging: device.isCharging,
                                    signal: device.signalStrength, size: 32)
                } else {
                    PhoneMeters(items: device.popoverMeters)
                }
            }
        } trailing: {
            trailing
        }
        .help(String(localized: "Open \(device.name) in Pairfoil"))
    }

    /// "Last seen" ages, so it keeps itself up to date.
    @ViewBuilder private var statusLine: some View {
        if !device.isConnected, case .lastSeen(let date)? = device.statusItems.first {
            RelativeTimeText(date) { String(localized: "Last seen \($0)") }
        } else {
            Text(device.popoverStatus)
        }
    }
}

/// A paired phone on the All tab: its tile, name and state, its battery,
/// and a chevron to its own tab.
struct PopoverPhoneListRow: View {
    let device: DeviceViewModel
    let tint: Color
    let choose: () -> Void

    var body: some View {
        PopoverRow(focusID: "phone-\(device.id)",
                   accessibilityLabel: device.name,
                   accessibilityValue: DeviceStatusItem.spokenSummary(device.statusItems),
                   verticalPadding: 3,
                   action: choose) {
            HStack(spacing: 10) {
                PhoneTile(type: device.deviceType, tint: tint, isConnected: device.isConnected, size: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text(device.name)
                        .font(PopoverMetrics.titleFont)
                        .lineLimit(1)
                    Group {
                        if !device.isConnected, case .lastSeen(let date)? = device.statusItems.first {
                            RelativeTimeText(date) { String(localized: "Last seen \($0)") }
                        } else {
                            Text(device.popoverStatus)
                        }
                    }
                    .font(PopoverMetrics.statusFont)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 8)
                PhoneMeters(items: device.popoverMeters.filter {
                    if case .battery = $0 { return true }
                    return false
                })
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .help(device.isConnected ? String(localized: "Show \(device.name)") : String(localized: "Open \(device.name) in Pairfoil"))
    }
}

/// What's done to the phone most, as Control Center's round buttons, four
/// to a row: Ring, Send Files, Clipboard and Pointer, each with its state
/// under it. Ring and the sends are momentary and only light up while
/// pressed; Pointer stays lit while its trackpad is open.
struct PopoverActions: View {
    let device: DeviceViewModel
    /// What Send Clipboard would send; nil or empty when nothing is copied.
    let clipboardPreview: String?
    let closePopover: () -> Void
    @State private var isShowingPointer = false
    /// Set when Ring is pressed; the phone rings until someone taps it,
    /// which it doesn't report, so "Ringing" shows for a while after.
    @State private var rangAt: Date?

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)

    var body: some View {
        LazyVGrid(columns: Self.columns, spacing: 4) {
            if DeviceAction.findPhone.isAvailable(on: device) {
                TimelineView(.periodic(from: rangAt ?? .now, by: 10)) { context in
                    let isRinging = rangAt.map { context.date.timeIntervalSince($0) < 10 } ?? false
                    Button {
                        rangAt = .now
                        DeviceAction.findPhone.perform(on: device)
                    } label: {
                        RoundControlLabel(title: String(localized: "Ring"),
                                          state: isRinging ? String(localized: "Ringing") : String(localized: "Find Phone"))
                    }
                    .buttonStyle(RoundControlStyle(systemImage: DeviceAction.findPhone.systemImage, isOn: isRinging))
                    .help(DeviceAction.findPhone.help(for: device))
                }
            }
            if DeviceAction.sendFiles.isAvailable(on: device) {
                Button {
                    closePopover()
                    DeviceAction.sendFiles.perform(on: device)
                } label: {
                    RoundControlLabel(title: DeviceAction.sendFiles.title, state: String(localized: "Choose"))
                }
                .buttonStyle(RoundControlStyle(systemImage: DeviceAction.sendFiles.systemImage))
                .help(DeviceAction.sendFiles.help(for: device))
            }
            if DeviceAction.sendClipboard.isAvailable(on: device) {
                let hasText = !(clipboardPreview?.isEmpty ?? true)
                Button {
                    closePopover()
                    DeviceAction.sendClipboard.perform(on: device)
                } label: {
                    RoundControlLabel(title: String(localized: "Clipboard"),
                                      state: String(localized: "Send to Phone"))
                }
                .buttonStyle(RoundControlStyle(systemImage: DeviceAction.sendClipboard.systemImage))
                .disabled(!hasText)
                // Says what it would send, so there's no guessing which way it goes.
                .help(clipboardPreview.flatMap { $0.isEmpty ? nil : String(localized: "Send “\($0)” to \(device.name)") }
                      ?? String(localized: "Nothing copied on this Mac"))
            }
            if device.isConnected && device.isPluginEnabled(.remotecontrol) {
                Button {
                    isShowingPointer.toggle()
                } label: {
                    RoundControlLabel(title: String(localized: "Pointer"),
                                      state: isShowingPointer ? String(localized: "On") : String(localized: "Off"))
                }
                .buttonStyle(RoundControlStyle(systemImage: "cursorarrow.motionlines", isOn: isShowingPointer))
                .popover(isPresented: $isShowingPointer, arrowEdge: .bottom) {
                    PhonePointerPanel(device: device)
                }
                .help(String(localized: "Move the pointer on \(device.name) from this Mac"))
            }
        }
        .padding(.vertical, 2)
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
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)
            Text(state)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .multilineTextAlignment(.center)
    }
}

/// The circle itself: grey, or filled with the accent colour when on.
/// Brighter under the pointer and darker while pressed, as system
/// controls are.
private struct RoundControlCircle: View {
    let systemImage: String
    let isOn: Bool
    let isPressed: Bool
    /// The pointer is anywhere on the button, its label too.
    let isHovering: Bool
    @Environment(\.isEnabled) private var isEnabled

    static let size: CGFloat = 40

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(width: Self.size, height: Self.size)
            .background {
                Circle().fill(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(isHovering && isEnabled ? 0.22 : 0.1)))
            }
            .overlay {
                // Pressed: darker, whatever the colour under it.
                Circle().fill(.black.opacity(isPressed ? 0.18 : 0))
            }
            .opacity(isEnabled ? 1 : 0.45)
            .animation(.easeOut(duration: 0.12), value: isOn)
            .animation(.easeOut(duration: 0.1), value: isHovering)
    }
}

/// A round button, as Control Center's: lit while pressed, or while what
/// it opened is open.
struct RoundControlStyle: ButtonStyle {
    let systemImage: String
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        RoundControl(configuration: configuration, systemImage: systemImage, isOn: isOn)
    }
}

private struct RoundControl: View {
    let configuration: ButtonStyleConfiguration
    let systemImage: String
    let isOn: Bool
    @State private var isHovering = false

    var body: some View {
        VStack(spacing: 5) {
            RoundControlCircle(systemImage: systemImage, isOn: isOn || configuration.isPressed,
                               isPressed: isOn && configuration.isPressed, isHovering: isHovering)
            configuration.label
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
        .onHover { isHovering = $0 }
    }
}
