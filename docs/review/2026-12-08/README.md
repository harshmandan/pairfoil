# Pairfoil review, 8 December 2026

Pairfoil compared with KDE Connect (desktop source pinned at `Vendor/kdeconnect-kde`, b7ffcd99e) and with Soduto (sannidhyaroy/Soduto v4.0.0). Nine read-only reviews; full reports are in this folder.

| Report | Covers |
|---|---|
| [1-plugins](1-plugins.md) | Every KDE plugin and the core protocol, field by field |
| [2-core](2-core.md) | Network, TLS, discovery, pairing, trust store, updater |
| [3-files-input-device](3-files-input-device.md) | Share, SFTP, Finder drive (NFS), ADB, input, commands, device plugins |
| [4-messages-media-ui](4-messages-media-ui.md) | SMS, contacts, notifications, media, calls, clipboard, SwiftUI |
| [5-macos-integrations](5-macos-integrations.md) | macOS APIs we use and could add, under self-signed distribution |
| [6-kde-issues](6-kde-issues.md) | KDE GitLab, kdeconnect-meta roadmap, 1026 open Bugzilla bugs |
| [7-soduto-features](7-soduto-features.md) | Feature table, Pairfoil vs Soduto |
| [8-soduto-code](8-soduto-code.md) | Code quality scorecard, Pairfoil vs Soduto |
| [9-soduto-issues](9-soduto-issues.md) | Soduto's issues, PRs and release history |
| [10](10-size-core.md), [11](11-size-features.md), [12](12-size-files-views.md) | Code size: what can be removed |

## Where we are

- **Protocol:** identity, protocol 8, pairing rules, cert pinning, UDP/mDNS discovery and payload ports match KDE. Every plugin the Android app uses is implemented. Gaps are at the field level (below), plus MMS sending, typing on the phone, and per-device plugin switches.
- **Code:** ~26.5k lines of Swift, no package dependencies, modern SwiftUI, about 120 tests. The design is sound: diffed, throttled view models, off-main SMS parsing, pinned payload TLS, strong file-name sanitising.
- **Against Soduto:** Pairfoil is ahead on Finder integration, SFTP trust, packet size limits, tests, crash surface, readability and dependencies. Soduto is ahead on TLS (1.3 via SwiftNIO), Keychain-held identity, the correct pairing code, battery alerts, and controlling the phone from the Mac.

| Area (out of 5) | Pairfoil | Soduto |
|---|---|---|
| Architecture | 4 | 3 |
| Modern Swift | 4 | 3 |
| Networking and TLS | 3 | 4 |
| Pairing UX | 3 | 4 |
| Files and Finder | 5 | 3 |
| Robustness | 4 | 3 |
| Tests | 3 | 1 |
| Hygiene | 4 | 2 |
| Security | 4 | 3 |

Weak spots: the hand-written network layer (SecureTransport, blocking sockets, threads parked per transfer), the local NFS server's trust model, idle battery use, and protocol claims we advertise but don't honour.

## Code size

26.4k lines in total: 18.2k app code, 2.2k tests, 3.0k comments, 2.8k blank. The app code is not bloated. Core is smaller than KDE's C++ for the same job (3.7k vs 5.7k), and most plugins are the same size or smaller than KDE's. Notifications is the outlier (1.75x), mostly for real features.

| Bucket | Lines |
|---|---|
| Safe cuts: dead code, duplication, generated inits, protocol defaults | ~1,140 (6%) |
| Riskier refactors: drop `AnyCodable`, `@MainActor` plugin protocol, merge TLS read/write, action closures | ~260 |
| Optional removals: old app and KDE migrations, GitHub update fallback, extra discovery paths, `RemoteVolumePlugin`, lock-phone sending | ~580 |
| Strategic: SSH/SFTP via Citadel (~1,000, adds ~8 packages), drop ADB (~350), FSKit instead of NFS (~300, needs macOS 26) | up to ~1,650 |

About 2.6k lines are our own SSH/SFTP client and NFS server. That is the price of no dependencies and a streaming Finder drive, and its protocol surface is already minimal. Keep `DeviceBatteryInfo.thresholdBatteryEvent` (needed for battery alerts) and `Quarantine.isSet` (used by tests).

## Roadmap

Effort: S = hours, M = days, L = a week or more.

### P0: fix before the next release

| Item | Why | Effort | Report |
|---|---|---|---|
| Lock down the NFS server: check the caller's uid, secret export path, reject `/`, `.`, `..` in names, keep `._*` writes inside their folder | Any local process can mount the phone, and a crafted name writes outside the metadata folder | S | 3 |
| Fix the fd reuse in `Staged` (NFS upload) | A reused fd can upload another file's bytes | S | 3 |
| Show KDE's 8-character pairing code | We show a fingerprint prefix the phone never shows, so users can't verify pairing | S | 1, 2, 7, 8 |
| Make TrustStore publish on main from a locked copy | Data race on `pairedDevices`: rare crashes | S | 2 |
| Limit unpaired connections: one deadline for the identity line, per-IP rate, max count, small buffer until paired | One peer can tie up threads and memory before pairing | S–M | 2 |
| Mark copied one-time codes concealed and transient | Clipboard sync sends them to every paired device | S | 4 |
| Forget everything on unpair, from either side | Contacts, read state, attachments, images and clipboard history stay behind | M | 4 |
| Stop advertising what we don't handle (`kdeconnect.notification` out, `notification.request`/`.reply` in), and send `clipboard.connect` on connect | Protocol honesty; the phone loads plugins for nothing and keeps a stale Mac clipboard | S | 1, 7 |
| Fail an unknown-size download on error; follow symlinks before sending | Truncated files are reported as complete | S | 2, 3 |

### P1: reliability, battery, performance

| Item | Effort | Report |
|---|---|---|
| Retry the UDP/TCP listeners and restart them on network change; say when port 1716 is taken | S | 9 |
| Non-blocking `connect()` with a 5 s timeout; abort when the identity after TLS doesn't match | S | 2, 7 |
| Back off UDP announces (10–15 min, none while asleep); stop routine ARP unicasts; run mDNS listener and `tailscale status` only while a paired device is away; measure overnight wakes | S | 2, 9 |
| Stable SMS message IDs from the phone's `_id`, so resyncs don't rebuild every thread | S–M | 4 |
| Request conversations once per connection; debounce thread opens | S | 4 |
| Don't block main on contacts during an incoming call; clear call state on disconnect; explicit pause/play instead of toggling | S | 4 |
| Large copies to the Finder drive: stream writes to a temp file, rename on commit; finish uploads before quitting | M–L | 3 |
| Bound payload concurrency, or make transfers async; drop per-packet `removeFirst` copies in SSH/SFTP | M | 2, 3 |
| Remote keyboard: send whole grapheme clusters, real key codes for shortcuts, key-ups | S | 3, 6 |
| Identity: key in the login keychain, built in-process (no openssl, no startup `fatalError`); backdate the cert | M | 2, 5, 8 |
| Swift 6: mark network/trust types `nonisolated`, turn on strict concurrency warnings | M | 2 |
| Launch at login: send the user to Login Items when macOS needs approval | S | 9 |
| Tests for NFS/XDR, SFTP framing, payload edge cases, input mapping, a real 3 KB Android identity packet; add CI | M | 3, 9 |

### P2: features

Parity with KDE and Soduto:

| Item | Effort | Report |
|---|---|---|
| Low-battery alerts (`thresholdEvent` is already parsed) | S | 1, 7 |
| Per-device plugin switches that also change what we advertise | M | 1, 7 |
| Accept `kdeconnect.lock.request` so the phone can lock the Mac (android!805) | S | 6 |
| Keep received files' dates; batch progress from `numberOfFiles`/`totalPayloadSize`; choose the download folder | S | 1, 6, 9 |
| MPRIS `rate`, `loopStatus`, `shuffle` both ways | S | 1, 6, 7 |
| Send MMS (attachments, group recipients) | M | 1, 4 |
| Type on the phone from the Mac (remotekeyboard); move the phone's pointer from the Mac | M | 1, 7 |
| List every Mac audio output to the phone | S | 1 |
| Report the real device type (desktop for a Mac mini or iMac); clean and cap our device name | S | 1, 7 |
| "Can't find your phone?" check: ports, VPN routes, what discovery saw, connect by IP | M | 9 |

macOS integrations (all work with self-signed signing unless noted):

| Item | Effort | Report |
|---|---|---|
| App Intents and Shortcuts: send file/text/SMS, ring phone, battery, media, clipboard. Also runs from Spotlight on macOS 26 | M | 5, 9 |
| Services menu "Send to phone" and an `sms:` link handler | S | 5, 9 |
| Quick Look and "Show in Finder" for received files and attachments | S | 5 |
| Phone battery in the menu bar (optional) | S | 9 |
| Notification polish: dedupe by content, sound choice, mute an app from the Mac | S | 9 |
| Widgets and Control Center controls (prototype first: may not register without a team ID) | M–L | 5 |
| Focus filter to mute mirroring per Focus | S–M | 5 |
| VoiceOver pass and String Catalogs for localisation | M | 5 |

### Watch upstream

- **P-384 keys** for new identities (bug 529960; MRs in kde, android, ios). Test that a P-384 phone still connects.
- **Do Not Disturb plugin** (android!786, kde!1062): `kdeconnect.dnd`, a natural fit for Focus.
- **Phone stream volumes** (android!552, kde!854): would make ringer volume possible.
- **Resumable transfers** (meta#38) and **clipboard images** (meta#13): not specified yet.
- **Bluetooth** (Soduto #88, android!818): wait for it to settle.
- Android drops connections from untrusted networks and global IPv6 (meta#34): explain it in the UI.

### Longer term

- Move the main link off SecureTransport. Network.framework can't do KDE's TLS role inversion after a plaintext line; swift-nio-ssl is the realistic path (L).
- FSKit as a second Finder frontend over the existing phone-file transport, once the minimum macOS allows it. Keep NFS until then; File Provider and macFUSE are poor fits.

### Not possible

CallKit (Catalyst only), communication notifications with avatars and the data-protection keychain (need a provisioning profile), plugging into Messages.app, Live Activities, Handoff, phone as webcam or second display, locking the phone (no Android handler), controlling the phone's volume through `systemvolume` (Android doesn't accept it).
