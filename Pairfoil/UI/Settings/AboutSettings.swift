//
//  AboutSettings.swift
//  Pairfoil
//
//  Settings › About: the version, updates and credits.
//

import SwiftUI

struct AboutSettings: View {
    @Bindable private var updates = UpdateController.shared

    var body: some View {
        Form {
            Section {
                VStack(spacing: 6) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 72, height: 72)
                        .accessibilityHidden(true)
                    Text("Pairfoil")
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(PairfoilCredits.version)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }

            Section {
                Toggle("Check for updates automatically", isOn: $updates.checksAutomatically)
                LabeledContent {
                    Button("Check Now") { updates.checkForUpdates() }
                } label: {
                    Text("Software update")
                    lastChecked
                }
            }

            Section {
                LabeledContent("Based on") {
                    Link("Tether by \(PairfoilCredits.author)", destination: PairfoilCredits.originalURL)
                }
                LabeledContent("Source code") {
                    Link("github.com/harshmandan/pairfoil", destination: PairfoilCredits.sourceURL)
                }
                LabeledContent("Found a bug?") {
                    Link("Report an issue", destination: PairfoilCredits.issuesURL)
                }
            }

            Section {
                Text("Pairfoil is free software under the GPL-2.0 license. It works with KDE Connect, but is an independent project and isn't affiliated with KDE.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var lastChecked: some View {
        if let release = updates.availableRelease {
            Text("Pairfoil \(release.version.description) is available.")
        } else if let date = updates.lastChecked {
            // Settings can stay open for hours; "now" mustn't stay "now".
            RelativeTimeText(date) { "Last checked \($0)." }
        } else {
            Text("Not checked yet.")
        }
    }
}
