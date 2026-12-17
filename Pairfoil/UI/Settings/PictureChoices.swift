//
//  PictureChoices.swift
//  Pairfoil
//
//  A choice drawn as small pictures with their names under them, as
//  System Settings › Appearance shows Light, Dark and Auto.
//

import SwiftUI

struct PictureChoice<Value: Hashable>: Identifiable {
    let value: Value
    let title: LocalizedStringKey
    let picture: AnyView

    var id: Value { value }

    init(_ value: Value, _ title: LocalizedStringKey, @ViewBuilder picture: () -> some View) {
        self.value = value
        self.title = title
        self.picture = AnyView(picture())
    }
}

struct PictureChoices<Value: Hashable>: View {
    @Binding var selection: Value
    let choices: [PictureChoice<Value>]

    static var pictureSize: CGSize { CGSize(width: 84, height: 54) }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(choices) { choice in
                let isSelected = choice.value == selection
                Button {
                    selection = choice.value
                } label: {
                    VStack(spacing: 5) {
                        choice.picture
                            .frame(width: Self.pictureSize.width, height: Self.pictureSize.height)
                            .clipShape(.rect(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator, lineWidth: 0.5))
                            .padding(3)
                            .overlay(
                                RoundedRectangle(cornerRadius: 9)
                                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 3)
                            )
                        Text(choice.title)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(choice.title))
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
    }
}

/// The pictures for the menu's settings: captures of the real menus, and
/// the phone's real status pieces.
enum MenuStylePictures {
    struct Glass: View {
        var body: some View { Image("MenuStyleGlass").resizable().scaledToFill() }
    }

    struct Classic: View {
        var body: some View { Image("MenuStyleClassic").resizable().scaledToFill() }
    }

    /// Wi-Fi, signal and battery, each on its own, as the menu shows them.
    struct Details: View {
        var body: some View {
            // Top to bottom: Wi-Fi, the bars with the network's name, then
            // the battery and its number.
            VStack(alignment: .leading, spacing: 3) {
                Image(systemName: "wifi")
                HStack(spacing: 3) {
                    Image(systemName: "cellularbars")
                    Text(verbatim: "5G")
                }
                HStack(spacing: 3) {
                    Image(systemName: "battery.75percent")
                        .foregroundStyle(.green)
                    Text(verbatim: "82%")
                }
            }
            .font(.system(size: 10, weight: .medium))
            .monospacedDigit()
            .fixedSize()
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .controlBackgroundColor))
        }
    }

    /// The one ring that holds them.
    struct Ring: View {
        var body: some View {
            GlassStatusRing(battery: 82, isCharging: false, signal: 3, size: 36)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .controlBackgroundColor))
        }
    }
}
