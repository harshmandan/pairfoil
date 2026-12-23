//
//  HiddenTextWarning.swift
//  Pairfoil
//
//  The warning in both menus that Android hid a notification's text. The
//  main window shows the same, from the same decision, as a bar.
//

import SwiftUI

extension DeviceViewModel {
    /// A hidden notification is listed and the warning wasn't put away.
    var showsHiddenTextWarning: Bool {
        notifications.contains(where: \.isRedacted) && NotificationPreferences.shared.showsHiddenTextWarning(id)
    }
}

/// Above the texts and notifications, either of which can be the hidden
/// one. A phone each: each has its own setting.
struct HiddenTextMenuWarnings: View {
    let devices: [DeviceViewModel]
    let menu: MenuModel

    var body: some View {
        ForEach(devices.filter(\.showsHiddenTextWarning)) { device in
            HiddenTextWarningCard(deviceName: device.name) {
                menu.actions.close()
                HiddenTextWindow.shared.show(deviceId: device.id)
            } neverAgain: {
                withAnimation(MenuAnimation.rows) {
                    NotificationPreferences.shared.setWarnsOfHiddenText(false, deviceId: device.id)
                }
            } dismiss: {
                withAnimation(MenuAnimation.rows) {
                    NotificationPreferences.shared.dismissHiddenTextWarning(device.id)
                }
            }
        }
    }
}

private struct HiddenTextWarningCard: View {
    let deviceName: String
    let setUp: () -> Void
    let neverAgain: () -> Void
    let dismiss: () -> Void
    @Environment(\.menuIsClassic) private var isClassic

    var body: some View {
        if isClassic {
            content
                .padding(10)
                .background(.primary.opacity(0.06), in: .rect(cornerRadius: Metrics.Radius.tile, style: .continuous))
        } else {
            content
                .padding(GlassMetrics.cardPadding)
                .glassMenuCard()
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "eye.slash.fill")
                    .font(.system(size: isClassic ? 13 : 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: iconSize, height: iconSize)
                    .background(Circle().fill(.orange))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Android is hiding sign-in codes")
                        .font(isClassic ? PopoverMetrics.titleFont : GlassMetrics.titleFont)
                    Text("In notifications from \(deviceName).")
                        .font(isClassic ? PopoverMetrics.statusFont : .system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 4)
                Button("Dismiss", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Dismiss until another is hidden")
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                button("Don't Show Again", action: neverAgain)
                button("Set Up", action: setUp)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var iconSize: CGFloat { isClassic ? PopoverMetrics.iconSize : 40 }

    @ViewBuilder
    private func button(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        if isClassic {
            Button(title, action: action)
        } else {
            Button(title, action: action)
                .glassMenuButton()
                .buttonBorderShape(.capsule)
        }
    }
}
