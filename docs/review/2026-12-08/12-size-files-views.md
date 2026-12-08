# LOC review — Features/Files/** and Views/**

Read-only review, 2026-12-08, branch `review/kde-parity`. I counted code lines with comments and blank lines left out (`grep -v '^\s*$|^\s*//'`).

| Area | Code lines |
|---|---|
| Features/Files total | 4,032 |
| PhoneDrive/SSH (SSHWire, SSHSocket, SSHConnection, SFTPClient) | 1,208 |
| PhoneDrive/NFS (RPCServer, PhoneNFSServer, PhoneMount) | 1,257 |
| Views total (incl. Main/, Components/, MenuBarIcon) | 2,722 |
| **Both areas** | **6,754** |

Comments and blank lines are about 19% of the 8,388 raw lines. Most comments explain *why*. Very few only repeat the code.

Before calling anything dead, I grepped `Pairfoil/`, `PairfoilTests/` and `PairfoilShare/`.

---

## 1. Safe cuts (risk none/low, behaviour-preserving)

### Features/Files

| # | File:lines | What | Est. lines | Risk | Conf. |
|---|---|---|---|---|---|
| F1 | `PhoneDrive/SSH/SFTPClient.swift:488-498` | `read(_:ranges:)` has no caller anywhere in the repo or tests. Dead. | 10 | none | high |
| F2 | `SFTPClient.swift:294,302,322-323,367,378,402-403` and callers `PhoneFileTransport.swift:143,175`, `PairfoilTests/SFTPLiveTests.swift:58` | Every caller passes `progress: { _ in }` to `download`/`upload`, and `download`'s `Int64` return is always discarded (`_ =`). Drop the parameter, the `total`/`sent` tracking and the return value. | 8 | low | high |
| F3 | `SFTPClient.swift:341-362` vs `469-486` | `readChunk` is `readOnce` plus a `pwrite`, written out again. Make `readChunk` call `readOnce`. | 10 | low | high |
| F4 | `SFTPClient.swift:534-536` vs `PhoneFileTransport.swift:41-43` | `SFTPClient.join` is the same function as the global `joinPath`. Keep one; the test at `SFTPLiveTests.swift:54` would need updating. | 3 | none | high |
| F5 | `SFTPClient.swift:36` | `Packet.lstat` is never used. (SETSTAT at `:415` is a bare `9`; name it if anything.) | 1 | none | high |
| F7 | `SSH/SSHConnection.swift:110,363,505` | `outgoingSequence` is incremented and reset but never read: GCM doesn't use the MAC sequence number. `incomingSequence` *is* read (`:426`), so it stays. | 3 | none | high |
| F9 | `SSH/SSHWire.swift:55-103`, `NFS/RPCServer.swift:15-79`, `SFTPClient.swift:171-184`, `RPCServer.swift:166` | Two near-identical big-endian readers and writers (`SSHReader`/`XDRReader`, `SSHWriter`/`XDRWriter`), plus three hand-written `reduce { $0 << 8 \| … }` parses. One `BigEndianReader`/`Writer` would cover both, with XDR adding 4-byte padding on top. | 18 | low | med |
| F10 | `NFS/PhoneNFSServer.swift:176-179`, `202-203` | In `handle`, the `(mountProgram,_),(nfsProgram,_)` case returns the same as `default`. In `mount()`, `case 3: break` and `default: break` say the same thing. | 3 | none | high |
| F11 | `RPCServer.swift:164,181` | `_ = isComplete`. Bind `_` in the closure instead. | 1 | none | high |
| F12 | `NFS/PhoneMount.swift:112-140`, `202-226` | `unmount`, `stopAfterEject` and `unmountNow` each repeat stopWatcher, `server.stop`, `hostName.remove`, nil and rmdir. Extract a `tearDown()`. The async `run` wrapper is used once, and `runNow` has a useless `@discardableResult`. | 9 | low | high |
| F14 | `TransferItem.swift:31,35-61`, `:14`, `FilesPane.swift:210-211,258`, `SharePlugin.swift:109` | (a) `speedBytesPerSec` is never read. (b) Status `.queued` is never assigned anywhere (only as the default parameter). (c) The 27-line explicit `init` only restates the memberwise init: make `id` a `var id = UUID()` and give the `var`s their defaults. (d) `TransferDirection: String, Codable` is never encoded (0 lines). | 30 | low | high |
| S1 | `SharePlugin.swift:55-65`, `204-216` | Default-valued arguments are passed explicitly (`transferredBytes: 0`, `progress: 0.0`, `timestamp: Date()`). | 6 | none | high |
| S2 | `SharePlugin.swift:349-355`, `373-379`, `383-390`; `ShareInbox.swift:213-218` | Four copies of building a `UNMutableNotificationContent` and posting it. Use one `notify(title:body:userInfo:)`. The same block appears in 11 places repo-wide; a shared helper would save about 40 lines in total. | 14 | low | high |
| S3 | `SharePlugin.swift:80-84`, `92-99`, `136-143`, `148-152`, `234-246`, `287-292`, `317-321` | Seven copies of `DispatchQueue.main.async { if let i = transfers.firstIndex(where: id) { … } }`. Use `updateTransfer(id) { $0.status = … }`. | 12 | low | high |
| S4 | `SharePlugin.swift:324-340` | `sendText` and `sendURL` are the same function with a different body key. | 5 | none | high |
| S6 | `SharePlugin.swift:172-178` vs `196-200` | Each file's attributes are read twice: once for the batch total, and again per file. Pass them through. | 4 | low | med |
| S7 | `SharePlugin.swift:29,39,45,51` | `init() {}`, plus "// 1. Text payload…" style comments that only repeat the `if`. | 4 | none | high |
| F15 | `FilesPane.swift:26-29`, `Views/Main/OverviewPane.swift:74-77` | The same "Files from X are saved to Downloads" footer is under `TransfersCard` in both places, with slightly different wording. Move it into `TransfersCard`. | 5 | low | high |
| F16 | `PhoneFileTransport.swift:135`, `ADBTransport.swift:172`, `PhoneNFSServer.swift:356` | `RemoteFile(path:…, isDirectory: true, size: 0, modified: nil)` for the root is written out three times (and twice more for volumes). Add `RemoteFile.folder(path:name:)`. | 3 | none | high |
| F17 | `ShareInbox.swift:86-87` | Destructures `Shared` into a tuple only to rename its fields. | 1 | none | high |
| **Files subtotal** | | | **~150** | | |

Also in Files (no lines saved): the header comment at `PhoneNFSServer.swift:9` and the doc comment at `:550` say "512 KB chunks", but `chunkSize` is 128 KB (`:44`). Review 3 caught this (L3, `3-files-input-device.md:195`). Review 8 repeats the wrong figure (`8-soduto-code.md:87`). Fix both comments.

### Views

| # | File:lines | What | Est. lines | Risk | Conf. |
|---|---|---|---|---|---|
| V1 | `MenuBarView.swift:628-629, 646-651` | `MenuRow.subtitle` is never passed. Dead parameter and branch. | 8 | none | high |
| V2 | `MenuBarView.swift:268-269` | A doc comment ("One line of the clipboard…") left with no declaration under it. | 2 | none | high |
| V3 | `MenuBarView.swift:132,178-179` | `deviceCard`'s `VStack(spacing: 14)` wraps a single `HStack`. Merge the paddings. | 3 | low | high |
| V4 | `SettingsView.swift:12-14`; `Main/MainWindowView.swift:79-81` | The explicit `init` in `SettingsView` is identical to the synthesized one. `MainWindowView(appModel:)` exists only for previews; use a default `initialSection: = .overview` instead. | 7 | none | high |
| V5 | `Components/DesignSystem.swift:12,46,139,141,143` | Unused `import UniformTypeIdentifiers`, and four empty `// MARK:` headers left from moved code. | 5 | none | high |
| V6 | `Components/Glass.swift:13-15,20` / `86,94-99` / `272-289` | `GlassMetrics.panelRadius` is only a default, and every caller passes `radius:`. `GlassCircleButton.showsTitle` is never false. `GlassSection`'s `trailing` slot is never used (its 3 callers pass title, footer and content only). | 12 | none | high |
| V7 | `Main/OverviewPane.swift:90-92,162`, `390-411` | `OverviewPane.margin` is a constant `0` threaded into `EdgeInsets`. The `Group {}` around a single `if` in `RemoteInputRow` adds nothing. | 6 | none | high |
| V8 | `Main/MainWindowView.swift:330-337` | `DeviceLabel` has an `if/else` that builds the same `Image` twice, differing only in `.secondary`, which the label already applies at `:338`. Check the sidebar's selected-row tint before cutting. | 4 | low | med |
| V9 | `MenuBarView.swift:363-374`, `Main/DeviceDetailView.swift:332-348`, `SettingsView.swift:310-314` | Three copies of `ForEach(FingerprintFormat.rows(…)) { Text }` in monospaced, selectable text. Use a `FingerprintText` view. | 8 | low | high |
| V11 | `Main/DeviceDetailView.swift:130-177` vs `181-219` | `NearbyDeviceView` and `OfflineDeviceView` share the hero, name and subtitle stack and the `.frame(maxWidth: 380).padding(32)`. Factor out a `DeviceStatePage(title:subtitle:) { … }`. Also, `isActive: device.status != .offline` is always false in the Offline view. | 10 | low | high |
| V12 | `MenuBarView.swift:305-317` vs `OverviewPane.swift:318-336` | Album art with a `music.note` placeholder, written twice at different sizes. Use `AlbumArt(size:radius:)`. | 12 | low | high |
| V14 | `MenuBarView.swift:541-545`, `613-617` | The two popover row types end with the same leading-36, trailing-8, vertical-3 padding and `accessibilityElement` modifiers. | 4 | none | high |
| V15 | `SettingsView.swift:92-105` | Three identical `Label(x, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)`. | 4 | none | high |
| V16 | `SettingsView.swift:143-157` | `aboutPanelCredits` rebuilds the same small-font attribute dictionary five times, and the last one spells it out again. | 3 | none | high |
| V17 | `Main/MainWindowView.swift:88` | Stale doc comment ("Phone notifications and unread texts…") sitting on `body`. | 1 | none | high |
| **Views subtotal** | | | **~89** | | |

**Safe total: about 240 lines, roughly 3.5% of the 6,754 code lines in this area.**

---

## 2. Riskier cuts (medium risk, or need a visual or interop check)

| # | File:lines | What | Est. lines | Risk | Conf. |
|---|---|---|---|---|---|
| R1 | `SSHConnection.swift:10,370,525-527` | Ed25519 host-key support. KDE Connect Android's `SimpleSftpServer.kt` uses the device identity key (`RsaHelper.getPublicKey`) as its only SSH host key. That key is EC secp256r1 on installs that made their key recently and RSA on older ones, where `keyAlgorithm` is unset and treated as RSA. It is never Ed25519. The ECDSA and RSA paths must both stay. Removing Ed25519 saves almost nothing, so it is optional. | 3 | low-med | high (Android master read 2026-12-08) |
| R2 | `MenuBarView.swift:145-171`, `OverviewPane.swift:111-123`, `MainWindowView.swift:345-351` | Connection, battery and network status is put together three times, with different order and styling (Wi-Fi first versus Tailscale last; green only on the connection type). A shared `device.statusParts` would cut lines but needs a design decision on order. | 12 | med | med |
| R3 | `SettingsView.swift:560-606`, `OverviewPane.swift:388-413`, `FilesPane.swift:84-120` | One row pattern three times: icon column, title, callout detail, Spacer and action. Generalize `PermissionRow` into an `IconRow`. Font sizes and icon widths differ (title3/26 versus title2/32 versus title2/28), so the visuals change slightly. | 15 | med | med |
| R4 | `SharePlugin.swift:31-32`, `SftpPlugin.swift:68` (and 14 stubs repo-wide) | Give `onConnected`/`onDisconnected` empty defaults in the `PluginProtocol.swift` extension. The protocol's own comment warns that a method defined only in an extension is dispatched statically. These two methods are already protocol requirements, so adding defaults is safe, but the edit is in Core, outside this area. In-area saving is 3 lines; repo-wide about 28. | 3 | low-med | high |
| **Risky total** | | | **~33** | | |

---

## 3. Not bloat: protocol surface is already minimal

- **SSH client (575 lines plus 71 wire plus 106 socket).**
  - Key exchange is curve25519 and ecdh-nistp256. Both are needed: Apache MINA offers curve25519 only where the JCE has XDH, so older Android needs P-256.
  - Ciphers are AES-GCM only (`SSHConnection.swift:371`). There is no CTR or CBC, no HMAC code, no compression and no public-key auth.
  - The MAC list at `:372` exists only to fill out KEXINIT.
  - Channel handling covers exactly one session channel plus window adjust. I found nothing else to remove.
- **SFTP client.** It uses exactly the v3 requests that `PhoneFileTransport` needs: OPEN, CLOSE, READ, WRITE, OPENDIR, READDIR, REMOVE, MKDIR, RMDIR, STAT, RENAME and SETSTAT. Only `lstat` is unused (F5).
- **NFS server.** It implements the procedures macOS's NFSv3 client issues: NULL, GETATTR, SETATTR, LOOKUP, ACCESS, READ, WRITE, CREATE, MKDIR, REMOVE, RMDIR, RENAME, READDIR/READDIRPLUS, FSSTAT, FSINFO, PATHCONF and COMMIT, plus MOUNT's MNT and UMNT. READLINK, SYMLINK, MKNOD and LINK already share one 3-line "not supported" arm (`PhoneNFSServer.swift:448-451`). READDIR and READDIRPLUS share one function. There is no unused procedure to cut.
- **ADBTransport (244 lines).** It is compact; the review's M5 issues are bugs, not bloat. Its overlap with `SFTPTransport` is limited to "do the operation, then `info(path)`" in three methods, which would save about 6 lines. Not worth it.

---

## 4. Strategic options (not counted as safe)

| Option | Own lines removed | Added | Net |
|---|---|---|---|
| **A. Citadel (swift-nio-ssh) replaces SSH and SFTP** | SSHWire 71, SSHSocket 106, SSHConnection 575, about 350 of SFTPClient: **about 1,100** | Adapter of about 120 lines (pipelined reads/writes at offsets, TOFU callback). Dependencies: Citadel, swift-nio, swift-nio-ssh, swift-crypto, swift-log, swift-atomics, swift-collections and BigInt. That is hundreds of thousands of third-party lines and a larger binary. | **about −1,000** |
| **B1. FSKit replaces NFS** | RPCServer 188, PhoneNFSServer about 850, about 150 of PhoneMount: **about 1,190** | FSKit extension target (FSUnaryFileSystem and FSVolume operations) of about 700–900 lines, plus about 100 lines of XPC or credential glue. | **about −200 to −400** |
| **B2. File Provider replaces NFS** | the same **about 1,190** | Replicated extension with enumerators, items and polling change-tracking (the phone has no change feed): about 900–1,300 lines. | **about 0 ± 300** |
| **C. Drop ADB** | ADBTransport 244, `PhoneFilesMethod`/ADB settings/`adbTransport`/`reportADB` in PhoneFilesController about 50, the ADB branch of `PhoneFilesRouter` about 30 (the router could disappear), the ADB UI in SettingsView about 25: **about 350** | nothing | **about −350** |

Pros and cons:

- **A, Citadel.**
  - Pro: deletes the crypto protocol code that review 8 flags as "a real audit burden". It also fixes M8 (quadratic buffers) for free, and NIO's buffers are well tested.
  - Con: adds about 8 packages. swift-nio-ssh lacks ssh-rsa host keys, and legacy KDE Connect installs still use RSA, so you depend on Citadel's RSA add-on (Soduto even needed a fork). You lose the zero-dependency property and must re-check Terrapin strict-kex support.
- **B1, FSKit.**
  - Pro: no loopback TCP server, so H1 (unauthenticated NFS on 127.0.0.1) goes away. No "server not responding" dialogs and no soft-mount timeouts.
  - Con: FSKit's non-block-device resources need macOS 26, while the target is 15. The user has to turn the extension on in System Settings. It adds a new target, entitlements and IPC, so the saving is only a few hundred lines.
- **B2, File Provider.**
  - Pro: native Finder integration with progress, eviction and offline copies, and no kernel hangs.
  - Con: files are fetched whole before they open, so streaming a video or browsing a 200 GB phone gets worse. You have to poll for changes, and the line count barely moves.
- **C, drop ADB.**
  - Pro: about 350 fewer lines, removes the M5/M6 bugs and the "full device access" footgun, and simplifies the router and Settings.
  - Con: loses an opt-in fallback that works when KDE Connect's SFTP plugin is off or broken, and faster LAN reads for people who already use ADB. Check usage before cutting.

---

## 5. Totals

| Bucket | Lines | Share of 6,754 |
|---|---|---|
| Safe (none/low) | **~240** (Files ~150, Views ~89) | ~3.5% |
| Riskier (med, or outside area) | **~33** | ~0.5% |
| Strategic, net | Citadel ~−1,000 · FSKit ~−300 · File Provider ~0 · drop ADB ~−350 | up to ~20% |

Repo-wide side wins found along the way:

- A shared notification helper would cover 11 call sites, about 40 lines.
- Default plugin lifecycle stubs would cover 14 stubs, about 28 lines.
- One `Process`-runner would replace about 5 hand-rolled runners (ADBTransport, PhoneMount, PhoneFilesController.showInFinder, DeviceIdentity, TailscaleDiscovery), roughly 30–50 lines.

## 6. Verdict

This area is **not bloated**. Files are small (only `PhoneNFSServer.swift` is over 800 raw lines). There is very little dead code: one unused SFTP method, one unused `MenuRow` parameter, a few never-used fields, init parameters and enum cases. The comments mostly explain why, not what.

The protocol code is already cut down to what KDE Connect's Android server and macOS's NFS client actually use: GCM-only SSH, the 12 SFTP v3 requests needed, and exactly the NFS procedures Finder issues.

Behaviour-preserving cleanup yields only about 240 lines (about 3.5%). It is mostly small duplication:

- notification and transfer-update boilerplate in SharePlugin
- the twin big-endian reader/writers for SSH and XDR
- the `TransferItem` init
- repeated SwiftUI fragments: fingerprint text, album art, device-state pages, status rows

The size here is **deliberate scope, not sloppiness**. About 2,450 lines (36%) implement SSH, SFTP and NFS by hand to keep zero dependencies and stream files into Finder. Only a strategic choice changes that materially:

- Citadel would save about 1,000 lines in exchange for about 8 packages and RSA-host-key caveats.
- Dropping ADB would save about 350 lines.
- FSKit or File Provider would barely reduce lines. They are worth doing for security and UX (H1, kernel timeouts), not for line count.
