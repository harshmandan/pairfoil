//
//  SettingRows.swift
//  Pairfoil
//
//  The rows General and a phone's page are built from, laid out as System
//  Settings lays out its own: a colour icon tile on each top-level setting,
//  a one-line description, an ⓘ for the longer story, and sub-settings
//  indented under their parent without an icon.
//

import SwiftUI

/// Sizes the rows share, so General and a phone's page line up.
enum SettingRowMetrics {
    /// The icon tile on a top-level row.
    static let tile: CGFloat = 22
    static let tileRadius: CGFloat = 6
    /// Between the tile and the title.
    static let tileGap: CGFloat = 12
    /// A sub-setting starts where its parent's title does.
    static let subIndent: CGFloat = tile + tileGap
    /// With the form's own row padding, a row is about 42 pt tall, one
    /// line or two, as in the design.
    static let minHeight: CGFloat = 26
}

/// A white SF Symbol on a rounded colour square, as System Settings marks
/// its panes and top-level rows.
struct SettingIcon: View {
    let systemImage: String
    let color: Color
    var size: CGFloat = SettingRowMetrics.tile
    var radius: CGFloat = SettingRowMetrics.tileRadius

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(color.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: size * 0.55, weight: .medium))
                    .foregroundStyle(.white)
                    .symbolRenderingMode(.monochrome)
            }
            .accessibilityHidden(true)
    }
}

/// The ⓘ after a row's title: the longer explanation in a popover, and a
/// way to the place a related setting lives, when there is one.
struct SettingInfoButton: View {
    let text: Text
    var actionTitle: LocalizedStringKey?
    var action: (() -> Void)?
    @State private var isShowing = false

    var body: some View {
        Button { isShowing.toggle() } label: {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("More information")
        .popover(isPresented: $isShowing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                text
                    .fixedSize(horizontal: false, vertical: true)
                if let actionTitle, let action {
                    Button(actionTitle) {
                        isShowing = false
                        action()
                    }
                }
            }
            .padding(14)
            .frame(width: 280, alignment: .leading)
        }
    }
}

/// What a row says under its title, and the ⓘ beside it.
struct SettingRowText {
    var title: Text
    /// The one line under the title.
    var description: Text?
    /// The longer story, behind ⓘ.
    var info: Text?
    var infoAction: (title: LocalizedStringKey, action: () -> Void)?
    /// Said instead of the description when the setting can't be used now.
    var disabledReason: String?
}

/// The title, ⓘ and one-line description of a row.
struct SettingRowLabel: View {
    let text: SettingRowText

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                text.title
                if let info = text.info {
                    SettingInfoButton(text: info, actionTitle: text.infoAction?.title, action: text.infoAction?.action)
                }
            }
            if let reason = text.disabledReason {
                Text(verbatim: reason)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let description = text.description {
                description
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: SettingRowMetrics.minHeight)
    }
}

/// A top-level switch: icon tile, title, description, ⓘ, switch.
struct SettingSwitchRow: View {
    let icon: String
    let color: Color
    let text: SettingRowText
    @Binding var isOn: Bool

    init(_ title: LocalizedStringKey, icon: String, color: Color,
         description: LocalizedStringKey? = nil, info: LocalizedStringKey? = nil,
         infoAction: (title: LocalizedStringKey, action: () -> Void)? = nil,
         isOn: Binding<Bool>, disabledReason: String? = nil) {
        self.init(icon: icon, color: color,
                  text: SettingRowText(title: Text(title), description: description.map { Text($0) },
                                       info: info.map { Text($0) }, infoAction: infoAction,
                                       disabledReason: disabledReason),
                  isOn: isOn)
    }

    init(icon: String, color: Color, text: SettingRowText, isOn: Binding<Bool>) {
        self.icon = icon
        self.color = color
        self.text = text
        _isOn = isOn
    }

    var body: some View {
        // Laid out by hand, not as the Toggle's label: the form would pin
        // the switch to the title's baseline, and System Settings centres
        // it on a two-line row.
        HStack(spacing: SettingRowMetrics.tileGap) {
            SettingIcon(systemImage: icon, color: color)
            SettingRowLabel(text: text)
            Spacer(minLength: 8)
            Toggle(isOn: $isOn) { text.title }
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(text.disabledReason != nil)
        }
    }
}

/// A top-level row whose control isn't a switch: a pop-up, a button.
struct SettingControlRow<Control: View>: View {
    let icon: String
    let color: Color
    let text: SettingRowText
    @ViewBuilder let control: Control

    var body: some View {
        LabeledContent {
            control
        } label: {
            HStack(spacing: SettingRowMetrics.tileGap) {
                SettingIcon(systemImage: icon, color: color)
                SettingRowLabel(text: text)
            }
        }
    }
}

/// A sub-setting's switch, under its parent and without an icon.
struct SettingSubSwitch: View {
    let text: SettingRowText
    @Binding var isOn: Bool

    init(_ title: LocalizedStringKey, description: LocalizedStringKey? = nil, info: LocalizedStringKey? = nil,
         isOn: Binding<Bool>, disabledReason: String? = nil) {
        self.init(text: SettingRowText(title: Text(title), description: description.map { Text($0) },
                                       info: info.map { Text($0) }, disabledReason: disabledReason),
                  isOn: isOn)
    }

    init(text: SettingRowText, isOn: Binding<Bool>) {
        self.text = text
        _isOn = isOn
    }

    var body: some View {
        HStack {
            SettingRowLabel(text: text)
            Spacer(minLength: 8)
            Toggle(isOn: $isOn) { text.title }
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(text.disabledReason != nil)
        }
        .settingSubRow()
    }
}

/// A sub-setting with a value and a chevron, which goes where the value is
/// changed, as System Settings' navigation rows do.
struct SettingLinkRow: View {
    let title: LocalizedStringKey
    let value: Text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                value
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: SettingRowMetrics.minHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settingSubRow()
    }
}

extension View {
    /// Indents a sub-setting so it starts under its parent's title.
    func settingSubRow() -> some View {
        padding(.leading, SettingRowMetrics.subIndent)
    }
}
