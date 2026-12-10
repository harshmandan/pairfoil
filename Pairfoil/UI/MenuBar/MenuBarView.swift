//
//  MenuBarView.swift
//  Pairfoil
//
//  Menu bar popover: what's new on the phone without opening the window.
//  The phone and its state, its latest notifications and anything else
//  waiting, what it's playing, then actions and app rows as menu items. One
//  surface, as system menus are, with dividers between sections.
//

import SwiftUI
import AppKit

struct MenuBarView: View {
    @Bindable var appModel: PairfoilAppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss
    @State private var isDropTargeted = false
    /// What Send Clipboard would send, read when the popover opens.
    @State private var clipboardPreview: String?
    /// The popover's own window, to tell its showing from another window's.
    @State private var popoverWindow = WindowReference()
    /// The pasteboard's change count when it was last read. Not observed:
    /// it only decides whether to read again.
    @State private var clipboardRead = ClipboardRead()
    /// Keyboard focus: on the popover itself when it opens, so no row is
    /// highlighted until an arrow key is pressed, as in a menu.
    @FocusState private var focus: PopoverFocus?
    /// The menu rows on show, top to bottom.
    @State private var rowOrder: [String] = []

    init(appModel: PairfoilAppModel) {
        self.appModel = appModel
    }

    var body: some View {
        // Laid out as macOS's own menu bar menus are (Control Center's
        // Sound menu): the phone as a header row, groups under small grey
        // labels with thin separators between them, rows that highlight
        // edge to edge, and plain text rows for the app at the foot.
        VStack(alignment: .leading, spacing: 0) {
            // Each section is a view of its own that reads only what it
            // shows, so a transfer's progress or a new notification redraws
            // that section and not the whole popover, which is kept, and so
            // kept redrawing, while it's closed.
            // A pairing request opens its own window (PairRequestWindow),
            // never a row here.
            if let device = appModel.primaryDevice {
                Group {
                    PopoverDeviceHeader(device: device, appModel: appModel) { open(.overview, on: device) }
                    PopoverVolume(device: device)
                    PopoverActions(device: device, clipboardPreview: clipboardPreview, closePopover: closePopover)
                        .padding(.top, 8)
                }
                .staggeredEntrance(1)
                Group {
                    PopoverSeparator()
                    PopoverNotifications(device: device) { open($0, on: device) }
                    PopoverUnreadMessages(device: device, appModel: appModel,
                                          open: { open($0, on: device) }, closePopover: closePopover)
                    PopoverTransferRow(device: device) { open($0, on: device) }
                    if device.hasNowPlaying {
                        PopoverNowPlaying(device: device) { open(.overview, on: device) }
                    }
                    PopoverRecentPhotos(device: device) { open(.photos, on: device) }
                        .padding(.top, 4)
                }
                .staggeredEntrance(2)
            } else if let problem = appModel.identityProblem {
                PopoverIdentityProblem(message: problem)
                    .staggeredEntrance(1)
            } else {
                PopoverEmpty(appModel: appModel) {
                    if let away = appModel.offlineDevices.first { open(.overview, on: away) } else { openMainWindow() }
                }
                .staggeredEntrance(1)
            }

            // With no phone connected the list always shows, so its
            // spinner says a search is on; with one, only when there's a
            // phone to pair.
            let isEmpty = appModel.primaryDevice == nil && appModel.identityProblem == nil
            if isEmpty || !appModel.pairablePhones.isEmpty {
                Group {
                    PopoverSeparator()
                    PopoverNearby(appModel: appModel)
                    if isEmpty {
                        MenuRow(title: String(localized: "Connect by Address…")) {
                            appModel.isShowingConnectByIP = true
                            openMainWindow()
                        }
                    }
                }
                .staggeredEntrance(3)
            }

            PopoverSeparator()

            if let release = UpdateController.shared.availableRelease {
                MenuRow(title: String(localized: "Update to Pairfoil \(release.version.description)…")) {
                    closePopover()
                    UpdateController.shared.showWindow()
                }
            }
            PopoverPause(canPause: appModel.canPause)
            PopoverKeepAwake()
            if appModel.canPause || PairfoilPause.shared.isPaused || KeepAwake.shared.isOn {
                PopoverSeparator()
            }
            MenuRow(title: String(localized: "Open Pairfoil")) { openMainWindow() }
            MenuRow(title: String(localized: "Pairfoil Settings…"), shortcut: ",") {
                closePopover()
                openSettings()
                NSApp.activate()
            }
            MenuRow(title: String(localized: "Quit Pairfoil"), shortcut: "q") { NSApp.terminate(nil) }
        }
        .padding(.vertical, 10)
        .frame(width: Metrics.popoverWidth)
        // Always at its full height. The popover is kept between openings,
        // and its window kept an older, shorter height: rows with two-line
        // notifications were then squeezed and their text ran into the
        // next row.
        .fixedSize(horizontal: false, vertical: true)
        // An empty view behind the popover takes focus each time it opens
        // (see didBecomeKey below), so that no row is highlighted then and
        // the arrow keys have somewhere to start from. Not through
        // defaultFocus: that kept focus pinned here, and the arrows
        // couldn't move it.
        .background {
            Color.clear
                .focusable()
                .focusEffectDisabled()
                .focused($focus, equals: .popover)
                .accessibilityHidden(true)
        }
        .environment(\.popoverFocus, $focus)
        .onPreferenceChange(MenuRowOrder.self) { order in
            MainActor.assumeIsolated { rowOrder = order }
        }
        .onKeyPress(.downArrow) { moveFocus(by: 1) }
        .onKeyPress(.upArrow) { moveFocus(by: -1) }
        .dropDestination(for: URL.self) { urls, _ in
            guard let device = appModel.primaryDevice else { return false }
            let files = urls.filter(\.isFileURL)
            device.sendFiles(files)
            return !files.isEmpty
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted, let device = appModel.primaryDevice {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .overlay {
                        Label("Send to \(device.name)", systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.regularMaterial, in: .capsule)
                    }
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        // No announcement from here: the service makes one whenever one of
        // Pairfoil's windows becomes key, the popover's included, so each
        // opening counts as the user looking. This one ran only on the
        // first opening, and doubled the service's.
        .onAppear {
            readClipboard()
            showSearchIfEmpty()
            // A second chance, in case the label's search came too early.
            _ = MenuBarDropView.install(appModel: appModel)
        }
        .readingWindow(into: popoverWindow)
        // The popover is kept between openings, so onAppear runs only once;
        // the clipboard is read again each time it's shown. Only when the
        // popover is: it was read whenever any window became key, the main
        // window, Settings and open panels included.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard popoverWindow.isSender(of: note) else { return }
            readClipboard()
            // Each opening is a look at the phone; it throttles itself.
            if let device = appModel.primaryDevice { RecentPhotos.shared.refreshIfStale(device) }
            showSearchIfEmpty()
            // The popover is kept between openings, and would open with
            // the row last chosen still highlighted.
            focus = .popover
        }
    }

    /// With no phone connected, opening the popover searches, as opening
    /// the Wi-Fi menu scans: the nearby list's spinner shows meanwhile.
    private func showSearchIfEmpty() {
        if appModel.primaryDevice == nil { appModel.lookForPhones() }
    }

    /// Moves the highlight to the next or previous menu row, from the top
    /// or bottom if none is highlighted, wrapping around as a menu does.
    /// Arrow keys meant for a reply field, or anything else that has
    /// focus, are left alone.
    private func moveFocus(by step: Int) -> KeyPress.Result {
        guard let focus, !rowOrder.isEmpty else { return .ignored }
        var current: Int?
        if case .row(let title) = focus { current = rowOrder.firstIndex(of: title) }
        let next = current.map { ($0 + step + rowOrder.count) % rowOrder.count } ?? (step > 0 ? 0 : rowOrder.count - 1)
        self.focus = .row(rowOrder[next])
        return .handled
    }

    /// Reads what's copied, unless nothing was copied since the last read:
    /// the change count says so without reading the pasteboard's contents.
    private func readClipboard() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != clipboardRead.changeCount else { return }
        clipboardRead.changeCount = pasteboard.changeCount
        let preview = pasteboard.string(forType: .string).map { $0.firstLine(limit: 120) }
        if preview != clipboardPreview { clipboardPreview = preview }
    }

    private func open(_ section: DeviceSection, on device: DeviceViewModel) {
        appModel.show(section, of: device.id)
        openMainWindow()
    }

    private func openMainWindow() {
        closePopover()
        openWindow(id: "main")
        NSApp.activate()
    }

    /// A menu closes when you choose from it. The dismiss action doesn't
    /// always close a MenuBarExtra, so the popover's own window is closed if
    /// it's still up. Not the key window: by then that can be another one,
    /// such as the main window the click just opened.
    func closePopover() {
        let popover = popoverWindow.window
        dismiss()
        DispatchQueue.main.async {
            if popover?.isVisible == true { popover?.close() }
        }
    }
}

private final class ClipboardRead {
    var changeCount: Int?
}

/// While the phone keeps this Mac awake: says so, and lets it sleep again.
/// A view of its own, so turning it on or off redraws only this row.
private struct PopoverKeepAwake: View {
    var keepAwake = KeepAwake.shared

    var body: some View {
        if keepAwake.isOn {
            MenuRow(title: String(localized: "Let This Mac Sleep"), detail: String(localized: "Kept awake")) {
                keepAwake.turnOff()
            }
        }
    }
}

/// Pausing Pairfoil for a while, or resuming it. A view of its own, so
/// pausing redraws only these rows.
private struct PopoverPause: View {
    /// False with no phone paired: there's nothing to pause. A pause
    /// already running can still be ended.
    let canPause: Bool
    var pause = PairfoilPause.shared

    var body: some View {
        if let until = pause.until {
            MenuRow(title: String(localized: "Resume Pairfoil"),
                    detail: String(localized: "Until \(Self.endText(until))")) {
                pause.resume()
            }
        } else if canPause {
            MenuRow(title: String(localized: "Pause for 1 Hour")) {
                pause.pause(for: 3600)
            }
            MenuRow(title: String(localized: "Pause Until Tomorrow")) {
                pause.pauseUntilTomorrow()
            }
        }
    }

    /// "14:20", or "Tue 08:00" when the pause ends on another day.
    static func endText(_ date: Date) -> String {
        Calendar.autoupdatingCurrent.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}

#if DEBUG
#Preview("Connected") {
    MenuBarView(appModel: .mock())
}

#Preview("Pair request") {
    MenuBarView(appModel: .mockPairRequest())
}

#Preview("Empty") {
    MenuBarView(appModel: .mockEmpty())
}
#endif
