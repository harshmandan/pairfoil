# 6. KDE Connect open issues and roadmap vs Pairfoil

Date: 2026-12-08. Read-only review. Nothing in the repo was changed.

## Sources and raw data

All raw data is in `/private/tmp/claude-501/s/857386860120/scratchpad/review/raw/`.

| Source | What I found | File |
| --- | --- | --- |
| GitLab `network/kdeconnect-kde` issues | 3 open (issues are mostly unused) | `issues-kde-1.json` |
| GitLab `network/kdeconnect-android` issues | 0 (issues off) | `issues-android-*.json` |
| GitLab `network/kdeconnect-ios` issues | 0 (issues off) | `issues-ios-*.json` |
| GitLab `network/kdeconnect-meta` issues | 20 open. **This is KDE's real cross-platform roadmap tracker.** | `meta-issues.json` |
| Open MRs | kde 38, android 42, ios 4, meta 1 | `mrs-*.json`, `meta-mrs.json` |
| Milestones | 401 without login (none public) | `milestones-*.json` |
| Bugzilla, product `kdeconnect`, open | 1026 bugs (861 UNCONFIRMED, 247 wishlist, 101 crash) | `bugzilla-kdeconnect.json` |
| Bugzilla, clustered | One line per bug, grouped by theme | `bugzilla-clustered.txt` |
| Protocol doc | `kdeconnect-meta/protocol.md` + JSON schemas | `meta-protocol.md`, `meta-tree.json`, `meta-commits.json` |
| Selected bug comments | 529960, 527537, 527538, 523376, 501352, 505461, 524179, 524876 ... | `bug-*-comments.json` |
| Android LAN code (for the private-address check) | `LanLinkProvider.kt`, `NetworkHelper.kt` | `android-*.kt` |
| community.kde.org/KDEConnect | Build and release docs only. No roadmap. | `wiki-kdeconnect.html` |

Bugzilla by component: android 359, common 319, windows 121, desktop 69, plasmoid 60, ios 44, messaging 26, **macos 22**, plasmamobile 6.
Bugs by year opened: 2026: 195, 2025: 148, 2024: 164, 2023: 151, older: the rest.

There is no published roadmap or milestone. The roadmap is the meta issues, the open MRs and recent commits to `protocol.md`.

Note: one kde issue, [#46 "Awareness: third-party native macOS implementation (KonnectMac)"](https://invent.kde.org/network/kdeconnect-kde/-/work_items/46) (May 2026), shows KDE knows about at least one other native Mac client. Its body is empty.

The clustering script is `/private/tmp/claude-501/s/857386860120/scratchpad/review/scripts/cluster.py`. It matches keywords in titles and puts each bug in its first matching theme. Counts are approximate.

## Protocol changes upstream (recent commits and open MRs)

Recent `protocol.md` commits (meta repo):

- 2026-11-21: new **MPRIS** properties (`rate`, `loopStatus`, `shuffle` documented); new **connectivity report** fields (`name`, `slot` per SIM).
- 2026-09-09: `kdeconnect.notification.request` `request: true` is **deprecated**. Initial sync now happens on connect.
- 2026-08-02: `specialKey` mapping documented (1-32).
- 2026-07-30: new `kdeconnect.runcommand.output` packet.
- 2026-03-08: `conversation` array (and `groupName`) added to `kdeconnect.notification`.
- 2025-12-27: discovery, connection and pairing documented.
- 2025-11-25: digitizer plugin.
- 2025-02-23: protocol version 8. 2025-01-21: `timestamp` in pair packets. Device IDs: 32-38 alphanumeric.

Open MRs that add or change packets:

| Change | MRs | New packets / effect |
| --- | --- | --- |
| Key upgrade P-256 to P-384 | [kde!1094](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/1094), [android!817](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/817), [ios!155](https://invent.kde.org/network/kdeconnect-ios/-/merge_requests/155), bug [529960](https://bugs.kde.org/show_bug.cgi?id=529960) | New peers will present secp384r1 certificates |
| Drop protocol v7 | [android!785](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/785) (draft) | v8 only |
| Do Not Disturb | [kde!1062](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/1062), [android!786](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/786) | `kdeconnect.dnd`, `kdeconnect.dnd.request` (enable, filter, named modes on Android 15+) |
| Lock the remote device from Android | [android!805](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/805) (and old !533) | Android will **send** `kdeconnect.lock.request` to desktops |
| Wake-on-LAN | [kde!1071](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/1071), [android!792](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/792), [meta#3](https://invent.kde.org/network/kdeconnect-meta/-/work_items/3) | `kdeconnect.wakeonlan` (desktop announces its MAC) |
| Displays and brightness | [kde!1088](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/1088), [android!808](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/808) | `kdeconnect.displays(.request)`, `kdeconnect.brightness(.request)` |
| Phone stream volumes from desktop | [kde!854](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/854), [android!552](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/552) | Ringer, alarm, notification volumes etc. |
| Geolocation (NMEA) | [kde!1032](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/1032), [android!529](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/529), [meta!12](https://invent.kde.org/network/kdeconnect-meta/-/merge_requests/12) | geolocation packets (schema in meta MR) |
| Reachability "ping/ack" | [kde!964](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/964), [android!654](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/654) | On-demand acknowledge, faster dead-peer detection |
| RDP screencast / remote desktop | [kde!996](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/996), [android!673](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/673), [android!670](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/670) | Capability negotiation for RDP |
| mDNS multicast answers | [kde!1080](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/1080), [kde!1085](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/1085) | Desktop-side discovery fix, no packet change |
| Custom devices across subnets / CIDR | [android!642](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/642), [android!448](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/448), [kde!953](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/953), [kde!993](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/993) | Behaviour only |
| Show rejected devices | [android!784](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/784), [meta#34](https://invent.kde.org/network/kdeconnect-meta/-/work_items/34) | UI only on Android |
| SMS read status, CLI attachments | [kde!1026](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/1026), [kde!1089](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/1089) | Desktop behaviour |
| Android as SMS client of another device | [android!798](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/798) | Android uses the SMS packets as a client (no change for Pairfoil) |
| Notification actions on D-Bus, OTP copy | [kde!1027](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/1027), [kde!1048](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/1048) | Desktop only |

Meta roadmap items with protocol impact but no MR yet: resume file transfers ([meta#38](https://invent.kde.org/network/kdeconnect-meta/-/work_items/38)), share with unpaired devices ([meta#35](https://invent.kde.org/network/kdeconnect-meta/-/work_items/35)), clipboard images ([meta#13](https://invent.kde.org/network/kdeconnect-meta/-/work_items/13)), MPRIS playback rate ([meta#12](https://invent.kde.org/network/kdeconnect-meta/-/work_items/12)), connectivity receiver on phones ([meta#1](https://invent.kde.org/network/kdeconnect-meta/-/work_items/1)), and the "new protocol wishlist" ([kde#2](https://invent.kde.org/network/kdeconnect-kde/-/work_items/2): update capabilities after the link is up).

## Themes

Counts are open Bugzilla bugs (first-match keyword clustering) plus related GitLab items.
Legend: **(a)** handled in Pairfoil, **(b)** Pairfoil likely has the same problem, **(c)** feature Pairfoil could add, **(d)** upstream change Pairfoil must follow.

### 1. Pairing and discovery reliability: 279 bugs (53 wishlist)

Largest theme. Mostly "can't find device", reconnect after sleep or network change, VPNs, firewalls, hotspots.

Representative: [516214](https://bugs.kde.org/show_bug.cgi?id=516214) (Android 1.34.4+ fails to discover on LAN, grave), [527538](https://bugs.kde.org/show_bug.cgi?id=527538) (macOS: phone stays disconnected after login until Refresh, mDNS socket failure), [524179](https://bugs.kde.org/show_bug.cgi?id=524179) (invisible after a link flap until restart), [521261](https://bugs.kde.org/show_bug.cgi?id=521261) (Android ignores discovery from public subnets). Meta: [meta#34](https://invent.kde.org/network/kdeconnect-meta/-/work_items/34).

- **(a)** Reconnect after network change and wake: `Core/Service/PairfoilService.swift:131-141` uses `NSWorkspace.didWakeNotification` and `NWPathMonitor` to redial paired devices. Covers 527538, 524179, 514470, 526688.
- **(a)** mDNS uses the system Bonjour stack (`NWBrowser`, `DNSServiceRegister` in `Core/Network/MDNSDiscovery.swift:110,347`), so the multicast-answer bugs fixed by kde!1080/!1085 don't apply.
- **(a)** Tailscale and connect by IP (`Core/Network/TailscaleDiscovery.swift`). Android accepts Tailscale's 100.64/10 and fd7a ULA addresses: `isPrivateAddress` includes CGNAT and unique-local (`raw/android-NetworkHelper.kt:88-94`).
- **(a)** Device ID and name rules match the protocol doc: `Core/Models/DeviceInfo.swift:203-213`. v8 only (`minimumProtocolVersion = 8`), so android!785 (drop v7) changes nothing.
- **(b)** Rejections are invisible. Android drops packets from a non-private source or on an untrusted network, without telling anyone (meta#34, android!784). A Mac user sees "phone never connects" with no hint. Android also rejects a *global* IPv6 source address. README says Pairfoil "works over IPv6"; check which source address it uses when dialling. Pairfoil could show a hint after N failed attempts ("Check KDE Connect's Trusted networks setting on the phone").
- **(c)** Connection diagnostics view (bugs [517829](https://bugs.kde.org/show_bug.cgi?id=517829), [529401](https://bugs.kde.org/show_bug.cgi?id=529401), [507969](https://bugs.kde.org/show_bug.cgi?id=507969)): show IP, port, which path (LAN, mDNS, Tailscale), and last error.
- **(d)** Reachability ack (kde!964 / android!654). If merged, use it to detect a dead phone faster than the current ~35 s.

### 2. Security and pairing verification: 6 bugs by keyword, but the most important theme for Pairfoil

Representative: [529960](https://bugs.kde.org/show_bug.cgi?id=529960) (upgrade to secp384r1, MRs in all three apps, opened 2026-12-06), [505461](https://bugs.kde.org/show_bug.cgi?id=505461) (verification key case differs between phone and PC), [501352](https://bugs.kde.org/show_bug.cgi?id=501352) (stale certificate used for verification key), [516591](https://bugs.kde.org/show_bug.cgi?id=516591).

- **(b) Pairfoil does not show KDE's verification key.** KDE v8 shows the first 8 hex characters of SHA-256(larger public key DER, smaller public key DER, pairing timestamp), upper case (`Vendor/kdeconnect-kde/core/backends/pairinghandler.cpp:188-209`). The phone shows this code, for example `2F48846B`. Pairfoil shows the phone certificate's SHA-256 fingerprint instead: `Core/Service/PairfoilService+Pairing.swift:81-82` ("Verification Key:\n\(fp.prefix(23))..."). The two never match, so a user can't check the pairing against the phone. Pairfoil already sends and checks `timestamp` (`Core/Network/DeviceConnection.swift:579-638`), so it has what it needs to compute the real code.
- **(d)** secp384r1: Pairfoil makes P-256 keys with `/usr/bin/openssl ecparam -name prime256v1` (`Core/Security/DeviceIdentity.swift:184`). Peers will soon present P-384 certificates. Pinning is by certificate SHA-256, so it should keep working, but test a P-384 peer through the SecureTransport handshake (`Core/Network/DeviceConnection.swift:324-339`). If upstream moves, switching new keys to `secp384r1` is a one-line change (LibreSSL supports it). Old pairings keep working because the existing key is kept.
- Risk, no MR yet: SecureTransport is TLS 1.2 only. If KDE ever requires TLS 1.3, Pairfoil's TLS layer has to move to Network.framework.
- **(a)** Clipboard never sends password-manager copies: `Features/Clipboard/ClipboardPlugin.swift:37-47,112` (covers macOS bug [494201](https://bugs.kde.org/show_bug.cgi?id=494201), "Exclude passwords ignored on macOS").
- **(a)** No SNI with the device ID (iOS bug [485323](https://bugs.kde.org/show_bug.cgi?id=485323)): no `SSLSetPeerDomainName` call.

### 3. File transfer and remote filesystem: 157 bugs (28 wishlist)

Representative: [503297](https://bugs.kde.org/show_bug.cgi?id=503297) (modification times reset), [440469](https://bugs.kde.org/show_bug.cgi?id=440469) (fails over 2 GiB), [528902](https://bugs.kde.org/show_bug.cgi?id=528902) and [524222](https://bugs.kde.org/show_bug.cgi?id=524222) (system proxy breaks transfers), [447508](https://bugs.kde.org/show_bug.cgi?id=447508) (send folders). Meta: [meta#36](https://invent.kde.org/network/kdeconnect-meta/-/work_items/36) (no progress on Windows/macOS), [meta#38](https://invent.kde.org/network/kdeconnect-meta/-/work_items/38) (resume), [meta#35](https://invent.kde.org/network/kdeconnect-meta/-/work_items/35) (unpaired sharing).

- **(a)** Progress, cancel, any size, unknown size, quarantine (README; `Features/Files/SharePlugin.swift`, `Core/Network/PayloadTransfer.swift:529`). This is exactly what meta#36 says the official Mac build lacks.
- **(a)** Raw BSD sockets, so a macOS system proxy should not interfere (528902, 524222). Not tested.
- **(a)** Phone as a Finder drive without sshfs/KIO, so the many Dolphin/sshfs bugs (e.g. [513949](https://bugs.kde.org/show_bug.cgi?id=513949) "too many SSH keys") don't apply.
- **(b)** Received files lose their dates. Pairfoil *sends* `creationTime` and `lastModified` (`SharePlugin.swift:266-274`) but never applies them to a received file. No `setAttributes` with dates exists in the code. Same as 503297, [424912](https://bugs.kde.org/show_bug.cgi?id=424912), [503168](https://bugs.kde.org/show_bug.cgi?id=503168).
- **(c)** Send a folder (447508, [474052](https://bugs.kde.org/show_bug.cgi?id=474052)): no directory handling in `SharePlugin.swift`. Could zip, or send files one by one.
- **(d)** Resume (meta#38) and one-off unpaired sharing (meta#35) will need new packet fields. Watch meta.

### 4. SMS and messaging: 60 bugs (15 wishlist)

Representative: [529347](https://bugs.kde.org/show_bug.cgi?id=529347) (dual SIM sends from wrong SIM), [401908](https://bugs.kde.org/show_bug.cgi?id=401908) and kde!1026 (read state), [514727](https://bugs.kde.org/show_bug.cgi?id=514727) (send attachments), [528225](https://bugs.kde.org/show_bug.cgi?id=528225) (alphanumeric senders merged), [525021](https://bugs.kde.org/show_bug.cgi?id=525021) (daemon aborts over ~990 conversations). Meta: [meta#22](https://invent.kde.org/network/kdeconnect-meta/-/work_items/22).

- **(a)** Dual SIM: sends `subID` of the conversation's SIM only when the phone reports more than one active SIM (`Features/Messages/SMSPlugin.swift:205-229`).
- **(a)** Read state: honours the phone's `read` field plus a local watermark (`SMSMessage.swift:107`, `SMSConversation.swift:60`, `SMSReadStateStore.swift`). Same goal as kde!1026.
- **(a)** OTP detection in texts and notifications (`Features/Notifications/OneTimeCode.swift`). Matches kde!1048, bugs [520107](https://bugs.kde.org/show_bug.cgi?id=520107), [513896](https://bugs.kde.org/show_bug.cgi?id=513896).
- **(a)** Background loading for big inboxes (`ViewModels/PairfoilAppModel.swift:332`). Worth a test with 1000+ threads (525021).
- **(c)** Send MMS with an attachment (514727, kde!1089). Not present: `sendSMS` sends text only.
- **(b?)** Check how Pairfoil groups alphanumeric senders and group threads (528225, [528032](https://bugs.kde.org/show_bug.cgi?id=528032)) and deleted threads ([524079](https://bugs.kde.org/show_bug.cgi?id=524079)). I did not verify these.
- **(d)** Telephony `sms` event and `messageBody` are deprecated. Pairfoil still handles them (`Features/Calls/TelephonyPlugin.swift:120-127`). Harmless; can be dropped later.

### 5. Notifications: 100 bugs (21 wishlist)

Representative: [529902](https://bugs.kde.org/show_bug.cgi?id=529902) (suppress duplicates shown by a desktop app), [527537](https://bugs.kde.org/show_bug.cgi?id=527537) (macOS: notifications fail, "legacy client"), [529520](https://bugs.kde.org/show_bug.cgi?id=529520) (macOS crash in notifications plugin), [411753](https://bugs.kde.org/show_bug.cgi?id=411753) (old notifications re-shown). Meta: [meta#16](https://invent.kde.org/network/kdeconnect-meta/-/work_items/16) (actions that make no sense on desktop).

- **(a)** Native `UNUserNotificationCenter`, so the macOS "legacy client" and Qt crash bugs don't apply.
- **(a)** Duplicate suppression when WhatsApp for Mac runs (`Features/Notifications/NativeNotificationFilter.swift`), `silent` handling for preexisting notifications (`NotificationPlugin.swift:351-370`), `conversation`/`groupName` (`NotificationPlugin.swift:403-434`), actions and inline reply.
- **(c)** Generalise duplicate suppression to other apps with Mac clients (Telegram, Signal, Slack), per 529902.
- **(c)** Per-app mute and "pause phone notifications for N minutes" ([404043](https://bugs.kde.org/show_bug.cgi?id=404043), [508971](https://bugs.kde.org/show_bug.cgi?id=508971)). I found no per-app filter in the code.
- **(c)** Follow macOS Focus: hold banners while a Focus is on. Pairs well with the DND plugin below.
- **(d)** `notification.request {request: true}` is deprecated. Pairfoil sends it on connect and uses the answer to prune stale banners (`NotificationPlugin.swift:177-189`). Android still answers today. If it stops, the prune step runs on the normal initial sync instead. Low risk, but don't rely on the answer. `cancel` in the same packet is still valid.
- Not possible on macOS: sending Mac notifications to the phone ([510367](https://bugs.kde.org/show_bug.cgi?id=510367)). Already in ROADMAP.

### 6. Clipboard: 48 bugs (15 wishlist)

Representative: [451258](https://bugs.kde.org/show_bug.cgi?id=451258) (images), [484409](https://bugs.kde.org/show_bug.cgi?id=484409) (sent on lock/unlock), [476552](https://bugs.kde.org/show_bug.cgi?id=476552) (sent when plugin re-enabled), [509915](https://bugs.kde.org/show_bug.cgi?id=509915) (Wi-Fi password leaked). Meta: [meta#13](https://invent.kde.org/network/kdeconnect-meta/-/work_items/13). Android: [android!779](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/779) (Shizuku auto-send), [android!407](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/407).

- **(a)** No resend on wake, unlock or connect: polling pauses while away and catches up silently (`ClipboardPlugin.swift:58-103`). Covers 484409, 476552, [482459](https://bugs.kde.org/show_bug.cgi?id=482459).
- **(a)** Password types never sent (see theme 2).
- **(c)** "Send clipboard now" action and keyboard shortcut ([522083](https://bugs.kde.org/show_bug.cgi?id=522083), [468691](https://bugs.kde.org/show_bug.cgi?id=468691)) for users who turn auto-sync off.
- **(d)** Image clipboard (meta#13). Needs a protocol change. ROADMAP lists it as not possible today; revisit if meta#13 moves.
- If android!779 (Shizuku) lands, the ROADMAP line "Send the phone's clipboard automatically: not possible" becomes partly wrong for Shizuku users.

### 7. Media control and volume: 49 bugs (17 wishlist)

Representative: [512901](https://bugs.kde.org/show_bug.cgi?id=512901) and [496580](https://bugs.kde.org/show_bug.cgi?id=496580) (macOS: media not picked up), [414513](https://bugs.kde.org/show_bug.cgi?id=414513) (out of sync at faster speeds), [429385](https://bugs.kde.org/show_bug.cgi?id=429385) (control phone volume from desktop). Meta: [meta#12](https://invent.kde.org/network/kdeconnect-meta/-/work_items/12).

- **(a)** Mac Now Playing to the phone, with artwork and volume (`Features/Media/MacMediaPlugin.swift`, `MacVolumePlugin.swift`). This is what the official macOS build lacks (512901, 496580).
- **(c/d)** MPRIS `rate`, `loopStatus`, `shuffle`: neither `MacMediaPlugin.swift` nor `MediaControlPlugin.swift` reads or sends them. Sending `rate` fixes the progress bar drift on the phone at 1.5x/2x (414513, meta#12).
- **(d)** Phone stream volumes (kde!854, android!552). If merged, ringer and notification volume become controllable. ROADMAP says "Change ringer or notification volume: not possible"; update then.

### 8. Remote input and presenter: 78 bugs (16 wishlist)

Representative: [462849](https://bugs.kde.org/show_bug.cgi?id=462849) (non-ASCII input), [525034](https://bugs.kde.org/show_bug.cgi?id=525034) (Caps Lock changes case), [529308](https://bugs.kde.org/show_bug.cgi?id=529308) and [522582](https://bugs.kde.org/show_bug.cgi?id=522582) (desktop keyboard to phone), [391083](https://bugs.kde.org/show_bug.cgi?id=391083) (special keys). Meta: [meta#33](https://invent.kde.org/network/kdeconnect-meta/-/work_items/33).

- **(a)** Text is typed with `keyboardSetUnicodeString`, so accents, Cyrillic, CJK and Caps Lock state work (`Features/Input/InputSynthesizer.swift:177-184`). `specialKey` table matches the documented 1-32 mapping (`InputSynthesizer.swift:32-66`).
- **(b, probable)** The same loop sends one UTF-16 unit per event. An emoji (a surrogate pair) becomes two events with half a character each, which most apps show as garbage. It also posts key-down only, with virtual key 0 (the "A" key). With a modifier from the phone (Cmd+C typed as `key:"c", super:true`), apps that read key codes see Cmd+A. Test both.
- **(c)** Mac keyboard to the phone (`mousepad.request` outgoing). Already in ROADMAP "Later".
- **(c)** Digitizer (drawing tablet). Already in ROADMAP "Later"; schema `kdeconnect.digitizer(.session)` is in meta.

### 9. Run command, lock, find my phone, telephony: 23 + 9 + 8 bugs

Representative: [465025](https://bugs.kde.org/show_bug.cgi?id=465025) (run commands broken on macOS), [512641](https://bugs.kde.org/show_bug.cgi?id=512641) (trigger commands from intents), [526013](https://bugs.kde.org/show_bug.cgi?id=526013) (place and hang up calls). Meta: [meta#32](https://invent.kde.org/network/kdeconnect-meta/-/work_items/32) (ring through DND).

- **(a)** Run commands and Mac Shortcuts work; `kdeconnect.runcommand.output` is supported (`Features/Commands/RunCommandPlugin.swift:14`, `DeviceInfo.swift:155`).
- **(c/d) The phone will be able to lock the Mac.** android!805 adds a "Lock" entry that sends `kdeconnect.lock.request` to the remote device. Pairfoil only *sends* `lock.request` and *receives* `lock` (`Features/Device/LockDevicePlugin.swift`, `DeviceInfo.swift:89,136`). It does not list `kdeconnect.lock.request` as incoming and never sends its own `kdeconnect.lock` state. Adding this is small: lock code already exists in `Features/Device/AwayLock.swift`.
- ROADMAP "Lock the phone from the Mac: not possible" is still true; android!805 is the other direction.

### 10. Battery, CPU and performance: 18 bugs

Representative: [514881](https://bugs.kde.org/show_bug.cgi?id=514881) (60 wake-ups/s), [524027](https://bugs.kde.org/show_bug.cgi?id=524027) (100% CPU when phone disconnects), [499267](https://bugs.kde.org/show_bug.cgi?id=499267) and [443998](https://bugs.kde.org/show_bug.cgi?id=443998) (low battery / charged alerts).

- **(a)** Idle cost is a product principle; the clipboard timer only runs while a device is connected and someone is at the Mac.
- **(c)** Battery alerts: already "Coming next" in ROADMAP. `battery.request` is deprecated; Pairfoil doesn't send it (good).
- **(d)** Connectivity report now has `name` and `slot` per SIM. `Features/Device/ConnectivityReportPlugin.swift` reads only type and strength. Pairfoil asks users to name SIMs by hand (`PhoneSIM.swift`); it could prefill from `name`.

### 11. Bluetooth: 21 bugs

Representative: [525160](https://bugs.kde.org/show_bug.cgi?id=525160) (RFCOMM server breaks BT audio), [513536](https://bugs.kde.org/show_bug.cgi?id=513536) (audio stutter), [527474](https://bugs.kde.org/show_bug.cgi?id=527474) (clipboard one way over BT), [android!818](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/818).

- Pairfoil has no Bluetooth backend, so none of these apply. Upstream's BT backend is still beta and causes headset problems. Not worth copying now.

### 12. New feature requests and roadmap (meta), as Mac candidates

| Item | Mac fit |
| --- | --- |
| DND plugin (kde!1062, android!786) | Good. Show phone DND in the menu bar, toggle it from the Mac, or offer a Shortcuts action so a Mac Focus can switch phone DND. macOS has no public API to set Focus, but Shortcuts automations can call Pairfoil. |
| Wake-on-LAN (meta#3) | Fair. Announce the Mac's MAC in `kdeconnect.wakeonlan`. Macs wake from sleep with "Wake for network access", not from shutdown. |
| Displays/brightness (kde!1088) | Weak. Mac brightness needs private APIs. |
| Geolocation (kde!1032) | Weak. macOS has no way to feed an external GPS to Core Location. |
| RDP remote desktop (kde!996) | Weak for Pairfoil's size goals. macOS has Screen Sharing (VNC) already. |
| Connectivity receiver on phone (meta#1) | Nothing for Pairfoil to do. |
| Unpaired one-off share (meta#35) | Good fit with the Share extension once the protocol exists. |
| Apple Shortcuts integration ([472069](https://bugs.kde.org/show_bug.cgi?id=472069), iOS) | Already planned in Pairfoil ROADMAP. |

### 13. Crashes and platform-only bugs: 101 crash-severity bugs overall, 163 "other"

Most crashes are in the Qt daemon, D-Bus or plasmashell. They don't carry over to a Swift app. The macOS component (22 bugs) is mostly things Pairfoil already solves natively: no listening ports ([492297](https://bugs.kde.org/show_bug.cgi?id=492297)), D-Bus errors after sleep ([463636](https://bugs.kde.org/show_bug.cgi?id=463636)), invisible dark-mode icon ([416049](https://bugs.kde.org/show_bug.cgi?id=416049)), softlocks ([517348](https://bugs.kde.org/show_bug.cgi?id=517348)). These are good material for Pairfoil's "why this app" story.

## Top 10 for a Mac client

1. **Verification key mismatch (b, security).** Pairfoil shows a certificate fingerprint, the phone shows KDE's 8-character key. Users can't verify pairing. Compute the v8 key from both public keys and the pair timestamp. `PairfoilService+Pairing.swift:81`; upstream `pairinghandler.cpp:188`. Context: [505461](https://bugs.kde.org/show_bug.cgi?id=505461).
2. **secp384r1 keys (d).** MRs in kde, android and ios at once ([529960](https://bugs.kde.org/show_bug.cgi?id=529960)). Test a P-384 peer against the SecureTransport handshake; consider generating P-384 for new identities (`DeviceIdentity.swift:184`).
3. **Accept `kdeconnect.lock.request` (c/d).** [android!805](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/805) lets the phone lock the desktop. Pairfoil would ignore it today. Small change using `AwayLock.swift`.
4. **Do Not Disturb plugin (c/d).** [android!786](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/786) / [kde!1062](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/1062). Natural fit with macOS Focus and Shortcuts.
5. **Silent connection rejections (b).** Android drops a Mac on a public or untrusted network without telling anyone ([meta#34](https://invent.kde.org/network/kdeconnect-meta/-/work_items/34), [521261](https://bugs.kde.org/show_bug.cgi?id=521261), [516214](https://bugs.kde.org/show_bug.cgi?id=516214)). Add a hint and a small diagnostics panel; check the IPv6 source address.
6. **Keep file dates on received files (b).** [503297](https://bugs.kde.org/show_bug.cgi?id=503297). Apply `lastModified`/`creationTime` in `SharePlugin.handlePayload`.
7. **MPRIS `rate`, `loopStatus`, `shuffle` (c/d).** New in protocol.md (2026-11). Fixes progress drift at non-1x speed ([meta#12](https://invent.kde.org/network/kdeconnect-meta/-/work_items/12)).
8. **Remote input edge cases (b, probable).** Emoji split into surrogate halves, and modifier shortcuts sent with key code 0 (`InputSynthesizer.swift:177-184`). Test before fixing.
9. **Phone stream volumes (d).** [android!552](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/552) / [kde!854](https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/854) would make ringer volume possible; update ROADMAP's "not possible" list if merged.
10. **Resume transfers and clipboard images (d).** [meta#38](https://invent.kde.org/network/kdeconnect-meta/-/work_items/38) and [meta#13](https://invent.kde.org/network/kdeconnect-meta/-/work_items/13) are the next protocol extensions in files and clipboard. Nothing to build until they're specified, but both change ROADMAP lines.

Also worth doing, smaller: MMS attachments when sending ([514727](https://bugs.kde.org/show_bug.cgi?id=514727)), SIM names from the connectivity report's `name`/`slot`, sending folders, per-app notification mute, wider duplicate suppression ([529902](https://bugs.kde.org/show_bug.cgi?id=529902)), Wake-on-LAN announce.

## Things I did not verify

- P-384 handshake through SecureTransport: reasoned, not tested (read-only task).
- Emoji and modifier behaviour in remote input: read from code, not run.
- SMS thread grouping for alphanumeric senders and group threads.
- Which local address Pairfoil uses when it dials over IPv6.
