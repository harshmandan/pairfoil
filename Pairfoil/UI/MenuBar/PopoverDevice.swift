//
//  PopoverDevice.swift
//  Pairfoil
//
//  The popover's top: the phone, how it's connected and its battery, a
//  switcher when more than one is connected, and the row of actions.
//

import SwiftUI

struct PopoverDeviceHeader: View {
    let device: DeviceViewModel
    @Bindable var appModel: PairfoilAppModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: device.deviceType.systemImageName)
                .font(.system(size: 26, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.headline)
                    .lineLimit(1)
                // The phone's state reads on the phone, not in a title above it.
                DeviceStatusLine(device: device, style: .labels)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            Spacer(minLength: 0)
            if appModel.connectedDevices.count > 1 { deviceSwitcher }
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
    }

    private var deviceSwitcher: some View {
        Menu {
            Picker("Device", selection: $appModel.selectedDeviceId) {
                ForEach(appModel.connectedDevices) { Text($0.name).tag(Optional($0.id)) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "chevron.up.chevron.down")
                .font(.callout.weight(.semibold))
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.borderless)
        .fixedSize()
        .accessibilityLabel("Choose device")
    }
}

/// What you do to the phone: one row of small tiles, each with its name.
struct PopoverActions: View {
    let device: DeviceViewModel
    /// What Send Clipboard would send; nil or empty when nothing is copied.
    let clipboardPreview: String?
    let closePopover: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach([DeviceAction.findPhone, .sendFiles, .sendClipboard], id: \.self) { action in
                if action.isAvailable(on: device) {
                    ActionTile(title: action.title, systemImage: action.systemImage) {
                        closePopover()
                        action.perform(on: device)
                    }
                    .help(help(for: action))
                    .disabled(action == .sendClipboard && (clipboardPreview?.isEmpty ?? true))
                }
            }
            // Stays open: the tile shows the phone's answer.
            DoNotDisturbTile(device: device)
        }
        .padding(.horizontal, 6)
    }

    /// Send Clipboard says what it would send, so there's no guessing which
    /// way it goes.
    private func help(for action: DeviceAction) -> String {
        guard action == .sendClipboard else { return action.help(for: device) }
        return clipboardPreview.flatMap { $0.isEmpty ? nil : String(localized: "Send “\($0)” to \(device.name)") } ?? String(localized: "Nothing copied on this Mac")
    }
}
