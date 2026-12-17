//
//  UpdateWindowView.swift
//  Pairfoil
//

import SwiftUI

struct UpdateWindowView: View {
    let controller: UpdateController

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            content
        }
        .padding(20)
        .frame(width: 480)
        .keepsDockPresence()
    }

    private var title: String {
        switch controller.state {
        case .available(let release), .installing(let release, _): String(localized: "Pairfoil \(release.version) is available")
        case .installed(let release): String(localized: "Pairfoil \(release.version.description) is installed")
        case .upToDate: String(localized: "Pairfoil is up to date")
        case .failed: String(localized: "Update failed")
        case .checking, .idle: String(localized: "Checking for updates…")
        }
    }

    private var subtitle: String {
        switch controller.state {
        case .available, .installing: String(localized: "You have version \(controller.currentVersion).")
        case .installed: String(localized: "Relaunch Pairfoil to use it. Until then you have version \(controller.currentVersion).")
        case .upToDate: String(localized: "Version \(controller.currentVersion) is the newest version.")
        case .failed(let message): message
        case .checking, .idle: String(localized: "Looking for a newer version on GitHub.")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch controller.state {
        case .available(let release):
            ReleaseNotesView(notes: release.notes)
            HStack {
                Button("Skip This Version") { controller.skip() }
                Spacer()
                Button("Later") { controller.closeWindow() }
                    .keyboardShortcut(.cancelAction)
                if controller.canInstall {
                    Button("Install and Relaunch") { controller.install() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Download…") { controller.openReleasePage() }
                        .keyboardShortcut(.defaultAction)
                }
            }

        case .installing(let release, let phase):
            ReleaseNotesView(notes: release.notes)
            VStack(alignment: .leading, spacing: 6) {
                if let fraction = phase.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                HStack {
                    Text(phase.message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    Button("Cancel") { controller.cancelInstall() }
                        .disabled(phase == .installing)
                }
            }

        case .installed:
            HStack {
                Spacer()
                Button("Later") { controller.closeWindow() }
                    .keyboardShortcut(.cancelAction)
                Button("Relaunch") { controller.relaunch() }
                    .keyboardShortcut(.defaultAction)
            }

        case .checking, .idle:
            // The title over it says it's checking.
            ProgressView()
                .progressViewStyle(.linear)
                .accessibilityHidden(true)

        case .upToDate:
            HStack {
                Spacer()
                Button("OK") { controller.closeWindow() }
                    .keyboardShortcut(.defaultAction)
            }

        case .failed:
            HStack {
                Button("Download from GitHub…") { controller.openReleasePage() }
                Spacer()
                Button("Close") { controller.closeWindow() }
                    .keyboardShortcut(.cancelAction)
                Button("Try Again") { controller.checkForUpdates() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// Lays out the release notes' Markdown: AttributedString handles only inline
/// styling, so headings and bullets are placed by hand.
struct ReleaseNotesView: View {
    let notes: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .heading(let text):
                        Text(inline(text))
                            .font(.headline)
                            .padding(.top, 6)
                            .accessibilityAddTraits(.isHeader)
                    case .bullet(let text):
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: "•").foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text(inline(text))
                        }
                    case .paragraph(let text):
                        Text(inline(text))
                    }
                }
            }
            .font(.callout)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
        .frame(height: 220)
        .background(.background.secondary, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }

    private enum Block {
        case heading(String)
        case bullet(String)
        case paragraph(String)
    }

    private var blocks: [Block] {
        notes.split(separator: "\n").compactMap { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { return nil }
            if line.hasPrefix("#") {
                return .heading(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces))
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                return .bullet(String(line.dropFirst(2)))
            }
            return .paragraph(line)
        }
    }

    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
    }
}

#if DEBUG
#Preview("Release notes") {
    ReleaseNotesView(notes: """
        ### 📤 Pairfoil in the Share menu
        - Choose **Share › Pairfoil** in Finder, Photos and Safari.
        - With more than one phone connected, Pairfoil asks which one.
        ### 🗂️ Sending several files now works
        - **Fixed:** files larger than 128 KB could arrive cut off.
        """)
    .padding()
    .frame(width: 480)
}
#endif
