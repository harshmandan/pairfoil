//
//  PairfoilService+Connections.swift
//  Pairfoil
//
//  Connections: accepting and dialling, swapping a device's connection, handing packets and payloads to plugins.
//

import Foundation

extension PairfoilService {
    /// KDE Connect's cap on devices that aren't paired, so a crowded or
    /// hostile network can't open connections without end. Applied to
    /// connections still in their handshake (nobody is known to be paired
    /// yet, and each lasts at most a few seconds) and to unpaired devices
    /// that finished it. Verified paired devices never count against it.
    static let maxUnpairedConnections = 42

    // MARK: - TCP Listener Delegate
    nonisolated func didAcceptConnection(socketFD: Int32, clientIP: String, clientPort: Int) {
        Task { @MainActor in
            let handshaking = self.pendingConnections.keys.filter { $0.hasPrefix("in_") }.count
            guard handshaking < Self.maxUnpairedConnections else {
                PairfoilLog("[PairfoilService] Refusing a connection: \(handshaking) connections are already introducing themselves")
                close(socketFD)
                return
            }
            let key = "in_\(clientIP):\(clientPort)"
            let connection = DeviceConnection(socketFD: socketFD, host: clientIP, port: clientPort)
            connection.pendingKey = key
            connection.trustStore = self.trustStore
            self.pendingConnections[key] = connection
            connection.delegate = self
            connection.connect()
        }
    }

    /// The listener bound a port after failing at launch: what we advertise
    /// over mDNS still names the old one.
    nonisolated func tcpListenerDidStartListening(port: UInt16) {
        Task { @MainActor in self.refreshAdvertisement() }
    }

    // MARK: - Connection Management
    /// False when there's nothing to dial: it's connected, or being dialled.
    @discardableResult
    func connect(to deviceId: String, host: String, port: Int) -> Bool {
        guard !isDeviceConnected(deviceId: deviceId), pendingConnections["out_\(deviceId)"] == nil else { return false }
        PairfoilLog("[PairfoilService] Connecting to \(deviceId) at \(host):\(port)")
        dial(deviceId, host: host, port: port)
        return true
    }

    /// Opens an outgoing connection and files it as pending under
    /// "out_<id>" until it connects or fails.
    func dial(_ deviceId: String, host: String, port: Int, requestPairing: Bool = false) {
        let key = "out_\(deviceId)"
        let connection = DeviceConnection(host: host, port: port, targetDeviceId: deviceId, isOutgoing: true)
        connection.pendingKey = key
        connection.pendingPairingRequest = requestPairing
        connection.trustStore = trustStore
        connection.delegate = self
        pendingConnections[key] = connection
        connection.connect()
    }

    /// Forgets a connection that was pending, by the key it was filed under
    /// when it was made, never by what the peer later claimed to be.
    func removePending(_ connection: DeviceConnection) {
        guard let key = connection.pendingKey, pendingConnections[key] === connection else { return }
        pendingConnections.removeValue(forKey: key)
    }

    // MARK: - DeviceConnectionDelegate
    nonisolated func deviceConnectionDidConnect(_ connection: DeviceConnection) {
        Task { @MainActor in
            guard let id = connection.peerDeviceInfo?.deviceId else { return }
            // Anything on the network can claim a device's ID. One that can't
            // prove it with the pinned certificate doesn't get to push out
            // the verified connection that's already there.
            if let current = self.connectedDevices[id], current !== connection,
               current.pairState == .paired, !current.isDisconnected, connection.pairState != .paired {
                PairfoilLog("[PairfoilService] Keeping the verified connection to \(id); refusing an unverified one")
                self.removePending(connection)
                connection.disconnect()
                return
            }
            // Nor one that came in the middle of pairing with another
            // certificate: the request it found there isn't its own. KDE
            // Connect refuses a link with another certificate the same way.
            if let open = self.heldPairings[id] ?? self.connectedDevices[id], open !== connection,
               open.isPairing, connection.pairState != .paired,
               !SocketTLS.fingerprintsMatch(open.peerCertificateFingerprint, connection.peerCertificateFingerprint) {
                PairfoilLog("[PairfoilService] Pairing with \(id) goes on; refusing a connection with another certificate")
                self.removePending(connection)
                connection.disconnect()
                return
            }
            // A new unpaired device beyond the cap waits; a paired one, or
            // one that already has a connection being replaced, doesn't.
            if connection.pairState != .paired, self.connectedDevices[id] == nil {
                let unpaired = self.connectedDevices.values.filter { $0.pairState != .paired && !$0.isDisconnected }.count
                if unpaired >= Self.maxUnpairedConnections {
                    PairfoilLog("[PairfoilService] Too many unpaired devices connected; ignoring \(id)")
                    self.removePending(connection)
                    connection.disconnect()
                    return
                }
            }
            self.removePending(connection)

            self.connectionLock.withLock {
                self.activeConnections[id] = connection
                self.heldPairings[id] = nil
            }
            self.noteAddress(of: connection, deviceId: id)
            self.updateDiscoveryActivity()
            self.showPairing(of: connection, deviceId: id)

            if let old = self.connectedDevices[id], old !== connection {
                PairfoilLog("[PairfoilService] Seamlessly replacing previous connection to \(id) with new active connection.")
                self.connectedDevices[id] = connection
                if connection.pairState == .paired, self.activatedConnections.remove(ObjectIdentifier(old)) != nil {
                    // A swap, not a new arrival: plugins keep what they know.
                    // Only the ones running move; the switches decide the rest.
                    self.activatedConnections.insert(ObjectIdentifier(connection))
                    let loaded = self.loadedPlugins.removeValue(forKey: ObjectIdentifier(old)) ?? []
                    self.loadedPlugins[ObjectIdentifier(connection)] = loaded
                    for plugin in self.plugins where loaded.contains(ObjectIdentifier(plugin)) {
                        plugin.onConnectionReplaced(old: old, new: connection)
                    }
                    self.reconcilePlugins(for: connection)
                } else {
                    self.activatePlugins(for: connection)
                    self.deactivatePlugins(for: old)
                }
                old.disconnect()
                return
            }

            self.connectedDevices[id] = connection

            // Only a verified, paired device gets its plugins started.
            self.activatePlugins(for: connection)
            PairfoilLog("[PairfoilService] Connected to \(connection.peerDeviceInfo?.deviceName ?? id)")
        }
    }

    nonisolated func deviceConnectionDidDisconnect(_ connection: DeviceConnection) {
        Task { @MainActor in
            // An inbound attempt only claims an ID; its failure must not
            // cancel the outbound connection to the same device, hence the
            // key it was filed under rather than the ID.
            self.removePending(connection)
            let id = connection.peerDeviceInfo?.deviceId ?? connection.targetDeviceId
            if let id = id {
                if self.connectedDevices[id] === connection {
                    if connection.isPairing {
                        self.holdPairing(of: connection, deviceId: id)
                    } else if !connection.hasHandedOverPairing {
                        self.outgoingPairingKeys[id] = nil
                    }
                    self.connectionLock.withLock { self.activeConnections[id] = nil }
                    self.connectedDevices.removeValue(forKey: id)
                    self.updateDiscoveryActivity()
                    self.deactivatePlugins(for: connection)
                    PairfoilLog("[PairfoilService] Disconnected from \(connection.peerDeviceInfo?.deviceName ?? id)")
                    if let info = connection.peerDeviceInfo, info.deviceType == .phone, connection.pairState == .paired {
                        AwayLock.shared.phoneDisconnected(id, name: info.deviceName)
                    }
                    if connection.pairState == .paired {
                        // "Last seen" is when it left, not when it last connected.
                        self.trustStore.updateLastSeen(deviceId: id)
                        self.redial(id)
                    }
                }
            }

            // If we dialled out and never completed a handshake, announce ourselves
            // directly to the peer so it can dial back. Upstream does the same on any
            // connection error, and it is what makes pairing work on networks where
            // inbound connections to one of the two devices are blocked.
            if connection.isOutgoing, connection.peerDeviceInfo == nil, let deviceId = connection.targetDeviceId {
                PairfoilLog("[PairfoilService] Outgoing connection to \(deviceId) failed; inviting a reverse connection")
                DiscoveryEvents.shared.record(.dialFailed(deviceId: deviceId), host: connection.host)
                self.reachOut(to: deviceId, host: connection.host)
            }
        }
    }

    nonisolated func deviceConnection(_ connection: DeviceConnection, didReceivePacket packet: NetworkPacket) {
        // Remote input skips the main actor: pointer moves arrive up to 120
        // times a second and lagged behind UI work there. DeviceConnection
        // has already checked the phone is paired, and mousepad requests
        // carry no payload.
        if packet.type == PacketType.mousepadRequest {
            // The switch is checked here too, as the dispatcher would.
            let device = connection.peerDeviceInfo.flatMap { self.trustStore.pairedDevice(for: $0.deviceId) }
            guard PluginCatalog.accepts(incoming: packet.type, from: device) else { return }
            InputSynthesizer.shared.enqueue(packet, from: connection.peerDeviceInfo?.deviceId)
            return
        }
        Task { @MainActor in
            let handlers = self.handlers(for: packet.type, from: connection.peerDeviceInfo?.deviceId)
            for plugin in handlers {
                plugin.handlePacket(connection: connection, packet: packet)
            }
            // A payload nothing reads isn't fetched: a peer could otherwise
            // fill the cache with types no plugin handles.
            guard !handlers.isEmpty else { return }
            self.receivePayload(of: packet, from: connection, handlers: handlers)
        }
    }

    /// A packet may announce a binary payload that follows on a separate TLS
    /// connection. Fetch it in the background and deliver the bytes separately.
    private func receivePayload(of packet: NetworkPacket, from connection: DeviceConnection, handlers: [PairfoilPlugin]) {
        // A file's size can be 0 (an empty file) or -1 (the phone didn't know it).
        guard let size = packet.payloadSize, size > 0 || size == -1 || (size == 0 && packet.type == SharePlugin.shareRequestType) else { return }
        // Notification artwork is small. Reject oversized announcements before
        // opening a payload socket or consuming disk space; text still arrives.
        if packet.type == PacketType.notification,
           size <= 0 || size > NotificationImages.maximumPayloadSize { return }
        guard let port = packet.payloadPort else {
            PairfoilLog("[PairfoilService] \(packet.type) announced \(size) bytes but no usable payload port: \(String(describing: packet.payloadTransferInfo))")
            // Its row would otherwise say "receiving" for good.
            for plugin in handlers {
                plugin.handlePayloadFailure(connection: connection, packet: packet, error: PayloadError.noUsablePort)
            }
            return
        }
        // The phone sends a notification's picture again with each new
        // notification. One already stored is used as it is, as the desktop
        // app does; the phone gives up on the transfer after 10 s.
        if packet.type == PacketType.notification,
           let hash = packet.string(for: "payloadHash"), !hash.isEmpty,
           let deviceId = connection.peerDeviceInfo?.deviceId,
           notificationPlugin.hasImage(deviceId: deviceId, hash: hash) {
            return
        }
        fetchPayload(of: packet, size: size, port: port, from: connection, handlers: handlers)
    }

    nonisolated func fetchPayload(of packet: NetworkPacket, size: Int64, port: UInt16, from connection: DeviceConnection,
                                  handlers: [PairfoilPlugin]) {
        PairfoilLog("[PairfoilService] \(packet.type) announced \(size) bytes; fetching from \(connection.host):\(port)")

        let handle = PayloadDownloader.download(
            host: connection.host,
            port: port,
            size: size,
            expectedPeerFingerprint: connection.peerCertificateFingerprint,
            onProgress: { fraction in
                Task { @MainActor in
                    for plugin in handlers {
                        plugin.handlePayloadProgress(connection: connection, packet: packet, fraction: fraction)
                    }
                }
            },
            completion: { result in
                Task { @MainActor in
                    switch result {
                    case .success(let fileURL):
                        // Unpaired while it downloaded: it would be stored
                        // after the device was forgotten, so it goes too.
                        guard let id = connection.peerDeviceInfo?.deviceId, self.trustStore.isTrusted(deviceId: id) else {
                            try? FileManager.default.removeItem(at: fileURL)
                            for plugin in handlers {
                                plugin.handlePayloadFailure(connection: connection, packet: packet, error: PayloadError.cancelled)
                            }
                            return
                        }
                        for plugin in handlers {
                            plugin.handlePayload(connection: connection, packet: packet, fileURL: fileURL)
                        }
                        // Plugins have moved or copied what they want to keep.
                        try? FileManager.default.removeItem(at: fileURL)
                    case .failure(let error):
                        PairfoilLog("[PairfoilService] Payload transfer failed for \(packet.type): \(error.localizedDescription)")
                        for plugin in handlers {
                            plugin.handlePayloadFailure(connection: connection, packet: packet, error: error)
                        }
                    }
                }
            }
        )
        // Kept so a received file can be cancelled from the Files list.
        if packet.type == SharePlugin.shareRequestType {
            sharePlugin.track(handle, forPacket: packet.id)
        }
    }

    nonisolated func deviceConnection(_ connection: DeviceConnection, didUpdatePairState state: PairState) {
        Task { @MainActor in
            guard let info = connection.peerDeviceInfo else { return }
            PairfoilLog("[PairfoilService] Pair state updated to \(state) for \(info.deviceName)")

            // Only the device's own connection says how its pairing goes: one
            // that was refused, or is still introducing itself, may be
            // someone else using its ID.
            let isCurrent = self.connectedDevices[info.deviceId] === connection || self.heldPairings[info.deviceId] === connection
            if isCurrent {
                // A key belongs to one request; once it's answered, refused or
                // timed out the phone stops showing it, so we do too.
                self.outgoingPairingKeys[info.deviceId] = state == .requested ? connection.verificationKey : nil
                self.noteAddress(of: connection, deviceId: info.deviceId)
            }

            if state == .requestedByPeer {
                guard isCurrent else { return }
                self.incomingPairRequest = (connection: connection, info: info)
                self.showPairingRequestNotification(info: info, connection: connection)
            } else if state == .paired {
                if self.incomingPairRequest?.info.deviceId == info.deviceId {
                    self.incomingPairRequest = nil
                }
                self.dismissPairingRequestNotification(deviceId: info.deviceId)
                self.activatePlugins(for: connection)
            } else if state == .notPaired {
                if connection.hasCertificateMismatch {
                    self.warnCertificateMismatch(info)
                }
                if let req = self.incomingPairRequest, req.connection === connection {
                    self.incomingPairRequest = nil
                    self.dismissPairingRequestNotification(deviceId: info.deviceId)
                }
                self.deactivatePlugins(for: connection)
            }
        }
    }

    /// Where a paired device was last reached, to look for it there again.
    /// Nothing is kept for a device that isn't paired.
    private func noteAddress(of connection: DeviceConnection, deviceId: String) {
        guard connection.pairState == .paired else { return }
        lastVerifiedEndpoints[deviceId] = (connection.host, connection.isOutgoing ? connection.port : nil)
        udpDiscovery.noteHost(connection.host, belongsTo: deviceId)
    }

    // MARK: - Pairing across connections

    /// Points what the windows show of a pairing at the device's new
    /// connection, which took the request over, or ends it there.
    private func showPairing(of connection: DeviceConnection, deviceId: String) {
        let key = connection.pairState == .requested ? connection.verificationKey : nil
        if outgoingPairingKeys[deviceId] != key { outgoingPairingKeys[deviceId] = key }
        guard let request = incomingPairRequest, request.info.deviceId == deviceId, request.connection !== connection else { return }
        if connection.pairState == .requestedByPeer {
            incomingPairRequest = (connection: connection, info: request.info)
        } else {
            incomingPairRequest = nil
            dismissPairingRequestNotification(deviceId: deviceId)
        }
    }

    /// A phone that swaps connections can close the old one just before the
    /// new one is ready, so a pairing request waits a moment for it.
    static let pairingHoldTime: Duration = .seconds(5)

    private func holdPairing(of connection: DeviceConnection, deviceId: String) {
        connectionLock.withLock { heldPairings[deviceId] = connection }
        Task {
            try? await Task.sleep(for: Self.pairingHoldTime)
            guard heldPairings[deviceId] === connection else { return }
            connectionLock.withLock { heldPairings[deviceId] = nil }
            outgoingPairingKeys[deviceId] = nil
            // Reports the end, which takes an incoming request down too.
            connection.abandonPairing()
        }
    }

    nonisolated func deviceConnection(_ connection: DeviceConnection, previousConnectionTo deviceId: String) -> DeviceConnection? {
        connectionLock.withLock { heldPairings[deviceId] ?? activeConnections[deviceId] }
    }

    /// Whether a pairing is under way with any device, or about to be.
    var isPairingUnderWay: Bool {
        !heldPairings.isEmpty
            || connectedDevices.values.contains { $0.isPairing && !$0.isDisconnected }
            || pendingConnections.values.contains { $0.pendingPairingRequest }
    }

    /// The connections whose plugins are running: one per device, verified
    /// and paired. During onConnected and onDisconnected it already includes,
    /// or no longer includes, the connection being reported.
    var pluginConnections: [DeviceConnection] {
        connectedDevices.values.filter { activatedConnections.contains(ObjectIdentifier($0)) }
    }

    /// Starts plugins for a connection once: when it is the device's active
    /// connection and verified as paired. Both conditions can become true in
    /// either order, so both paths call this.
    func activatePlugins(for connection: DeviceConnection) {
        guard connection.pairState == .paired,
              let id = connection.peerDeviceInfo?.deviceId,
              connectedDevices[id] === connection,
              activatedConnections.insert(ObjectIdentifier(connection)).inserted else { return }
        // Only a verified connection counts as the phone being here.
        AwayLock.shared.phoneConnected(id)
        // Like KDE's reloadPlugins: a plugin switched off for this device
        // isn't started, so it never hears of the connection.
        let running = plugins(runningFor: id)
        loadedPlugins[ObjectIdentifier(connection)] = Set(running.map(ObjectIdentifier.init))
        for plugin in running {
            plugin.onConnected(connection: connection)
        }
    }

    func deactivatePlugins(for connection: DeviceConnection) {
        guard activatedConnections.remove(ObjectIdentifier(connection)) != nil else { return }
        let loaded = loadedPlugins.removeValue(forKey: ObjectIdentifier(connection)) ?? []
        for plugin in plugins where loaded.contains(ObjectIdentifier(plugin)) {
            plugin.onDisconnected(connection: connection)
        }
    }
}
