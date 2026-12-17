//
//  PermissionRows.swift
//  Pairfoil
//
//  Permission rows shared by Settings › Permissions and onboarding.
//

import SwiftUI

/// The phone drive, on or off: the same setting as Settings › Files.
struct PhoneDriveToggle: View {
    var body: some View {
        @Bindable var files = PhoneFilesController.shared
        Toggle("Show phones in Finder", isOn: $files.isEnabled)
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.small)
    }
}

/// The phone drive, offered like a permission: nothing is mounted until it's
/// turned on here, in Settings › Files, or in onboarding, so any question
/// macOS asks about network volumes comes right after the user's own click.
struct PhoneDriveRow: View {
    var body: some View {
        PermissionRow(
            title: "Show phones in Finder",
            detail: "Mounts each connected phone as a drive, for phones with Phone Files on. macOS may ask whether Pairfoil can access files on a network volume; that's the drive.",
            systemImage: "externaldrive",
            status: PhoneFilesController.shared.isEnabled ? .allowed : .unknown
        ) {
            PhoneDriveToggle()
        }
    }
}

/// Local Network, Notifications and Accessibility: each with what it's for,
/// whether it's on, and the one button that turns it on.
struct MacPermissionRows: View {
    private let permissions = Permissions.shared

    var body: some View {
        PermissionRow(
            title: "Local Network",
            detail: "Find your phone and connect to it on Wi-Fi. Pairfoil can't work without it.",
            systemImage: "network",
            status: permissions.localNetwork
        ) {
            if permissions.localNetwork == .off {
                Button("Open Settings…") { permissions.openLocalNetworkSettings() }
            }
        }

        PermissionRow(
            title: "Notifications",
            detail: "Show phone notifications and let you reply from banners.",
            systemImage: "bell.badge",
            status: permissions.notifications
        ) {
            switch permissions.notifications {
            case .notAsked: Button("Allow") { permissions.turnOnNotifications() }
            case .off: Button("Open Settings…") { permissions.turnOnNotifications() }
            default: EmptyView()
            }
        }

        PermissionRow(
            title: "Accessibility",
            detail: "Let your phone move the pointer, type and click as a remote trackpad and presenter. Optional.",
            systemImage: "cursorarrow.motionlines",
            status: permissions.accessibility
        ) {
            if permissions.accessibility != .allowed {
                Button("Allow…") { permissions.turnOnAccessibility() }
            }
        }
    }
}

struct PermissionRow<Action: View>: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let systemImage: String
    let status: Permissions.Status
    @ViewBuilder var action: Action

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                    statusLabel
                }
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The words are one element, "Notifications, Off, Show phone
            // notifications…"; the action stays its own, so a switch keeps
            // its state and can be flipped where it is.
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            action
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch status {
        case .allowed:
            Label("Allowed", systemImage: "checkmark.circle.fill")
                .labelStyle(.iconOnly)
                .foregroundStyle(.green)
        case .off:
            Text("Off").font(.caption.weight(.medium)).foregroundStyle(.orange)
        case .notAsked:
            Text("Not asked yet").font(.caption.weight(.medium)).foregroundStyle(.secondary)
        case .unknown:
            EmptyView()
        }
    }
}
