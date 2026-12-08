//
//  SocketTLS.swift
//  Pairfoil
//
//  Shared helpers for the SecureTransport-over-BSD-socket stack used by both the
//  packet connection and payload transfers.
//
//  KDE Connect upgrades an already-open TCP stream to TLS after a plaintext
//  identity line, which Network.framework cannot express, so the raw socket and
//  SecureTransport stay. What these helpers change is how we wait: instead of
//  sleeping in a loop and hoping the socket is ready, we block in poll() until
//  the kernel says it is, bounded by an explicit deadline.
//

import Foundation
import Security
import Darwin
import CryptoKit

nonisolated enum SocketTLS {
    /// Longest single poll() while re-driving a handshake.
    ///
    /// SecureTransport does not say whether a would-block handshake step is
    /// waiting to read or to write. Reads are by far the common case, so we wait
    /// for readability but cap each wait so a pending write is retried promptly.
    private static let handshakeStepWait: TimeInterval = 0.05

    /// Blocks until `fd` reports any of `events` or `deadline` passes.
    ///
    /// - Returns: `true` if the socket became ready, `false` on timeout or error.
    @discardableResult
    static func wait(fd: Int32, for events: Int32, until deadline: Date) -> Bool {
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return false }

            var pfd = pollfd(fd: fd, events: Int16(events), revents: 0)
            let result = Darwin.poll(&pfd, 1, Int32(min(remaining, 3600) * 1000))
            if result > 0 { return true }
            if result == 0 { return false }
            if errno == EINTR { continue }
            return false
        }
    }

    enum LineError: Error, Equatable {
        case timedOut, tooLong, closed
    }

    /// Reads one newline-terminated line from a non-blocking socket, without
    /// the newline, and nothing after it: the bytes that follow are the TLS
    /// handshake, which SecureTransport must read itself.
    ///
    /// The whole line has to arrive by `deadline`, so a peer that trickles
    /// bytes can't hold the connection open. Each wait peeks at what has
    /// arrived and consumes only up to the newline; bytes before it are
    /// consumed as they come, so poll() doesn't keep reporting them.
    static func readLine(fd: Int32, maxBytes: Int, deadline: Date) -> Result<Data, LineError> {
        var line = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            guard wait(fd: fd, for: POLLIN, until: deadline) else { return .failure(.timedOut) }
            // One byte past the limit is enough to know the line is too long.
            let room = min(chunk.count, maxBytes + 1 - line.count)
            let peeked = recv(fd, &chunk, room, MSG_PEEK)
            if peeked == 0 { return .failure(.closed) }
            if peeked < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                return .failure(.closed)
            }
            let newline = chunk[0..<peeked].firstIndex(of: UInt8(ascii: "\n"))
            // Take the bytes up to and including the newline, or all of them.
            let take = newline.map { $0 + 1 } ?? peeked
            var taken = 0
            while taken < take {
                let n = chunk.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + taken, take - taken, 0) }
                if n > 0 { taken += n; continue }
                if n < 0, errno == EINTR { continue }
                return .failure(.closed)
            }
            line.append(contentsOf: chunk[0..<(newline ?? take)])
            if line.count > maxBytes { return .failure(.tooLong) }
            if newline != nil { return .success(line) }
        }
    }

    /// Connects a socket within `timeout` instead of the kernel's 75 s, so
    /// an address that no longer answers doesn't hold up the redial schedule
    /// or a thread. Leaves the socket non-blocking. Returns 0 or an errno.
    static func connect(_ fd: Int32, to address: sockaddr_storage, length: socklen_t, deadline: Date) -> Int32 {
        SocketAddress.setNonBlocking(fd)
        var address = address
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, length) }
        }
        if result == 0 { return 0 }
        guard errno == EINPROGRESS || errno == EINTR else { return errno }
        guard wait(fd: fd, for: POLLOUT, until: deadline) else { return ETIMEDOUT }
        var error: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0 else { return errno }
        return error
    }

    /// Writes all of `data` to a non-blocking socket before `deadline`.
    static func writeAll(fd: Int32, _ data: Data, deadline: Date) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var written = 0
            while written < data.count {
                let n = Darwin.write(fd, base + written, data.count - written)
                if n > 0 { written += n; continue }
                if n < 0, errno == EINTR { continue }
                if n < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                    guard wait(fd: fd, for: POLLOUT, until: deadline) else { return false }
                    continue
                }
                return false
            }
            return true
        }
    }

    /// Drives `SSLHandshake` to completion, sleeping in poll() between steps.
    ///
    /// Peer authentication is deliberately left to the caller: KDE Connect peers
    /// use self-signed certificates that are pinned by fingerprint after the
    /// handshake, so `errSSLPeerAuthCompleted` / `errSSLClientCertRequested` are
    /// simply stepped past here.
    static func handshake(_ ctx: SSLContext, fd: Int32, deadline: Date) -> OSStatus {
        var status: OSStatus = errSSLWouldBlock
        while status == errSSLWouldBlock
            || status == errSSLPeerAuthCompleted
            || status == errSSLClientCertRequested {
            guard Date() < deadline else { return errSSLWouldBlock }

            status = SSLHandshake(ctx)
            if status == errSSLWouldBlock {
                let stepDeadline = min(deadline, Date().addingTimeInterval(handshakeStepWait))
                wait(fd: fd, for: POLLIN, until: stepDeadline)
            }
        }
        return status
    }

    /// Writes the whole buffer to the socket or fails; never returns having
    /// written part of it.
    ///
    /// A short write on a framed stream corrupts every packet after it, so a
    /// non-`noErr` result means the connection must be torn down.
    ///
    /// When the socket buffer fills, SecureTransport accepts the rest of the
    /// data into its own buffer and returns `errSSLWouldBlock` with the full
    /// byte count. Those bytes have not reached the socket yet, so keep calling
    /// `SSLWrite` with no new data until it reports `noErr`. Closing before that
    /// silently drops them (a file arrived cut off at the 128 KB socket buffer).
    static func writeAll(_ ctx: SSLContext, fd: Int32, _ data: Data, deadline: Date) -> OSStatus {
        var status: OSStatus = noErr
        data.withUnsafeBytes { raw in
            guard var ptr = raw.baseAddress else { return }
            var remaining = data.count
            while remaining > 0 {
                var written = 0
                status = SSLWrite(ctx, ptr, remaining, &written)
                if written > 0 {
                    remaining -= written
                    ptr = ptr.advanced(by: written)
                }
                if status == errSSLWouldBlock {
                    guard wait(fd: fd, for: POLLOUT, until: deadline) else { return }
                    continue
                }
                if status != noErr { return }
            }
        }
        guard status == noErr || status == errSSLWouldBlock else { return status }

        // Flush whatever SecureTransport is still holding.
        while status == errSSLWouldBlock {
            guard wait(fd: fd, for: POLLOUT, until: deadline) else { return errSSLWouldBlock }
            var written = 0
            status = SSLWrite(ctx, nil, 0, &written)
        }
        return status
    }

    /// Notices within about a minute that a phone has vanished without
    /// closing the connection (Wi-Fi turned off, out of range), so it stops
    /// showing as connected. macOS's defaults take minutes: a probe every 75 s,
    /// 8 times. Probes are only sent while nothing else is flowing, and the
    /// phone's kernel answers them without waking KDE Connect.
    ///
    /// It can't be much shorter. A phone with its screen off parks its Wi-Fi
    /// radio between beacons and can take several seconds to answer anything
    /// (9 s measured on a Pixel 9), so a tighter window drops a phone that is
    /// only asleep, and the notifications that arrive before it reconnects.
    static func detectDeadPeerQuickly(_ fd: Int32) {
        func set(_ level: Int32, _ option: Int32, _ value: Int32) { SocketAddress.set(fd, level, option, value) }
        set(SOL_SOCKET, SO_KEEPALIVE, 1)
        // KDE Connect desktop's values. Each probe wakes the phone's radio,
        // so a probe every 10 s of quiet cost its battery. A phone that left
        // is noticed within a minute; the Mac's own network changes and wakes
        // are handled at once by redialling.
        set(IPPROTO_TCP, TCP_KEEPALIVE, 30)  // idle seconds before the first probe
        set(IPPROTO_TCP, TCP_KEEPINTVL, 10)  // seconds between probes
        set(IPPROTO_TCP, TCP_KEEPCNT, 3)     // unanswered probes before giving up
        // Keepalive is suspended while sent data is unacknowledged; without this,
        // retransmitting to a vanished phone would keep the connection for minutes.
        set(IPPROTO_TCP, TCP_RXT_CONNDROPTIME, 60)
    }

    /// The peer's leaf certificate, once the handshake has finished.
    static func peerCertificate(_ ctx: SSLContext) -> SecCertificate? {
        var trust: SecTrust?
        guard SSLCopyPeerTrust(ctx, &trust) == noErr, let trust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] else { return nil }
        return chain.first
    }

    /// SHA-256 fingerprint of the peer's leaf certificate, lowercase hex with colons.
    static func peerFingerprint(_ ctx: SSLContext) -> String? {
        peerCertificate(ctx).map(fingerprint(of:))
    }

    static func fingerprint(of certificate: SecCertificate) -> String {
        let digest = SHA256.hash(data: SecCertificateCopyData(certificate) as Data)
        return digest.map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    /// Fingerprints are compared case-insensitively: older builds stored them in
    /// mixed case. An empty stored value never matches.
    static func fingerprintsMatch(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs, !lhs.isEmpty, !rhs.isEmpty else { return false }
        return lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }
}

// MARK: - Untrusted file names

nonisolated enum SafeFilename {
    /// The longest name `sanitize` returns, in UTF-8 bytes. APFS allows 255;
    /// the rest leaves room for the " (12)" `uniqueURL` may add, and for the
    /// "._" macOS puts in front of a name when it copies one to a drive that
    /// keeps metadata in separate files.
    static let maxNameBytes = 200
    /// An extension longer than this isn't kept whole when a name is cut.
    private static let maxExtensionBytes = 20

    /// Characters that reorder how text is drawn. In a file name they make it
    /// show something other than what it is: "invoice<U+202E>fdp.app" reads
    /// as "invoice" + "ppa.pdf". No real name needs them.
    static let bidiControls = Set(
        "\u{061C}\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}".unicodeScalars
    )

    /// Reduces a peer-supplied name to a single path component that cannot
    /// escape the directory it is joined to.
    static func sanitize(_ raw: String?, fallback: String = "ReceivedFile") -> String {
        let candidate = (raw ?? "")
            .components(separatedBy: CharacterSet(charactersIn: "/\\:\0"))
            .last { !$0.isEmpty } ?? ""

        // Bidi controls and control characters (tab, newline, bell...) go
        // wherever they are, not only at the ends, before the checks below
        // look at the name. Other invisible format characters stay: emoji
        // such as 👩‍👩‍👧 are joined by them, and Persian names use them too.
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: candidate.unicodeScalars.filter {
            !bidiControls.contains($0) && $0.properties.generalCategory != .control
        })
        var name = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        // A leading dot would hide the file; "." and ".." would point elsewhere.
        while name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty { return fallback }
        return shortened(name, toBytes: maxNameBytes)
    }

    /// `name` cut to at most `limit` UTF-8 bytes, keeping its extension when
    /// that's short. Counted in bytes because that's what the file system
    /// limits: 150 characters of Chinese are 450 bytes, of emoji about 600.
    /// Cut between whole characters, so no emoji or accent is split.
    static func shortened(_ name: String, toBytes limit: Int) -> String {
        guard name.utf8.count > limit else { return name }
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, ext.utf8.count <= maxExtensionBytes else { return prefix(of: name, bytes: limit) }
        let base = (name as NSString).deletingPathExtension
        return prefix(of: base, bytes: limit - ext.utf8.count - 1) + "." + ext
    }

    /// The longest run of whole characters from the start of `text` that fits in `bytes`.
    private static func prefix(of text: String, bytes: Int) -> String {
        var used = 0
        var end = text.startIndex
        for character in text {
            used += character.utf8.count
            guard used <= bytes else { break }
            end = text.index(after: end)
        }
        return String(text[..<end])
    }

    /// The name itself for 0, else the name with " (counter)" before its extension.
    private static func numbered(_ clean: String, _ counter: Int) -> String {
        guard counter > 0 else { return clean }
        let base = (clean as NSString).deletingPathExtension
        let ext = (clean as NSString).pathExtension
        return ext.isEmpty ? "\(base) (\(counter))" : "\(base) (\(counter)).\(ext)"
    }

    /// Joins `filename` (sanitised) to `directory`, appending " (n)" until unused.
    /// Only a guess: something else can take the name before the caller uses
    /// it. To put a file there, use `moveToUniqueURL`, which can't lose that race.
    static func uniqueURL(in directory: URL, for filename: String) -> URL {
        let clean = sanitize(filename)
        var target = directory.appendingPathComponent(clean, isDirectory: false)
        var counter = 1
        while FileManager.default.fileExists(atPath: target.path) {
            target = directory.appendingPathComponent(numbered(clean, counter), isDirectory: false)
            counter += 1
        }

        // Belt and braces: the resolved path must still live in `directory`.
        let parent = target.deletingLastPathComponent().standardizedFileURL.path
        guard parent == directory.standardizedFileURL.path else {
            return directory.appendingPathComponent(UUID().uuidString, isDirectory: false)
        }
        return target
    }

    /// Moves `source` into `directory` as `filename` (sanitised), or as
    /// "name (n)" if that's taken, and returns where it went. The move itself
    /// claims the name (a rename with RENAME_EXCL fails if the name exists),
    /// so two files of the same name arriving together each get their own;
    /// checking first and moving after let the second move fail.
    static func moveToUniqueURL(_ source: URL, in directory: URL, for filename: String) throws -> URL {
        let clean = sanitize(filename)
        let folder = directory.standardizedFileURL.path
        for counter in 0..<10_000 {
            let target = directory.appendingPathComponent(numbered(clean, counter), isDirectory: false)
            guard target.deletingLastPathComponent().standardizedFileURL.path == folder else { break }
            if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            let error = errno
            switch error {
            case EEXIST:
                continue
            case EXDEV:
                // Another volume: copy across. moveItem refuses an existing
                // name too, so the loop still goes on to the next one.
                do {
                    try FileManager.default.moveItem(at: source, to: target)
                    return target
                } catch CocoaError.fileWriteFileExists {
                    continue
                }
            default:
                throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
            }
        }
        // Every numbered name is taken: a random one can't be.
        let target = directory.appendingPathComponent(UUID().uuidString + "-" + clean, isDirectory: false)
        try FileManager.default.moveItem(at: source, to: target)
        return target
    }
}
