//
//  DiagnosticsReader.swift
//  Pairfoil
//
//  Reads the live facts for the diagnostics panel. Only reads: it lists
//  addresses and this process's own sockets, and asks the service what it
//  heard. It sends nothing and changes nothing.
//

import Darwin
import Foundation

enum DiagnosticsReader {
    static func snapshot(service: PairfoilService = .shared, events: DiscoveryEvents = .shared,
                         localNetworkOff: Bool = Permissions.shared.localNetwork == .off) -> DiagnosticsSnapshot {
        var tailscaleIP: String?
        if case .running(let selfIP, _) = service.tailscaleStatus { tailscaleIP = selfIP }
        return DiagnosticsSnapshot(
            addresses: interfaceAddresses(),
            listeners: .from(sockets: ownSockets(), expectedTCPPort: service.tcpListener.activePort),
            localNetworkOff: localNetworkOff,
            heard: heard(from: events.events, names: deviceNames(service: service)),
            connectedHosts: service.connectedDevices.values.filter { !$0.isDisconnected }.map(\.host),
            tailscaleIP: tailscaleIP)
    }

    /// Names for device IDs: Bonjour and failed dials know only the ID.
    private static func deviceNames(service: PairfoilService) -> [String: String] {
        var names: [String: String] = [:]
        for device in service.discoveredDevices { names[device.deviceId] = device.deviceName }
        for (id, paired) in service.trustStore.pairedDevices { names[id] = paired.deviceName }
        return names
    }

    nonisolated static func heard(from events: [DiscoveryEvent], names: [String: String]) -> [HeardDevice] {
        events.map { event in
            switch event.kind {
            case .identity(_, let name):
                HeardDevice(id: event.id, source: .announcement, name: name, host: event.host, date: event.date)
            case .bonjour(let deviceId):
                HeardDevice(id: event.id, source: .bonjour, name: names[deviceId], host: event.host, date: event.date)
            case .dialFailed(let deviceId):
                HeardDevice(id: event.id, source: .failedConnection, name: deviceId.flatMap { names[$0] },
                            host: event.host, date: event.date)
            }
        }
    }

    /// Every address on an interface that's up.
    nonisolated static func interfaceAddresses() -> [InterfaceAddress] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var result: [InterfaceAddress] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, let address = entry.pointee.ifa_addr,
                  [sa_family_t(AF_INET), sa_family_t(AF_INET6)].contains(address.pointee.sa_family) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(decoding: host.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            result.append(InterfaceAddress(interface: String(cString: entry.pointee.ifa_name), address: text))
        }
        return result
    }

    /// This process's TCP and UDP sockets, from the kernel's own list, as
    /// `lsof` reads it. The listeners don't say whether their bind worked,
    /// and asking the kernel can't be wrong about it.
    nonisolated static func ownSockets() -> [OwnSocket] {
        let pid = getpid()
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        // Room for sockets opened between the two calls.
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 32)
        let filled = fds.withUnsafeMutableBytes { buffer in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, Int32(buffer.count))
        }
        guard filled > 0 else { return [] }

        var sockets: [OwnSocket] = []
        for fd in fds.prefix(Int(filled) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size else { continue }
            let socket = info.psi
            guard socket.soi_family == AF_INET || socket.soi_family == AF_INET6 else { continue }
            switch Int(socket.soi_kind) {
            case Int(SOCKINFO_TCP):
                let tcp = socket.soi_proto.pri_tcp
                sockets.append(OwnSocket(isTCP: true, localPort: port(tcp.tcpsi_ini.insi_lport),
                                         isListening: tcp.tcpsi_state == TSI_S_LISTEN))
            case Int(SOCKINFO_IN) where socket.soi_protocol == IPPROTO_UDP:
                sockets.append(OwnSocket(isTCP: false, localPort: port(socket.soi_proto.pri_in.insi_lport),
                                         isListening: false))
            default:
                continue
            }
        }
        return sockets
    }

    /// The kernel keeps ports in network byte order.
    nonisolated private static func port(_ raw: Int32) -> UInt16 {
        UInt16(bigEndian: UInt16(truncatingIfNeeded: raw))
    }
}
