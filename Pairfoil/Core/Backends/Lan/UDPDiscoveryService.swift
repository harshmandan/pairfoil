//
//  UDPDiscoveryService.swift
//  Pairfoil
//

import Foundation
import Darwin

/// Called on the discovery queue.
nonisolated protocol UDPDiscoveryDelegate: AnyObject, Sendable {
    func didDiscoverDevice(host: String, port: Int, deviceInfo: DeviceInfo)
    func isDeviceConnected(deviceId: String) -> Bool
    /// Only a paired device's addresses are kept.
    func isDevicePaired(deviceId: String) -> Bool
    /// Addresses of devices that are connected right now.
    func connectedHosts() -> Set<String>
}

/// Reads and sends on its own queue, off the main actor.
nonisolated final class UDPDiscoveryService: @unchecked Sendable {
    static let defaultPort: UInt16 = 1716
    weak var delegate: UDPDiscoveryDelegate?

    private var socketFD: Int32 = -1
    private var readSource: DispatchSourceRead?
    private let queue = DispatchQueue(label: "com.harshmandan.pairfoil.udp", qos: .utility)
    private var isRunning = false
    private var listenPort = UDPDiscoveryService.defaultPort
    private let bindRetry: BindRetry
    private var knownTargetIPs = Set<String>()
    /// The user's phones on their Tailscale network, refreshed by PairfoilService.
    private var tailscaleTargetIPs = Set<String>()
    private var lastDirectResponse: [String: Date] = [:]
    /// Which device each address belongs to. A phone has several (Wi-Fi,
    /// Tailscale, an old network), and announcing to any of them while it's
    /// connected makes KDE Connect open a new connection and drop the current
    /// one. Kept across launches: Tailscale addresses don't change.
    private var hostOwners: [String: String] = [:]
    private static let hostOwnersKey = "pairfoil_host_owners"
    private static let lastPeerKey = "pairfoil_last_peer_ip"
    private var lastLoggedBroadcastTargets = Set<String>()
    private var hasLoggedOutboundPacket = false

    private let defaults: UserDefaults

    /// Tests pass their own `defaults` so they never touch the saved addresses.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        bindRetry = BindRetry(queue: queue)
        hostOwners = defaults.dictionary(forKey: Self.hostOwnersKey) as? [String: String] ?? [:]
        if let lastIP = defaults.string(forKey: Self.lastPeerKey) {
            knownTargetIPs.insert(lastIP)
        }
        if let manualIPs = defaults.stringArray(forKey: Self.manualPeersKey) {
            for ip in manualIPs {
                knownTargetIPs.insert(ip)
            }
        }
    }

    func addKnownTarget(ip: String) {
        let trimmed = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        queue.async {
            self.knownTargetIPs.insert(trimmed)
            var current = self.defaults.stringArray(forKey: Self.manualPeersKey) ?? []
            if !current.contains(trimmed) {
                current.append(trimmed)
                self.defaults.set(current, forKey: Self.manualPeersKey)
            }
        }
    }

    /// Addresses added with Connect by Address, announced to on every
    /// round until removed in Settings › Network.
    static let manualPeersKey = "pairfoil_manual_peer_ips"

    static func savedAddresses(in defaults: UserDefaults) -> [String] {
        defaults.stringArray(forKey: manualPeersKey) ?? []
    }

    /// Stops announcing to a saved address. Waits for the discovery queue,
    /// so Settings lists what's left straight after.
    func removeKnownTarget(ip: String) {
        queue.sync {
            self.knownTargetIPs.remove(ip)
            let kept = (self.defaults.stringArray(forKey: Self.manualPeersKey) ?? []).filter { $0 != ip }
            if kept.isEmpty {
                self.defaults.removeObject(forKey: Self.manualPeersKey)
            } else {
                self.defaults.set(kept, forKey: Self.manualPeersKey)
            }
        }
    }

    /// Records that `host` is one of `deviceId`'s addresses.
    func noteHost(_ host: String, belongsTo deviceId: String) {
        queue.async {
            guard self.hostOwners[host] != deviceId else { return }
            self.hostOwners[host] = deviceId
            // Bounded, for networks that hand out a new address every visit.
            if self.hostOwners.count > 64 {
                self.hostOwners = Dictionary(uniqueKeysWithValues: self.hostOwners.suffix(48))
            }
            self.defaults.set(self.hostOwners, forKey: Self.hostOwnersKey)
        }
    }

    /// Forgets which addresses were the device's, once it's unpaired: where
    /// a phone has been is about that phone. Waits for the discovery queue,
    /// so a note queued before this can't put an address back.
    func forgetHosts(of deviceId: String) {
        queue.sync {
            self.keepHosts { $0 != deviceId }
        }
    }

    /// Drops the addresses of devices that aren't paired, which versions up
    /// to 1.0 kept for any phone heard on the network.
    func forgetHosts(exceptOf pairedIds: Set<String>) {
        queue.sync { self.keepHosts(of: pairedIds.contains) }
    }

    /// On `queue`.
    private func keepHosts(of isKept: (String) -> Bool) {
        let dropped = hostOwners.filter { !isKept($0.value) }.map(\.key)
        if !dropped.isEmpty {
            for host in dropped { hostOwners[host] = nil }
            defaults.set(hostOwners, forKey: Self.hostOwnersKey)
        }
        // An address the user saved stays until they remove it.
        knownTargetIPs.subtract(Set(dropped).subtracting(Self.savedAddresses(in: defaults)))
        if let last = defaults.string(forKey: Self.lastPeerKey), hostOwners[last] == nil {
            defaults.removeObject(forKey: Self.lastPeerKey)
            if !Self.savedAddresses(in: defaults).contains(last) { knownTargetIPs.remove(last) }
        }
    }

    /// Whether `host` is an address of a device that's connected right now,
    /// by any of its addresses.
    private func belongsToConnectedDevice(_ host: String, connectedHosts: Set<String>) -> Bool {
        if connectedHosts.contains(host) { return true }
        guard let owner = hostOwners[host] else { return false }
        return delegate?.isDeviceConnected(deviceId: owner) ?? false
    }

    /// Replaces the Tailscale targets, announcing ourselves to any new ones right
    /// away so a phone that just came online doesn't wait for the next cycle.
    func setTailscaleTargets(_ ips: Set<String>) {
        queue.async {
            let connected = self.delegate?.connectedHosts() ?? []
            let added = ips.subtracting(self.tailscaleTargetIPs).filter { !self.belongsToConnectedDevice($0, connectedHosts: connected) }
            self.tailscaleTargetIPs = ips
            guard !added.isEmpty,
                  let data = try? DeviceIdentity.shared.toDeviceInfo().toUdpDiscoveryPacket().serialize() else { return }
            PairfoilLog("[UDPDiscovery] Announcing to Tailscale peers: \(added.sorted().joined(separator: ", "))")
            for ip in added {
                DiscoveryActivityLog.shared.record(.directAnnouncement)
                self.sendDatagram(data: data, toIP: ip)
            }
        }
    }

    func start(listenPort: UInt16 = UDPDiscoveryService.defaultPort) {
        guard !isRunning else { return }
        isRunning = true
        self.listenPort = listenPort

        if !setupSocket(port: listenPort) {
            queue.async { self.scheduleBindRetry() }
        }
        // Once on start, as KDE Connect desktop does. Later announcements are
        // PairfoilService's to schedule (DiscoverySchedule): it knows about
        // sleep, network changes and the user looking.
        broadcastPresence()
    }

    /// Binds again straight away if the port couldn't be bound before, as
    /// after a network change.
    func restartIfNeeded() {
        queue.async {
            guard self.isRunning, self.socketFD < 0 else { return }
            if self.setupSocket(port: self.listenPort) { self.bindRetry.reset() }
        }
    }

    /// Without a socket Pairfoil neither hears phones nor announces itself,
    /// so a failed bind (another app holding the port) is retried rather
    /// than given up on for the rest of the session. On `queue`.
    private func scheduleBindRetry() {
        bindRetry.schedule { [weak self] in
            guard let self, self.socketFD < 0 else { return }
            if self.setupSocket(port: self.listenPort) {
                self.bindRetry.reset()
            } else {
                self.scheduleBindRetry()
            }
        }
    }

    @discardableResult
    private func setupSocket(port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else {
            PairfoilLog("[UDPDiscovery] Failed to create UDP socket: \(errno)")
            return false
        }

        // Behind a socket content filter a blocking send can sleep forever, and this
        // queue also receives, so sends must never block.
        SocketAddress.setNonBlocking(fd)

        SocketAddress.set(fd, SOL_SOCKET, SO_REUSEADDR, 1)
        SocketAddress.set(fd, SOL_SOCKET, SO_REUSEPORT, 1)
        SocketAddress.set(fd, SOL_SOCKET, SO_BROADCAST, 1)

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(port).bigEndian
        addr.sin_addr.s_addr = in_addr_t(INADDR_ANY)

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if bindResult < 0 {
            let error = errno
            if error == EADDRINUSE {
                PairfoilLog("[UDPDiscovery] UDP port \(port) is in use by another app (KDE Connect itself?); phones can't find this Mac until it's free. Trying again in \(Int(bindRetry.delay)) s")
            } else {
                PairfoilLog("[UDPDiscovery] Failed to bind UDP socket on port \(port): \(String(cString: strerror(error))). Trying again in \(Int(bindRetry.delay)) s")
            }
            close(fd)
            return false
        }

        self.socketFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.readDatagram()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        self.readSource = source
        PairfoilLog("[UDPDiscovery] Listening for UDP discovery broadcasts on port \(port)")
        return true
    }

    private func readDatagram() {
        var buffer = [UInt8](repeating: 0, count: 8192)
        var senderAddr = sockaddr_in()
        var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)

        let bytesRead = withUnsafeMutablePointer(to: &senderAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                recvfrom(socketFD, &buffer, buffer.count, 0, $0, &senderLen)
            }
        }

        guard bytesRead > 0 else { return }

        let senderIP = String(cString: inet_ntoa(senderAddr.sin_addr))
        let data = Data(buffer[0..<bytesRead])

        guard let packet = try? NetworkPacket.unserialize(from: data),
              let deviceInfo = DeviceInfo.from(packet: packet) else {
            return
        }

        if deviceInfo.deviceId == DeviceIdentity.shared.deviceId {
            return
        }

        let tcpPort = deviceInfo.tcpPort ?? Int(UDPDiscoveryService.defaultPort)
        // A phone passing through that was never paired: where it is isn't
        // kept, in the log either.
        if delegate?.isDevicePaired(deviceId: deviceInfo.deviceId) ?? false {
            PairfoilLog("[UDPDiscovery] Heard \(deviceInfo.deviceName) (\(deviceInfo.deviceId)) at \(senderIP):\(tcpPort)")
            knownTargetIPs.insert(senderIP)
            noteHost(senderIP, belongsTo: deviceInfo.deviceId)
            defaults.set(senderIP, forKey: Self.lastPeerKey)
        } else {
            PairfoilLog("[UDPDiscovery] Heard a device that isn't paired (\(deviceInfo.deviceId))")
        }

        let isConnected = delegate?.isDeviceConnected(deviceId: deviceInfo.deviceId) ?? false

        // Only send direct unicast presence if the device is NOT already actively connected
        // and we haven't responded to this sender recently
        if !isConnected {
            let lastSent = lastDirectResponse[senderIP] ?? .distantPast
            if Date().timeIntervalSince(lastSent) > 30 {
                lastDirectResponse[senderIP] = Date()
                sendDirectPresence(to: senderIP)
            }
        }

        delegate?.didDiscoverDevice(host: senderIP, port: tcpPort, deviceInfo: deviceInfo)
    }

    /// Announces this Mac. `routine` is one Pairfoil makes on its own (after
    /// a wake or network change, or while a paired device is away): it skips devices that are already connected, because KDE Connect on
    /// Android answers every announcement by opening a fresh connection, which
    /// would otherwise churn a healthy one every cycle.
    func broadcastPresence(routine: Bool = false) {
        // Without an identity (the keychain refused it) there's nothing to
        // announce. The UI asks to look for phones whenever the menu opens,
        // and `shared` stops the app when there's no identity.
        guard let identity = DeviceIdentity.current else { return }
        let packet = identity.toDeviceInfo().toUdpDiscoveryPacket()
        guard let data = try? packet.serialize() else { return }

        if !hasLoggedOutboundPacket {
            hasLoggedOutboundPacket = true
            let json = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "<undecodable>"
            PairfoilLog("[UDPDiscovery] Outbound discovery packet: \(json)")
        }

        queue.async {
            self.sendBroadcastData(data, routine: routine)
        }
    }

    private var lastDirectPresenceSent: [String: Date] = [:]

    func sendDirectPresence(to host: String, throttled: Bool = true) {
        // As broadcastPresence: Connect by Address can be used with no identity.
        guard let identity = DeviceIdentity.current else { return }
        let packet = identity.toDeviceInfo().toUdpDiscoveryPacket()
        guard let data = try? packet.serialize() else { return }

        queue.async {
            let last = self.lastDirectPresenceSent[host] ?? .distantPast
            guard !throttled || Date().timeIntervalSince(last) > 10 else { return }
            self.lastDirectPresenceSent[host] = Date()
            DiscoveryActivityLog.shared.record(.directAnnouncement)
            self.sendDatagram(data: data, toIP: host)
        }
    }

    private func getBroadcastAddresses() -> [String] {
        var addresses: [String] = []
        for interface in IPv4Interface.list() where interface.isBroadcastCapable {
            if let broadcast = interface.broadcast.map(IPv4Interface.dotted), !addresses.contains(broadcast) {
                addresses.append(broadcast)
            }
        }
        return addresses.isEmpty ? ["255.255.255.255"] : addresses
    }

    private func sendBroadcastData(_ data: Data, routine: Bool = false) {
        guard socketFD >= 0 else { return }
        let connected = delegate?.connectedHosts() ?? []

        // 1. Known past & manual target IPs and tailnet phones, first in case the round is cut short.
        var targets = Array(knownTargetIPs.union(tailscaleTargetIPs))

        // 2. A broadcast reaches connected phones too, so a routine announcement
        // only broadcasts while nothing is connected.
        if !routine || connected.isEmpty {
            for ip in getBroadcastAddresses() where !targets.contains(ip) {
                targets.append(ip)
            }
        }

        if routine {
            targets.removeAll { belongsToConnectedDevice($0, connectedHosts: connected) }
        }
        guard !targets.isEmpty else { return }
        DiscoveryActivityLog.shared.record(.announceRound)

        if Set(targets) != lastLoggedBroadcastTargets {
            lastLoggedBroadcastTargets = Set(targets)
            PairfoilLog("[UDPDiscovery] Broadcasting discovery to \(targets.joined(separator: ", "))")
        }

        for ip in targets {
            guard sendDatagram(data: data, toIP: ip) else { break }
        }
    }

    private static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// Returns false when the send buffer is full, so a round can stop early.
    @discardableResult
    private func sendDatagram(data: Data, toIP ip: String) -> Bool {
        // A test run hosts the app with throwaway identities: sending would
        // show the phones on this Wi-Fi a new "Mac" each run.
        guard socketFD >= 0, !Self.isTesting else { return false }
        var targetAddr = sockaddr_in()
        targetAddr.sin_family = sa_family_t(AF_INET)
        targetAddr.sin_port = in_port_t(UDPDiscoveryService.defaultPort).bigEndian

        if inet_pton(AF_INET, ip, &targetAddr.sin_addr) <= 0 {
            return true
        }

        let (sent, err) = data.withUnsafeBytes { rawBuffer -> (Int, Int32) in
            guard let baseAddress = rawBuffer.baseAddress else { return (0, 0) }
            let sent = withUnsafePointer(to: &targetAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(self.socketFD, baseAddress, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            return (sent, errno)
        }
        guard sent < 0 else { return true }
        if err == EAGAIN || err == ENOBUFS {
            PairfoilLog("[UDPDiscovery] Send buffer full at \(ip) (errno \(err)); skipping the rest of this round")
            return false
        }
        if err != EHOSTUNREACH && err != ENETUNREACH && err != EHOSTDOWN {
            PairfoilLog("[UDPDiscovery] Failed to send discovery to \(ip): errno \(err)")
        }
        return true
    }
}
