# Pairfoil core review: Network, Security, Service, Models, App, Updates

Scope: `Pairfoil/Core/**`, `Pairfoil/App/**`, `Pairfoil/Updates/**`, plugin dispatch.
Reference: `Vendor/kdeconnect-kde/core` (pinned 2026-12-08).
Read only. Nothing built or run.

Build settings that matter here: `SWIFT_VERSION = 5.0`, `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`,
`SWIFT_APPROACHABLE_CONCURRENCY = YES`, no `SWIFT_STRICT_CONCURRENCY`, app not sandboxed, self-signed.

Severity: High / Medium / Low. Effort: S (< half day), M (1-3 days), L (a week or more).

---

## Summary table (ranked)

| # | Sev | Finding | Effort | Conf. |
|---|-----|---------|--------|-------|
| 1 | High | TrustStore: `@Published` dictionary written on connection queues, read on main without the lock (data race, off-main publishing) | S-M | High |
| 2 | High | Pre-identity DoS: unbounded incoming sockets, byte-by-byte blocking read, 5 s per byte, 64 KB, no rate limit; unpaired peers get a 32 MB buffer | S-M | High |
| 3 | High | Pairing "Verification Key" is a cert fingerprint prefix; KDE/Android show an 8-char SHA-256 key over both public keys + timestamp. User cannot compare, MITM undetectable | M | High (mismatch) / Med-High (phone shows key) |
| 4 | High | Swift 6 readiness: DeviceConnection, TCPListenerService, UDPDiscoveryService, TrustStore, plugin + delegate protocols are implicitly `@MainActor` but run on background queues | M | High |
| 5 | Med | Encrypted identity not checked against the plaintext/dialled deviceId; bookkeeping (`out_<id>`, `connectingDeviceIds`) can leak and block auto-reconnect of a paired device | S | Med-High |
| 6 | Med | Outgoing `connect()` is blocking with no timeout (SO_SNDTIMEO does not bound connect on XNU, ~75 s) | S | Med-High |
| 7 | Med | Payload transfers park a GCD thread per transfer on semaphores; bursts (notification icons, SMS attachments) risk thread explosion / starvation | M | Med |
| 8 | Med | Discovery energy: UDP rebroadcast every 45 s forever while any paired device is away (or none paired), plus unicast to every ARP neighbour; every KDE Android on the LAN reconnects each time | S | Med-High |
| 9 | Med | Always-on raw mDNS listener and a `tailscale status` process every 60 s, even when every paired device is connected | S | High |
| 10 | Med | Identity key at rest: `key.pem` plaintext next to the p12 and its passphrase file; cert notBefore not backdated; openssl spawned on main; `fatalError` path | M | High |
| 11 | Low | TCPListener `stop()` double-closes the listening fd | S | High |
| 12 | Low | UDP discovery state grows without bound; UDP reflection to spoofed sources; `hostOwners` pruning is random, not LRU | S | High |
| 13 | Low | KDE parity gaps: no pair:false on timeout, disconnect on unpair/reject, protocolVersion default 8, tcpPort range, deviceType always laptop, no cert-CN check | S each | High |
| 14 | Low | `inet_ntoa` (static buffer) used from several threads | S | High |
| 15 | Low | Plugin dispatch: linear filter per packet, all plugin work on main | S | High |
| 16 | Low | Payload edge cases: uploader "first connection wins"; unknown-size download treats an error as success | S | Med |
| 17 | Low | Packet serialisation via JSONEncoder + AnyCodable (slow, NSNumber/Bool ambiguity) | M | Med |
| 18 | Low | Updater: per-byte AsyncBytes loop; add `kSecCSStrictValidate` | S | Med |
| 19 | Low | Logging all `.public` (names, IPs, file names); debug log in `/tmp` follows symlinks | S | High |
| 20 | Low | Tests mutate real singletons (real pairing list, real identity); dead / duplicated code | S-M | High |

SecureTransport vs Network.framework is discussed separately below (no change recommended short term).

---

## 1. TrustStore data race and off-main publishing (High)

What: `pairedDevices` is `@Published` (`Pairfoil/Core/Security/TrustStore.swift:12`). It is written under `lock`
from connection queues (`DeviceConnection.swift:502` `updateLastSeen`, `:546`/`:568`/`:675` `remove`, `:702` `add`).
It is read on main without the lock: `PairfoilService+Discovery.swift:133`, `ViewModels/PairfoilAppModel.swift:188,203,221`,
`ViewModels/SettingsViewModel.swift:86`. The `@Published` setter also fires `objectWillChange` and the `$pairedDevices`
publisher on the writing thread. `PairfoilService.swift:126` subscribes without `receive(on:)`, so that sink (a
MainActor-isolated closure) runs on a connection queue.

Why: concurrent read/write of a Swift Dictionary is undefined behaviour (rare crash, corrupted reads). SwiftUI warns
"Publishing changes from background threads". Under Swift 6 the sink at `PairfoilService.swift:126` would trap.

Fix: keep the real map in a private locked var. Expose `pairedDevice(for:)`/`isTrusted`/`snapshot()` as locked,
nonisolated reads. Publish a copy to a main-actor `@Published` property via `DispatchQueue.main.async`. Remove the manual
`objectWillChange.send()` calls. Add `.receive(on: DispatchQueue.main)` at `PairfoilService.swift:126`.

Effort S-M. Confidence high.

## 2. Pre-identity denial of service (High)

What:
- `TCPListenerService.swift:80-85` accepts every connection; `PairfoilService+Connections.swift:15-23` creates a
  `DeviceConnection` for each with no cap and no per-IP rate limit.
- `DeviceConnection.swift:283-300` reads the identity line one byte per `read()` syscall, blocking, with
  `SO_RCVTIMEO` of 5 s *per read*, up to 64 KB. A peer sending one byte every 4 s holds the connection for days.
- Each such connection blocks a GCD worker thread (its serial queue targets an overcommit global queue).
- After TLS, an unpaired peer can fill `readBuffer` up to `maxPacketBytes` = 32 MB (`DeviceConnection.swift:109,393`).

KDE (`backends/lan/lanlinkprovider.cpp:45-51, 480-499, 583-620, 726`): 8 KB identity max, 1 s timer for the plaintext
identity and 1 s for the encrypted one, 500 ms per-IP and per-deviceId rate limit, max 42 unpaired links.

Why: anyone on the LAN (or tailnet) can exhaust threads and memory. GCD thread exhaustion also stalls payload
transfers and timers.

Fix:
- Read the identity with `poll()` against one overall deadline (1-2 s) into a buffer; use `recv(MSG_PEEK)` to find
  the newline and then consume exactly that many bytes (keeps the "never eat TLS bytes" property, ~2 syscalls not 2000).
- Cap identity at 8 KB, as KDE.
- Per-IP rate limit (500 ms) and a cap on pending pre-identity connections (e.g. 16) in `didAcceptConnection`.
- Cap the post-TLS buffer at ~64 KB until `pairState == .paired`, then 32 MB.
- Apply KDE's 1 s timeout for the encrypted identity after the handshake.

Effort S-M. Confidence high.

## 3. Pairing verification key does not match KDE (High)

What: `PairfoilService+Pairing.swift:81-82` shows `"Verification Key:\n" + first 23 chars of the peer cert fingerprint`.
The UI (`Views/MenuBarView.swift:363-369`, `Views/Main/DeviceDetailView.swift:332-338`) shows the full peer fingerprint.
KDE (`backends/pairinghandler.cpp:188-209`) computes the key both sides display:
`SHA256(max(spkiA, spkiB) || min(spkiA, spkiB) || decimal(timestamp))`, first 8 hex chars, upper case.
`spki*` is the DER SubjectPublicKeyInfo of each certificate; `timestamp` is the pair request's timestamp.
Pairfoil never stores the request timestamp (`DeviceConnection.swift:579, 633`).

Why: the user has nothing to compare with what the phone shows, so a LAN MITM during pairing goes unnoticed (TOFU with
no out-of-band check). The label "Verification Key" is misleading.

Fix: store `pairingTimestamp` (own when `.requested`, peer's when `.requestedByPeer`). Compute the KDE key from our
`DeviceIdentity.secCertificate` and the peer leaf cert (`SecCertificateCopyKey` + `SecKeyCopyExternalRepresentation`
gives the raw EC point; prepend the fixed P-256 SPKI header, or parse SPKI from the cert DER). Show the 8-char key in
the notification and request card. Keep the full fingerprint in device details. Add a unit test against a known
KDE vector.

Effort M. Confidence high that it differs; medium-high that Android displays the key in its pairing dialog.

## 4. Swift 6 / strict concurrency readiness (High)

What: with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, every unannotated type is `@MainActor`. These run on
background queues but are not marked `nonisolated`:
- `DeviceConnection` (`DeviceConnection.swift:104`). Only some members are `nonisolated`; the read/handshake/pairing
  methods run on `connectionQueue`.
- `TCPListenerService` (`TCPListenerService.swift:13`), `UDPDiscoveryService` (`UDPDiscoveryService.swift:16`),
  `TrustStore` (`TrustStore.swift:9`).
- `PairfoilPlugin`, `DeviceConnectionDelegate`, `UDPDiscoveryDelegate`, `TCPListenerDelegate`
  (`PluginProtocol.swift:8`, `DeviceConnection.swift:97`, `UDPDiscoveryService.swift:9`, `TCPListenerService.swift:9`).
`@unchecked Sendable` plus Swift 5 minimal checking hides this. `MDNSDiscovery`, `DeviceIdentity`, `PayloadUploader`
are correctly `nonisolated`.

Why: switching to Swift 6 mode gives many errors, and closures like `source.setEventHandler { self?.readIncomingEncrypted() }`
become `@MainActor` and trap at runtime on `connectionQueue`. Today it is a latent bug farm.

Fix: mark the network/security types `nonisolated` explicitly (as `MDNSDiscovery` already is). Make delegate protocols
`nonisolated` or `Sendable` with explicit hops. Turn on `SWIFT_STRICT_CONCURRENCY = complete` as warnings and burn down.
Longer term: one actor (or one serial executor) per connection instead of queue + `NSLock` + `nonisolated(unsafe)`.

Effort M. Confidence high.

## 5. Identity deviceId not cross-checked; reconnect bookkeeping can leak (Medium)

What: after TLS, `handlePacket` (`DeviceConnection.swift:450-455`) accepts the first encrypted identity as is. It does not
compare it to the plaintext identity (incoming, `:311`) or the dialled `targetDeviceId` (outgoing). It also ignores the
incoming `targetDeviceId`, `targetProtocolVersion`, and the cert CN. KDE aborts on all of these
(`lanlinkprovider.cpp:420-436, 531-541, 698-704`).
Consequence: if paired device A's old address now answers as paired device B (DHCP reuse), `deviceConnectionDidConnect`
removes `out_B` not `out_A` (`PairfoilService+Connections.swift:58`), and on disconnect `id` is B, so `out_A` and
`connectingDeviceIds[A]` are never cleared (`:98-105`). `didDiscoverDevice` then skips A (`PairfoilService+Discovery.swift:56`)
and `connect(to:)` returns early (`+Connections.swift:29`). A stops auto-connecting until relaunch.

Fix: abort the connection when the encrypted deviceId differs from the plaintext / dialled id, or when `targetDeviceId`
is not ours, or protocol versions differ. Store the bookkeeping key on the connection at creation and clean up by that
key.

Effort S. Confidence medium-high.

## 6. Blocking connect with no timeout (Medium)

What: `DeviceConnection.swift:231-239` sets `SO_SNDTIMEO`/`SO_RCVTIMEO` then calls blocking `connect()`. On XNU,
connect waits on `so_timeo` with no timeout, so an unreachable host blocks for the TCP connect timeout
(`net.inet.tcp.keepinit`, 75 s). The plaintext identity `write` is also not checked for partial writes beyond
`== count`.

Why: the redial schedule (`PairfoilService+Discovery.swift:152`, 0/2/5/10 s...) is effectively 75 s per attempt because
`connect(to:)` dedupes on the pending key. A thread is blocked meanwhile.

Fix: set `O_NONBLOCK` before `connect`, expect `EINPROGRESS`, `poll(POLLOUT)` with a 5 s deadline, check `SO_ERROR`.
Reuse `SocketTLS.wait`. Use `SocketTLS.writeAll`-style loop for the plaintext line.

Effort S. Confidence medium-high.

## 7. Payload transfers park threads on semaphores (Medium)

What: `PayloadDownloader.download` (`PayloadTransfer.swift:435`) and the uploader's `stream` (`:269`) run on
`DispatchQueue.global` and block on `DispatchSemaphore` (`FirstAnswer`, `:140-159`) for each state change, each send
and each 64 KB receive, for the whole transfer. `waitForPeerToClose` (`:178-187`) loops up to 5 s more.

Why: one blocked worker per transfer. A burst of notifications with icons, or SMS attachment fetches, can park dozens
of threads. GCD caps the pool; NW callbacks that would signal the semaphores need threads too, so stalls until
`ioStallTimeout` (60 s) are possible. Also wastes memory (512 KB stack each).

Fix: make transfers async (NWConnection callbacks wrapped in `withCheckedThrowingContinuation`, a `Task` per transfer),
or keep the blocking style but run on one dedicated serial `OperationQueue` with `maxConcurrentOperationCount` 3-4.
Optional: 256 KB-1 MB chunks and two sends in flight for throughput.

Effort M. Confidence medium.

## 8. Discovery storm and energy (Medium)

What: `UDPDiscoveryService.startBroadcasting` (`UDPDiscoveryService.swift:265-282`) announces every 45 s while any paired
device is not connected, and forever when nothing is paired (`pairedDeviceIds.isEmpty` short-circuits the skip at `:275`).
Each round sends to known IPs, Tailscale IPs, every broadcast address and every resolved ARP neighbour (`:420-456`).
KDE desktop announces on start and on network change only (`lanlinkprovider.cpp:169-195`), plus mDNS.

Why: KDE Connect Android opens a TCP+TLS connection to the sender of every UDP identity it gets. So every 45 s every
KDE phone on the LAN (strangers included) reconnects to this Mac: radio wakeups on their side, a SecureTransport
handshake on ours (and the per-handshake leak noted at `PayloadTransfer.swift:79-82`). Unicast to all ARP neighbours
also wakes printers/TVs.

Fix: exponential backoff for routine rounds (45 s, 90 s ... capped at 10-15 min), reset on wake / path change / user
"Look for devices". Skip ARP unicast in routine rounds. Do not run routine rounds at all when nothing is paired.
Debounce the `NWPathMonitor` handler (`PairfoilService.swift:136-139`) before `redialPairedDevices`.

Effort S. Confidence medium-high.

## 9. Always-on mDNS sniffing and Tailscale polling (Medium)

What:
- `MDNSDiscovery.startListening` (`MDNSDiscovery.swift:215-266`) joins 224.0.0.251 on every `en*` interface while at
  least one device is paired, waking on every mDNS packet on the LAN (AirPlay, Chromecast, printers: often several per
  second) to `memmem` each payload.
- `startTailscaleDiscovery` (`PairfoilService+Discovery.swift:174-187`) spawns `tailscale status --json` every 60 s
  whenever the setting is on (default on) and Tailscale is installed.

Why: steady CPU wakeups and a process spawn per minute for a menu bar app, even when every paired device is connected
and neither source has anything to add.

Fix: listen to raw mDNS only while some paired device is disconnected (feed `setPairedDeviceIds` with "paired and not
connected"). Run Tailscale refresh only while a paired device is away, on wake / path change, with backoff to 5 min.

Effort S. Confidence high.

## 10. Identity key protection and certificate parameters (Medium)

What (`DeviceIdentity.swift`):
- `key.pem` (unencrypted EC key) stays on disk next to `identity.p12` and `identity.pass` (`:40-56, 183-195`). The p12
  passphrase therefore protects nothing. All three are in Time Machine backups.
- Cert via `/usr/bin/openssl req -x509 -days 3650` (`:185-186`): notBefore = now. KDE backdates notBefore by one year
  (`sslhelper.cpp:206-209`) so a peer with a slow clock still accepts it. A KDE desktop peer verifies paired certs with
  OpenSSL (`lanlinkprovider.cpp:638-641`), which checks dates. Subject `CN=<id>, O=KDE, OU=KDE Connect`, P-256: matches KDE.
- First launch spawns 3 `openssl` processes synchronously on main (`PairfoilApp.swift:51`). `fatalError` if it fails
  (`DeviceIdentity.swift:105-107`).
- Dead: `certificatePEM` and `secCertificate` are never read outside init.

Fix: delete `key.pem` after a verified p12 export, and keep the passphrase in the login keychain as one generic password
(the app's self-signed designated requirement is stable across updates), or drop the passphrase file and document that
the p12 is protected only by file mode. Better: generate the key with `SecKeyCreateRandomKey` and build the cert
in-process (swift-certificates), backdating notBefore 1 year, no process spawns. Replace `fatalError` with a visible
error state.

Effort M. Confidence high.

## 11. TCPListener double close (Low)

What: `TCPListenerService.stop()` (`TCPListenerService.swift:46-52`) cancels the read source, whose cancel handler
closes `fd` (`:72-74`), then also calls `close(serverFD)`. The second close can hit a reused fd number (e.g. a new
DeviceConnection socket). `UDPDiscoveryService.stop` already does this correctly (`:124-127`).
`PairfoilService.stop()` has no callers today, so it is latent.

Fix: drop the explicit `close`; set `serverFD = -1` only. Effort S. Confidence high.

## 12. UDP discovery state and reflection (Low)

What (`UDPDiscoveryService.swift`): `knownTargetIPs` (`:209`), `lastDirectResponse` (`:220`), `lastDirectPresenceSent`
(`:260`) and `PairfoilService.discoveredDeviceEndpoints` never shrink. Any datagram that parses as an identity adds its
(spoofable) source IP and triggers a unicast reply to it (`:217-222`), so the Mac reflects to arbitrary addresses, once
per 30 s per address. `hostOwners` is trimmed with `Dictionary.suffix(48)` (`:78-80`), which drops random entries, not
the oldest. `UserDefaults` is written on every received datagram (`:211`). `SO_REUSEPORT` on 1716 (`:144`) lets another
local process share the port and steal unicast. Two throttles for the same thing (30 s and 10 s).

Fix: cap the sets (LRU, e.g. 64), only reply to private / link-local / tailnet sources, add KDE's per-IP 500 ms rate limit
before parsing, write `last_peer_ip` only when it changes, store `hostOwners` with timestamps.

Effort S. Confidence high.

## 13. Smaller KDE parity gaps (Low)

- Pairing timeout does not send `pair:false` to the peer (`DeviceConnection.swift:594-604`; KDE `pairinghandler.cpp:173-179`).
- Pairfoil disconnects 0.2 s after unpair / reject / decline (`:572, 664, 677`). KDE keeps the link, so the phone stays
  visible for an immediate retry.
- Missing `protocolVersion` defaults to 8 (`DeviceInfo.swift:228`); KDE defaults to 0 and rejects.
- Any tcpPort 1-65535 accepted (`DeviceInfo.swift:198, 235-239`); KDE only 1716-1764 (`lanlinkprovider.h:77-78`).
- No protocol downgrade check for trusted devices (KDE `isProtocolDowngrade`).
- deviceType is always `.laptop` (`DeviceIdentity.swift:280`); iMac / mini / Studio should be `desktop`.
- Cert CN not compared with deviceId (`lanlinkprovider.cpp:698-704`). Pinning makes this low impact for paired devices.
- Trusted-device pinning happens after the handshake rather than inside it (KDE sets the stored cert as CA). Equivalent
  in effect, since nothing but identity/pair is sent before the check.

## 14. `inet_ntoa` is not thread-safe (Low)

`UDPDiscoveryService.swift:193, 310, 348`, `TailscaleDiscovery.swift:153`. Darwin's `inet_ntoa` returns a static buffer;
`HostResolver.ipv4` runs on a detached task while the UDP queue also calls it. Use `inet_ntop` (or
`SocketAddress.describe`). Also consolidate the four `getifaddrs` walkers (`UDPDiscoveryService.swift:330, 390`,
`MDNSDiscovery.swift:312`, `ViewModels/Permissions.swift:179`). Effort S.

## 15. Plugin dispatch (Low)

`PairfoilService+Connections.swift:150-161`: every packet hops to main, then filters 19 plugins by
`supportedPacketTypes.contains` (several are computed arrays). All plugin handling, including multi-MB SMS sync
packets, runs on the main actor. Build a `[String: [PairfoilPlugin]]` table once in `init`. Let heavy plugins parse
off-main and publish results. Effort S (table), M (off-main parsing). Confidence high.

## 16. Payload edge cases (Low)

- `PayloadUploader` accepts the first connection and cancels the listener (`PayloadTransfer.swift:260-271`). A LAN host
  that connects first with the wrong cert fails the verify block and ends the transfer. Keep listening until a verified
  peer or the 30 s timeout, and/or accept only from the device's IP.
- Unknown-size download (`size == -1`) treats a receive error as end of file and returns success
  (`PayloadTransfer.swift:527-531`): a truncated file is delivered as complete. Only `isComplete && error == nil`
  should succeed. Also no disk cap for unknown size (paired peer only).
- `PayloadUploader.listen` waits up to 2 s per port synchronously (`:283-304`); make sure it is never called on main.
- `SafeFilename` (`SocketTLS.swift:164-181`) keeps bidi controls (U+202E) inside names, so `"invoice\u{202E}gpj.app"`
  can display as `invoice.ppa.jpg`-style. Strip `Cf` characters. Quarantine marking mitigates.

## 17. Packet serialisation (Low)

`NetworkPacket.serialize` (`NetworkPacket.swift:248-253`) goes through `JSONEncoder` and `AnyCodable` boxing for every
value, while `unserialize` already uses `JSONSerialization`. Received values are NSNumbers, and `case let bool as Bool`
(`:61`) matches NSNumber 0/1, so re-encoding a received body can turn `1` into `true`. `AnyCodable ==` fails for NSNumber.
Fix: store the body as `[String: Any]` (sendable wrapper) and serialise with `JSONSerialization` both ways; drop
`AnyCodable` or keep it only for Codable models. Effort M. Confidence medium.

## 18. Updater details (Low)

- `UpdateInstaller.download` iterates `AsyncBytes` one byte at a time (`UpdateInstaller.swift:146-149`): millions of
  async iterations for a 10-30 MB zip. Use `URLSession.download(for:)` and hash the file in 1 MB chunks.
- Add `kSecCSStrictValidate` (and `kSecCSRestrictSymlinks`) to `SecStaticCodeCheckValidity` (`BundleSignature.swift:25`).
  Optionally express the check as a `SecRequirement` (`identifier "..." and certificate leaf = H"..."`).
- If `NSApp.terminate` is cancelled after install, the relaunch shell loop waits forever (harmless but lingering).

## 19. Logging (Low)

`PairfoilLog` logs every message with `privacy: .public` (`PairfoilLog.swift:18`), including device names, IPs, file
names (`PayloadTransfer.swift:278, 353`) and fingerprints. These end up in sysdiagnoses. Use `.private` for names, IPs and
file names (or a second parameter). Per-datagram logs (`UDPDiscoveryService.swift:207`) are noisy. The debug file
`/tmp/pairfoil.log` is opened with `FileHandle(forWritingTo:)`, which follows a pre-planted symlink; use
`open(O_NOFOLLOW|O_CREAT, 0600)` or the user's temp dir.

## 20. Testability, dead and duplicated code (Low)

- `testTrustStoreOperations` and `testDeviceIdentity` (`PairfoilTests/PairfoilTests.swift:94-120`) use `TrustStore.shared`
  and `DeviceIdentity.shared`, i.e. the real pairing list in the app's defaults and the real identity folder. A test run
  rewrites the user's trust store. Inject a `UserDefaults(suiteName:)` and a storage directory.
- No tests for the core state machine: line framing, pairing transitions, trust checks, discovery decisions. These are
  pure enough to test once socket I/O is behind a small protocol.
- Dead: `DeviceIdentity.certificatePEM`, `DeviceIdentity.secCertificate` (only set), `PairedDevice.certificatePEM`
  (always nil, `DeviceConnection.swift:700`), `error` parameter of `notifyDisconnect` (always nil).
- Redundant lock: `DeviceConnection.lock` guards `readBuffer`, which is only touched on `connectionQueue`.
- Duplication: `kdeSSLRead`/`kdeSSLWrite` share poll logic; three hex-digest formatters; four interface walkers.
- Deadlines use `Date()` (wall clock) in `SocketTLS` and `PayloadTransfer`; a clock jump can stretch or cut them. Use
  `DispatchTime` / `ContinuousClock`.
- `DeviceConnection.targetDeviceId` is written on the connection queue (`:311`) and read on main (`+Connections.swift:98`)
  without the lock.

---

## SecureTransport vs Network.framework

KDE inverts TLS roles: the side that opened TCP is the TLS server, the side that accepted is the TLS client, and TLS
starts after a plaintext line. Network.framework fixes the role by direction (NWConnection = client, NWListener
connection = server) and has no role override or STARTTLS. So the main link cannot move to NWConnection/NWListener;
the comment at `SocketTLS.swift:8-12` is right. Payloads (uploader = TCP server + TLS server, downloader = client +
client) match NW's roles and already use it, with pinning in the verify block. Good.

SecureTransport is deprecated, has no TLS 1.3, and (per `PayloadTransfer.swift:79-82`) leaks per handshake. Short term:
keep it, but put it behind a small `TLSStream` protocol (handshake, read, write, peer cert) so it can be swapped and
faked in tests. Long term: swift-nio-ssl (BoringSSL) supports both roles and adding TLS mid-pipeline after a line decoder,
and gives TLS 1.3 and non-blocking I/O without thread-per-connection. Effort L. Reducing handshake churn (finding 8)
is the cheap win in the meantime.

Threading model today: one serial queue per connection, blocking syscalls on it (connect, identity read, handshake
polls, `writeAll` up to 15 s). Reads stall while a large write is in progress on the same queue. Android drains its
socket on its own thread, so this is not a deadlock in practice. A non-blocking design (or NIO) would remove the
blocked threads in findings 2, 6 and 7.

App Nap: nothing opts out. That is fine for battery. Consider `ProcessInfo.beginActivity(.userInitiated)` only while
the phone drives input (mousepad/presenter) or a file transfer runs (add `.idleSystemSleepDisabled` for large
transfers), so timers and sockets are not coalesced at those moments.

---

## What is good (keep)

- Trust model: a device is paired only if its ID is in the store *and* it presents the pinned SHA-256 cert
  (`DeviceConnection.swift:491-511`). Pre-trust allowlist in both directions (`:113, 472-475, 715-718`). An unverified
  connection cannot displace a verified one (`+Connections.swift:47-56`). Only a verified peer can unpair itself
  (`:554-569`). Mismatch warning to the user.
- Pairing rules match KDE: requests need a timestamp within 30 min, accepts carry none, 30 s timeout, re-pair from a
  paired device resets trust (`:523-592` vs `pairinghandler.cpp:28-84`). Accept checks the request still matches what the
  user saw (`+Pairing.swift:33-43`).
- Payload TLS: pinned in `sec_protocol_options_set_verify_block`, refused without a pin, client cert required on the
  server, host taken from the connection, never the packet (`PayloadTransfer.swift:96-125`, `+Connections.swift:192-196`).
  Incoming dir purged at launch. Payload not fetched if no plugin handles the type; notification image size capped.
- Framing: incremental newline scan with `scannedBytes`, one `removeSubrange` per read, 32 MB cap (same as KDE),
  `JSONSerialization` parse (`DeviceConnection.swift:422-446`, `NetworkPacket.swift:261-271`).
- `SocketTLS.writeAll` flushes SecureTransport's buffered bytes and tears down on partial writes. Keepalive values match
  KDE plus `TCP_RXT_CONNDROPTIME`. `SO_NOSIGPIPE` everywhere. Dual-stack listener without `SO_REUSEPORT`, mapped-IPv4
  normalised.
- PKCS#12 imported memory-only (no keychain ACL stalls). Per-install passphrase migration from the shared legacy one.
  Removal of the preloaded author device.
- TrustStore write ordering with snapshot numbers, encoding outside the defaults write, unreadable data backed up.
- `SafeFilename` + `uniqueURL` containment check; quarantine marking of received files.
- Tailscale: only online Android/iOS peers of the same user; local CLI only.
- Updater: HTTPS, ephemeral session, version in archive must equal the feed version and be newer than running
  (no downgrade), SHA-256 when provided, full nested code-signature check plus leaf-cert equality with the running app,
  atomic `replaceItemAt`, relaunch via positional args (no shell injection), translocation handled via `notWritable`.
- Logging through `os.Logger`, debug file 0600 and rotated.
