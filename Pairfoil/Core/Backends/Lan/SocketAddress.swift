//
//  SocketAddress.swift
//  Pairfoil
//
//  IPv4 and IPv6 addresses for the TCP sockets. Listeners are dual-stack,
//  as KDE Connect desktop's are, so a phone can connect over either; an
//  IPv4 peer then shows up as an IPv4-mapped IPv6 address, which is turned
//  back into plain IPv4 so it matches the address discovery saw.
//

import Darwin

nonisolated enum SocketAddress {
    static func set(_ fd: Int32, _ level: Int32, _ option: Int32, _ value: Int32) {
        var value = value
        setsockopt(fd, level, option, &value, socklen_t(MemoryLayout<Int32>.size))
    }

    static func setNonBlocking(_ fd: Int32) {
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }

    /// A socket address for an IPv4 or IPv6 literal ("192.168.1.5",
    /// "fe80::1%en0"), or nil for anything else.
    static func make(host: String, port: UInt16) -> (storage: sockaddr_storage, length: socklen_t)? {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &result) == 0, let info = result else { return nil }
        defer { freeaddrinfo(result) }
        var storage = sockaddr_storage()
        withUnsafeMutableBytes(of: &storage) { buffer in
            buffer.copyMemory(from: UnsafeRawBufferPointer(start: info.pointee.ai_addr, count: Int(info.pointee.ai_addrlen)))
        }
        return (storage, info.pointee.ai_addrlen)
    }

    /// The host and port in a socket address, with an IPv4-mapped address
    /// given as plain IPv4.
    static func describe(_ storage: sockaddr_storage) -> (host: String, port: Int) {
        var storage = storage
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        var service = [CChar](repeating: 0, count: Int(NI_MAXSERV))
        let length = socklen_t(storage.ss_len)
        let status = withUnsafePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, length, &host, socklen_t(host.count), &service, socklen_t(service.count), NI_NUMERICHOST | NI_NUMERICSERV)
            }
        }
        guard status == 0 else { return ("", 0) }
        var text = String(cString: host)
        if text.hasPrefix("::ffff:"), text.contains(".") { text.removeFirst(7) }
        return (text, Int(String(cString: service)) ?? 0)
    }

    /// A listening socket on every IPv4 and IPv6 address, or -1. No
    /// SO_REUSEPORT: it would let another local process bind the same port.
    static func listener(port: UInt16) -> Int32 {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        set(fd, SOL_SOCKET, SO_REUSEADDR, 1)
        // Accepts IPv4 too.
        set(fd, IPPROTO_IPV6, IPV6_V6ONLY, 0)
        var addr = sockaddr_in6()
        addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = port.bigEndian
        addr.sin6_addr = in6addr_any
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        guard bound == 0 else {
            // Callers read errno to tell a port in use (EADDRINUSE) from
            // other failures; close() must not change it.
            let error = errno
            close(fd)
            errno = error
            return -1
        }
        return fd
    }

    /// Accepts a connection, with the peer's address.
    static func accept(_ serverFD: Int32) -> (fd: Int32, host: String, port: Int)? {
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let fd = withUnsafeMutablePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(serverFD, $0, &length) }
        }
        guard fd >= 0 else { return nil }
        // A write after the peer has gone must fail, not raise SIGPIPE,
        // which would end Pairfoil: a phone that cancels a transfer does this.
        set(fd, SOL_SOCKET, SO_NOSIGPIPE, 1)
        let peer = describe(storage)
        return (fd, peer.host, peer.port)
    }
}

/// One IPv4 address of an interface that is up and running, as getifaddrs
/// lists them. Addresses are in host byte order.
nonisolated struct IPv4Interface {
    let name: String
    let flags: Int32
    let address: UInt32
    let mask: UInt32?
    /// The broadcast address, on an interface that has one.
    let broadcast: UInt32?

    var isBroadcastCapable: Bool { flags & IFF_BROADCAST != 0 && flags & IFF_LOOPBACK == 0 }

    static func list() -> [IPv4Interface] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        func ipv4(_ address: UnsafeMutablePointer<sockaddr>?) -> UInt32? {
            guard let address, address.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
            return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
        }
        return sequence(first: first, next: { $0.pointee.ifa_next }).compactMap { pointer in
            let entry = pointer.pointee
            let flags = Int32(entry.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, let address = ipv4(entry.ifa_addr) else { return nil }
            return IPv4Interface(name: String(cString: entry.ifa_name), flags: flags, address: address,
                                 mask: entry.ifa_netmask.map { $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) } },
                                 broadcast: ipv4(entry.ifa_dstaddr))
        }
    }

    static func dotted(_ address: UInt32) -> String {
        [24, 16, 8, 0].map { String((address >> $0) & 0xFF) }.joined(separator: ".")
    }
}
