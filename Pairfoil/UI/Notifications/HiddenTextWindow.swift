//
//  HiddenTextWindow.swift
//  Pairfoil
//
//  Takes the person through letting KDE Connect read the notifications
//  Android hides: five steps that tick themselves off as Pairfoil finds
//  each one done, with what to do said only for the one they're on.
//

import AppKit
import SwiftUI

@MainActor
final class HiddenTextWindow: NSObject, NSWindowDelegate {
    static let shared = HiddenTextWindow()
    private var window: NSWindow?

    func show(deviceId: String) {
        if window == nil {
            let fixer = HiddenTextFixer(learned: { phone, isAllowed in
                let paired = PairfoilAppModel.shared.pairedDevices
                guard let device = paired.first(where: { $0.id == deviceId }),
                      HiddenTextAccess.isSamePhone(phone, as: device.name, pairedCount: paired.count) else { return }
                NotificationPreferences.shared.setHiddenTextAllowed(isAllowed, deviceId: deviceId)
                // Those listed stay hidden until the phone sends them again.
                if isAllowed { NotificationPreferences.shared.dismissHiddenTextWarning(deviceId) }
            })
            let view = HiddenTextSetupView(fixer: fixer) { [weak self] in self?.window?.close() }
            let window = NSWindow(contentViewController: NSHostingController(rootView: view.pairfoilMotionPreference()))
            window.title = String(localized: "Show Sign-in Codes")
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        // In the Dock while it's open: the steps take the person to
        // Terminal or a browser, and they have to find their way back.
        DockPresence.windowOpened()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Taken apart, which also ends its looking for a phone.
        window?.contentViewController = nil
        window = nil
        DockPresence.windowClosed()
    }
}

struct HiddenTextSetupView: View {
    let close: () -> Void
    @State private var fixer: HiddenTextFixer

    static let width: CGFloat = 460
    private static let platformTools = URL(string: "https://developer.android.com/tools/releases/platform-tools")!
    private static let brewCommand = "brew install android-platform-tools"
    private static let hasHomebrew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
        .contains(where: FileManager.default.isExecutableFile)

    init(fixer: HiddenTextFixer, close: @escaping () -> Void) {
        _fixer = State(initialValue: fixer)
        self.close = close
    }

    var body: some View {
        VStack(spacing: 22) {
            header
            if fixer.stage.step < 5 { steps }
            footer
        }
        .padding(24)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .task { await fixer.watch() }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 8) {
            Group {
                if case .done = fixer.stage {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .green)
                } else {
                    Image(systemName: "eye.slash")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.tint)
                }
            }
            .font(.system(size: 42))
            .frame(height: 50)
            .accessibilityHidden(true)
            title
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            detail
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
    }

    private var title: Text {
        switch fixer.stage {
        case .done(_, isAllowed: true): Text("Sign-in Codes Will Show")
        case .done(_, isAllowed: false): Text("Sign-in Codes Are Hidden Again")
        default: Text("Show Sign-in Codes on This Mac")
        }
    }

    private var detail: Text {
        switch fixer.stage {
        case .done(let phone, isAllowed: true):
            Text("New notifications and texts from \(phone.name) show in full. If one is still hidden, restart the phone. You can unplug it and turn USB debugging off now.")
        case .done(let phone, isAllowed: false):
            Text("Android hides sensitive text on \(phone.name) from KDE Connect again. You can unplug it and turn USB debugging off now.")
        default:
            // What it opens up, said before anything changes.
            Text("Android hides codes and other sensitive text from KDE Connect. This lets KDE Connect read them and send them to this Mac. You can undo it here.")
        }
    }

    // MARK: Steps

    private var steps: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                step(0, "Install adb") { adbStep }
                step(1, "Connect your phone") { phoneStep }
                step(2, "Turn on USB debugging") { debuggingStep }
                step(3, "Allow this Mac on the phone") { approvalStep }
                step(4, "Let KDE Connect read hidden text") { changeStep }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(.smooth(duration: 0.25), value: fixer.stage.step)
    }

    private func step(_ index: Int, _ title: LocalizedStringKey, @ViewBuilder detail: () -> some View) -> some View {
        let current = fixer.stage.step
        return HStack(alignment: .top, spacing: 10) {
            Group {
                if index < current {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Image(systemName: "\(index + 1).circle\(index == current ? ".fill" : "")")
                        .foregroundStyle(index == current ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                }
            }
            .font(.system(size: 18))
            .frame(width: 22)
            .accessibilityLabel(index < current ? Text("Done") : Text("Step \(index + 1)"))
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .fontWeight(index == current ? .semibold : .regular)
                    .foregroundStyle(index == current ? .primary : .secondary)
                if index == current { detail() }
            }
            .padding(.top, 1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var adbStep: some View {
        if case .checking = fixer.stage {
            waiting("Checking")
        } else {
            if Self.hasHomebrew {
                words("adb is Google’s tool for changing settings on Android phones. It isn’t on this Mac. Paste this into Terminal:")
                CommandLine(text: Self.brewCommand)
            } else {
                words("adb is Google’s tool for changing settings on Android phones. It isn’t on this Mac. Download Platform-Tools for Mac, open the zip, then choose the folder here.")
                HStack {
                    Link("Download from Google", destination: Self.platformTools)
                    Spacer()
                    Button("Choose Folder", action: chooseADB)
                }
            }
            waiting("Waiting for adb")
        }
    }

    @ViewBuilder
    private var phoneStep: some View {
        if case .failed(_, let message) = fixer.stage {
            problem(message)
        } else {
            words("Plug it into this Mac with a USB cable and unlock it. If nothing happens, try another cable: some only charge.")
            waiting("Waiting for your phone")
        }
    }

    @ViewBuilder
    private var debuggingStep: some View {
        if case .needsDebugging(let name) = fixer.stage {
            words("It’s off on \(name). On the phone, tap Build number in Settings › About phone seven times. Then turn on USB debugging in Developer options.")
            if let search = Self.search(for: name) {
                Link("Search How to Do This on \(name)", destination: search)
            }
            waiting("Waiting for USB debugging")
        }
    }

    @ViewBuilder
    private var approvalStep: some View {
        switch fixer.stage {
        case .needsApproval(let phone):
            words("Unlock the phone and tap Allow when it asks about USB debugging. If it doesn’t ask, unplug it and plug it back in.")
            waiting("Waiting for \(phone.name)")
        case .needsReconnect(let name):
            words("\(name) isn’t answering. Unplug it, unlock it, and plug it back in.")
            waiting("Waiting for \(name)")
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var changeStep: some View {
        switch fixer.stage {
        case .ready(let phone, let isAllowed):
            if fixer.phones.count > 1 {
                // The change goes to the one named.
                Picker("Phone", selection: Binding(get: { phone.serial }, set: fixer.choose)) {
                    ForEach(fixer.phones) { Text($0.name).tag($0.serial) }
                }
            }
            if isAllowed {
                words("Already on for \(phone.name). If text is still hidden, restart the phone.")
            } else {
                words("Pairfoil changes this one setting on \(phone.name) and restarts KDE Connect. The phone disconnects for a few seconds.")
            }
        case .working(let phone):
            waiting("Changing the setting on \(phone.name)")
        case .failed(_, let message):
            problem(message)
        default:
            EmptyView()
        }
    }

    private func words(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func problem(_ message: String) -> some View {
        Label {
            Text(message)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.callout)
    }

    private func waiting(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    /// Where the switch is differs by maker, and a search finds it.
    static func search(for phone: String) -> URL? {
        var url = URLComponents(string: "https://www.google.com/search")
        url?.queryItems = [URLQueryItem(name: "q", value: "turn on USB debugging \(phone)")]
        return url?.url
    }

    private func chooseADB() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose the platform-tools folder you downloaded.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let path = ADBTransport.executable(in: url) {
            UserDefaults.standard.set(path, forKey: ADBTransport.chosenPathKey)
        } else {
            let alert = NSAlert()
            alert.messageText = String(localized: "adb isn’t in “\(url.lastPathComponent)”")
            alert.informativeText = String(localized: "Choose the folder named platform-tools.")
            alert.runModal()
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            switch fixer.stage {
            case .working:
                Button("Cancel", action: close).disabled(true)
            case .ready(_, isAllowed: false):
                cancelButton
                mainButton("Allow") { Task { await fixer.change(to: true) } }
            case .ready(_, isAllowed: true):
                Button("Hide Again") { Task { await fixer.change(to: false) } }
                mainButton("Done", action: close)
            case .failed:
                cancelButton
                mainButton("Try Again", action: fixer.tryAgain)
            case .done:
                mainButton("Done", action: close)
            default:
                cancelButton
            }
        }
    }

    private var cancelButton: some View {
        Button("Cancel", role: .cancel, action: close)
            .keyboardShortcut(.cancelAction)
    }

    private func mainButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
    }
}

/// A command to paste into Terminal, with Copy.
private struct CommandLine: View {
    let text: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(.primary.opacity(0.06), in: .rect(cornerRadius: Metrics.Radius.tile, style: .continuous))
    }
}

#if DEBUG
#Preview("USB debugging is off") {
    HiddenTextSetupView(fixer: HiddenTextFixer(showing: .needsDebugging(name: "Pixel 9 Pro"))) {}
}
#endif
