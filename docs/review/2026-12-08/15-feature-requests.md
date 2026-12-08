# 15. Feature requests the earlier reviews missed, Recent Photos, and Chrome tabs

Date: 2026-12-08. Read-only review. Nothing was posted on GitHub or GitLab. Nothing in the repo was changed except this file.

**Pairfoil state used.** `main` at `9b97d34` (P0–P2 plus remote control merged, PRs #6–#11), `CHECKLIST.md` and `next.md` as of this afternoon, and `ROADMAP.md`. The repo changed during this review: `fix/p2` was merged to `main`, and a `feature/recent-photos` worktree appeared, with no commits beyond `main` yet. CHECKLIST now lists "Recent Photos in the menu bar … in progress". Code paths below are relative to `Pairfoil/` on `main`.

**Data fetched fresh today.** Raw files are in `/private/tmp/claude-501/s/857386860120/scratchpad/fr/`:
- `fork-issues.json`: all 47 issues of sannidhyaroy/Soduto, open and closed.
- `up-issues.json`: all 35 issues of soduto/Soduto, open and closed. The earlier review only had the 21 open ones.
- `disc-sannidhyaroy.json`: all 15 discussions. soduto/Soduto has none.
- `bz-wish.json`: 247 open wishlist bugs in Bugzilla product `kdeconnect`.
- `meta-open.json`: 20 open kdeconnect-meta issues.
- `android/`: the Android SFTP plugin sources and the repo tree.

**Legend.**

| Status | Meaning |
|---|---|
| **Has** | Pairfoil already does it. |
| **Partial** | Pairfoil does part of it. |
| **Planned** | Open item in CHECKLIST.md or ROADMAP.md. |
| **In progress** | Being built now. |
| **Watch** | next.md "Watch upstream". |
| **No** | next.md "Decided against", or ROADMAP "Not possible". |
| **Missing** | Not done, not planned. |
| **Upstream** | Needs a KDE packet or phone-side change that doesn't exist yet. |

The Stock? column says whether it works with stock KDE Connect for Android and no extra phone app: Yes, Partial or No.

---

## Task 1: Every feature request

### 1a. Soduto (both repos, all issues and discussions)

Bugs, build problems, "is it maintained?" threads and the maintainer's chores are left out: fork #7–#13, #20, #24, #26, #27, #32, #39, #40, #43, #45, #47, #48, #69, #72, #74, #75, #81, #82 and up #2–#4, #7, #9, #14, #15, #17, #20, #24–#27, #29–#31, #33–#36, #38.

| Link | Request | Pairfoil | Stock? |
|---|---|---|---|
| [fork#44](https://github.com/sannidhyaroy/Soduto/issues/44) | Gallery view of the phone's DCIM, Photos-like | **In progress** (`feature/recent-photos`). See Task 2. | Yes (SFTP) |
| [fork#2](https://github.com/sannidhyaroy/Soduto/issues/2) | Pick the only device automatically on menu-bar drop | **Has**: popover drop sends to the primary device (`UI/MenuBar/MenuBarView.swift:121`) | Yes |
| [fork#4](https://github.com/sannidhyaroy/Soduto/issues/4) | Custom notification sound | **Has** (Settings › Notifications) | Yes |
| [fork#5](https://github.com/sannidhyaroy/Soduto/issues/5), [D#52](https://github.com/sannidhyaroy/Soduto/discussions/52), [fork#78](https://github.com/sannidhyaroy/Soduto/issues/78)–[80](https://github.com/sannidhyaroy/Soduto/issues/80) | Sync DND / Focus both ways | **Planned**: waits for kde!1062 / android!786. Focus filter **Has**. | No, until merged |
| [fork#6](https://github.com/sannidhyaroy/Soduto/issues/6), [fork#31](https://github.com/sannidhyaroy/Soduto/issues/31) | Whole chat thread, not only the last line | **Has** (`conversation` lines) | Yes |
| [fork#15](https://github.com/sannidhyaroy/Soduto/issues/15), [up#18](https://github.com/soduto/Soduto/issues/18) | Homebrew | **Has** (cask) | – |
| [fork#17](https://github.com/sannidhyaroy/Soduto/issues/17) | Android app icon on banners | **No** (ROADMAP "Not possible") | No |
| [fork#21](https://github.com/sannidhyaroy/Soduto/issues/21) | Run commands | **Has** | Yes |
| [fork#30](https://github.com/sannidhyaroy/Soduto/issues/30) | List view in the file browser | **Has** structurally: Finder drive | Yes |
| [fork#37](https://github.com/sannidhyaroy/Soduto/issues/37) | Multi-select in the share extension | **Has** | Yes |
| [fork#42](https://github.com/sannidhyaroy/Soduto/issues/42), [up#28](https://github.com/soduto/Soduto/issues/28) | Transfer progress and a "done" notice | **Has** | Yes |
| [fork#51](https://github.com/sannidhyaroy/Soduto/issues/51) | Update channels (stable/beta/nightly) | **Missing**: one feed, `App/Updates/ReleaseFeed.swift` has no channel | Yes |
| [fork#54](https://github.com/sannidhyaroy/Soduto/issues/54) | Regex or keyword filter for notifications | **Partial**: per-app mute, content dedupe, silent progress updates. No text filter. | Yes |
| [fork#55](https://github.com/sannidhyaroy/Soduto/issues/55) | Group banners by thread | **Has** (`threadIdentifier`, `NotificationPlugin.swift:584`) | Yes |
| [fork#63](https://github.com/sannidhyaroy/Soduto/issues/63), [up#11](https://github.com/soduto/Soduto/issues/11) | Right-click / Share menu "send to phone" | **Has** (Services + Share extension) | Yes |
| [fork#66](https://github.com/sannidhyaroy/Soduto/issues/66) | Digitizer (phone as drawing tablet) | **Planned** (ROADMAP "Later") | Yes |
| [fork#73](https://github.com/sannidhyaroy/Soduto/issues/73) | Virtual HID tablet, pressure in every app | **Missing, not feasible**: needs a DriverKit entitlement; same class as next.md "Not possible" | No |
| [fork#71](https://github.com/sannidhyaroy/Soduto/issues/71) | Per-direction plugin toggles | **Partial**: per-device plugin switches, clipboard auto-send toggle | Yes |
| [fork#76](https://github.com/sannidhyaroy/Soduto/issues/76), [D#36](https://github.com/sannidhyaroy/Soduto/discussions/36) | CLI / Shortcuts (open phone files, send files) | **Has**: 8 App Intents (`App/Intents/PhoneIntents.swift`), including OpenPhoneDrive and SendFile, usable with `shortcuts run` | Yes |
| [fork#87](https://github.com/sannidhyaroy/Soduto/issues/87), [up#32](https://github.com/soduto/Soduto/issues/32) | Bluetooth transport | **Watch** (next.md) | Partial (KDE BT is beta) |
| [up#1](https://github.com/soduto/Soduto/issues/1) | macOS 10.11 support | **No** (macOS 15+) | – |
| [up#5](https://github.com/soduto/Soduto/issues/5) | Media control | **Has**, both ways | Yes |
| [up#6](https://github.com/soduto/Soduto/issues/6) | Clipboard sync | **Has** | Yes |
| [up#10](https://github.com/soduto/Soduto/issues/10) | Battery % in the menu bar | **Has** (optional) | Yes |
| [up#13](https://github.com/soduto/Soduto/issues/13) | Apple Silicon build | **Has** (universal) | – |
| [up#16](https://github.com/soduto/Soduto/issues/16) | Notification mirroring | **Has** | Yes |
| [up#21](https://github.com/soduto/Soduto/issues/21) | Turn clipboard sync off | **Has** | Yes |
| [up#22](https://github.com/soduto/Soduto/issues/22) | Choose the download folder | **Has** (`Plugins/Share/DownloadFolder.swift`) | Yes |
| [up#23](https://github.com/soduto/Soduto/issues/23), [up#37](https://github.com/soduto/Soduto/issues/37) | Image clipboard | **No** (ROADMAP), **Watch** meta#13 | No |

Soduto README roadmap items that aren't issues, for completeness:
- Proximity Media (pause the Mac's media when the phone leaves) is **Missing** and cheap. Hook `Core/Daemon/AwayLock.swift` into the existing `CallMediaPauser`.
- "Shake to send" is N/A.
- Mac notifications to the phone are **No**.

### 1b. kdeconnect-meta open issues (20)

| Link | Request | Pairfoil | Stock? |
|---|---|---|---|
| [meta#38](https://invent.kde.org/network/kdeconnect-meta/-/work_items/38) | Resume interrupted transfers | **Watch** (next.md) | No |
| [meta#36](https://invent.kde.org/network/kdeconnect-meta/-/work_items/36) | Transfer progress on macOS | **Has** | Yes |
| [meta#35](https://invent.kde.org/network/kdeconnect-meta/-/work_items/35) | Share with unpaired devices | **Upstream** | No |
| [meta#34](https://invent.kde.org/network/kdeconnect-meta/-/work_items/34) | Tell the user a device was rejected | **Has** (diagnostics panel) | Yes |
| [meta#16](https://invent.kde.org/network/kdeconnect-meta/-/work_items/16) | Hide notification actions that make no sense on a desktop | **Missing** (small: hide "Mark as read"/"Archive"-style actions per app?) | Yes |
| [meta#13](https://invent.kde.org/network/kdeconnect-meta/-/work_items/13) | Clipboard images | **Watch** | No |
| [meta#12](https://invent.kde.org/network/kdeconnect-meta/-/work_items/12) | MPRIS playback rate | **Has** | Yes |
| [meta#6](https://invent.kde.org/network/kdeconnect-meta/-/work_items/6) | Remote filesystem the other way (browse the Mac) | **Upstream**: Android has no SFTP client | No |
| [meta#4](https://invent.kde.org/network/kdeconnect-meta/-/work_items/4) | Phone screen mirroring | **No** (next.md). See scrcpy in 1d. | No (Partial with ADB) |
| [meta#3](https://invent.kde.org/network/kdeconnect-meta/-/work_items/3) | Wake-on-LAN | **Missing / Upstream** (kde!1071, android!792 open) | No, until merged |
| [meta#1](https://invent.kde.org/network/kdeconnect-meta/-/work_items/1) | Phone shows the desktop's connectivity | **Upstream** (phone has no receiver) | No |
| [meta#33](https://invent.kde.org/network/kdeconnect-meta/-/work_items/33), [#37](https://invent.kde.org/network/kdeconnect-meta/-/work_items/37), [#32](https://invent.kde.org/network/kdeconnect-meta/-/work_items/32), [#29](https://invent.kde.org/network/kdeconnect-meta/-/work_items/29), [#24](https://invent.kde.org/network/kdeconnect-meta/-/work_items/24), [#22](https://invent.kde.org/network/kdeconnect-meta/-/work_items/22), [#31](https://invent.kde.org/network/kdeconnect-meta/-/work_items/31), [#25](https://invent.kde.org/network/kdeconnect-meta/-/work_items/25), [#23](https://invent.kde.org/network/kdeconnect-meta/-/work_items/23) | Android UI, or KDE desktop internals (D-Bus, systemd-resolved) | N/A | – |

### 1c. KDE Bugzilla wishlist (247 open): items that matter to a Mac client

These 119 bugs are relevant to a Mac client. The other 128 are listed by ID in the Appendix.

**Already in Pairfoil (Has / Partial):**

| Bug(s) | Request | Pairfoil |
|---|---|---|
| [393448](https://bugs.kde.org/393448) | Lock the computer when you walk away | Has (AwayLock) |
| [336726](https://bugs.kde.org/336726) | Pairing-request spam | Has (P0 limits on unpaired connections) |
| [436980](https://bugs.kde.org/436980) | Snooze or cancel phone alarms | Has: the alarm's notification actions are forwarded |
| [448109](https://bugs.kde.org/448109), [448282](https://bugs.kde.org/448282), [527764](https://bugs.kde.org/527764), [470775](https://bugs.kde.org/470775) | Send text or links both ways; open received links | Has |
| [451404](https://bugs.kde.org/451404), [529308](https://bugs.kde.org/529308) | Type on the phone from the PC; non-ASCII | Has (`Plugins/RemoteKeyboard/`). 529308's CJK case is worth a real-phone test |
| [472907](https://bugs.kde.org/472907), [512379](https://bugs.kde.org/512379) | Connect over VPN or NAT | Has (Tailscale) |
| [472920](https://bugs.kde.org/472920), [516591](https://bugs.kde.org/516591), [525654](https://bugs.kde.org/525654) | Per-device plugin choices | Has / Partial |
| [509996](https://bugs.kde.org/509996), [426096](https://bugs.kde.org/426096) | Buttons that run commands, with feedback | Has (run command + output) |
| [517901](https://bugs.kde.org/517901), [528973](https://bugs.kde.org/528973) | Battery % in the tray | Has |
| [373684](https://bugs.kde.org/373684) | Carrier signal | Has |
| [392164](https://bugs.kde.org/392164), [522083](https://bugs.kde.org/522083), [468691](https://bugs.kde.org/468691) | Send-clipboard button and shortcut | Has (Send Clipboard + an App Intent, which can take a Shortcuts key) |
| [432554](https://bugs.kde.org/432554), [438505](https://bugs.kde.org/438505), [518104](https://bugs.kde.org/518104), [439648](https://bugs.kde.org/439648), [451189](https://bugs.kde.org/451189) | Click to open, multi-file send, send from the tray, phone as a drive, native share | Has |
| [439385](https://bugs.kde.org/439385), [475570](https://bugs.kde.org/475570), [510069](https://bugs.kde.org/510069), [507969](https://bugs.kde.org/507969), [517829](https://bugs.kde.org/517829), [358440](https://bugs.kde.org/358440), [518113](https://bugs.kde.org/518113), [436507](https://bugs.kde.org/436507), [460304](https://bugs.kde.org/460304) | Refresh, add by address, show IP, connectivity analysis, firewall / client-isolation hints | Has (auto-reconnect, connect by IP/name, diagnostics panel) |
| [473829](https://bugs.kde.org/473829) | Device type | Has |
| [482459](https://bugs.kde.org/482459) | Don't send the clipboard on lock | Has |
| [484135](https://bugs.kde.org/484135), [520107](https://bugs.kde.org/520107) | Parse notification content; OTP copy | Has (OTP) |
| [504361](https://bugs.kde.org/504361), [425297](https://bugs.kde.org/425297) | Name the playing app; cover art to the phone | Has |
| [505252](https://bugs.kde.org/505252), [402350](https://bugs.kde.org/402350) | CLI: battery, SMS | Partial (Shortcuts: Get Battery, Send SMS; no "read SMS") |
| [508971](https://bugs.kde.org/508971), [404043](https://bugs.kde.org/404043) | More notification control; silence for a while | Partial (mute app, sound, Focus filter; no "pause for 1 h" button) |
| [529902](https://bugs.kde.org/529902) | Suppress duplicates shown by a desktop app | Partial (WhatsApp only, `NativeNotificationFilter.swift`) |
| [519109](https://bugs.kde.org/519109) | Clipboard filter | Partial (password-manager types skipped; no pattern filter) |
| [359313](https://bugs.kde.org/359313), [493760](https://bugs.kde.org/493760) | Notification / SMS count on the icon | Has |
| [401908](https://bugs.kde.org/401908) | Replying marks the SMS read on the phone | Partial (local read watermark; phone can't be told) |
| [359857](https://bugs.kde.org/359857) | More options when a call comes in | Partial (pause media, silence) |
| [483989](https://bugs.kde.org/483989) | Remember offline peers and their last battery | Has (last seen and last battery charge kept, per `PairfoilService+Forgetting.swift:36`) |
| [479722](https://bugs.kde.org/479722), [512629](https://bugs.kde.org/512629), [523273](https://bugs.kde.org/523273) | Report the Mac's battery; media keys; copy SMS timestamps | Has / Has / Missing (trivial) |
| [472069](https://bugs.kde.org/472069), [506460](https://bugs.kde.org/506460) | Shortcuts integration; tagged releases | Has |
| [447508](https://bugs.kde.org/447508), [474052](https://bugs.kde.org/474052) | Send folders | **Partial**: refused with a message (`SharePlugin.swift:287`). See 1d #3. |

**Planned, decided against, or upstream-blocked:**

| Bug(s) | Request | Pairfoil |
|---|---|---|
| [394712](https://bugs.kde.org/394712) | DND following Android | Planned (DND plugin) |
| [445511](https://bugs.kde.org/445511) | Phone as a graphics tablet | Planned (digitizer) |
| [509318](https://bugs.kde.org/509318) | Choose which browser tab plays | Planned ("Every player on the Mac", ROADMAP Later) |
| [413430](https://bugs.kde.org/413430), [436461](https://bugs.kde.org/436461) | Unlock the PC with the phone | No (ROADMAP) |
| [410149](https://bugs.kde.org/410149), [526013](https://bugs.kde.org/526013), [501807](https://bugs.kde.org/501807) | Place, answer or hang up calls; `tel:` | No / Upstream (no dial packet) |
| [492614](https://bugs.kde.org/492614) | Send the phone's clipboard automatically | No (Android 10+) |
| [429385](https://bugs.kde.org/429385) | Phone ringer / stream volume | No, Watch android!552 |
| [451258](https://bugs.kde.org/451258) | Image clipboard | No, Watch meta#13 |
| [391624](https://bugs.kde.org/391624) | Screen sharing | No (next.md). scrcpy idea below |
| [394547](https://bugs.kde.org/394547) | Use the phone camera | No: upstream *removed* its photo plugin (android!398, 2023). next.md: no webcam |
| [362990](https://bugs.kde.org/362990), [374017](https://bugs.kde.org/374017), [477564](https://bugs.kde.org/477564), [385875](https://bugs.kde.org/385875), [451360](https://bugs.kde.org/451360) | Phone as mic, audio streaming, gamepad, multitouch gestures, touchpad mode | Upstream (no packets) |
| [393664](https://bugs.kde.org/393664) | Wake-on-LAN | Upstream (kde!1071 / android!792) |
| [449995](https://bugs.kde.org/449995), [429147](https://bugs.kde.org/429147), [453370](https://bugs.kde.org/453370), [461545](https://bugs.kde.org/461545) | USSD, hotspot toggle, brightness sync, phone GPS | Upstream. GPS is also No on macOS: Core Location can't take an external source |
| [451375](https://bugs.kde.org/451375), [408903](https://bugs.kde.org/408903), [464654](https://bugs.kde.org/464654) | SMS delivery reports, read receipts, RCS | Upstream / No (Android exposes no RCS API) |
| [469874](https://bugs.kde.org/469874), [470755](https://bugs.kde.org/470755), [472146](https://bugs.kde.org/472146) | Unpaired one-off share, command parameters, compression | Upstream |
| [415397](https://bugs.kde.org/415397), [481510](https://bugs.kde.org/481510) | Continue a YouTube video on the other device; switch browser tabs remotely | Upstream for a real hand-off. Tab switching on the Mac could be a built-in run command (see 1d) |
| [383384](https://bugs.kde.org/383384) | Don't send desktop notifications to the phone while the screen is on | No (Mac → phone notifications impossible) |

**Missing and feasible with stock KDE Connect.** These are ranked in 1d. Bugs:
- [422503](https://bugs.kde.org/422503) queue for offline
- [420068](https://bugs.kde.org/420068) / [367726](https://bugs.kde.org/367726) backup and sync
- [474252](https://bugs.kde.org/474252) / [392101](https://bugs.kde.org/392101) / [410360](https://bugs.kde.org/410360) pause or soft-disconnect
- [484396](https://bugs.kde.org/484396) scrcpy
- [443998](https://bugs.kde.org/443998) charged-to-X% alert
- [492946](https://bugs.kde.org/492946) Mac-side trusted networks
- [424889](https://bugs.kde.org/424889) / [452676](https://bugs.kde.org/452676) plugins off by default for new devices
- [468660](https://bugs.kde.org/468660) / [456158](https://bugs.kde.org/456158) confirm or Touch ID before commands or input
- [504277](https://bugs.kde.org/504277) dark mode, [517485](https://bugs.kde.org/517485) sleep timer and [481510](https://bugs.kde.org/481510) tab switching, all as built-in run commands
- [342267](https://bugs.kde.org/342267) print received files
- [418412](https://bugs.kde.org/418412) / [476684](https://bugs.kde.org/476684) / [476685](https://bugs.kde.org/476685) presenter pointer speed and laser look
- [458735](https://bugs.kde.org/458735) custom click action
- [459678](https://bugs.kde.org/459678) contacts into macOS Contacts
- [486761](https://bugs.kde.org/486761) hide spam / unknown senders
- [464071](https://bugs.kde.org/464071) packet stats in diagnostics
- [420060](https://bugs.kde.org/420060) hide OTPs in the list
- [360961](https://bugs.kde.org/360961) clipboard length cap
- [422768](https://bugs.kde.org/422768) reorder Mac commands

### 1d. Missing features ranked by value for a Mac user (stock KDE Connect only)

| # | Feature | Sources | Effort | Why |
|---|---|---|---|---|
| 1 | **Recent photos and screenshots in the menu bar** | fork#44; ChromeOS Phone Hub | 3–5 d | The most "Apple-like" missing piece. It already runs on the existing SFTP client. In progress; see Task 2. |
| 2 | **Import new photos to the Mac** (one-way, "new since last import", into a chosen folder) | 420068, 367726 | 2–3 d after #1 | Reuses #1's scanner. Image Capture-style import without a cable. |
| 3 | **Send folders** by uploading over SFTP into `Download/<folder>` (or zip as a fallback) instead of refusing | 447508, 474052 | 1–2 d | Today a dropped folder is refused. The SFTP upload path (temp name, then rename) already exists. |
| 4 | **Queue sends for an offline phone**: files, texts, links sent when it reconnects, with a visible queue | 422503 | 1–2 d | Common "I'll send it now and forget" case. Fits the share extension and Services menu. |
| 5 | **Pause Pairfoil for 1 h / until tomorrow**: no clipboard out, notifications held. Also "pause media when phone leaves" (Soduto roadmap). | 474252, 404043, 392101 | 1 d | Privacy during screen-sharing and meetings. Focus filter covers part of it, but a one-click pause is clearer. |
| 6 | **Notification keyword filter** ("hide notifications containing …" per app) | fork#54, 519109 | 1 d | WhatsApp "Sending media…" style noise. Per-app mute is too coarse. |
| 7 | **Mirror the phone with scrcpy** when ADB mode is set up and `scrcpy` is installed: one button | 484396, 391624, meta#4 | 0.5–1 d | Power users already have ADB configured for the drive. Nothing to install on the phone, though it needs Developer options. |
| 8 | **More built-in run commands** like Keep Mac awake: Toggle Dark Mode, Sleep Mac in 30 min, Next/Previous browser tab, Mute Mac | 504277, 517485, 481510 | 0.5 d each | Users get these on the phone without writing shell. Same mechanism as `KeepAwake.swift`. |
| 9 | **Mac-side trusted networks**: only discover and connect on chosen Wi-Fi networks | 492946 | 1 d | Privacy on public Wi-Fi. KDE's phone side has it; the Mac side doesn't. |
| 10 | **"Charged to X%" alert**, next to low-battery | 443998, ROADMAP "fully charged" | 0.5 d | ROADMAP still promises "Phone fully charged". Only low-battery shipped. |
| 11 | **Plugins off by default for new devices** (a template) | 424889, 452676 | 0.5 d | Needed once tablets or a second phone pair. |
| 12 | **Touch ID / confirmation before phone-triggered commands or remote input** (optional) | 468660, 456158 | 0.5–1 d | Defence if the phone is stolen while unlocked. |
| 13 | **Beta update channel** | fork#51 | 0.5 d | Lets testers get builds early without hurting stable. |
| 14 | Generalise native-app dedupe beyond WhatsApp (Telegram, Signal, Slack Mac apps) | 529902 | 0.5 d | Small. |
| 15 | Hide nonsensical notification actions | meta#16 | 0.5 d | Polish. |
| 16 | Presenter pointer speed and laser colour/size | 418412, 476684/5 | 0.5 d | Polish. |
| 17 | Print received files (a "Print" action, or an auto-print folder) | 342267 | 0.5 d | Niche. |
| 18 | Export phone contacts to macOS Contacts | 459678 | 1 d | Niche. Writing to Contacts needs a permission prompt. |
| 19 | Hide spam / unknown senders in Messages; hide OTPs in the list; copy SMS timestamp | 486761, 420060, 523273 | ≤0.5 d each | Polish. |
| 20 | Packet stats in diagnostics; clipboard length cap; reorder commands | 464071, 360961, 422768 | small | Low value. |

---

## Task 2: Recent Photos (ChromeOS Phone Hub style)

### 2.1 Does KDE already offer this?

No.
- kdeconnect-android has no gallery, photo or thumbnail plugin. Its plugins are battery, clipboard, connectivityreport, contacts, digitizer, findmyphone, findremotedevice, inputdevicesreceiver, mousepad, mousereceiver, mpris, mprisreceiver, notifications, ping, presenter, receivenotifications, remotekeyboard, remotekeyboardime, runcommand, sftp, share, sms, systemvolume and telephony.
- The old `photo` plugin (`kdeconnect.photo.request`, which only opened the camera) was **removed** in [android!398](https://invent.kde.org/network/kdeconnect-android/-/merge_requests/398) (2023-09-15).
- No open MRs in kde or android match "gallery", "photo" or "thumbnail".
- `kdeconnect-meta/protocol.md` has no photo, gallery or MediaStore packet.
- So SFTP (or ADB) is the only route with stock KDE Connect.

### 2.2 What the phone's SFTP server exposes

Source: kdeconnect-android `plugins/sftp/SftpPlugin.kt`, `SimpleSftpServer.kt` and `NativeStorageFileSystemFactory.kt` (copies in `fr/android/`).

**Android 11+ (`SUPPORTS_NATIVEFS`, API 30+).**
- Needs "All files access" (`MANAGE_EXTERNAL_STORAGE`). Without it the phone answers `errorMessage`, which Pairfoil already records in `PhoneFileAccess`.
- `multiPaths` lists every `StorageManager.storageVolumes` directory, for example `/storage/emulated/0` (internal) and `/storage/XXXX-XXXX` (SD card). `pathNames` holds their descriptions.
- The filesystem is real and rooted at `/`, so `DCIM/Camera` is simply `<volume>/DCIM/Camera`.
- `Android/data` and `Android/obb` stay blocked by Android. `Android/media` (WhatsApp media) is readable.

**Android ≤10 (SAF).**
- Paths are virtual: `/<DisplayName>/…`, built from the folders the user picked in the plugin settings.
- DCIM is reachable only if the user shared it, or shared a parent of it. Probe and say so in the UI.

**Lifetime.**
- `startBrowsing` starts the server on the first free port in 1739–1764. It stays up **until the plugin is destroyed**: the device disconnects, the plugin is turned off, or the process dies.
- There is no idle stop.
- Each `sftp.request` makes a **new password**, but `start()` returns early if the server is already running, and open sessions are unaffected.
- SSH sessions themselves are closed by Apache MINA SSHD's idle timeout. From memory, the default is 10 min; not verified.
- Pairfoil's `SFTPTransport` already reconnects: it re-requests credentials and checks the pinned host key.
- Starting the server is cheap. One request per popover-open burst is fine.

**Auth.** The phone also accepts public-key auth with the device's KDE certificate key (`SimplePublicKeyAuthenticator`). Pairfoil uses the password, which is fine.

### 2.3 Folders to scan

For each volume:

| Folder | Who uses it | Default |
|---|---|---|
| `DCIM/Camera` | Almost every OEM camera, Pixel included | on |
| `Pictures/Screenshots` | Pixel / AOSP, OnePlus (newer) | on |
| `DCIM/Screenshots` | Samsung, Xiaomi/MIUI, older OnePlus | on |
| `Movies`, `DCIM/Screen recordings` | Pixel / Samsung screen recordings | off, v2 (video) |
| `Pictures/*` (Telegram, Instagram, edited photos) | various | off (option) |
| `Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Images` | WhatsApp | off (option) |
| `Download` | browser saves | off (option) |

Missing folders return `SFTPError.noSuchFile`. Remember per device which ones exist, re-checking daily, so later scans skip them.

Skip names that start with `.`:
- `.pending-…` (being written)
- `.trashed-…` (Android 11+ trash)
- `.thumbnails`, `.nomedia`

Photos the user offloaded with Google Photos "Free up space" aren't on the phone any more. Recent Photos shows only what's stored locally; say so in help text.

### 2.4 Getting the newest N cheaply

SFTP has no "sort by date" or "limit". The way to do it is `READDIR`, whose replies already carry `size` and `mtime` for each entry. `SFTPClient.list` returns them in `RemoteFile`, so no per-file `stat` is needed.

1. `stat` the folder first, which is one round trip. A directory's mtime changes when entries are added or removed. If the mtime and the entry count match the last scan, reuse the cached list. Verify on a phone that FUSE `/storage/emulated` updates the directory mtime; if it doesn't, fall back to (2) with a 30 s time-to-live.
2. Otherwise run `list(folder)`, filter by image extension (`jpg jpeg heic heif png webp gif dng`; plus `mp4` in v2), merge across folders, sort by `modified` descending and take N (default 12).
3. Cost estimate: about 150 bytes per entry, so a 5,000-photo `DCIM/Camera` is about 0.75 MB to list, once. The phone's cost is a stat per file inside Apache SSHD, likely 1–3 s for 10k files on mid-range phones. That's why step 1 matters.
4. **ADB route (optional, faster).** Pairfoil's ADBTransport only runs file commands. `ls -t` over a folder, or `find -newer`, is within that principle. `content query --uri content://media/external/images/media --sort "date_added DESC"` would give the newest items across *all* folders in one call, but it widens what ADB runs. Leave it as a later option.

### 2.5 Thumbnails without downloading whole files

`SFTPTransport.read(path, offset:length:)` already supports range reads with cached handles (max 12 open). Per format:

- **JPEG (camera photos):** read the first **64 KB**. The EXIF APP1 segment is capped at 64 KB and holds IFD1 with `JPEGInterchangeFormat` (0x0201) and `JPEGInterchangeFormatLength` (0x0202). The embedded thumbnail is usually 160×120, 5–20 KB.
  - Parse it with a small EXIF reader (about 80 lines, unit-testable with fixtures) and apply the Orientation tag (0x0112).
  - An alternative is `CGImageSourceCreateWithData(first64KB)` plus `CGImageSourceCreateThumbnailAtIndex` with `kCGImageSourceCreateThumbnailFromImageIfAbsent: false`, but whether ImageIO returns the embedded thumbnail from truncated data is unverified. The manual parser is deterministic.
  - 160×120 is enough for a ~64 pt cell at 2× only if upscaled a little. For sharper cells, use the 64 KB result as a placeholder, then optionally fetch the full file when the popover stays open. Pixel "Ultra HDR" JPEGs still carry EXIF; verify that IFD1 is present on Pixel and Samsung.
- **PNG (Pixel screenshots):** there's no embedded thumbnail. Download the whole file (typically 0.3–3 MB) if it's ≤ 8 MB, with at most 2 downloads at a time. Make a 256 px thumbnail with `CGImageSourceCreateThumbnailAtIndex(…FromImageAlways)`, keep the full file in cache only until it's evicted, and keep the thumbnail.
- **HEIC (Samsung option, some Xiaomi):** a HEIF `thmb` item exists, but its bytes are in `mdat` at an offset given by `iloc` in the `meta` box near the start. Doing it properly takes 2 range reads plus wrapping the HEVC item for ImageIO, which is fiddly. v1: download the whole file (2–4 MB) under the same cap. v2: parse `iloc`.
- **WebP/GIF/DNG:** whole file under the cap, otherwise a generic icon.
- **Video (v2):** use `AVURLAsset` with an `AVAssetResourceLoaderDelegate` backed by `read(offset:length:)`, then `AVAssetImageGenerator` at t=0. It reads only `moov` plus the first GOP. If the Finder drive is mounted, `QLThumbnailGenerator` on the NFS path does the same for free.
- **Cache key:** `deviceId + path + size + mtime`. Store 256 px JPEG thumbnails in `DeviceStorage.caches/Pairfoil/RecentPhotos/<deviceId>/`, the same pattern as `NotificationImages`, with an LRU of about 60 entries.

**Data per first open, N = 12:**
- All JPEG: about 0.8 MB.
- All PNG screenshots: worst case about 20 MB.
- After that, only new items are fetched.

### 2.6 Actions

| Action | How |
|---|---|
| **Open** | Download the full file to `caches/…/RecentPhotos/<deviceId>/full/` (keep received-file dates via `ReceivedFileDates`), then `NSWorkspace.open`. |
| **Quick Look** (Space) | `QLPreviewPanel` on the downloaded file. Received files already do this. |
| **Copy** | Download, then write the file URL **and** the image data (`NSImage`/`public.jpeg`/`public.png`) to the pasteboard, so pasting works in Finder, Messages and Slack. Verify `ClipboardPlugin` doesn't then send the file's *name* to the phone as text (Soduto up#34). Mark it as Pairfoil's own write or skip file-URL clips. |
| **Save to Downloads** | Download into `DownloadFolder.shared.folderForReceivedFile()`, keep dates, add quarantine like received files, post the usual "saved" notification. |
| **Show in Finder** | If the drive is mounted, reveal the same file inside the mount. The path maps from the SFTP volume to the drive root: one volume shows its contents; several show a folder each. Otherwise Save to Downloads, then reveal. Label it "Show in Finder" only when the drive is mounted, else "Save and Show in Finder". |
| **Drag out** | AppKit `NSFilePromiseProvider`: Finder gets a promise and the file is downloaded on drop. That's more robust in a popover than SwiftUI `Transferable` `FileRepresentation`, but both work. Give the drag image the thumbnail. |
| **Share…** | `NSSharingServicePicker` on the downloaded file. Free once Open exists. |

### 2.7 When to refresh

- **On popover open**, if the last scan is older than 30 s and the device is connected. This is the main trigger, and it costs nothing when the popover stays closed.
- **On the main window's Overview** (a larger grid), same rule.
- **Not on a "new photo" notification.** Android 11+ shows screenshots as a floating preview, not a notification, and the camera posts none, so a notification trigger is unreliable.
- **No background polling.** Optionally, prefetch once on connect, off by default.
- When the phone is reached over Tailscale (100.64/10, fd7a::/48), the phone may be on mobile data. Default to "only on the local network" and show "Photos load on your home network" with a button to load anyway.

### 2.8 Privacy

- **Opt-in per device**, off by default, as a switch in Settings › Devices › Plugins ("Recent Photos").
- Explain it in the switch's text: photos and screenshots can contain private information, thumbnails are cached on this Mac, and the phone must allow KDE Connect file access.
- **The cache holds only thumbnails** plus a small LRU of full files that were opened, copied or dragged.
- **Clear the cache:**
  - when the switch is turned off;
  - on unpair, by adding a line to `PairfoilService.forgetDevice` or doing it inside `PhoneFilesController.forget`, next to the Finder metadata cleanup;
  - from Settings › Files.
- Put `.metadata_never_index` in the cache folder so Spotlight doesn't index phone photos. Caches are already excluded from Time Machine.
- Respect the Focus filter: hide the strip under "Show None".
- Never fetch while no one is at the Mac (screens asleep). The popover-open trigger guarantees that.

### 2.9 Battery and data

- Phone: one directory stat per folder, a listing only when something changed, and up to 12 × 64 KB reads. That's a short Wi-Fi burst per popover open, with no wake locks or polling. The SFTP server is already running for the Finder drive, if enabled.
- Mac: negligible. Decode at most 2 images at a time, off the main actor.
- Close the photos SFTP session after about 60 s idle, or share the drive's router so only one session exists.

### 2.10 Implementation plan

All new code goes under `Pairfoil/Plugins/Sftp/RecentPhotos/` unless noted.

| File | What | Size |
|---|---|---|
| `PhoneFilesController.swift` (edit) | Make `router(for:)` internal (`func transport(for:)`), so Recent Photos shares the drive's SFTP/ADB router, host-key pin and session, and works while the drive is off. Add `forget` hook. | ~15 lines |
| `RecentPhotosScanner.swift` (actor) | Folder list per volume (`multiPaths`), folder-mtime cache, `list` → filter → sort → top N; SAF-mode probe; existence memo. Takes `any PhoneFileTransport` (testable with a fake). | ~180 |
| `ExifThumbnail.swift` | JPEG APP1/IFD1 parser, Orientation. Pure function on `Data`. | ~100 |
| `PhotoThumbnailer.swift` (actor) | Strategy per type (64 KB EXIF read / whole-file under cap / icon), concurrency 2, ImageIO downscale, disk cache with LRU. | ~180 |
| `RecentPhotosStore.swift` (`@MainActor @Observable`) | Per-device items and state (`off`, `loading`, `ready([PhonePhoto])`, `noAccess(String)`, `remoteOnly`), throttled `refresh(deviceId)`, `download(item) -> URL`, `forget(deviceId)`, setting keys `pairfoil_recentphotos_<deviceId>`. The `_deviceId` suffix means `removeStoredDefaults` clears them automatically on unpair. | ~200 |
| `UI/MenuBar/PopoverRecentPhotos.swift` | A strip of 6 thumbnails (two rows of 3, or one scrolling row), a "Show All" link to the main window, a context menu (Open, Quick Look, Copy, Save to Downloads, Show in Finder, Share), file-promise drag, VoiceOver labels ("Screenshot, 2 minutes ago"), arrow-key focus like other popover rows. Insert after `PopoverTransferRow` in `MenuBarView.swift`. | ~220 |
| `UI/MainWindow/RecentPhotosGrid.swift` | Larger grid in Overview or a Files sub-tab (v1.1). | ~150 |
| `UI/Settings/DevicePluginsSettings.swift` (edit) | Switch, folder choices, "Only on local network", "Clear cache". | ~50 |
| `App/Intents/PhoneIntents.swift` (edit, optional) | "Get Latest Phone Photo / Screenshot" returning a file: handy for Shortcuts. | ~60 |
| `Core/Daemon/PairfoilService+Forgetting.swift` (edit) | `RecentPhotosStore.shared.forget(deviceId)` (removes the cache folder). | ~3 |
| Tests | EXIF fixtures (with or without a thumbnail, rotated, truncated), scanner against a fake `PhoneFileTransport` (sort, filters, `.trashed-`, mtime shortcut, missing folders), throttle, forget clears the cache, store state transitions. | ~300 |
| `Localizable.xcstrings`, ROADMAP | Strings; move "Recent photos" into Available when shipped. | – |

**Effort:**
- v1 (JPEG EXIF + PNG/HEIC whole-file, popover strip, the six actions, settings, forget, tests): about **3–4 days**.
- v2 (video frames, HEIC `iloc` thumbnails, main-window grid, Shortcuts action, import-new-photos from 1d #2): **+2–3 days**.

**Real-phone checks to add:**
- Pixel and Samsung, Android 11+ with All files access: folder set, EXIF IFD1 present, directory mtime updates on a new photo.
- Android ≤10 SAF without DCIM shared: clear message.
- SD-card volume.
- 10k-file `DCIM/Camera` timing.
- Over Tailscale: "local only" respected.
- Unpair: cache gone.

---

## Task 3: "Recent Chrome tabs" (Phone Hub)

Not possible. Confirmed:

- **No KDE packet.** `kdeconnect-meta/protocol.md` has no browser, tab or history packet. No open MR adds one. The nearest Bugzilla wishes are [481510](https://bugs.kde.org/481510) (switch tabs on the remote PC) and [415397](https://bugs.kde.org/415397) (continue a YouTube video on the other device). Both are open wishes with no protocol work.
- **No Android API.**
  - Android has no public way for another app to read Chrome's open tabs.
  - The old `Browser.BOOKMARKS_URI` / history content provider was removed in Android 6.0 (API 23), and Chrome never exposed tabs through it.
  - Phone Hub gets "recent Chrome tabs" from **Chrome Sync** (the Google account's synced sessions), not from the phone.
  - Scraping Chrome through an accessibility service would need a dedicated phone app, which goes against Pairfoil's principle.
- **What a Mac user can do today:**
  - Chrome on the Mac, signed into the same Google account, already shows the phone's tabs: History › "Tabs from other devices".
  - Chrome on Android › Share › KDE Connect sends a single URL, which Pairfoil opens.
- Pairfoil reading the Mac's Chrome profile to find synced sessions would rely on undocumented data in another app's profile. Not recommended.

---

## Appendix: Wishlist bugs not relevant to a Mac client (128)

Added to the 119 in 1c, this accounts for all 247.

**Phone app UI or phone-side behaviour (81):** 365305, 376153, 382037, 387396, 392824, 395319, 400174, 402384, 404576, 412074, 412099, 412272, 414514, 414755, 415091, 423350, 425660, 429509, 430716, 433049, 434426, 434682, 435047, 435048, 435616, 437907, 438624, 439628, 443720, 443856, 444499, 446037, 448218, 448578, 449677, 452708, 455460, 462365, 463983, 464314, 466889, 468015, 468434, 469429, 470673, 473121, 474054, 474712, 477240, 477336, 478408, 479577, 479919, 482209, 484778, 485997, 489517, 489831, 491880, 492728, 493417, 494056, 494223, 496190, 498010, 499715, 501379, 503859, 507474, 508167, 509535, 512641, 513594, 514557, 515331, 519904, 520017, 520485, 522022, 524452, 525027.

**Other platforms or KDE desktop internals (Windows, Plasma, Plasma Mobile, Ubuntu Touch, Fire/Android TV, Wear, iOS app) (47):** 383694, 388519, 393208, 395149, 397068, 414707, 416133, 417615, 422692, 422769, 437863, 441418, 443831, 445246, 446532, 446781, 451737, 451945, 454814, 459587, 459770, 460278, 461145, 461728, 467697, 469331, 471994, 472897, 473316, 473946, 475279, 476031, 477450, 481779, 483821, 485172, 488344, 488432, 490501, 495709, 499267, 499830, 502700, 508860, 508913, 522211, 523251. 499267 (low-battery warning, Plasma Mobile) is already **Has** in Pairfoil.

Each ID links as `https://bugs.kde.org/<id>`. The generator script is `/private/tmp/claude-501/s/857386860120/scratchpad/frscripts/appendix.py`.

## Not verified

- Whether Android's FUSE storage updates a directory's mtime when a photo is added (2.4 step 1).
- Whether Pixel and Samsung JPEGs carry an IFD1 thumbnail, and whether ImageIO extracts it from truncated data.
- Apache SSHD's default idle timeout on the phone.
- Whether `ClipboardPlugin` sends a copied photo's file name to the phone.
- Whether 529308 (CJK typed into the phone) works with Pairfoil's new RemoteKeyboard.
