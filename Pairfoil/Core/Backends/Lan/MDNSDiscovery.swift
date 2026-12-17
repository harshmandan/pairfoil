//
//  MDNSDiscovery.swift
//  Pairfoil
//
//  Finds phones through KDE Connect's mDNS service and advertises this Mac, for
//  networks that drop broadcasts.
//

import Foundation
import Network
import dnssd

nonisolated protocol MDNSDiscoveryDelegate: AnyObject, Sendable {
    /// A device's KDE Connect service resolved to an IPv4 address on this Mac's network.
    func didFindDevice(deviceId: String, host: String)
}

nonisolated final class MDNSDiscovery: @unchecked Sendable {
    static let serviceType = "_kdeconnect._udp"

    weak var delegate: MDNSDiscoveryDelegate?

    // Everything below is only touched on `queue`.
    private let queue = DispatchQueue(label: "com.harshmandan.pairfoil.mdns", qos: .utility)
    private var isRunning = false
    private var identity: DeviceInfo?
    private var browser: NWBrowser?
    private var wantsBrowsing = false
    private var resolving: [String: NWConnection] = [:]
    private var registration: DNSServiceRef?
    private var pathMonitor: NWPathMonitor?
    private var subnets: [(address: in_addr_t, mask: in_addr_t)] = []
    private var readvertisePending = false

    init() {}

    func start(advertising identity: DeviceInfo) {
        queue.async {
            guard !self.isRunning else { return }
            self.isRunning = true
            self.identity = identity
            self.subnets = Self.localSubnets()
            self.startMonitoringPath()
            self.advertise(identity)
        }
    }

    /// Browsing wakes this Mac for mDNS traffic on the network, so it runs
    /// only while PairfoilService is looking for a phone. Advertising, which
    /// is how phones find this Mac, isn't affected.
    func setBrowsing(_ browse: Bool) {
        queue.async {
            guard self.isRunning, browse != self.wantsBrowsing else { return }
            self.wantsBrowsing = browse
            if browse {
                self.startBrowsing()
            } else {
                self.browser?.cancel()
                self.browser = nil
                for connection in self.resolving.values { connection.cancel() }
                self.resolving = [:]
                DiscoveryActivityLog.shared.record(.browseStop)
                PairfoilLog("[mDNS] Stopped browsing")
            }
        }
    }

    func updateAdvertisement(_ identity: DeviceInfo) {
        queue.async {
            guard self.isRunning else { return }
            self.identity = identity
            self.stopAdvertising()
            self.advertise(identity)
        }
    }

    // MARK: - Browsing

    private func startBrowsing() {
        let browser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: .udp)
        browser.stateUpdateHandler = { [weak self] state in
            guard case .failed(let error) = state else { return }
            PairfoilLog("[mDNS] Browsing failed: \(error); retrying in 10 s")
            self?.queue.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, self.isRunning, self.wantsBrowsing else { return }
                self.browser?.cancel()
                self.startBrowsing()
            }
        }
        browser.browseResultsChangedHandler = { [weak self] _, changes in
            for change in changes {
                switch change {
                case .added(let result), .changed(old: _, new: let result, flags: _):
                    // KDE Connect names its service after the device id.
                    if case .service(let deviceId, _, _, _) = result.endpoint {
                        self?.resolve(result.endpoint, deviceId: deviceId)
                    }
                default:
                    break
                }
            }
        }
        browser.start(queue: queue)
        self.browser = browser
        DiscoveryActivityLog.shared.record(.browseStart)
        PairfoilLog("[mDNS] Browsing for \(Self.serviceType)")
    }

    /// A UDP connection is ready once its endpoint resolves; nothing is sent on it.
    private func resolve(_ endpoint: NWEndpoint, deviceId: String) {
        guard deviceId != identity?.deviceId, resolving[deviceId] == nil else { return }
        let parameters = NWParameters.udp
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let connection = NWConnection(to: endpoint, using: parameters)
        resolving[deviceId] = connection
        DiscoveryActivityLog.shared.record(.mdnsResolve)

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            switch state {
            case .ready:
                if case .hostPort(host: .ipv4(let address), port: _)? = connection?.currentPath?.remoteEndpoint {
                    self?.finishResolving(deviceId, host: address.rawValue.map(String.init).joined(separator: "."))
                } else {
                    self?.finishResolving(deviceId, host: nil, failure: "no IPv4 address")
                }
            case .failed(let error):
                self?.finishResolving(deviceId, host: nil, failure: "\(error)")
            case .cancelled:
                self?.finishResolving(deviceId, host: nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 5) { [weak self, weak connection] in
            guard let self, let connection, self.resolving[deviceId] === connection else { return }
            self.finishResolving(deviceId, host: nil, failure: "timed out after 5 s")
        }
    }

    private func finishResolving(_ deviceId: String, host: String?, failure: String? = nil) {
        guard let connection = resolving.removeValue(forKey: deviceId) else { return }
        connection.cancel()
        guard let host else {
            if let failure {
                PairfoilLog("[mDNS] Couldn't resolve \(deviceId): \(failure)")
            }
            return
        }
        // Only devices on a local Wi-Fi or Ethernet subnet, never over a VPN tunnel.
        var target = in_addr()
        guard inet_pton(AF_INET, host, &target) == 1,
              subnets.contains(where: { $0.address & $0.mask == target.s_addr & $0.mask }) else {
            PairfoilLog("[mDNS] Ignoring \(deviceId): not on a local network")
            return
        }
        // Not where: it may never have been paired.
        PairfoilLog("[mDNS] Found \(deviceId)")
        delegate?.didFindDevice(deviceId: deviceId, host: host)
    }

    // MARK: - Network changes

    /// Pairfoil may start before Wi-Fi is up, or a cable may be plugged in later.
    private func startMonitoringPath() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            guard let self, self.isRunning else { return }
            self.readvertiseIfNeeded()
            self.subnets = Self.localSubnets()
        }
        monitor.start(queue: queue)
        pathMonitor = monitor
    }

    /// In network byte order, as `in_addr` holds them.
    private static func localSubnets() -> [(address: in_addr_t, mask: in_addr_t)] {
        IPv4Interface.list().compactMap { interface in
            guard interface.name.hasPrefix("en"), let mask = interface.mask else { return nil }
            return (interface.address.bigEndian, mask.bigEndian)
        }
    }

    // MARK: - Advertising

    /// Mirrors KDE Connect desktop: named after our device id, TXT id/name/type/protocol.
    private func advertise(_ info: DeviceInfo) {
        guard let tcpPort = info.tcpPort, tcpPort > 0 else { return }
        let txt = Self.txtRecord([
            ("id", info.deviceId),
            ("name", info.deviceName),
            ("type", info.deviceType.rawValue),
            ("protocol", String(info.protocolVersion))
        ])

        // No automatic renaming: phones read our device id from the service name.
        var ref: DNSServiceRef?
        let context = Unmanaged.passUnretained(self).toOpaque()
        let error = txt.withUnsafeBytes { raw in
            DNSServiceRegister(&ref, DNSServiceFlags(kDNSServiceFlagsNoAutoRename), 0, info.deviceId, Self.serviceType, nil, nil,
                               UInt16(tcpPort).bigEndian, UInt16(txt.count), raw.baseAddress, Self.registerReply, context)
        }
        guard error == kDNSServiceErr_NoError, let ref else {
            advertisingFailed(error)
            return
        }
        DNSServiceSetDispatchQueue(ref, queue)
        registration = ref
        PairfoilLog("[mDNS] Advertising \(Self.serviceType) on TCP port \(tcpPort)")
    }

    private func stopAdvertising() {
        if let registration {
            DNSServiceRefDeallocate(registration)
            self.registration = nil
        }
    }

    // Called on `queue`, which the registration is scheduled on.
    private static let registerReply: DNSServiceRegisterReply = { _, _, errorCode, _, _, _, context in
        guard errorCode != kDNSServiceErr_NoError, let context else { return }
        Unmanaged<MDNSDiscovery>.fromOpaque(context).takeUnretainedValue().advertisingFailed(errorCode)
    }

    /// A name conflict usually means another device has our device id, but a second
    /// copy of Pairfoil or a Bonjour Sleep Proxy after wake can cause one too, so it's
    /// retried slowly and on network changes. One retry is pending at a time.
    private func advertisingFailed(_ error: DNSServiceErrorType) {
        stopAdvertising()
        let isConflict = error == kDNSServiceErr_NameConflict
        PairfoilLog(isConflict
            ? "[mDNS] Another device is advertising our device id; retrying in 5 min"
            : "[mDNS] Advertising failed: error \(error); retrying in 10 s")
        guard !readvertisePending else { return }
        readvertisePending = true
        queue.asyncAfter(deadline: .now() + (isConflict ? 300 : 10)) {
            self.readvertisePending = false
            self.readvertiseIfNeeded()
        }
    }

    private func readvertiseIfNeeded() {
        guard isRunning, registration == nil, let identity else { return }
        advertise(identity)
    }

    /// DNS TXT record data: each entry is one length byte, then `key=value`.
    private static func txtRecord(_ entries: [(String, String)]) -> Data {
        var data = Data()
        for (key, value) in entries {
            let entry = Data("\(key)=\(value)".utf8.prefix(255))
            data.append(UInt8(entry.count))
            data.append(entry)
        }
        return data
    }
}
