//
//  PairfoilAppModel.swift
//  Pairfoil
//
//  Root @Observable view model providing unified application state to SwiftUI surfaces.
//

import SwiftUI
import Observation
import Combine
import AppKit

struct PairRequestViewModel: Identifiable, Sendable {
    let id: String
    let deviceName: String
    let deviceType: DeviceType
    /// Identifies the request being accepted, so a newer one that took its
    /// place isn't accepted by mistake. Not shown.
    let fingerprint: String?
    /// The 8-character code KDE Connect shows on the phone for this request.
    let verificationKey: String?
}

@Observable
@MainActor
final class PairfoilAppModel {
    static let shared = PairfoilAppModel()

    var connectedDevices: [DeviceViewModel] = []
    /// The SMS revision each device view model's threads were last built
    /// from; per view model, since one can be replaced by a fresh one.
    @ObservationIgnored private var smsRevisionSeen: [ObjectIdentifier: Int] = [:]
    var availableDevices: [DeviceViewModel] = []
    var offlineDevices: [DeviceViewModel] = []
    var incomingPairRequest: PairRequestViewModel?

    /// Nearby phones to offer pairing with: not the one already asking,
    /// which its request shows.
    var pairablePhones: [DeviceViewModel] {
        availableDevices.filter { $0.id != incomingPairRequest?.id }
    }
    /// Where the main window points: a device, or one of its sections. The
    /// sidebar is bound to it, and everything that opens a section (the
    /// popover, a notification's click, Show All) sets it through `show`.
    /// It was five copies kept in step by the window, which could lose a
    /// section depending on which copy changed first, and forgot the
    /// section whenever the window closed.
    ///
    /// It's kept between launches, so the window opens where it was left.
    var route: SidebarItem? {
        didSet {
            guard route != oldValue, !isFallingBack else { return }
            // Somewhere chosen, by the user or for them: where to open next
            // time, and the end of waiting to go back anywhere else.
            heldRoute = nil
            saveRoute()
        }
    }
    /// Where the window should go once its device is back: the route saved
    /// at the last launch, or the section a device was on when it
    /// disconnected. Meanwhile the window shows the device itself.
    @ObservationIgnored private var heldRoute: SidebarItem?
    /// True while the route is moved for the user, not by them, so the move
    /// isn't saved as their choice.
    @ObservationIgnored private var isFallingBack = false
    /// Where the route is kept between launches. None for demo data.
    @ObservationIgnored var routeStore: UserDefaults?
    nonisolated static let routeKey = "pairfoil_main_route"
    var isShowingConnectByIP = false
    /// The Add Phone window: the one place pairing starts, from the
    /// window's + button, the menu bar's More menu, Settings › Devices and
    /// the first-run page.
    var isShowingAddPhone = false
    /// True while a search the user asked for, or opened a window for, is
    /// running: what the "Looking for phones…" spinners show. It ends after
    /// `lookingDuration`, so a spinner never turns for good. Discovery
    /// itself goes on quietly in the background.
    private(set) var isLooking = false
    /// How long a spinner says it's looking. The service keeps searching
    /// for longer (DiscoverySchedule.lookingWindow); a phone that answers
    /// later still appears in the nearby list.
    @ObservationIgnored var lookingDuration: Duration = .seconds(20)
    @ObservationIgnored private var lookingTask: Task<Void, Never>?
    /// Ends a pause once no phone is paired; nil for demo data, so previews
    /// and tests never touch the real pause.
    @ObservationIgnored var pause: PairfoilPause?
    /// The "Can't find your phone?" panel.
    var isShowingDiagnostics = false
    /// Why Pairfoil can't connect at all: it has no identity. Set at launch.
    var identityProblem: String?
    /// Opens or brings forward the main window, from outside a view (a
    /// notification click). Set by the app, which holds `openWindow`.
    @ObservationIgnored var openMainWindowAction: (() -> Void)?
    /// Opens Settings from outside a view (the glass menu's window), set
    /// by the app as `openMainWindowAction` is.
    @ObservationIgnored var openSettingsAction: (() -> Void)?
    /// Replies being written in the menu bar, by device and thread; kept
    /// while the popover closes and opens again.
    private var quickReplyDrafts: [String: String] = [:]

    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var deviceCache: [String: DeviceViewModel] = [:]
    @ObservationIgnored private var isMockMode: Bool = false

    /// Whether any phone is paired, connected or not. With none, there's
    /// nothing to pause, and the empty states offer pairing instead.
    var hasPairedPhone: Bool { !connectedDevices.isEmpty || !offlineDevices.isEmpty }

    /// Pausing holds back a paired phone's banners and sounds; with no
    /// phone paired it would do nothing, so the menu bar and Settings don't
    /// offer it. A pause already running can still be ended.
    var canPause: Bool { hasPairedPhone }

    /// Paired devices first (connected, then offline), as shown in the sidebar.
    var pairedDevices: [DeviceViewModel] {
        connectedDevices + offlineDevices
    }

    var allDevices: [DeviceViewModel] {
        connectedDevices + availableDevices + offlineDevices
    }

    /// The device the window points at. Choosing another shows its overview.
    var selectedDeviceId: String? {
        get { route?.deviceId }
        set {
            guard newValue != route?.deviceId else { return }
            route = newValue.map(SidebarItem.device)
        }
    }

    /// Points the main window at a section of a device.
    func show(_ section: DeviceSection, of deviceId: String) {
        let target = SidebarItem(deviceId: deviceId, section: section)
        if route != target { route = target }
    }

    var selectedDevice: DeviceViewModel? {
        guard let id = selectedDeviceId else { return nil }
        return allDevices.first { $0.id == id }
    }

    /// The device the menu bar acts on: the selected one if connected, else the first connected.
    var primaryDevice: DeviceViewModel? {
        if let selected = selectedDevice, selected.isConnected { return selected }
        return connectedDevices.first
    }

    /// Notifications and unread texts on connected phones: the Dock badge
    /// and the menu bar icon both show it. Stored, and set only when it
    /// changes: as a computed sum, every view reading it observed every
    /// phone's whole notification list, so the app's scenes and the main
    /// window were rebuilt by any notification changing.
    private(set) var waitingCount = 0

    init(isMock: Bool = false) {
        self.isMockMode = isMock
        if !isMock {
            routeStore = .standard
            pause = .shared
            restoreSavedRoute()
            setupLiveSubscriptions()
            rebuildDeviceLists()
        }
    }

    private func setupLiveSubscriptions() {
        let service = PairfoilService.shared

        service.$incomingPairRequest
            .receive(on: DispatchQueue.main)
            .sink { [weak self] request in
                guard let self else { return }
                self.incomingPairRequest = request.map {
                    PairRequestViewModel(
                        id: $0.info.deviceId,
                        deviceName: $0.info.deviceName,
                        deviceType: $0.info.deviceType,
                        fingerprint: $0.connection.peerCertificateFingerprint,
                        verificationKey: $0.connection.verificationKey
                    )
                }
                PairRequestWindow.shared.show(self.incomingPairRequest, appModel: self)
            }
            .store(in: &cancellables)

        // An unpaired device's view model holds copies of its texts,
        // contacts and notifications, and the menu bar its half-typed
        // replies: none outlive the device being forgotten.
        service.deviceForgotten
            .sink { [weak self] deviceId in self?.forget(deviceId: deviceId) }
            .store(in: &cancellables)

        let deviceListChanges: [AnyPublisher<Void, Never>] = [
            service.$connectedDevices.map { _ in () }.eraseToAnyPublisher(),
            service.$discoveredDevices.map { _ in () }.eraseToAnyPublisher(),
            service.$outgoingPairingKeys.map { _ in () }.eraseToAnyPublisher(),
            TrustStore.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher()
        ]
        Publishers.MergeMany(deviceListChanges)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.rebuildDeviceLists() }
            .store(in: &cancellables)

        let pluginChanges: [AnyPublisher<Void, Never>] = [
            service.batteryPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.connectivityReportPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.doNotDisturbPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.sharePlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.smsPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.runCommandPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.mediaControlPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.notificationPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.contactsPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.clipboardPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.remoteKeyboardPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher()
        ]
        // objectWillChange fires before the value lands; hop a runloop turn and
        // coalesce bursts (a single SMS sync can publish hundreds of times).
        // A throttle, not a debounce: a steady stream (a transfer's progress)
        // never pauses long enough for a debounce to fire.
        Publishers.MergeMany(pluginChanges)
            .throttle(for: .milliseconds(50), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] in self?.updateDevicePluginStates() }
            .store(in: &cancellables)
    }

    /// Returns the cached view model for `id`, creating it once.
    private func device(id: String, name: String, type: DeviceType, status: DeviceStatus) -> DeviceViewModel {
        let vm = deviceCache[id] ?? DeviceViewModel(id: id, name: name, deviceType: type, status: status)
        vm.actions = PairfoilService.shared
        deviceCache[id] = vm
        if vm.name != name { vm.name = name }
        if vm.deviceType != type { vm.deviceType = type }
        if vm.status != status {
            vm.status = status
            vm.isAwaitingPairing = false
        }
        return vm
    }

    func rebuildDeviceLists() {
        guard !isMockMode else { return }
        let service = PairfoilService.shared
        let trustStore = TrustStore.shared

        var connected: [DeviceViewModel] = []
        var available: [DeviceViewModel] = []
        var offline: [DeviceViewModel] = []
        var connectedIds = Set<String>()

        // A connection only counts once its certificate has been verified.
        for (deviceId, conn) in service.connectedDevices where !conn.isDisconnected && conn.pairState == .paired {
            connectedIds.insert(deviceId)
            let paired = trustStore.pairedDevice(for: deviceId)
            let vm = device(
                id: deviceId,
                name: conn.peerDeviceInfo?.deviceName ?? paired?.deviceName ?? "Device",
                type: conn.peerDeviceInfo?.deviceType ?? paired?.deviceType ?? .phone,
                status: .connected
            )
            let viaTailscale = TailscaleDiscovery.isTailscaleAddress(conn.host)
            if vm.isViaTailscale != viaTailscale { vm.isViaTailscale = viaTailscale }
            let disabled = paired?.disabledPlugins ?? []
            if vm.disabledPlugins != disabled { vm.disabledPlugins = disabled }
            if vm.pairedDate != paired?.pairedDate { vm.pairedDate = paired?.pairedDate }
            connected.append(vm)
        }

        // Connected but not verified: never paired, or presenting a different
        // certificate than the pinned one (e.g. KDE Connect was reinstalled).
        // Either way the fix is to pair, so these show as nearby, not offline.
        let unverifiedIds = Set(service.connectedDevices.compactMap { id, conn in
            !conn.isDisconnected && conn.pairState != .paired ? id : nil
        })

        for (pairedId, paired) in trustStore.pairedDevices where !connectedIds.contains(pairedId) && !unverifiedIds.contains(pairedId) {
            let vm = device(id: pairedId, name: paired.deviceName, type: paired.deviceType, status: .offline)
            if vm.lastSeen != paired.lastSeenDate { vm.lastSeen = paired.lastSeenDate }
            if vm.disabledPlugins != paired.disabledPlugins { vm.disabledPlugins = paired.disabledPlugins }
            if vm.pairedDate != paired.pairedDate { vm.pairedDate = paired.pairedDate }
            offline.append(vm)
        }

        // Nearby, unpaired: anything heard through discovery, plus devices that
        // connected straight in without broadcasting first (common over
        // Tailscale or when the phone was given this Mac's address).
        var nearby: [String: DeviceInfo] = [:]
        for disc in service.discoveredDevices { nearby[disc.deviceId] = disc }
        for (deviceId, conn) in service.connectedDevices where !conn.isDisconnected && conn.pairState != .paired {
            if let info = conn.peerDeviceInfo { nearby[deviceId] = info }
        }
        let knownIds = connectedIds.union(Set(trustStore.pairedDevices.keys).subtracting(unverifiedIds))
        for info in nearby.values where !knownIds.contains(info.deviceId) {
            let vm = device(id: info.deviceId, name: info.deviceName, type: info.deviceType, status: .available)
            let key = service.outgoingPairingKeys[info.deviceId]
            if vm.pairingVerificationKey != key { vm.pairingVerificationKey = key }
            available.append(vm)
        }

        let byName: (DeviceViewModel, DeviceViewModel) -> Bool = {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        // Only when they differ: each write redraws the menu bar and the
        // sidebar, and this runs on every connection event.
        func assign(_ list: [DeviceViewModel], to keyPath: ReferenceWritableKeyPath<PairfoilAppModel, [DeviceViewModel]>) {
            if !list.elementsEqual(self[keyPath: keyPath], by: ===) { self[keyPath: keyPath] = list }
        }
        assign(connected.sorted(by: byName), to: \.connectedDevices)
        assign(available.sorted(by: byName), to: \.availableDevices)
        assign(offline.sorted(by: byName), to: \.offlineDevices)

        updateDevicePluginStates()
        ShareInbox.shared.publishConnectedDevices(connectedDevices)
        let paired = trustStore.pairedDevices
        PhoneFilesController.shared.update(
            paired: paired.mapValues(\.deviceName),
            connected: connectedIds,
            filesOff: Set(paired.values.filter { !$0.isPluginEnabled(.sftp) }.map(\.deviceId))
        )

        devicesChanged()
    }

    /// What follows from the device lists changing, beyond the lists: the
    /// route stays on a device that exists, and a pause ends with the last
    /// pairing. Tests call it after setting demo lists.
    func devicesChanged() {
        settleRoute(connectedIds: Set(connectedDevices.map(\.id)))
        // A pause outliving every pairing would silently hold back the
        // next phone's banners, with no menu bar row left to end it.
        if !hasPairedPhone, pause?.isPaused == true { pause?.resume() }
    }

    // MARK: - Looking for phones

    /// "Look for Phones": announces this Mac to every phone and browses
    /// for them, and shows a spinner while it does.
    func lookForPhones() {
        refreshDiscovery(thorough: true)
        showLooking()
    }

    /// Shows the spinner for `lookingDuration`, as when the popover or the
    /// first-run page opens: the service is searching then anyway.
    func showLooking() {
        lookingTask?.cancel()
        if !isLooking { isLooking = true }
        let duration = lookingDuration
        lookingTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.isLooking = false
        }
    }

    // MARK: - Route

    /// Takes up the route saved at the last launch. It's applied once the
    /// device lists say whether its device is still around.
    func restoreSavedRoute() {
        heldRoute = routeStore?.string(forKey: Self.routeKey).flatMap(SidebarItem.init(storedValue:))
    }

    /// Keeps the route on a device that exists, after the device lists
    /// change.
    func settleRoute(connectedIds: Set<String>) {
        // A device that drops loses its section rows; the window falls back
        // to the device itself, and returns to the section when the device
        // reconnects, unless the user has gone elsewhere meanwhile.
        if let route, route.section != .overview, !connectedIds.contains(route.deviceId) {
            heldRoute = route
            fallBack(to: .device(route.deviceId))
        }
        // A page whose plugin was just turned off goes, and isn't held:
        // it comes back only when the user turns the plugin on and opens it.
        if let route, let device = connectedDevices.first(where: { $0.id == route.deviceId }), !device.shows(route.section) {
            fallBack(to: .device(route.deviceId))
        }
        if let held = heldRoute {
            if connectedIds.contains(held.deviceId) || (held.section == .overview && allDevices.contains { $0.id == held.deviceId }) {
                fallBack(to: held)
                heldRoute = nil
            } else if allDevices.contains(where: { $0.id == held.deviceId }) {
                fallBack(to: .device(held.deviceId))
            } else {
                // Unpaired, or a nearby device that's no longer around:
                // nothing to wait for.
                heldRoute = nil
            }
        }
        // Only paired devices are chosen for the user. With none, the window
        // shows its first-run page, which lists nearby phones to pair; a
        // nearby phone's own page is a click away in the sidebar.
        if selectedDeviceId == nil || !allDevices.contains(where: { $0.id == selectedDeviceId }) {
            selectedDeviceId = connectedDevices.first?.id ?? offlineDevices.first?.id
        }
    }

    /// Moves the route without saving it, so the saved route stays the
    /// user's last choice.
    private func fallBack(to target: SidebarItem) {
        guard route != target else { return }
        isFallingBack = true
        route = target
        isFallingBack = false
    }

    private func saveRoute() {
        guard let routeStore else { return }
        if let route {
            routeStore.set(route.storedValue, forKey: Self.routeKey)
        } else {
            routeStore.removeObject(forKey: Self.routeKey)
        }
    }

    private func updateDevicePluginStates() {
        guard !isMockMode else { return }
        let service = PairfoilService.shared

        for dev in connectedDevices {
            let id = dev.id
            // What a plugin turned off for the device still holds from before
            // isn't shown: the plugin hears nothing new and would show it stale.
            let on = dev.isPluginEnabled
            // Assign only on change: this runs after every plugin update (a busy
            // SMS sync publishes hundreds of times) and each write re-renders.
            if !on(.battery) {
                update(dev, \.batteryPercent, nil)
                update(dev, \.isCharging, false)
            } else if let battery = service.batteryPlugin.deviceBatteries[id] {
                update(dev, \.batteryPercent, battery.currentCharge)
                update(dev, \.isCharging, battery.isCharging)
            }
            if !on(.connectivityReport) {
                update(dev, \.networkType, nil)
                update(dev, \.signalStrength, nil)
            } else if let signal = service.connectivityReportPlugin.signalStrength[id] {
                update(dev, \.networkType, signal.networkType)
                update(dev, \.signalStrength, signal.strength)
            }
            let sims = (on(.connectivityReport) ? service.connectivityReportPlugin.subscriptions[id] ?? [:] : [:])
                .sorted { $0.key < $1.key }
                .enumerated()
                .map { PhoneSIM(id: $1.key, number: $0 + 1, networkType: $1.value.shortLabel) }
            update(dev, \.sims, sims)
            update(dev, \.phoneDoNotDisturb, on(.dnd) ? service.doNotDisturbPlugin.states[id] : nil)
            update(dev, \.transfers, on(.share) ? service.sharePlugin.transfers.filter { $0.deviceId == id } : [])
            update(dev, \.incomingBatch, on(.share) ? service.sharePlugin.incomingBatches[id] : nil)
            let contacts = on(.contacts) ? service.contactsPlugin.books[id] ?? ContactBook() : ContactBook()
            // Sorted only when texts changed: this runs on every plugin change.
            // New contacts can put an RCS chat into a person's SMS thread.
            if !on(.sms) {
                // Forgotten as seen, so turning Messages on reads the texts again.
                smsRevisionSeen[ObjectIdentifier(dev)] = nil
                update(dev, \.smsThreads, [])
                update(dev, \.unreadMessageCount, 0)
            } else if smsRevisionSeen[ObjectIdentifier(dev)] != service.smsPlugin.revision || dev.contacts != contacts {
                smsRevisionSeen[ObjectIdentifier(dev)] = service.smsPlugin.revision
                // Each thread's date is read once, not in every comparison:
                // a phone can have thousands of conversations. RCS chats
                // from notifications are sorted in with the texts.
                let threads = service.smsPlugin.displayedConversations(for: id, contacts: contacts).values
                    .map { (date: $0.lastDate, thread: $0) }
                    .sorted { $0.date > $1.date }
                    .map(\.thread)
                update(dev, \.smsThreads, threads)
                // Read on this Mac counts as read, across reconnects and restarts.
                update(dev, \.readWatermarks, service.smsPlugin.readState.watermarks(for: id))
                update(dev, \.unreadMessageCount, dev.unreadCount(in: threads))
            }
            update(dev, \.contacts, contacts)
            update(dev, \.commands, service.runCommandPlugin.commands(for: id))
            update(dev, \.notifications, on(.notifications) ? service.notificationPlugin.notifications[id] ?? [] : [])
            update(dev, \.isLoadingNotifications, on(.notifications) && service.notificationPlugin.loading.contains(id))
            update(dev, \.receivedClipboard, on(.clipboard) ? service.clipboardPlugin.received[id] ?? [] : [])
            let typing = on(.remotekeyboard)
            update(dev, \.phoneKeyboardActive, typing && service.remoteKeyboardPlugin.isKeyboardActive(on: id))
            update(dev, \.phoneKeyboardEcho, typing ? service.remoteKeyboardPlugin.echoes[id]?.text ?? "" : "")
            update(dev, \.appGlyphs, service.notificationPlugin.appGlyphs[id] ?? [:])

            let media = on(.mprisremote) ? service.mediaControlPlugin.media[id] : nil
            let nowPlaying = media?.nowPlaying
            update(dev, \.nowPlayingTitle, nowPlaying?.title)
            update(dev, \.nowPlayingArtist, nowPlaying?.artist)
            update(dev, \.nowPlayingAlbum, nowPlaying?.album)
            update(dev, \.nowPlayingIsPlaying, nowPlaying?.isPlaying ?? false)
            update(dev, \.nowPlayingTrack, nowPlaying)
            update(dev, \.mediaPlayers, media?.players ?? [])
            update(dev, \.currentMediaPlayer, nowPlaying?.player)
            dev.setAlbumArt(media?.albumArt)

            let hasPlayer = !(media?.players ?? []).isEmpty
            if hasPlayer, let nowPlaying {
                update(dev, \.volume, Float(nowPlaying.volume) / 100)
            }
            update(dev, \.canSetVolume, hasPlayer)
        }
        recountWaiting()
        WidgetBridge.shared.publish(primaryDevice.map(WidgetSnapshot.Device.init), hasPairedPhone: hasPairedPhone)
    }

    /// Sets `waitingCount`, and the Dock badge with it, when the count moved.
    func recountWaiting() {
        // A text's notification is the unread text itself: counted once,
        // under texts, as the window and menu bar list it.
        let count = connectedDevices.reduce(0) { $0 + $1.windowNotifications.count + $1.unreadMessageCount }
        guard count != waitingCount else { return }
        waitingCount = count
        DockPresence.setBadge(count)
    }

    private func update<Value: Equatable>(_ device: DeviceViewModel, _ keyPath: ReferenceWritableKeyPath<DeviceViewModel, Value>, _ value: Value) {
        if device[keyPath: keyPath] != value { device[keyPath: keyPath] = value }
    }

    // MARK: - Actions

    func acceptIncomingPairRequest(_ request: PairRequestViewModel) {
        // The service clears its request when it accepts and the change reaches
        // us; clearing here too would hide a newer request it refused to accept.
        PairfoilService.shared.acceptIncomingPairRequest(deviceId: request.id, fingerprint: request.fingerprint)
    }

    func rejectIncomingPairRequest() {
        PairfoilService.shared.rejectIncomingPairRequest()
        incomingPairRequest = nil
        PairRequestWindow.shared.show(nil, appModel: self)
    }

    /// Shows a device's Messages in the main window, on one conversation
    /// when `threadId` is given, as when a text's notification is clicked.
    func openMessages(deviceId: String?, threadId: Int64? = nil) {
        if let deviceId, let device = connectedDevices.first(where: { $0.id == deviceId }) {
            if let threadId { device.requestedThreadId = threadId }
            show(.messages, of: deviceId)
        }
        guard let openMainWindowAction else { return }
        openMainWindowAction()
        NSApp.activate()
    }

    /// Everything the window and menu bar hold for a device that was
    /// unpaired, from this Mac or from the phone.
    func forget(deviceId: String) {
        if let vm = deviceCache.removeValue(forKey: deviceId) {
            smsRevisionSeen[ObjectIdentifier(vm)] = nil
        }
        // An unpaired phone often stays on the network and comes straight
        // back as nearby, under the same ID. Pointing at it then would show
        // its Pair page rather than the window's own empty state, and a
        // held section would reopen its old Messages page if it paired again.
        // Cleared through the setter, which also drops the saved route, so
        // the next launch doesn't look for it either.
        if heldRoute?.deviceId == deviceId { heldRoute = nil }
        if route?.deviceId == deviceId {
            route = nil
        } else if routeStore?.string(forKey: Self.routeKey).flatMap(SidebarItem.init(storedValue:))?.deviceId == deviceId {
            routeStore?.removeObject(forKey: Self.routeKey)
        }
        quickReplyDrafts = quickReplyDrafts.filter { !$0.key.hasPrefix("\(deviceId):") }
        MessageDrafts.forget(deviceId: deviceId)
        if isMockMode {
            connectedDevices.removeAll { $0.id == deviceId }
            offlineDevices.removeAll { $0.id == deviceId }
            availableDevices.removeAll { $0.id == deviceId }
            devicesChanged()
            recountWaiting()
        } else {
            rebuildDeviceLists()
        }
    }

    // MARK: - Quick reply

    private static func draftKey(deviceId: String, threadId: Int64) -> String { "\(deviceId):\(threadId)" }

    func quickReplyDraft(deviceId: String, threadId: Int64) -> String {
        quickReplyDrafts[Self.draftKey(deviceId: deviceId, threadId: threadId)] ?? ""
    }

    func setQuickReplyDraft(_ text: String, deviceId: String, threadId: Int64) {
        quickReplyDrafts[Self.draftKey(deviceId: deviceId, threadId: threadId)] = text.isEmpty ? nil : text
    }

    /// Sends the menu bar's reply to a conversation, from the SIM it uses,
    /// and counts the conversation as read. False when there's nothing to
    /// send or nowhere to send it.
    @discardableResult
    func sendQuickReply(deviceId: String, threadId: Int64) -> Bool {
        let key = Self.draftKey(deviceId: deviceId, threadId: threadId)
        let text = (quickReplyDrafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              let device = connectedDevices.first(where: { $0.id == deviceId }),
              let thread = device.smsThreads.first(where: { $0.threadId == threadId }),
              !thread.addresses.isEmpty else { return false }
        // An RCS chat is answered only through its notification, never by SMS.
        switch device.replyMode(for: thread) {
        case .sms:
            device.sendSMS(to: thread.addresses, message: text, threadId: threadId,
                           subId: device.defaultSIM(for: thread))
        case .notification(let notification):
            guard device.replyInRCSChat(text, thread: thread, through: notification) else { return false }
        case .unavailable:
            return false
        }
        device.markThreadRead(threadId)
        quickReplyDrafts[key] = nil
        return true
    }

    func refreshDiscovery(thorough: Bool = true) {
        // The services never started without an identity; searching then
        // would use one that isn't there.
        guard !isMockMode, identityProblem == nil, DeviceIdentity.current != nil else { return }
        PairfoilService.shared.refreshDiscovery(thorough: thorough)
        Permissions.shared.refresh()
    }

    /// Adds a device by IPv4 address or host name; false if the name doesn't resolve.
    func addManualPeer(address: String) async -> Bool {
        guard !isMockMode else { return true }
        return await PairfoilService.shared.addManualPeer(address: address)
    }

}

#if DEBUG
// MARK: - Mocks for Previews

extension PairfoilAppModel {
    static func mock() -> PairfoilAppModel {
        let model = PairfoilAppModel(isMock: true)
        model.connectedDevices = [.mockConnectedPhone(), .mockConnectedTablet()]
        model.availableDevices = [.mockAvailablePhone()]
        model.offlineDevices = [.mockOfflinePhone()]
        model.selectedDeviceId = "mock_phone"
        model.recountWaiting()
        return model
    }

    static func mockEmpty() -> PairfoilAppModel {
        PairfoilAppModel(isMock: true)
    }

    static func mockPairRequest() -> PairfoilAppModel {
        let model = PairfoilAppModel.mock()
        model.incomingPairRequest = PairRequestViewModel(
            id: "pair_req_dev",
            deviceName: "Nothing Phone (2)",
            deviceType: .phone,
            fingerprint: "a4:1f:9c:22:7e:d0:4b:88:13:6a:f2:e5:90:3c:7d:01:bb:48:c6:5e:09:d7:21:f3:6e:84:a0:55:cd:12:9b:3f",
            verificationKey: "54DC916E"
        )
        return model
    }
}
#endif
