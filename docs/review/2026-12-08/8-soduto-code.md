# Code quality and architecture: Pairfoil vs Soduto

Scope: Pairfoil at `/Users/harsh/Developer/pairfoil` (branch `review/kde-parity`, commit deef926), against Soduto (sannidhyaroy fork, v4.0.0, commit 974ce9c). In this report `S/` means the Soduto checkout at `/private/tmp/claude-501/s/857386860120/scratchpad/ext/soduto/`. All paths without `S/` are in Pairfoil. I only read the code. Nothing was built or run. Counts come from grep, so they are approximate.

## Size at a glance

| | Pairfoil | Soduto |
|---|---|---|
| Swift lines (app, extensions and tests) | ~26.5k in 116 app files and 20 test files | ~42.5k in 140 files |
| Obj-C / C | none of its own (one prebuilt binary, `Vendor/MediaRemoteAdapter.framework`) | ~8.4k lines (SimplePing, IO.m, launcher, and a MYUtilities tree that is not compiled) |
| SPM dependencies | **0** | 14 (SwiftNIO, NIOSSL, NIOSSH via Citadel, swift-certificates, swift-crypto, BigInt, Sparkle, mediaremote-adapter, and others) (`S/Soduto.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`) |
| UI | SwiftUI first (30 files import SwiftUI), AppKit used where needed | Mixed: 14 window controllers, 2 storyboards and 7 XIBs, plus 34 SwiftUI files hosted in AppKit |
| Swift files over 800 lines | 1 (`PhoneNFSServer.swift`, 1011) | 11 (largest: `MediaPlayerService.swift` 1836, `NotificationsService.swift` 1718, `TransferProgressHUD.swift` 1570, `Connection.swift` 1217) |
| Deployment target | macOS 15 | macOS 14 |
| Tests | ~120 `@Test` (Swift Testing) and 2 UI tests | 2 XCTest methods (`S/SodutoTests/SodutoTests.swift:55,79`) |
| CI | none (no `.github/`) | none (no `.github/`) |

## 1. Architecture and layering

**Plugins.**
- Pairfoil: one small protocol, `PairfoilPlugin` (`Pairfoil/Core/Service/PluginProtocol.swift:8`). It declares the packet types it handles, connect and disconnect hooks, and payload hooks.
  - Plugins are listed by hand in `PairfoilService.init` (`Pairfoil/Core/Service/PairfoilService.swift:89`).
  - Dispatch fans out by packet type: every plugin that claims the type gets the packet (`PairfoilService+Connections.swift:150-160`).
  - Payloads are fetched only if some plugin wants the packet (`:156-159`). That is a nice touch.
  - The comment at `PluginProtocol.swift:20-24` records a real bug: extension-only methods were statically dispatched. Good institutional memory.
- Soduto: a `Service` protocol (`S/Soduto/Core/Service.swift`) with incoming and outgoing capabilities, `setup`/`cleanup`/`forgetData`, and `actions(for:)` that build menus.
  - It adds a layer of protocols, `ServiceBase`, `IncomingService`, `OutgoingService` and `BidirectionalService`, that give each service per-direction enable flags for free (`Service.swift`, the "Service Toggle Protocol Hierarchy" section).
  - Services are registered in `AppDelegate` (`S/Soduto/AppDelegate.swift:57+`).
  - Dispatch is a first-handler-wins chain (`S/Soduto/Core/Device.swift:525-532`). It depends on registration order, so it is more fragile than Pairfoil's fan-out.
- Verdict: both are reasonable. Soduto's capability and direction model is richer and more declarative. Pairfoil's fan-out is simpler and safer.

**Device and connection model.**
- Pairfoil has one `DeviceConnection` per socket, with a serial queue each (`DeviceConnection.swift:104,159`). A `@MainActor` singleton, `PairfoilService`, owns the state. It is split across `+Connections`, `+Discovery` and `+Pairing` extensions.
  - When a device reconnects, `onConnectionReplaced` hands its state to the new connection (`PluginProtocol.swift:14-18`).
  - The service also keeps three `nonisolated(unsafe)` dictionaries guarded by an `NSLock` (`PairfoilService.swift:76-82`). This works, but it is a weak spot for Swift 6.
- Soduto has a `Device` that can hold several `Connection`s (`S/Soduto/Core/Device.swift:192`), with a pending-packet queue.
  - Packets that were not sent are reclaimed from a closed connection and re-sent on another one (`Device.swift:535-560`).
  - `DeviceManager`, `ConnectionProvider` (856 lines) and the `MDNS*` files keep discovery apart from transport.
  - Small quirk: reclaimed packets are appended, then `popLast` sends them, so a batch of reclaimed packets is re-sent newest-first (`Device.swift:256,536,556`). Low confidence that this matters.

**UI versus protocol.** Both keep protocol code under `Core/`. Pairfoil's plugins are `ObservableObject` and feed views directly, so features are vertical slices (`Features/<Area>/` holds the plugin and its views). Soduto has `Services/` plus `UI/Controllers` and `UI/Views`, but services call UI directly. For example, `RunCommandService` calls `HUDToast.show` (`S/Soduto/Services/RunCommandService.swift`, near the `executeLocalCommand` guard). Neither has a strict boundary between protocol and UI.

**Third-party code.**
- Pairfoil has zero package dependencies. It implements these itself:
  - SSH-2 and SFTP (`Features/Files/PhoneDrive/SSH/SSHConnection.swift:1-15`, CryptoKit only)
  - an NFSv3 and MOUNT server (`PhoneNFSServer.swift`, `RPCServer.swift`)
  - TLS over SecureTransport
  - the identity, made by running `/usr/bin/openssl`
- Soduto leans on SwiftNIO and NIOSSL (BoringSSL), swift-certificates and Citadel (NIOSSH). One of these is a fork, `Wellz26/swift-nio-ssh`, a supply-chain point to watch.
- Soduto also ships `S/Soduto/MYUtilities/` (about 56 Obj-C files). The project references these files, but none is in a Sources build phase. It is dead vendored code.

## 2. Language and frameworks

- **Pairfoil**
  - Swift 5 language mode with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` (on the app target) and `SWIFT_APPROACHABLE_CONCURRENCY` and `MEMBER_IMPORT_VISIBILITY` set everywhere.
  - About 520 `async`/`await` uses, about 137 `DispatchQueue` uses, and 59 `@MainActor`. The design leans on async/await and keeps queues for socket I/O.
  - 56 `@unchecked Sendable` or `nonisolated(unsafe)` escapes. Plugins are `@unchecked Sendable` (for example `Features/Calls/TelephonyPlugin.swift:15`). Moving to Swift 6 mode would need real work, but the defaults are already Swift 6 style.
  - No Obj-C of its own.
- **Soduto**
  - Swift 5 (the test target is still `SWIFT_VERSION = 4.0`). No strict-concurrency or default-isolation settings.
  - About 190 `async`/`await` uses, about 145 GCD uses, 51 `@MainActor`, and 19 `MainActor.assumeIsolated`. That last call traps if it runs off the main thread.
  - Delegate-heavy, and its core dates from 2016 (`Service.swift` header, first commit 2017-07-19). `Connection` is still an `NSObject` subclass with delegate protocols (`S/Soduto/Core/Connection.swift:27-47`).
  - Obj-C remnants: `SimplePing.m`, `IO.m`, the Obj-C `SodutoLauncher`, and a bridging header (`S/Soduto/Soduto-Bridging-Header.h`).
  - Further from Swift 6 than Pairfoil.

## 3. Networking and TLS

| | Pairfoil | Soduto |
|---|---|---|
| Control socket | BSD socket, `poll()`, **SecureTransport** (`SSLCreateContext`, `DeviceConnection.swift:324-340`; `SocketTLS.swift:1-13` explains why) | SwiftNIO channel with a custom STARTTLS handler and NIOSSL/BoringSSL (`S/Soduto/Core/Connection.swift:1-15`, `Core/Network/STARTTLSHandler.swift`) |
| TLS versions | TLS 1.2 minimum. SecureTransport cannot do TLS 1.3, and Apple deprecated it in 10.15. Expect deprecation warnings at 13 call sites. | TLS 1.2 and 1.3 through BoringSSL |
| Payload socket | Network.framework `NWProtocolTLS` with a `sec_protocol` verify block (`PayloadTransfer.swift:98-108`), driven by blocking semaphores (`:142-156`) | NIO, same stack as control (`S/Soduto/Core/DownloadTask.swift`, `UploadTask.swift`) |
| Key and cert | EC P-256, made by shelling out to `/usr/bin/openssl` (`DeviceIdentity.swift:179-195`). The PEM key and PKCS#12 are stored on disk with 0600 permissions, and the P12 passphrase sits in a file next to them (`:231-266`). **Not in the Keychain.** | RSA-2048 key generated in the **Keychain** (`S/Soduto/Core/CertificateUtils.swift:402`). The certificate is built in-process with swift-certificates (`:419-430`). |
| Pinning | SHA-256 fingerprint pinned at pairing. Checked after the handshake on control (`DeviceConnection.swift:491-511`) and on payload connections (tested at `PairfoilTests.swift:192,226`). | Accept all during the handshake, then compare full DER after it (`S/Soduto/Core/Network/TLSTrustHandler.swift:46-51`, `Connection.swift:951-965`) |
| Protocol | v8 (`NetworkPacket.swift:84`). Pair timestamp checked within ±30 min (`DeviceConnection.swift:514-545`). | v8 (`S/Soduto/Core/DataPacket.swift:29`). Falls back to v7. |
| Verification code | Shows the **SHA-256 certificate fingerprint** (`Core/Utils/FingerprintFormat.swift`, `MenuBarView.swift:369`). It does **not** compute KDE's 8-character code. | Computes KDE's 8-character "XXXX XXXX" code from both public keys and the timestamp (`CertificateUtils.swift:213-240`), so the user can compare it with the phone |
| Frame limit | 64 KB identity line (`DeviceConnection.swift:106`). 32 MB packet cap (`:109,393`). | **No cap.** `KDEConnectPacketDecoder` buffers until it sees `\n` (`S/Soduto/Core/PacketCodec.swift:20-47`), and `ByteToMessageHandler` has no `maximumBufferSize` (`Connection.swift:617`). An unauthenticated peer can grow memory without bound. Medium-high confidence. |
| Keepalive | TCP-level | TCP keepalive plus a non-standard `soduto.keepalive` packet (`Connection.swift:1122-1123`). Peers ignore unknown packet types, so this is harmless. |

Neither checks that the certificate's CN equals the claimed `deviceId`. Pinning at pairing makes this mostly moot.

## 4. File transfer and Finder integration

- **Pairfoil**
  - Streams in 64 KB chunks (`PayloadTransfer.swift:37,323-336`), straight to a temp file, never fully in memory (`PluginProtocol.swift:26-31`).
  - One blocking thread per transfer. 64 KB is small for Wi-Fi throughput; 256 KB to 1 MB would cut syscalls.
  - Finder integration is a **loopback NFSv3 server**, mounted with `mount_nfs`. It reads in 512 KB chunks with read-ahead, and writes back when the file closes (`PhoneNFSServer.swift:1-14`, `PhoneMount.swift:74-81`, `rsize=131072,wsize=262144`).
  - The SFTP backend is home-grown, with TOFU host-key pinning (`PhoneFileTransport.swift:62-75`). There is also an ADB backend.
  - Result: a real Finder volume, with no File Provider extension and no admin password. Ambitious, and a lot of protocol surface to own.
- **Soduto**
  - NIO upload with a 1 MB buffer (`S/Soduto/Core/UploadTask.swift:74`) and a polished transfer HUD (1570 lines).
  - File browsing happens in a **separate "Soduto Files" app**, a custom collection-view browser over Citadel SFTP. It is not Finder, and it is not a File Provider.
  - Citadel is set to `hostKeyValidator: .acceptAnything()` (`S/Soduto Files/SftpFileSystem.swift:58,284`), so there is no host-key check.
  - The SFTP password is put into a URL that is handed to the helper app (`S/Soduto/Services/SftpService.swift:158,217`).
- Pairfoil is clearly ahead here, both on Finder integration and on SFTP trust.

## 5. Robustness

- **Reconnect.**
  - Pairfoil redials paired devices after a wake and on `NWPathMonitor` changes (`PairfoilService.swift:128-137`, `+Discovery.swift:115-161`). It also has Tailscale discovery.
  - Soduto has mDNS "reconnect knocks" with per-device exponential backoff from 10 s to 60 s, and advertisement retry from 5 s to 60 s (`S/Soduto/Core/MDNSDiscoveryProvider.swift:58-121`). Its packet-reclaim queue is also good.
- **Crash sites.**
  - Pairfoil:
    - 0 `try!`
    - 2 real `fatalError`s at startup if openssl or the identity fails (`DeviceIdentity.swift:106,111`). It does quarantine a broken identity and regenerate first (`:95-103`).
    - 1 `as! SecIdentity` (`:171`)
    - a handful of trivial `!`s (constant URLs, `MenuBarIcon.swift:65`)
  - Soduto:
    - about 13 `try!` on regex literals (safe in practice)
    - about 60 force unwraps in core code, for example `pairingHandler!` (`Connection.swift:242-255`), `channel!` (`:1099`), `self.delegate!` (`DefaultPairingHandler.swift:131-173`), and `identity!` (`DeviceManager.swift:113`)
    - 19 `MainActor.assumeIsolated` calls
    - Its crash surface is clearly larger.
- **Error handling.**
  - Pairfoil uses typed errors (`PayloadError`, `SSHError`) with user-readable messages. Its comments explain the failure modes.
  - Soduto uses `os.Logger` throughout and typed `ConnectionError`. Some paths fail silently with `try?`.
- **Thread safety.**
  - Pairfoil: a serial queue per connection, `@MainActor` service state, and NSLock-guarded shadow dictionaries. These are the riskiest part.
  - Soduto: NIO event loops that hop to main for delegates (`Connection.swift:92,245,486,851`). The model is sound, but it relies on discipline.

## 6. Tests and CI

- **Pairfoil**: about 120 Swift Testing cases across 19 files, 2761 lines.
  - Valuable ones:
    - real localhost TLS payload round-trip (`PairfoilTests.swift:144`)
    - rejection of an unpinned or missing pin (`:192,226`)
    - path traversal in file names (`:267`)
    - the mount name staying inside the mounts folder (`:282`)
    - 25 KDE parity tests (`KDEParityTests.swift`)
    - parsing of notifications, SMS and contacts, and the updater
  - Some files are marketing and snapshot helpers rather than tests (`ReadmeGraphics.swift`, `MarketingCaptures.swift`), plus a live SFTP test.
- **Soduto**: 2 keychain identity tests using `try!` (`S/SodutoTests/SodutoTests.swift`). In effect it is untested.
- Neither repo has CI. Pairfoil has `scripts/release.sh` and `test-updater.sh`.

## 7. Hygiene

- **Pairfoil**
  - Small files; the median feature file is about 150-250 lines.
  - Clear "why" comments, consistent `[Component]` log prefixes, and 0 TODO/FIXME.
  - Upstream kdeconnect-kde is a submodule for parity reference.
  - Minor: `PairfoilService` holds many loose `var` dictionaries (`PairfoilService.swift:58-84`).
- **Soduto**
  - 11 files over 800 lines, mixing view, layout and logic (`TransferProgressHUD.swift` 1570, `MediaPlayerService.swift` 1836).
  - Dead `MYUtilities/` tree and a test target still on Swift 4.
  - 7 TODO/FIXME.
  - Mixed storyboard, XIB and SwiftUI.
  - Good: `protocol.md` (2445 lines) documents the packets.
  - `S/Soduto Files/AppDelegate.swift:66` keeps a commented-out line with a hostname, username and password from the original 2016 author. I did not reproduce it here. It is a hygiene issue and possibly a leaked credential.

## 8. Security

| Item | Pairfoil | Soduto |
|---|---|---|
| Unpaired peer gating | Plugin packets dropped unless paired (`DeviceConnection.swift:470-476`). Outbound also gated (`:714-718`). | Dropped, and an unpair packet sent back (`Connection.swift:840-848`) |
| Packet size DoS | Capped (64 KB / 32 MB) | Uncapped (see §3) |
| File names | `SafeFilename.sanitize` (`SocketTLS.swift:161`), tested | `URL.sanitizedFileName` strips path, `:`, `\`, `.`, `..` (`S/Soduto/Core/Utils/URL.swift:23-40`) |
| Run command | Runs only commands configured by key, through `/bin/sh -c` or `shortcuts run <name>` with no shell (`RunCommandPlugin.swift:247-256`). Sends stdout and stderr back to the phone. | Runs only by key, checks an enabled flag, blocks concurrent runs, uses `<shell> -l -c` (`RunCommandService.swift:248-269`). Comparable. |
| Clipboard | Skips concealed, transient and auto-generated pasteboard types (`ClipboardPlugin.swift:38-40`) | Same type set (`S/Soduto/Core/Utils/NSPasteboard.swift:17-23`) |
| Logging | Every line is `privacy: .public` (`PairfoilLog.swift:17-18`), but content is counted, not logged ("N characters"). DEBUG builds also write `/tmp/pairfoil.log` with 0600 permissions. | 361 `.public` interpolations and 0 `.private`. Full packets logged in DEBUG only (`Connection.swift:779-782`). Release logs keep the OTP prefix, app and sender (`OTPExtractor.swift:524-532`). |
| Key storage | Private key as a PEM file on disk (0600, folder 0700), not in the Keychain. Weaker than Soduto. | Keychain |
| SFTP | TOFU pinned host key | `acceptAnything()`, password in a URL |
| Local services | NFS on 127.0.0.1 with AUTH_NONE (`RPCServer.swift:115,148,206`). Other local users or processes could read the phone's files while it is mounted. Low to medium risk. | n/a |
| Own crypto protocol code | Hand-written SSH-2 (Terrapin-aware, AES-GCM only). Owning this is a real audit burden. | Uses Citadel/NIOSSH (but on a fork) |

## Scorecard (1-5)

| Area | Pairfoil | Soduto | Why |
|---|---|---|---|
| Architecture and layering | 4 | 3 | P: small plugin protocol, type fan-out, feature slices; a god-object service. S: rich capability and direction model, multi-connection devices; 2016 delegate core, order-dependent handler chain. |
| Language and modernity | 4 | 3 | P: SwiftUI, MainActor-default, approachable concurrency, no Obj-C. S: AppKit, storyboards and SwiftUI mixed, Obj-C remnants, no strict concurrency. |
| Networking and TLS stack | 3 | 4 | P: deprecated SecureTransport, TLS 1.2 only, openssl shell-out, no Keychain. S: NIO and BoringSSL with TLS 1.3 and a Keychain identity; but no frame cap. |
| Pairing UX correctness | 3 | 4 | S shows KDE's 8-character verification code; P shows a fingerprint the phone does not display. |
| File transfer and Finder | 5 | 3 | P: streaming NFS Finder volume with read-ahead and pinned SFTP. S: separate browser app, SFTP with no host-key check; 1 MB upload buffers are good. |
| Robustness | 4 | 3 | P: almost no force-unwraps, redial on wake and path change. S: about 60 core `!`, 19 `assumeIsolated`; but good backoff and packet reclaim. |
| Tests and CI | 3 | 1 | P: about 120 meaningful tests including TLS and pinning; no CI. S: 2 tests; no CI. |
| Hygiene | 4 | 2 | P: small files, clear comments. S: 11 files over 800 lines, dead MYUtilities, Swift 4 test target, a credential left in a comment. |
| Security | 4 | 3 | P: frame caps, pinned SFTP, gating both ways; the PEM key on disk, NFS AUTH_NONE and the home-grown SSH pull it down. S: Keychain and BoringSSL are strong; the uncapped decoder and `acceptAnything` SFTP hurt. |

Confidence: high on the facts cited, medium on scores, which are judgment calls.

## Ideas to borrow from Soduto

1. **Show KDE's 8-character verification code** during pairing. The algorithm is the sorted public-key DER, plus the timestamp, through SHA-256, taking the first 4 bytes (`S/Soduto/Core/CertificateUtils.swift:213-258`). That is what the Android app shows. High value, small change.
2. **Keep the identity in the Keychain** (or at least the private key), and generate the certificate in-process instead of shelling out to `/usr/bin/openssl`. That removes both `fatalError`s in `DeviceIdentity.swift:106,111` and the passphrase file. Without new dependencies this needs a small DER writer. Soduto uses swift-certificates.
3. **Plan a way off SecureTransport.** Options: Network.framework with a framer that does the plaintext identity line and then adds TLS (hard), or NIO+NIOSSL as Soduto did. At minimum, track it as deprecation risk and a TLS-1.3 gap.
4. **Capability and direction toggles as protocol defaults** (`IncomingService`/`OutgoingService` in `S/Soduto/Core/Service.swift`). This gives uniform "receive X / send X" switches per plugin without hand-written gating.
5. **A pending-packet queue with reclaim on disconnect** (`S/Soduto/Core/Device.swift:535-560`), so a send during a reconnect is not silently dropped. Pairfoil's `send` returns early when it is closed (`DeviceConnection.swift:712`).
6. **Per-device knock backoff** for discovery (`S/Soduto/Core/MDNSDiscoveryProvider.swift:58-121`).
7. **Bigger transfer buffers.** Soduto uses 1 MB writes; Pairfoil's 64 KB chunk is likely below Wi-Fi throughput. Benchmark this.
8. **A packet reference doc** like `S/protocol.md`.

## Where Pairfoil is clearly ahead

- **Finder integration.** A real mounted volume with streaming reads and write-back on close, against Soduto's separate browser app.
- **SFTP trust.** A TOFU-pinned host key, against `acceptAnything()`.
- **Input bounds.** Identity and packet size caps, against an unbounded NIO decoder.
- **Tests.** About 120 meaningful cases, including real TLS pinning and traversal tests, against 2.
- **Modern Swift.** MainActor-default isolation, mostly async/await, SwiftUI throughout, no Obj-C, macOS 15 APIs.
- **Crash surface.** Close to zero `!`/`try!` in core code.
- **Zero third-party dependencies**, so there is no supply-chain exposure. The trade-off is owning SSH, NFS and TLS code.
- **File size and readability.** One file over 800 lines, against 11, and comments that explain the why.
