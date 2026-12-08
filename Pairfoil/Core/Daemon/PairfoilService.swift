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
        for id in ids { lastDiscovered[id] = nil }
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
    let presenterPlugin = PresenterPlugin()
    let smsPlugin: SMSPlugin
    let contactsPlugin: ContactsPlugin
    let runCommandPlugin = RunCommandPlugin()
    let sftpPlugin = SftpPlugin()

    let udpDiscovery: UDPDiscoveryService
    let mdnsDiscovery = MDNSDiscovery()
    var pairedDevicesObserver: AnyCancellable?
    var wakeObserver: AnyCancellable?
    var wakeTask: Task<Void, Never>?
    var redialTasks: [String: Task<Void, Never>] = [:]
    var pathMonitor: NWPathMonitor?
    var reachOutTasks: [String: Task<Void, Never>] = [:]
    var tailscaleTimer: DispatchSourceTimer?
    var warnedMismatches: Set<String> = []
    let tcpListener = TCPListenerService()
    var discoveredDeviceEndpoints: [String: (host: String, port: Int)] = [:]
    var connectingDeviceIds = Set<String>()
    var pendingConnections: [String: DeviceConnection] = [:]
    var plugins: [PairfoilPlugin] = []
    nonisolated let connectionLock = NSLock()
    /// The live connection to each device, readable from any thread. Discovery
    /// also reads which devices are connected and at what address from it.
    nonisolated(unsafe) var activeConnections: [String: DeviceConnection] = [:]
    /// Connections whose plugins have been started, so each starts exactly once.
    var activatedConnections = Set<ObjectIdentifier>()

    /// Tests pass their own `storage` and `trustStore`, so nothing they do
    /// reaches the real pairings or what's stored for them.
    init(storage: DeviceStorage = .standard, trustStore: TrustStore = .shared) {
        self.storage = storage
        self.trustStore = trustStore
        clipboardPlugin = ClipboardPlugin(defaults: storage.defaults)
        notificationPlugin = NotificationPlugin(
            imagesDirectory: storage.isStandard ? NotificationImages.defaultDirectory : storage.notificationImagesRoot,
            glyphsDirectory: storage.appGlyphsRoot)
        batteryPlugin = BatteryPlugin(defaults: storage.defaults)
        smsPlugin = SMSPlugin(
            readState: storage.isStandard ? .shared : SMSReadStateStore(defaults: storage.defaults),
            attachmentsRoot: storage.attachmentsRoot, trustStore: trustStore)
        contactsPlugin = ContactsPlugin(root: storage.contactsRoot)
        udpDiscovery = UDPDiscoveryService(defaults: storage.defaults)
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
            presenterPlugin,
            smsPlugin,
            contactsPlugin,
            runCommandPlugin,
            sftpPlugin
        ]
        udpDiscovery.delegate = self
        mdnsDiscovery.delegate = self
        tcpListener.delegate = self
        // From init, not start: a device unpaired at any moment is forgotten.
        // Sent on the main thread.
        removalObserver = trustStore.removals.sink { [weak self] deviceId in
            MainActor.assumeIsolated { self?.forgetDevice(deviceId) }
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
        udpDiscovery.setPairedDeviceIds(Set(trustStore.pairedDevices.keys))
        // Sent on the main thread once a change has landed.
        pairedDevicesObserver = trustStore.objectWillChange.sink { [weak self] _ in
            guard let self else { return }
            self.udpDiscovery.setPairedDeviceIds(Set(self.trustStore.pairedDevices.keys))
        }
        startTailscaleDiscovery()
        wakeObserver = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.announceAfterWake() }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                // A listener that couldn't bind may be able to now.
                self?.tcpListener.restartIfNeeded()
                self?.udpDiscovery.restartIfNeeded()
                self?.redialPairedDevices()
            }
        }
        monitor.start(queue: .main)
        pathMonitor = monitor
        PairfoilLog("[PairfoilService] Service started successfully.")
    }

    // MARK: - Remote device actions

    func ringPhone(_ deviceId: String) {
        guard let conn = connectedDevices[deviceId] else { return }
        findMyPhonePlugin.ring(deviceId: deviceId, connection: conn)
    }

    func mediaAction(_ action: String, deviceId: String) {
        guard let conn = connectedDevices[deviceId] else { return }
        mediaControlPlugin.sendAction(action, connection: conn)
    }

    /// KDE Connect for Android takes volume changes only through its media
    /// controls (`kdeconnect.mpris.request` with `setVolume`), applied to the
    /// active player's stream, so this needs a media app with a session.
    /// It never answers `systemvolume.request`: on Android that plugin is the
    /// phone controlling a computer.
    func setPhoneVolume(_ volume: Int, deviceId: String) {
        guard let conn = connectedDevices[deviceId],
              !(mediaControlPlugin.media[deviceId]?.players ?? []).isEmpty else { return }
        mediaControlPlugin.setVolume(volume, connection: conn)
    }

    /// `thorough` announces to every candidate, connected phones included, as
    /// the "Look for Devices" buttons do. Otherwise
    /// it's the routine broadcast, which leaves connected phones alone: KDE Connect
    /// on Android answers any announcement by opening a new connection and
    /// dropping its current one.
    func refreshDiscovery(thorough: Bool = true) {
        if thorough {
            udpDiscovery.broadcastPresence()
        } else {
            udpDiscovery.broadcastPresence(routine: true)
        }
        refreshTailscale()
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
        udpDiscovery.broadcastPresence()
        return true
    }

    func sendFiles(_ urls: [URL], to deviceId: String) {
        guard let conn = connectedDevices[deviceId] else { return }
        sharePlugin.sendFiles(urls, to: conn)
    }

    func sendText(_ text: String, to deviceId: String) {
        guard let conn = connectedDevices[deviceId] else { return }
        sharePlugin.sendText(text, to: conn)
    }

    func sendURL(_ url: URL, to deviceId: String) {
        guard let conn = connectedDevices[deviceId] else { return }
        sharePlugin.sendURL(url, to: conn)
    }

}
