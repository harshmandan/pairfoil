//
//  PopoverIdentity.swift
//  Pairfoil
//
//  Shown in place of the device when Pairfoil has no identity, so it can't
//  connect to anything. Better than quitting at launch with no word.
//

import AppKit
import SwiftUI

struct PopoverIdentityProblem: View {
    let message: String

    var body: some View {
        // Laid out as a header row, but not one: there's nothing to choose.
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: PopoverMetrics.iconSize * 0.56, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: PopoverMetrics.iconSize, height: PopoverMetrics.iconSize)
                .background(Circle().fill(.orange))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("Can't Connect")
                    .font(PopoverMetrics.titleFont.weight(.semibold))
                Text(message)
                    .font(PopoverMetrics.detailFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PopoverMetrics.textInset)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)

        // The identity is read once at launch, so trying again means
        // relaunching; macOS asks for the keychain again as it starts.
        MenuRow(title: String(localized: "Try Again"),
                subtitle: String(localized: "Relaunches Pairfoil; macOS asks for the keychain again")) {
            Relauncher.relaunchAfterExit(Bundle.main.bundleURL)
            NSApp.terminate(nil)
        }
        MenuRow(title: String(localized: "Open Keychain Access")) {
            // Found by bundle ID: macOS has moved Keychain Access between releases.
            if let keychainAccess = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.keychainaccess") {
                NSWorkspace.shared.openApplication(at: keychainAccess, configuration: .init())
            }
        }
    }
}
