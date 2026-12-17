# Line-count review: Core, App, Updates, ViewModels, PairfoilShare

Scope: `Pairfoil/Core/**`, `Pairfoil/App/**`, `Pairfoil/Updates/**`, `Pairfoil/ViewModels/**`, `PairfoilShare/**`
(40 files). Branch `review/kde-parity` @ 4cc55bf. I only read the code. Nothing was edited or built.
Every "unused" claim was checked with grep over `Pairfoil/`, `PairfoilShare/`, `PairfoilTests/` and `PairfoilUITests/`.

Size of this area (lines that are not blank and not `//` comments):

| Area | Code lines |
|---|---|
| Core (Network, Security, Service, Models, Utils) | 3,688 |
| Updates | 748 |
| ViewModels | 955 |
| App | 227 |
| PairfoilShare | 212 |
| **Total** | **5,830** (about 32% of the 18,376 app lines) |

Risk: none = mechanical; low = small behaviour surface, easy to test; med = hot path or touches many call sites.
"Lines" means net lines removed after any helper is added.

---

## 1. Dead code (safe)

| # | Where | What | Lines | Risk | Conf. |
|---|---|---|---|---|---|
| D1 | `Core/Service/PairfoilService.swift:145-185`, `Core/Network/TCPListenerService.swift:42-54`, `Core/Network/UDPDiscoveryService.swift:117-128`, `Core/Network/MDNSDiscovery.swift:63-78` | `PairfoilService.stop()` has no callers (only `start()` is called, from `PairfoilApp.init`). The three sub-service `stop()` methods are called only from it. Removing them also removes the latent double-`close` in `TCPListenerService.stop` (2-core #11). | ~82 | low | high |
| D2 | `PairfoilService.swift:65-66`, `PairfoilService+Discovery.swift:49-51` | `announcedAt` is written and never read. | 5 | none | high |
| D3 | `PairfoilService+Connections.swift:139-145` (+ `tcpPort:` param of `UDPDiscoveryService.sendDirectPresence`) | The `else` branch for "outgoing connection with no `targetDeviceId`" can't run. Both outgoing constructors (`connect(to:)` and `requestPair`) pass a device ID, and `targetDeviceId` is only written for incoming connections (`DeviceConnection.swift:311`). The matching guard at `DeviceConnection.swift:252-256` is dead for the same reason. | ~7 (+5 if `targetDeviceId` becomes non-optional for outgoing) | low | med-high |
| D4 | `Core/Security/DeviceIdentity.swift:23,25,117-118`; `Core/Models/PairedDevice.swift:14,25,35`; `DeviceConnection.swift:700` | `DeviceIdentity.certificatePEM` and `.secCertificate` are only set. `PairedDevice.certificatePEM` is always nil. Codable ignores the stored key, so dropping the property is safe. | 8 | none | high |
| D5 | `DeviceConnection.swift:99,758-760`, `+Connections.swift:96` | The `error:` parameter of `deviceConnectionDidDisconnect` and `notifyDisconnect` is always nil and never read. Inline the 1-line wrapper. | 3 | none | high |
| D6 | `ViewModels/PairfoilAppModel.swift:44,93-96,464,474` | `PairfoilAppModel.isRunning` is written (a sink, plus mocks) and no view reads it. | 7 | none | high |
| D7 | `ViewModels/DeviceViewModel.swift:31,115,135`, `PairfoilAppModel.swift:320`, mock `:363` | `DeviceViewModel.cellularSignalStrength` is set and never read by a view. | 5 | none | high |
| D8 | `Core/Network/TailscaleDiscovery.swift:27` | `TailscalePeer.os` is never read. | 1-2 | none | high |
| D9 | Imports: `DeviceIdentity` (Network, CryptoKit), `DeviceConnection` (CryptoKit), `PairfoilService+Connections` (AppKit, Network, UserNotifications), `+Discovery` (AppKit, Network, UserNotifications), `+Pairing` (AppKit, Network), `PairfoilService.swift` (SwiftUI, UserNotifications), `SettingsViewModel` (UserNotifications, ApplicationServices), `PairfoilAppModel` (UserNotifications) | Unused imports: none of the file's symbols come from these modules. | ~16 | none | med-high (the compiler confirms) |
| D10 | `UDPDiscoveryService.swift:233` | The `tcpPort:` parameter of `broadcastPresence` is never passed. | 0 (simpler signature) | none | high |

Used only by tests. Remove these with their tests, or keep them; not counted as safe:
`Quarantine.isSet` (`Updates/UpdateInstaller.swift:229-234`, 6 lines) and `UpdateController.setPreviewState` (`UpdateController.swift:206-211`, 6 lines).

Checked and in use (not dead): every `PacketType` constant, all `NetworkPacket` getters (`has`, `stringArray`, `object`, `objectArray`, `int64`, `double`, `payloadPort`), `FingerprintFormat`, `String.firstLine` and `joinedLines`, `SafeFilename`, `HostResolver`, `isTailscaleAddress`, `PayloadUploader.Offer.size`, every `DeviceViewModel` action method, and `mockEmpty`/`mockPairRequest` (previews and tests).

**Dead code subtotal: ~134 lines.**

---

## 2. Duplication and over-engineering (safe or low risk)

| # | Where | What | Lines | Risk | Conf. |
|---|---|---|---|---|---|
| O1 | `Core/Models/NetworkPacket.swift:136-190` | `int`, `int64` and `double` each try `Int`, `Int64`, `NSNumber` (and `Float`) in turn. On Darwin, any number boxed in `Any` casts to `NSNumber`, so each needs only an `NSNumber` branch and a `String` branch. | ~25 | low | high |
| O2 | `Core/Network/DeviceConnection.swift:120-171` (+ `DeviceIdentity.swift:17-34`, `PayloadTransfer.swift:87-92`) | Six hand-written `nonisolated(unsafe) _x` backing fields, each with a 4-line `get`/`set` through `stateLock`. One small `@Locked` property wrapper (or `Mutex`/`OSAllocatedUnfairLock`, since the target is macOS 15) makes each one a single line. No caller needs more than one field updated atomically, so per-field locking keeps the current behaviour. | ~25 net | low-med | med |
| O3 | `DeviceConnection.swift:167,385-392,424-436` | `lock` guards `readBuffer` and `scannedBytes`, which are only touched on `connectionQueue` (2-core #20). | ~5 | low | high |
| O4 | `DeviceConnection.swift` (12 `didUpdatePairState` calls, 3 copies of `asyncAfter(0.2) { disconnect() }`) | Add `setPairState(_:)`, which sets the state and notifies, and `disconnectSoon()`. | ~14 | low | high |
| O5 | `DeviceConnection.swift:148,168-171,188-189,404-414` | `isDisconnected` only forwards `isClosed`, so keep one. `init(socketFD:)` sets `SO_NOSIGPIPE` again, after `SocketAddress.accept` already set it. `readIncomingEncrypted` has two branches that both log and disconnect. | ~11 | low | high |
| O6 | `Core/Security/TrustStore.swift:92-141` | `add`, `remove`, `updateLastSeen` and `updateSetting` repeat the same steps: lock, mutate, encode, unlock, write, then `main.async objectWillChange.send()`. One `mutate(_:)` helper covers all four. | ~20 | low | high |
| O7 | `PairfoilService.swift:80-84`, `+Connections.swift:61-65,107-111`, `+Pairing.swift:56-60`, `+Discovery.swift:15-32` | `activeDeviceIds` and `activeHosts` are always written together with `activeConnections`, and both can be derived from it (`host` is a `let`). Keep only `activeConnections`. | ~10 | low | high |
| O8 | `UDPDiscoveryService.swift:330-359,389-417`, `MDNSDiscovery.swift:312-329`, `ViewModels/Permissions.swift:176-197` | Four separate `getifaddrs` walkers (2-core #14). One `IPv4Interfaces.list()` can return (name, address, mask, broadcast, flags), and each caller filters the result. | ~40 | low | high |
| O9 | `UDPDiscoveryService.swift:139-158`, `MDNSDiscovery.swift:221-234`, `SocketAddress.swift:53-57`, `DeviceConnection.swift:188-189,227-233,283-284,321-322` | Socket boilerplate repeats: `var x: Int32 = 1; setsockopt(...)` pairs, `fcntl O_NONBLOCK` (3 times), and `sockaddr_in` bind (2 times). Generalise the `set(level, option, value)` helper that already exists inside `detectDeadPeerQuickly`. | ~15 | low | high |
| O10 | `PairfoilService+Discovery.swift:97-106,118-124,151-160` | Three copies of the `for second in [...] { sleep(second - elapsed) ... }` schedule loop. Add `runSchedule(_:body:)`. | ~6 | low | high |
| O11 | `Core/Models/DeviceInfo.swift` | `DeviceType.from(string:)` is an if-chain (16-30): replace with `DeviceType(rawValue: lower) ?? (lower == "smartphone" ? .phone : .unknown)`, which gives the same results, ~11 lines. The three identity-packet builders (159-196) repeat the same 4 keys: add a shared `baseBody`, ~8 lines. The explicit memberwise `init` (54-70) can become property defaults, ~16 lines. `DeviceIdentity.toDeviceInfo` (`DeviceIdentity.swift:276-286`) passes default values explicitly, ~4 lines. | ~39 | none | high |
| O12 | `Core/Models/PairedDevice.swift:20-40` | The hand-written init matches the synthesized memberwise init plus defaults. Both callers use declaration order. | ~18 | none | high |
| O13 | `PairfoilAppModel.swift:20-25` | `PairRequestViewModel.init` is the same as the memberwise init, and both callers pass every argument. | 7 | none | high |
| O14 | `DeviceViewModel.swift:106-147` | A 19-parameter init exists only for the DEBUG mocks. Put defaults on the properties, keep `init(id:name:deviceType:status:)`, and have the mocks set properties. The mocks don't get longer. | ~33 | none | high |
| O15 | `TCPListenerService.swift:9-11,17`, `MDNSDiscovery.swift:14-19,26` | Single-implementation delegate protocols with 1-2 methods each, implemented only by `PairfoilService`. A closure (`onAccept`, `onFound`, `onHeard`) does the same job. Keep `DeviceConnectionDelegate` and `UDPDiscoveryDelegate`: they are bigger, and useful for tests. | ~8 | low | high |
| O16 | `Updates/ReleaseFeed.swift:91-104` + `UpdateInstaller.swift:110-114` | The ephemeral `URLSession` plus `User-Agent` setup is written twice: about 4 lines. Also in this row: the "Later" button is duplicated in both branches of `UpdateWindowView.swift:60-70` (3 lines). `PayloadTransfer.swift:337-342/518-525` has the whole-percent progress throttle twice (~5 lines). `PeerCheck`'s `NSLock` can become `Mutex<Bool>` (~3 lines). | ~15 | none-low | high |
| O17 | `ViewModels/SettingsViewModel.swift:95-112` | `setLaunchAtLogin` has nested ifs and sets `launchAtLogin` twice (once in `do`, once in `catch`). It folds to ~9 lines. | ~8 | none | high |
| O18 | `PairfoilShare/ShareViewController.swift:107-129` | `loadURL` ignores its `type:` parameter. `loadURL` and `loadText` can be one generic `loadObject(ofClass:)` wrapper. | ~6 | low | high |
| O19 | `MDNSDiscovery.swift:394-403` | A hand-written TXT encoder. `NWTXTRecord([...]).data` does the same (entry order may differ, which doesn't matter). | ~7 | low | med |

**Duplication / over-engineering subtotal: ~312 lines.**

## 3. Comments that only restate the code

These are not "why" comments. Examples: `// Create UDP discovery packet`, `// Parse from packet` (`DeviceInfo.swift:158,172,185,216`), most capability-list comments such as `// Ring request.` and `// Lock state reports.` (`DeviceInfo.swift:81-153`, about 12), `// Send initial plaintext connection packet`, `// Handle pairing packet`, `// Send full encrypted identity packet`, `// EOF: peer closed socket` (`DeviceConnection.swift`, about 6), `// Start background discovery and network services` and its 4 siblings (`PairfoilApp.swift:50-58`), `// Body getters` and `// Packet serialization` (`NetworkPacket.swift`), `// Ignore our own broadcast` and `// MARK: - UDP Discovery Delegate`/`TCP Listener Delegate`, and file-header taglines like "Native macOS SwiftUI @Observable view model…".
**About 36 lines.** Risk none.

Optional, a matter of style: the Xcode template header (`//`, `//  File.swift`, `//  Pairfoil`, `//`) in all 40 files is **160 lines**. Files that have a real description keep it.

---

## 4. Riskier cuts (behaviour-preserving in intent, but on a hot path or touching many files)

| # | Where | What | Lines | Risk | Conf. |
|---|---|---|---|---|---|
| R1 | `NetworkPacket.swift:8-112,248-253` | Replace `AnyCodable` with a `[String: Any]` body (in an `@unchecked Sendable` wrapper) and `JSONSerialization` in both directions. `unserialize` already uses `JSONSerialization`. This removes the 74-line `AnyCodable`, the unwrap-on-init code and the `unwrappedValue` loop. It also fixes the NSNumber-to-Bool re-encoding issue (2-core #17). Costs: about 40 `AnyCodable(x)` wrappers in Features have to be unwrapped (character-level edits, not lines), `KDEParityTests.swift:279` decodes with `JSONDecoder`, `payloadSize: nil` must still be left out, and `Double` formatting may differ. | ~80 (core) | med | med-high |
| R2 | `DeviceConnection.swift:11-95` | `kdeSSLRead` and `kdeSSLWrite` are about 85 lines of nearly identical loops that differ only in `read`/`write`, POLLIN/POLLOUT and EOF/ECONNRESET mapping. One parameterised function can replace both. This is the TLS I/O path for every packet. | ~25 | med | med |
| R3 | `DeviceViewModel.swift:80-104,191-327`, `PairfoilAppModel.swift:230-304` | 24 `on*` closure properties, 24 forwarding methods, and a 75-line `wireConnectedActions`, all to route about 24 actions to `PairfoilService` by device ID. A small `DeviceActions` object (or direct `PairfoilService.shared` calls keyed by `id`, with no-ops in mock mode) removes the closure layer. It touches previews and mock mode, and `markThreadRead` has a preview fallback. | ~60 | med | med |

**Risky subtotal: ~165 lines** (+12 if the test-only helpers are removed with their tests).

---

## 5. Optional: remove a feature (not counted above)

| Feature | Where | Saves |
|---|---|---|
| Tether to Pairfoil migration | `App/TetherMigration.swift` + call in `PairfoilApp.swift:19` | ~65 |
| Legacy identity/trust migrations (KDEConnect folder, `kdeconnect_*` keys, legacy p12 passphrases and re-wrap, preloaded-device purge, legacy trust key) | `DeviceIdentity.swift:36-38,66-80,124-154`; `TrustStore.swift:21-29` | ~45 |
| GitHub API fallback for update checks (keep only `latest.json`) | `ReleaseFeed.swift:59-70,85-89,122-183` | ~60 |
| Raw mDNS traffic watcher (fast reconnect of a rejoining phone) | `MDNSDiscovery.swift:189-310` + `didHear`/`heardAt` plumbing | ~125 |
| Subnet sweep ("Look for Devices" on content-filtered networks) | `UDPDiscoveryService.swift:361-417` | ~55 |
| ARP-neighbour unicast announcements | `UDPDiscoveryService.swift:284-328,435-438` | ~45 |
| Debug log file `/tmp/pairfoil.log` (DEBUG builds only) | `PairfoilLog.swift:19-67` | ~45 |
| Demo-data mode and mocks (DEBUG only, not shipped) | ViewModels mocks, `PairfoilApp.swift:20-40`, `Permissions.swift:40-47` | ~150 |

---

## Totals

| Category | Lines |
|---|---|
| Dead code (safe) | ~134 |
| Duplication / over-engineering (safe or low risk) | ~312 |
| Restating comments | ~36 |
| **Safe total** | **~480 (about 8% of 5,830)** |
| Template file headers (optional style) | +160 |
| **Riskier cuts** | **~165 (+12 test-only)** |
| Safe + risky | ~645 (about 11%) |
| Optional feature removals (not behaviour-preserving) | ~440 shipped + ~195 DEBUG-only |

## Verdict

This area is not bloated for what it does. Core is about 3.7k lines. KDE's equivalent is the `lanlink` backend, the pairing handler and core, about 5.7k lines of C++ without the vendored 1.2k-line `mdns.h`. KDE gets TLS, JSON, sockets and mDNS from Qt. Pairfoil does the same with raw BSD sockets, SecureTransport, Network.framework payloads, `dnssd`, a Tailscale bridge and its own updater, and its files are small and well commented. The extra lines are mostly boilerplate, not speculative abstraction. The biggest sources:
- hand-written lock accessors (`DeviceConnection` state, `TrustStore` mutators)
- `AnyCodable` next to `JSONSerialization`
- four copies of the `getifaddrs` walker and repeated `setsockopt` calls
- explicit memberwise inits
- one dead lifecycle chain (`PairfoilService.stop` and its sub-`stop()`s)
- a closure-injection layer between `DeviceViewModel` and the service

About 480 lines (8%) can go with no behaviour change, and ~650 (11%) with the medium-risk refactors. Beyond that, the big wins are feature decisions: legacy migrations, the GitHub API fallback, and the extra discovery paths (raw mDNS, sweep, ARP). Those are product choices, not cleanup.
