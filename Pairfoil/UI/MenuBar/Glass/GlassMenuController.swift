//
//  GlassMenuController.swift
//  Pairfoil
//
//  The status item and the window the glass menu opens in. MenuBarExtra
//  draws its own popover panel round its content, which can't hold cards
//  that float on their own, so the menu is a borderless, clear panel of
//  its own under the icon. It behaves as a menu: it opens on a click on
//  the icon, closes on a click anywhere else or on Escape, and doesn't
//  make Pairfoil the active app.
//

import AppKit
import Observation
import SwiftUI

/// Where the menu's window goes and what closes it, worked out apart from
/// AppKit so tests can reach it.
nonisolated enum GlassMenuLayout {
    /// The stack's gap from the screen's side when the icon is near it.
    static let screenMargin: CGFloat = 8

    /// The window's frame: centred on the icon, under the menu bar, moved
    /// in so the stack (not its halo) stays `screenMargin` from the sides.
    static func frame(iconMidX: CGFloat, visibleFrame: CGRect, height: CGFloat,
                      width: CGFloat, halo: CGFloat) -> CGRect {
        let height = min(height, visibleFrame.height)
        var x = iconMidX - width / 2
        let lowest = visibleFrame.minX + screenMargin - halo
        let highest = visibleFrame.maxX - screenMargin - (width - halo)
        x = min(max(x, lowest), max(lowest, highest))
        return CGRect(x: x.rounded(), y: visibleFrame.maxY - height, width: width, height: height)
    }

    /// The part of the screen the menu may use: under the menu bar. A menu
    /// bar that hides itself takes nothing off the visible frame, yet it's
    /// showing when its icon is clicked, and the stack covered it.
    static func area(visibleFrame: CGRect, screenFrame: CGRect, barHeight: CGFloat) -> CGRect {
        let barIsCounted = screenFrame.maxY - visibleFrame.maxY > 8
        guard !barIsCounted else { return visibleFrame }
        var area = visibleFrame
        area.size.height = screenFrame.maxY - barHeight - visibleFrame.minY
        return area
    }

    /// Whether the menu closes when an app becomes the active one: another
    /// app does. Pairfoil's own panels and popovers opened from the menu
    /// don't, nor does a system alert, which belongs to a background agent.
    static func closes(forActivated pid: pid_t, policy: NSApplication.ActivationPolicy,
                       own: pid_t = ProcessInfo.processInfo.processIdentifier) -> Bool {
        pid != own && policy == .regular
    }
}

/// A panel that can take typing (a reply) without activating the app, and
/// closes on Escape.
final class GlassMenuPanel: NSPanel {
    var onCancel: (() -> Void)?
    /// Two fingers to the right on a card dismiss it.
    let swipes = CardSwipeRouter()

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        // Over other windows, under real menus (the More menu opens over it).
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        // Each card draws its own glass edge; a window shadow would outline
        // the clear halo.
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        // On the desktop it opened on, which a swipe slides away with it,
        // as other menus go; opening again brings it to the current one.
        // Joining every desktop kept it on screen through the swipe.
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .scrollWheel else { return super.sendEvent(event) }
        swipes.route(event) { super.sendEvent($0) }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

@MainActor
final class GlassMenuController: NSObject {
    private(set) static var shared: GlassMenuController?

    /// Starts the status item and the menu. Once; later calls do nothing.
    static func install(appModel: PairfoilAppModel) {
        guard shared == nil else { return }
        shared = GlassMenuController(appModel: appModel)
    }

    private let appModel: PairfoilAppModel
    private let icon: MenuBarIconState
    private let statusItem: NSStatusItem
    private let state = GlassMenuState()
    private lazy var menu = MenuModel(appModel: appModel, actions: MenuActions(
        close: { [weak self] in self?.closeForChoice() },
        openMainWindow: { [weak self] in self?.openMainWindow() },
        openSettings: { [weak self] in self?.openSettings() }))
    /// The style `panel` is in. Only the chosen one is built.
    private var style = MenuStyle.current
    private lazy var panel = makePanel(for: style)
    #if DEBUG
    /// The panel the "sizes" command reports on.
    private var classicPanel: GlassMenuPanel { panel }
    #endif
    /// The blur behind the cards, the panel's root view.
    private var halo: FeatheredEffectView?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    /// Kept for the app's life, apart from `observers`, which closing
    /// clears: closing used to drop these too.
    private var appObservers: [NSObjectProtocol] = []
    private var settingObservers: [DefaultsKeyObserver] = []
    /// When the menu last closed: a click on the icon that closed it by
    /// taking focus away shouldn't open it again straight after.
    private var closedAt = Date.distantPast

    private init(appModel: PairfoilAppModel) {
        self.appModel = appModel
        icon = MenuBarIconState(appModel: appModel)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        statusItem.autosaveName = "PairfoilGlassMenu"
        // Shown outright: a new item first takes a generic name ("Item-0"),
        // and the switched-off MenuBarExtra had saved those as hidden, so
        // the icon never appeared. The person can still hide it from the
        // menu bar with ⌘-drag or in System Settings.
        statusItem.isVisible = true
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(toggle)
            // A menu opens on the press, not the release.
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            button.imagePosition = .imageLeading
            // Files dropped on the icon go to the phone.
            button.addSubview(MenuBarDropView(button: button, appModel: appModel))
        }
        observeIcon()
        // The battery setting lives in UserDefaults, which Observation
        // doesn't see. Its key alone: every write anywhere in the app used
        // to redraw the icon.
        settingObservers = [
            DefaultsKeyObserver(key: MenuBarIcon.batterySettingKey) { [weak self] in self?.icon.readSetting() },
            DefaultsKeyObserver(key: MenuStyle.settingKey) { [weak self] in self?.buildChosenStyle() },
        ]
        // Once a swipe to another desktop has slid it away, it's closed
        // there too, so it isn't waiting on the old desktop.
        appObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.panel.isVisible else { return }
                    self.close()
                }
            })
        // Nor is it still open after the lid opens or the screen unlocks.
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            appObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.panel.isVisible else { return }
                        self.close()
                    }
                })
        }
        // Nor over an app opened without a click, such as with ⌘Tab.
        appObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let app, GlassMenuLayout.closes(forActivated: app.processIdentifier, policy: app.activationPolicy)
                else { return }
                MainActor.assumeIsolated {
                    guard let self, self.panel.isVisible else { return }
                    self.close()
                }
            })
        #if DEBUG
        // For checking the real blur on screen from a script: shows the menu
        // without making it key, so nobody's focus moves, and hides it.
        // `PairfoilDebugGlassMenu` with object "show" or "hide".
        appObservers.append(DistributedNotificationCenter.default().addObserver(
            forName: .init("PairfoilDebugGlassMenu"), object: nil, queue: .main) { [weak self] note in
                let command = note.object as? String
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if command == "layers" {
                        func dump(_ layer: CALayer, _ depth: Int) {
                            var line = String(repeating: "  ", count: depth) + String(describing: type(of: layer))
                            line += " name=\(layer.name ?? "-") opacity=\(layer.opacity) bg=\(String(describing: layer.backgroundColor)) compositing=\(String(describing: layer.compositingFilter))"
                            if let filters = layer.filters { line += " filters=\(filters)" }
                            for filter in layer.filters ?? [] {
                                if let object = filter as? NSObject {
                                    line += " [\(object.value(forKey: "name") ?? "?") radius=\(String(describing: object.value(forKey: "inputRadius")))]"
                                }
                            }
                            PairfoilLog("[Layers] " + line)
                            for sub in layer.sublayers ?? [] { dump(sub, depth + 1) }
                        }
                        if let layer = self.halo?.layer { dump(layer, 0) }
                    } else if command == "hover" || command == "unhover" {
                        // As the pointer on, or off, the first notification.
                        DebugHover.shared.isOn = command == "hover"
                    } else if command == "sizes" {
                        let content = self.classicPanel.contentView
                        PairfoilLog("[Classic] panel \(self.classicPanel.frame) content \(content?.frame ?? .zero) host \(content?.subviews.first?.frame ?? .zero) measured \(self.classicHeight)")
                    } else if command == "photo" || command == "unphoto" {
                        // The Photos page opens, or closes, its first photo.
                        NotificationCenter.default.post(name: .pairfoilDebugOpenPhoto, object: command == "photo")
                    } else if command == "all" {
                        // As a click on the classic menu's "N more notifications".
                        NotificationCenter.default.post(name: .pairfoilDebugShowAll, object: nil)
                    } else if command == "end" {
                        self.state.scrollToEndRequests += 1
                    } else if command == "open" {
                        // The same path as a click on the icon.
                        self.open()
                    } else if command == "show" {
                        self.place()
                        self.menu.opened()
                        self.panel.alphaValue = 1
                        self.panel.orderFrontRegardless()
                    } else {
                        self.close()
                        self.panel.orderOut(nil)
                    }
                }
            })
        #endif
        observeHeight()
        observeContentBottom()
        // The panel is kept, so the menu is laid out and measured before
        // the first opening.
        _ = panel
    }

    // MARK: - Panels

    /// Drops the panel of the style no longer chosen and builds the other,
    /// ahead of its first opening. An open menu stays until it closes.
    private func buildChosenStyle() {
        guard style != MenuStyle.current, !panel.isVisible else { return }
        style = .current
        halo = nil
        panel.contentView = nil
        panel = makePanel(for: style)
    }

    private func makePanel(for style: MenuStyle) -> GlassMenuPanel {
        let panel = style == .classic ? makeClassicPanel() : makeGlassPanel()
        panel.onCancel = { [weak self] in self?.close() }
        return panel
    }

    // MARK: - Icon

    /// Draws the icon and draws it again whenever what it shows changes.
    private func observeIcon() {
        withObservationTracking {
            renderIcon()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeIcon() }
        }
    }

    private func renderIcon() {
        guard let button = statusItem.button else { return }
        let look = icon.look
        let image = MenuBarIcon.cachedImage(count: look.count, isConnected: look.isConnected,
                                            battery: look.battery, isPaused: look.isPaused)
        if button.image !== image { button.image = image }
        if button.title != look.title { button.title = look.title }
    }

    // MARK: - Opening and closing

    /// The classic menu's natural height, measured as rows come and go.
    private var classicHeight: CGFloat = 0

    /// The classic menu, as Pairfoil showed it before the glass one: the
    /// popover's rows in a menu-material window under the icon.
    private func makeClassicPanel() -> GlassMenuPanel {
        let panel = GlassMenuPanel()
        // The glass draws its own edge; a window shadow showed as a dark
        // band around its rounded corners.
        panel.hasShadow = false
        // In a scroll view: with every notification shown it can be taller
        // than the screen, and the window stops at the screen's edge.
        let root = ClassicMenuScroll(menu: menu, state: state) {
            MenuBarView(menu: menu)
                .pairfoilMotionPreference()
                // Its natural height, followed as rows come and go while open.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] height in
                    guard let self else { return }
                    self.classicHeight = height
                    // After this layout pass, not inside it: a window resized
                    // during it applied the change to its content once more.
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.style == .classic, self.panel.isVisible else { return }
                        self.place()
                    }
                }
        }
        let host = NSHostingView(rootView: AnyView(root))
        // The controller sizes the window from the measured height.
        host.sizingOptions = []
        if #available(macOS 26.0, *) {
            // As a menu's own background on macOS 26: the system's glass,
            // which shows what's behind it.
            // The glass behind the menu, both filling a plain view the
            // window sizes. As the glass's own content, the menu let the
            // glass resize itself to the scroll view's small natural size.
            let container = NSView()
            // Clipped to the glass's shape: the menu drew square into the
            // bottom corner.
            container.wantsLayer = true
            container.layer?.cornerRadius = 12
            container.layer?.cornerCurve = .continuous
            container.layer?.masksToBounds = true
            let glass = NSGlassEffectView()
            glass.cornerRadius = 12
            for view in [glass, host] as [NSView] {
                view.frame = container.bounds
                view.autoresizingMask = [.width, .height]
                container.addSubview(view)
            }
            panel.contentView = container
        } else {
            let background = NSVisualEffectView()
            background.material = .menu
            background.blendingMode = .behindWindow
            background.state = .active
            background.wantsLayer = true
            background.layer?.cornerRadius = 12
            background.layer?.cornerCurve = .continuous
            background.layer?.masksToBounds = true
            host.frame = background.bounds
            host.autoresizingMask = [.width, .height]
            background.addSubview(host)
            panel.contentView = background
        }
        // Laid out once now, so the first opening knows its height.
        panel.setContentSize(NSSize(width: Metrics.popoverWidth, height: 600))
        host.layoutSubtreeIfNeeded()
        return panel
    }

    private func makeGlassPanel() -> GlassMenuPanel {
        let panel = GlassMenuPanel()
        let root = GlassMenuRoot(menu: menu, state: state)
            .pairfoilMotionPreference()
        let host = NSHostingView(rootView: root)
        // The controller sizes the window; the stack only reports its height.
        host.sizingOptions = []
        // The blur is the window's content view, the stack inside it, as
        // Notification Center blurs its whole column with soft edges: its
        // soft mask fades the blur only there, not on a subview, and from
        // inside SwiftUI's layers a behind-window blur draws none at all.
        // The mask's fade lies in the margin round the cards, so it never
        // fades the stack itself.
        let halo = HaloBackdrop.makeEffectView(feather: GlassMenuRoot.haloMargin, topFeather: GlassMenuRoot.topInset)
        self.halo = halo
        host.frame = halo.bounds
        host.autoresizingMask = [.width, .height]
        halo.addSubview(host)
        halo.contentBottom = state.contentBottom > 0 ? state.contentBottom : nil
        panel.contentView = halo
        // Laid out once now, so the first opening knows its height.
        panel.setContentSize(NSSize(width: GlassMenuRoot.width, height: state.maxHeight))
        host.layoutSubtreeIfNeeded()
        return panel
    }

    /// The blur ends a little past the bottom bar.
    private func observeContentBottom() {
        withObservationTracking {
            halo?.contentBottom = state.contentBottom > 0 ? state.contentBottom : nil
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeContentBottom() }
        }
    }

    /// Keeps the open window as tall as the stack as cards come and go.
    private func observeHeight() {
        withObservationTracking {
            _ = state.contentHeight
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.style == .glass, self.panel.isVisible { self.place() }
                self.observeHeight()
            }
        }
    }

    @objc private func toggle() {
        if panel.isVisible {
            close()
        } else if Date.now.timeIntervalSince(closedAt) > 0.25 {
            open()
        }
    }

    private var screen: NSScreen? { statusItem.button?.window?.screen ?? NSScreen.main }

    private func place() {
        guard let button = statusItem.button, let buttonWindow = button.window, let screen else { return }
        let icon = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        // The status item's window is as tall as the menu bar, hidden or not.
        let visible = GlassMenuLayout.area(visibleFrame: screen.visibleFrame, screenFrame: screen.frame,
                                           barHeight: max(buttonWindow.frame.height, screen.safeAreaInsets.top))
        // A stack taller than the screen scrolls.
        if state.maxHeight != visible.height { state.maxHeight = visible.height }
        if style == .classic {
            // The classic menu: its own size, just under the icon, kept on
            // screen, as a menu bar extra's window sits.
            let size = CGSize(width: Metrics.popoverWidth, height: classicHeight > 0 ? classicHeight : 400)
            let height = min(size.height, visible.height - 8)
            var x = (icon.midX - size.width / 2).rounded()
            x = min(max(x, visible.minX + 8), visible.maxX - 8 - size.width)
            let frame = CGRect(x: x, y: icon.minY - 4 - height, width: size.width, height: height)
            if panel.frame != frame || panel.contentView?.frame.size != frame.size {
                panel.setFrame(frame, display: true)
                // The glass view doesn't always follow the window's new size,
                // and AppKit then pins it to the window's bottom: the menu
                // looked dropped, or cut at the top with space under it.
                panel.contentView?.frame = CGRect(origin: .zero, size: frame.size)
                // Worked out again for the new size and the glass's rounded
                // corners; a stale one showed as a dark edge.
                panel.invalidateShadow()
                state.classicFits = size.height <= visible.height - 8
                state.classicResizes += 1
            }
            return
        }
        let height = state.contentHeight > 0 ? state.contentHeight : visible.height
        let frame = GlassMenuLayout.frame(iconMidX: icon.midX, visibleFrame: visible, height: height,
                                          width: GlassMenuRoot.width, halo: GlassMenuRoot.haloMargin)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    /// Moves on each open and close, so a fade-out that finishes after
    /// the menu opened again doesn't hide it.
    private var transition = 0

    private func open() {
        transition += 1
        buildChosenStyle()
        menu.opened()
        place()
        panel.alphaValue = 0
        // Key, so the arrow keys, Escape and a reply's typing reach it; a
        // non-activating panel leaves the app in front as it was.
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 1
        }
        statusItem.button?.highlight(true)
        watchForOutsideClicks()
    }

    /// Something in the menu was chosen. The classic menu goes at once, as a
    /// menu does; the glass one fades.
    private func closeForChoice() { close(fades: style == .glass) }

    func close(fades: Bool = true) {
        guard panel.isVisible else { return }
        stopWatching()
        closedAt = .now
        statusItem.button?.highlight(false)
        transition += 1
        guard fades else {
            finishClosing()
            return
        }
        let closing = transition
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.transition == closing else { return }
                self.finishClosing()
            }
        }
    }

    private func finishClosing() {
        panel.orderOut(nil)
        menu.closed()
        // The style may have been changed by the click that closed it. Not
        // now: a row of the panel it drops may still be handling that click.
        DispatchQueue.main.async { [weak self] in self?.buildChosenStyle() }
    }

    /// A click in another app or on another of Pairfoil's windows closes
    /// the menu, as does Pairfoil's panel losing focus to another window.
    private func watchForOutsideClicks() {
        stopWatching()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            MainActor.assumeIsolated {
                // Only Pairfoil's titled windows: the icon toggles the menu
                // itself, and menus and popovers opened from it are part of it.
                if let self, let window = event.window, window.styleMask.contains(.titled) { self.close() }
            }
            return event
        }) {
            monitors.append(local)
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
                // Asked once the new key window is set: the Pointer popover
                // is the panel's child and keeps it open.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, let key = NSApp.keyWindow, key !== self.panel else { return }
                        if key.parent !== self.panel { self.close() }
                    }
                }
            })
    }

    private func stopWatching() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    private func openMainWindow() {
        closeForChoice()
        appModel.openMainWindowAction?()
        NSApp.activate()
    }

    private func openSettings() {
        closeForChoice()
        appModel.openSettingsAction?()
        NSApp.activate()
    }
}

/// Calls back when one UserDefaults key changes, on the main actor.
nonisolated final class DefaultsKeyObserver: NSObject, Sendable {
    private let key: String
    private let changed: @MainActor @Sendable () -> Void

    init(key: String, changed: @escaping @MainActor @Sendable () -> Void) {
        self.key = key
        self.changed = changed
        super.init()
        UserDefaults.standard.addObserver(self, forKeyPath: key, options: [], context: nil)
    }

    deinit {
        UserDefaults.standard.removeObserver(self, forKeyPath: key)
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        let changed = changed
        Task { @MainActor in changed() }
    }
}

/// Settings › General › Menu Bar › Style: the glass cards, or the classic
/// menu Pairfoil had before.
enum MenuStyle: String, CaseIterable, Identifiable {
    case glass
    case classic

    static let settingKey = "pairfoil_menu_style"

    static var current: MenuStyle {
        UserDefaults.standard.string(forKey: settingKey).flatMap(MenuStyle.init) ?? .glass
    }

    var id: String { rawValue }
}

#if DEBUG
extension Notification.Name {
    static let pairfoilDebugShowAll = Notification.Name("PairfoilDebugShowAll")
    static let pairfoilDebugOpenPhoto = Notification.Name("PairfoilDebugOpenPhoto")
}

/// Draws the classic menu's first notification as hovered, for recording
/// the hover on screen without moving anyone's pointer.
@MainActor @Observable final class DebugHover {
    static let shared = DebugHover()
    var isOn = false
}
#endif

/// The classic menu's scroll view. When the content gets shorter while
/// scrolled to its end (a reply closed), it comes back to the end rather
/// than leaving empty space under the last item.
private struct ClassicMenuScroll<Content: View>: View {
    let menu: MenuModel
    let state: GlassMenuState
    @ViewBuilder let content: Content
    @State private var position = ScrollPosition(edge: .top)

    var body: some View {
        ScrollView(.vertical) { content }
            .scrollBounceBehavior(.basedOnSize)
            .scrollPosition($position)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y > max(geometry.contentSize.height - geometry.containerSize.height, 0) + 1
            } action: { _, isPastEnd in
                if isPastEnd { position.scrollTo(edge: .bottom) }
            }
            // The window is the content's own height whenever it fits on
            // screen: nothing to scroll then, so back to the top. Each
            // opening starts at the top too.
            .onChange(of: state.classicResizes) {
                if state.classicFits { position.scrollTo(edge: .top) }
            }
            .onChange(of: menu.openings) { position.scrollTo(edge: .top) }
    }
}
