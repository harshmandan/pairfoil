//
//  PairfoilService.swift
//  Pairfoil
//

import Foundation
import AppKit
import Combine
import Network

@MainActor
final class PairfoilService: ObservableObject, UDPDiscoveryDelegate, MDNSDiscoveryDelegate, TCPListenerDelegate, DeviceConnectionDelegate {
    static let shared = PairfoilService()

    @Published var isRunning: Bool = false
    @Published var discoveredDevices: [DeviceInfo] = []
    /// When each discovered device last announced itself.
    var lastDiscovered: [String: Date] = [:]
    /// An unpaired device not heard from in this long leaves the Nearby list.
    static let discoveryLifetime: TimeInterval = 10 * 60

    /// Drops unpaired devices that stopped announcing, so the list doesn't
    /// keep every phone that ever passed through the network.
    func pruneDiscoveredDevices() {
        let cutoff = Date().addingTimeInterval(-Self.discoveryLifetime)
        let stale = discoveredDevices.filter { device in
            !trustStore.isTrusted(deviceId: device.deviceId) && (lastDiscovered[device.deviceId] ?? .distantPast) < cutoff
        }
        guard !stale.isEmpty else { return }
        let ids = Set(stale.map(\.deviceId))
        discoveredDevices.removeAll { ids.contains($0.deviceId) }
        for id in ids {
            lastDiscovered[id] = nil
            discoveredDeviceEndpoints[id] = nil
        }
    }
    @Published var connectedDevices: [String: DeviceConnection] = [:]
    @Published var incomingPairRequest: (connection: DeviceConnection, info: DeviceInfo)?
    /// The verification key of each pairing this Mac asked for and the device
    /// hasn't answered yet, by device ID. The phone shows the same key.
    @Published var outgoingPairingKeys: [String: String] = [:]
    @Published var tailscaleStatus: TailscaleStatus = .notInstalled

    let trustStore: TrustStore
    /// Where what's stored about devices is kept.
    let storage: DeviceStorage
    /// The ID of each device forgotten (see forgetDevice), after the daemon's
    /// own state for it is gone, for the windows to drop theirs.
    let deviceForgotten = PassthroughSubject<String, Never>()
    var removalObserver: AnyCancellable?
    let pingPlugin = PingPlugin()
    let clipboardPlugin: ClipboardPlugin
    let notificationPlugin: NotificationPlugin
    let batteryPlugin: BatteryPlugin
    let mediaControlPlugin = MediaControlPlugin()
    let findMyPhonePlugin = FindMyPhonePlugin()
    let connectivityReportPlugin = ConnectivityReportPlugin()
    let telephonyPlugin = TelephonyPlugin()
    let macVolumePlugin = MacVolumePlugin()
    let macMediaPlugin = MacMediaPlugin()
    let sharePlugin = SharePlugin()
    let mousepadPlugin = MousepadPlugin()
    let remoteKeyboardPlugin = RemoteKeyboardPlugin()
    let remoteControlPlugin = RemoteControlPlugin()
    let presenterPlugin = PresenterPlugin()
    let smsPlugin: SMSPlugin
    let contactsPlugin: ContactsPlugin
    let runCommandPlugin: RunCommandPlugin
    let lockDevicePlugin = LockDevicePlugin()
    let doNotDisturbPlugin: DoNotDisturbPlugin
    let sftpPlugin = SftpPlugin()

    let udpDiscovery: UDPDiscoveryService
    let mdnsDiscovery = MDNSDiscovery()
    var pairedDevicesObserver: AnyCancellable?
    var wakeObserver: AnyCancellable?
    /// Sleep, display sleep and windows becoming key.
    var activityObservers: Set<AnyCancellable> = []
    var wakeTask: Task<Void, Never>?
    /// The routine announcements while a paired device is away.
    var discoverySchedule = DiscoverySchedule()
    var announceTask: Task<Void, Never>?
    var networkChangeTask: Task<Void, Never>?
    /// Between willSleep and didWake. A dark wake (Power Nap) runs code but
    /// posts no didWake, so this stays set through it.
    var isSystemAsleep = false
    /// This Mac's addresses as it went to sleep: one gone at wake means it
    /// woke on another network, and every connection from before is dead.
    var addressesAtSleep = Set<UInt32>()
    /// The displays are off: nobody is using the Mac.
    var areDisplaysAsleep = false
    var lastUserLook = Date.distantPast
    /// The mDNS browse and the Tailscale poll are running.
    var isSearching = false
    /// Ends the user's looking window.
    var lookingExpiryTask: Task<Void, Never>?
    var redialTasks: [String: Task<Void, Never>] = [:]
    var pathMonitor: NWPathMonitor?
    var reachOutTasks: [String: Task<Void, Never>] = [:]
    var tailscaleTimer: Task<Void, Never>?
    var warnedMismatches: Set<String> = []
    let tcpListener = TCPListenerService()
    var discoveredDeviceEndpoints: [String: (host: String, port: Int)] = [:]
    /// Where each paired device's last verified connection was. No port for
    /// one it opened itself: its own end isn't what it listens on.
    var lastVerifiedEndpoints: [String: (host: String, port: Int?)] = [:]
    var pendingConnections: [String: DeviceConnection] = [:]
    var plugins: [PairfoilPlugin] = []
    nonisolated let connectionLock = NSLock()
    /// The live connection to each device, readable from any thread. Discovery
    /// also reads which devices are connected and at what address from it.
    /// nonisolated(unsafe) is safe: every access holds `connectionLock`.
    nonisolated(unsafe) var activeConnections: [String: DeviceConnection] = [:]
    /// Connections that closed with a pairing request open, kept for a few
    /// seconds for the device's next connection to take the request over.
    /// nonisolated(unsafe) is safe: every write holds `connectionLock` and is
    /// made on the main actor, which reads without it; others take the lock.
    nonisolated(unsafe) var heldPairings: [String: DeviceConnection] = [:]
    /// Connections whose plugins have been started, so each starts exactly once.
    var activatedConnections = Set<ObjectIdentifier>()
    /// The plugin objects started on each activated connection: those its
    /// device has switched on. Kept so switching one stops or starts just it.
    var loadedPlugins: [ObjectIdentifier: Set<ObjectIdentifier>] = [:]
    var pluginSwitchObserver: AnyCancellable?

    /// Tests pass their own `storage` and `trustStore`, so nothing they do
    /// reaches the real pairings or what's stored for them.
    init(storage: DeviceStorage = .standard, trustStore: TrustStore = .shared) {
        self.storage = storage
        self.trustStore = trustStore
        // Before any plugin reads a setting that moved to each phone.
        SettingsMigration.run(defaults: storage.defaults, trustStore: trustStore)
        runCommandPlugin = RunCommandPlugin(defaults: storage.defaults, trustStore: trustStore)
        clipboardPlugin = ClipboardPlugin(defaults: storage.defaults, trustStore: trustStore)
        notificationPlugin = NotificationPlugin(
            imagesDirectory: storage.isStandard ? NotificationImages.defaultDirectory : storage.notificationImagesRoot,
            glyphsDirectory: storage.appGlyphsRoot)
        batteryPlugin = BatteryPlugin(defaults: storage.defaults)
        smsPlugin = SMSPlugin(
            readState: storage.isStandard ? .shared : SMSReadStateStore(defaults: storage.defaults),
            attachmentsRoot: storage.attachmentsRoot, trustStore: trustStore,
            rcsChats: RCSChatStore(root: storage.rcsChatsRoot, defaults: storage.defaults))
        contactsPlugin = ContactsPlugin(root: storage.contactsRoot)
        doNotDisturbPlugin = DoNotDisturbPlugin(defaults: storage.defaults)
        udpDiscovery = UDPDiscoveryService(defaults: storage.defaults)
        udpDiscovery.forgetHosts(exceptOf: Set(trustStore.pairedDevices.keys))
        self.plugins = [
            pingPlugin,
            clipboardPlugin,
            notificationPlugin,
            batteryPlugin,
            mediaControlPlugin,
            findMyPhonePlugin,
            connectivityReportPlugin,
            telephonyPlugin,
            macVolumePlugin,
            macMediaPlugin,
            sharePlugin,
            mousepadPlugin,
            remoteKeyboardPlugin,
            remoteControlPlugin,
            presenterPlugin,
            smsPlugin,
            contactsPlugin,
            runCommandPlugin,
            lockDevicePlugin,
            sftpPlugin,
            doNotDisturbPlugin
        ]
        udpDiscovery.delegate = self
        mdnsDiscovery.delegate = self
        tcpListener.delegate = self
        // From init, not start: a device unpaired at any moment is forgotten.
        // Sent on the main thread.
        removalObserver = trustStore.removals.sink { [weak self] deviceId in
            MainActor.assumeIsolated { self?.forgetDevice(deviceId) }
        }
        // From init too: a switch flipped before start still applies.
        observePluginSwitches()
        // Messaging notifications feed Messages' RCS chats, while the SMS
        // plugin decides whether the device wants them.
        notificationPlugin.onMessagingNotification = { [weak self] notification in
            self?.smsPlugin.handleMessagingNotification(notification)
        }
        notificationPlugin.onNotificationRemoved = { [weak self] deviceId, id in
            self?.smsPlugin.messagingNotificationRemoved(id: id, deviceId: deviceId)
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        PhoneNowPlaying.shared.start()
        // Nothing is downloading yet, so what an earlier run left was cut off
        // when it quit or crashed mid-transfer. Another Pairfoil running now
        // (a test host, a UI test's copy) keeps its own folder.
        PayloadDownloader.removeLeftovers()
        let attachmentsRoot = storage.attachmentsRoot
        DispatchQueue.global(qos: .utility).async { SMSPlugin.removeUnsortedAttachments(in: attachmentsRoot) }

        tcpListener.start()
        udpDiscovery.start()
        mdnsDiscovery.start(advertising: DeviceIdentity.shared.toDeviceInfo(tcpPort: Int(tcpListener.activePort)))
        // Sent on the main thread before the change lands, hence the hop.
        pairedDevicesObserver = trustStore.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateDiscoveryActivity() }
        }
        observeActivity()
        updateDiscoveryActivity()
        // Tailscale is polled only while looking for a device; read it once
        // anyway, for Settings to show.
        if !isSearching { refreshTailscale() }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                // A listener that couldn't bind may be able to now.
                self?.tcpListener.restartIfNeeded()
                self?.udpDiscovery.restartIfNeeded()
                self?.redialPairedDevices()
                self?.networkDidChange()
            }
        }
        monitor.start(queue: .main)
        pathMonitor = monitor
        PairfoilLog("[PairfoilService] Service started successfully.")
    }

    // MARK: - Remote device actions

    func ringPhone(_ deviceId: String) {
        guard let conn = connection(for: deviceId, plugin: .findmyphone) else { return }
        findMyPhonePlugin.ring(deviceId: deviceId, connection: conn)
    }

    func mediaAction(_ action: String, deviceId: String) {
        guard let conn = connection(for: deviceId, plugin: .mprisremote) else { return }
        mediaControlPlugin.sendAction(action, connection: conn)
    }

    func setMediaLoopStatus(_ status: String, deviceId: String) {
        guard let conn = connectedDevices[deviceId] else { return }
        mediaControlPlugin.setLoopStatus(status, connection: conn)
    }

    func setMediaShuffle(_ on: Bool, deviceId: String) {
        guard let conn = connectedDevices[deviceId] else { return }
        mediaControlPlugin.setShuffle(on, connection: conn)
    }

    func seekMedia(toMilliseconds position: Int, deviceId: String) {
        guard let conn = connectedDevices[deviceId] else { return }
        mediaControlPlugin.setPosition(milliseconds: position, connection: conn)
    }

    /// KDE Connect for Android takes volume changes only through its media
    /// controls (`kdeconnect.mpris.request` with `setVolume`), applied to the
    /// active player's stream, so this needs a media app with a session.
    /// It never answers `systemvolume.request`: on Android that plugin is the
    /// phone controlling a computer.
    func setPhoneVolume(_ volume: Int, deviceId: String) {
        guard let conn = connection(for: deviceId, plugin: .mprisremote),
              !(mediaControlPlugin.media[deviceId]?.players ?? []).isEmpty else { return }
        mediaControlPlugin.setVolume(volume, connection: conn)
    }

    /// `thorough` announces to every candidate, connected phones included, as
    /// the "Look for Devices" buttons do. Otherwise
    /// it's the routine broadcast, which leaves connected phones alone: KDE Connect
    /// on Android answers any announcement by opening a new connection and
    /// dropping its current one.
    func refreshDiscovery(thorough: Bool = true) {
        let wasSearching = isSearching
        userIsLooking()
        announce(routine: !thorough)
        // Starting the search polls Tailscale by itself.
        if wasSearching { refreshTailscale() }
    }

    /// Adds a peer by IPv4 address or host name (including Tailscale MagicDNS
    /// names). Returns false if the name doesn't resolve.
    func addManualPeer(address: String) async -> Bool {
        let host = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let ip = await Task.detached { HostResolver.ipv4(for: host) }.value
        guard let ip else {
            PairfoilLog("[PairfoilService] Could not resolve \(host)")
            return false
        }
        PairfoilLog("[PairfoilService] Adding manual peer \(host) (\(ip))")
        udpDiscovery.addKnownTarget(ip: ip)
        udpDiscovery.sendDirectPresence(to: ip)
        announce(routine: false)
        return true
    }

    /// Settings › Network › Saved Addresses › Remove.
    func removeManualPeer(address: String) {
        PairfoilLog("[PairfoilService] Removing saved address \(address)")
        udpDiscovery.removeKnownTarget(ip: address)
    }

    func sendFiles(_ urls: [URL], to deviceId: String) {
        guard let conn = connection(for: deviceId, plugin: .share) else { return }
        sharePlugin.sendFiles(urls, to: conn)
    }

    func sendText(_ text: String, to deviceId: String) {
        guard let conn = connection(for: deviceId, plugin: .share) else { return }
        sharePlugin.sendText(text, to: conn)
    }

    func sendURL(_ url: URL, to deviceId: String) {
        guard let conn = connection(for: deviceId, plugin: .share) else { return }
        sharePlugin.sendURL(url, to: conn)
    }

}
