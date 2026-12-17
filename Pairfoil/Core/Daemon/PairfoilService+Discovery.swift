//
//  PairfoilService+Discovery.swift
//  Pairfoil
//
//  Finding devices: UDP and mDNS announcements, reaching out, redialling after a wake or a network change, and Tailscale.
//

import Foundation
import AppKit
import Combine

extension PairfoilService {
    // MARK: - UDP Discovery Delegate

    /// Whether there's no need to look for the device. Anyone can connect
    /// with a paired phone's ID, so for a paired one only a verified
    /// connection counts: otherwise the real phone would never be looked
    /// for. A device that isn't paired has nothing to verify yet.
    nonisolated func isDeviceConnected(deviceId: String) -> Bool {
        connection(for: deviceId).map { countsAsConnected($0, deviceId: deviceId) } ?? false
    }

    nonisolated private func countsAsConnected(_ connection: DeviceConnection, deviceId: String) -> Bool {
        switch connection.pairState {
        case .paired: true
        // This Mac's user asked it to pair again, as after a reinstall.
        case .requested: true
        case .requestedByPeer, .notPaired: !trustStore.isTrusted(deviceId: deviceId)
        }
    }

    nonisolated func isDevicePaired(deviceId: String) -> Bool { trustStore.isTrusted(deviceId: deviceId) }

    /// The device's current connection. A phone that reconnects (switching
    /// from Wi-Fi to Tailscale, say) gets a new one, so long-running work such
    /// as a multi-file send looks it up again instead of keeping the first.
    nonisolated func connection(for deviceId: String) -> DeviceConnection? {
        connectionLock.withLock { activeConnections[deviceId] }
    }

    nonisolated func connectedHosts() -> Set<String> {
        let connections = connectionLock.withLock { activeConnections }
        return Set(connections.filter { countsAsConnected($0.value, deviceId: $0.key) }.map(\.value.host))
    }

    nonisolated func didDiscoverDevice(host: String, port: Int, deviceInfo: DeviceInfo) {
        Task { @MainActor in
            self.discoveredDeviceEndpoints[deviceInfo.deviceId] = (host, port)
            DiscoveryEvents.shared.record(.identity(deviceId: deviceInfo.deviceId, name: deviceInfo.deviceName), host: host)

            self.lastDiscovered[deviceInfo.deviceId] = Date()
            self.pruneDiscoveredDevices()
            if let index = self.discoveredDevices.firstIndex(where: { $0.deviceId == deviceInfo.deviceId }) {
                // A device can be renamed; keep what it says now.
                if self.discoveredDevices[index].deviceName != deviceInfo.deviceName {
                    self.discoveredDevices[index] = deviceInfo
                }
            } else {
                self.discoveredDevices.append(deviceInfo)
            }

            // Only auto-connect if device is already paired in trustStore
            if self.trustStore.isTrusted(deviceId: deviceInfo.deviceId) {
                self.connect(to: deviceInfo.deviceId, host: host, port: port)
            }
        }
    }

    // MARK: - mDNS Discovery Delegate

    /// Unpaired devices get one announcement, as KDE Connect desktop does.
    nonisolated func didFindDevice(deviceId: String, host: String) {
        Task { @MainActor in
            DiscoveryEvents.shared.record(.bonjour(deviceId: deviceId), host: host)
            if self.trustStore.isTrusted(deviceId: deviceId) {
                self.reachOut(to: deviceId, host: host)
            } else if !self.isDeviceConnected(deviceId: deviceId) {
                self.udpDiscovery.sendDirectPresence(to: host)
            }
        }
    }

    /// A phone isn't reachable for about a second after rejoining, and macOS can mark
    /// its address down for 20 s (net.link.ether.inet.host_down_time), hence the schedule.
    func reachOut(to deviceId: String, host: String) {
        let key = "\(deviceId)@\(host)"
        guard !isDeviceConnected(deviceId: deviceId), reachOutTasks[key] == nil else { return }
        // Also for a device that isn't paired yet, whose address isn't kept.
        let isPaired = trustStore.isTrusted(deviceId: deviceId)
        PairfoilLog("[PairfoilService] Reaching out to \(deviceId)" + (isPaired ? " at \(host)" : ""))
        if isPaired { udpDiscovery.noteHost(host, belongsTo: deviceId) }
        reachOutTasks[key] = Task {
            defer { reachOutTasks[key] = nil }
            var elapsed = 0.0
            // More than a second apart: the phone ignores a repeat from the
            // same address within one.
            for second in [0, 1.2, 2.5, 5, 10, 21, 30, 45] {
                try? await Task.sleep(for: .seconds(second - elapsed))
                elapsed = second
                guard !Task.isCancelled, !isDeviceConnected(deviceId: deviceId),
                      !pendingConnections.keys.contains(where: { $0.hasPrefix("in_\(host):") }) else { return }
                udpDiscovery.sendDirectPresence(to: host, throttled: false)
            }
            PairfoilLog("[PairfoilService] Sent last attempt to \(deviceId) at 45 s")
        }
    }

    /// Nothing is announced while asleep, so without this a phone would wait
    /// for the next scheduled announcement. Wi-Fi takes a few seconds to come
    /// back, hence more than one announcement.
    func announceAfterWake() {
        DiscoveryActivityLog.shared.record(.wake)
        isSystemAsleep = false
        AwayLock.shared.systemWoke()
        // A call that ended while asleep never said so, and the phone won't
        // repeat it: its card would stay, and media stay paused.
        for deviceId in trustStore.pairedDevices.keys {
            telephonyPlugin.endCalls(on: deviceId)
        }
        // A wake that leaves the displays off posts screensDidSleep again.
        areDisplaysAsleep = false
        discoverySchedule.reset(.woke)
        restartAnnouncements()
        redialPairedDevices()
        wakeTask?.cancel()
        wakeTask = Task {
            var elapsed = 0.0
            for second in [1.0, 4, 10] {
                try? await Task.sleep(for: .seconds(second - elapsed))
                elapsed = second
                guard !Task.isCancelled, isRunning, !isSystemAsleep else { return }
                if second == 4 { dropConnectionsFromAnotherNetwork() }
                announce(routine: true)
            }
            // The poll's first run came at wake, likely before the network,
            // and tailscaled can take longer still.
            if isSearching { refreshTailscale() }
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, isRunning, !isSystemAsleep else { return }
            if isSearching { refreshTailscale() }
        }
    }

    /// Woke on another network, or with a new address: the connections from
    /// before can't carry anything, but take up to a minute to time out, all
    /// the while showing the phone as connected and keeping it from being
    /// dialled again. Closed now, so it is.
    func dropConnectionsFromAnotherNetwork() {
        let now = Set(IPv4Interface.list().map(\.address))
        guard !addressesAtSleep.isEmpty, !addressesAtSleep.isSubset(of: now) else { return }
        PairfoilLog("[PairfoilService] Woke on another network; reconnecting")
        for connection in connectedDevices.values { connection.disconnect() }
        redialPairedDevices()
    }

    // MARK: - When to announce

    /// Announces this Mac, but not while pairing: KDE Connect on Android
    /// answers an announcement with a new connection and drops the one it
    /// has. The request moves over, but there's nothing to gain by making it.
    /// A request lasts 30 s at most, and the next announcement isn't far off.
    func announce(routine: Bool) {
        guard !isPairingUnderWay else { return }
        udpDiscovery.broadcastPresence(routine: routine)
    }

    /// Asleep, or the displays are off. Phones find this Mac by themselves
    /// meanwhile: KDE Connect announces when it joins a network, and our
    /// mDNS registration and listeners stay up.
    var isIdle: Bool { isSystemAsleep || areDisplaysAsleep }

    func observeActivity() {
        let workspace = NSWorkspace.shared.notificationCenter
        wakeObserver = workspace.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.announceAfterWake() }
        workspace.publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.isSystemAsleep = true
                self.addressesAtSleep = Set(IPv4Interface.list().map(\.address))
                // A ring doesn't go on through the lid closing and pick up
                // again on wake.
                for deviceId in self.trustStore.pairedDevices.keys { CallRinger.shared.stop(deviceId: deviceId) }
                self.updateDiscoveryActivity()
            }
            .store(in: &activityObservers)
        workspace.publisher(for: NSWorkspace.screensDidSleepNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.areDisplaysAsleep = true
                self?.updateDiscoveryActivity()
            }
            .store(in: &activityObservers)
        workspace.publisher(for: NSWorkspace.screensDidWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.displaysDidWake() }
            .store(in: &activityObservers)
        // The popover, the main window (Nearby) or Settings coming forward:
        // the user may be looking for a phone.
        NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.userOpenedWindow() }
            .store(in: &activityObservers)
    }

    /// The user is back; a phone that came home meanwhile hears about us now
    /// rather than at the end of a long backoff.
    func displaysDidWake() {
        areDisplaysAsleep = false
        guard isRunning, !isSystemAsleep else { return }
        discoverySchedule.reset(.woke)
        announce(routine: true)
        restartAnnouncements()
    }

    /// Switching between windows shouldn't announce each time.
    func userOpenedWindow() {
        guard isRunning, Date.now.timeIntervalSince(lastUserLook) > 30 else { return }
        // Every paired phone connected: nothing to look for, and opening a
        // window or the menu restarted the search and the Tailscale poll.
        let paired = trustStore.pairedDevices.keys
        guard paired.isEmpty || paired.contains(where: { !isDeviceConnected(deviceId: $0) }) else { return }
        refreshDiscovery(thorough: false)
    }

    /// KDE Connect desktop announces on every network change. A change comes
    /// as a burst of path updates, hence the wait. Not while asleep: a dark
    /// wake (Power Nap) brings the network up without the user.
    func networkDidChange() {
        networkChangeTask?.cancel()
        networkChangeTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, isRunning, !isIdle else { return }
            discoverySchedule.reset(.networkChanged)
            announce(routine: true)
            restartAnnouncements()
            // A phone may be reachable over Tailscale now: poll soon again.
            if isSearching { setTailscalePolling(true) }
        }
    }

    /// Starts the schedule again from its first, shortest wait.
    func restartAnnouncements() {
        announceTask?.cancel()
        announceTask = nil
        updateDiscoveryActivity()
    }

    /// Call whenever a paired device connects or leaves, the pairings change,
    /// or the Mac sleeps or wakes.
    func updateDiscoveryActivity() {
        guard isRunning else { return }
        let paired = Set(trustStore.pairedDevices.keys)
        let connected = paired.filter(isDeviceConnected)
        if DiscoverySchedule.shouldAnnounce(paired: paired, connected: connected, idle: isIdle) {
            if announceTask == nil { scheduleNextAnnouncement() }
        } else if announceTask != nil || discoverySchedule.round > 0 {
            announceTask?.cancel()
            announceTask = nil
            // The next device to leave starts again at the shortest wait.
            discoverySchedule.reset(.deviceLeft)
        }

        let search = DiscoverySchedule.shouldSearch(
            paired: paired, connected: connected,
            userLooking: Date.now.timeIntervalSince(lastUserLook) < DiscoverySchedule.lookingWindow, idle: isIdle)
        guard search != isSearching else { return }
        isSearching = search
        PairfoilLog("[PairfoilService] \(search ? "Looking" : "Stopped looking") for devices over mDNS and Tailscale")
        mdnsDiscovery.setBrowsing(search)
        setTailscalePolling(search)
    }

    /// Opening the popover or a window, or Look for Devices: search for new
    /// devices for a while, even with every paired one connected.
    func userIsLooking() {
        lastUserLook = .now
        lookingExpiryTask?.cancel()
        lookingExpiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(DiscoverySchedule.lookingWindow + 1), tolerance: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.updateDiscoveryActivity()
        }
        discoverySchedule.reset(.userLooked)
        restartAnnouncements()
    }

    /// The redial after a disconnect is what brings a phone back that only
    /// dropped; this is for one that went somewhere and may come back
    /// without announcing itself.
    private func scheduleNextAnnouncement() {
        let wait = discoverySchedule.nextInterval()
        announceTask = Task { [weak self] in
            // The leeway lets macOS fold the wakeup in with others.
            try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(wait / 10))
            guard let self, !Task.isCancelled else { return }
            self.announceTask = nil
            guard self.isRunning, !self.isIdle else { return }
            self.announce(routine: true)
            self.updateDiscoveryActivity()
        }
    }

    /// After a wake or a network change: every paired device with a known
    /// address that isn't connected.
    func redialPairedDevices() {
        // Not in Power Nap: the network comes up while the Mac sleeps, and
        // dialling then leaves the phone holding a socket that goes dead.
        guard isRunning, !isSystemAsleep else { return }
        for deviceId in trustStore.pairedDevices.keys {
            redial(deviceId, restart: true)
        }
    }

    /// Dials a paired device that should still be there. An announcement only
    /// invites the phone to connect, and a phone that never saw the old
    /// connection close (this Mac's Wi-Fi dropped, or it slept) ignores it
    /// until its own side times out. Its listener answers straight away.
    func redial(_ deviceId: String, restart: Bool = false) {
        guard isRunning, trustStore.isTrusted(deviceId: deviceId), !redialEndpoints(deviceId).isEmpty else { return }
        if restart {
            redialTasks[deviceId]?.cancel()
        } else if redialTasks[deviceId] != nil {
            return
        }
        let task = Task {
            var elapsed = 0.0
            var dials = 0
            for second in [0.0, 2, 5, 10, 20, 30, 45, 60] {
                try? await Task.sleep(for: .seconds(second - elapsed))
                elapsed = second
                // Read each time: the phone may have announced a new address.
                let endpoints = redialEndpoints(deviceId)
                guard !Task.isCancelled, isRunning, !isSystemAsleep, trustStore.isTrusted(deviceId: deviceId),
                      !isDeviceConnected(deviceId: deviceId), !endpoints.isEmpty,
                      // The phone is already connecting to us from there: a
                      // second handshake would only replace it.
                      !pendingConnections.keys.contains(where: { key in
                          endpoints.contains { key.hasPrefix("in_\($0.host):") }
                      }) else { break }
                let endpoint = endpoints[dials % endpoints.count]
                // Counted only when dialled: while one address is still
                // being tried, the other keeps its turn.
                if connect(to: deviceId, host: endpoint.host, port: endpoint.port) { dials += 1 }
            }
            if !Task.isCancelled { redialTasks[deviceId] = nil }
        }
        redialTasks[deviceId] = task
    }

    private func redialEndpoints(_ deviceId: String) -> [(host: String, port: Int)] {
        Self.redialEndpoints(verified: lastVerifiedEndpoints[deviceId], heard: discoveredDeviceEndpoints[deviceId])
    }

    /// Where to dial a paired device, in turn: first where it was last
    /// verified, then where it last announced itself. Anyone on the network
    /// can announce with its ID, so that address alone could keep this Mac
    /// dialling the wrong one.
    nonisolated static func redialEndpoints(verified: (host: String, port: Int?)?,
                                            heard: (host: String, port: Int)?) -> [(host: String, port: Int)] {
        guard let verified else { return heard.map { [$0] } ?? [] }
        let announcedPort = heard?.host == verified.host ? heard?.port : nil
        let first = (host: verified.host, port: announcedPort ?? verified.port ?? Int(UDPDiscoveryService.defaultPort))
        guard let heard, heard.host != verified.host else { return [first] }
        return [first, heard]
    }

    func refreshAdvertisement() {
        guard isRunning else { return }
        mdnsDiscovery.updateAdvertisement(DeviceIdentity.shared.toDeviceInfo(tcpPort: Int(tcpListener.activePort)))
    }


    // MARK: - Tailscale

    /// Runs `tailscale status` every minute while a phone may be found that
    /// way (see updateDiscoveryActivity), starting with one straight away.
    func setTailscalePolling(_ poll: Bool) {
        tailscaleTimer?.cancel()
        tailscaleTimer = nil
        guard poll else { return }
        // Straight away, then less and less often: each run starts the
        // Tailscale tool, a large program, and a phone left at home kept it
        // running every minute all day. A wake, a network change or someone
        // looking for a phone starts it over at the shortest wait.
        tailscaleTimer = Task { [weak self] in
            let waits = [0, 60, 120, 240, 480]
            var run = 0
            while !Task.isCancelled {
                let wait = run < waits.count ? waits[run] : 900
                run += 1
                try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(max(10, wait / 10)))
                guard !Task.isCancelled, let self else { return }
                // No run for a setting that's off; turning it on is picked up
                // on the next one.
                if TailscaleDiscovery.isEnabled { self.refreshTailscale() }
            }
        }
    }

    /// Re-reads the tailnet and points discovery at the user's online phones.
    /// With the setting off, only drops them.
    func refreshTailscale() {
        let discovery = udpDiscovery
        Task.detached(priority: .utility) {
            let enabled = TailscaleDiscovery.isEnabled
            if enabled { DiscoveryActivityLog.shared.record(.tailscalePoll) }
            let status = TailscaleDiscovery.currentStatus(isEnabled: enabled)
            let targets: Set<String>
            if case .running(_, let phones) = status {
                targets = Set(phones.map(\.ip))
            } else {
                targets = []
            }
            await MainActor.run { [weak self] in
                discovery.setTailscaleTargets(targets)
                if self?.tailscaleStatus != status { self?.tailscaleStatus = status }
            }
        }
    }
}
