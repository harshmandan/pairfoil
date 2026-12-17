# Soduto's issue tracker, and what it means for Pairfoil

Date: 2026-12-08. Read-only review. Nothing was posted on GitHub.

Sources:
- Fork: https://github.com/sannidhyaroy/Soduto. All 47 issues, all 26 PRs, 14 releases, 15 discussions.
- Original: https://github.com/soduto/Soduto. The 21 open issues.
- Raw JSON: `/private/tmp/claude-501/s/857386860120/scratchpad/review/raw/soduto-*.json` (fork-issues, fork-prs, fork-releases, fork-contributors, fork-discussions, fork-repo, upstream-open-issues).
- Fork README (cloned at `/private/tmp/claude-501/s/857386860120/scratchpad/ext/soduto/README.md`) and the v4.0.0 release notes.
- Pairfoil code at `/Users/harsh/Developer/pairfoil` (README.md, ROADMAP.md, PRODUCT.md, `Pairfoil/`, `PairfoilShare/`).

Paths below without a prefix are relative to `/Users/harsh/Developer/pairfoil/Pairfoil/`.

---

## 1. Soduto fork activity

### Size and people
- 283 stars, 19 forks. Discussions are on. A Discord ("Soduto Labs") exists.
- 47 issues: 20 open, 27 closed. 30 of the 47 came from users. The other 17 are the maintainer's own task tickets.
- 26 PRs: 20 merged, 4 closed, 2 open.
- In practice there is one maintainer. Contributors by commits: sannidhyaroy 491, giedrius-stanevicius (original author) 288, sidevesh 26, ponzu840w 18. Five others have 1 to 5 commits each.
- The original repo is effectively dead. Its pinned thread "THIS REPO IS ABANDONED" points people to the fork (soduto/Soduto#30, 27 comments). "Is it still active?" (soduto/Soduto#2) has 35 comments.

### Release cadence
| Release | Date |
|---|---|
| v1.0.3-beta … v1.1.3-nightly (6 releases) | Nov 2022 – Apr 2023 |
| v2.0.0 … v2.0.3-nightly (4 releases) | Apr – Sep 2023 |
| *(no release for 28 months)* | Sep 2023 – Jan 2026 |
| v3.0.0-nightly | 2026-01-14 |
| v3.1.0-nightly | 2026-02-07 |
| v3.1.1-nightly (last build for macOS 11–13) | 2026-12-06 |
| **v4.0.0, the first "stable" release** | 2026-12-06 |

The pattern is bursty: work happens between semesters, then nothing for months. Users noticed. Fork #82 had to ask for a new build because a fix sat on `main` for 9 months. Fork #40 shows a user still running the 2021 official build.

### What landed in the last ~6 months
Almost everything landed as two big merges on 2026-12-05:
- **PR #70** (opened in March, merged in December). Messages window (SMS/MMS, dual-SIM, contacts), Device Dashboard, live transfer HUD with cancel, OTP extraction, notification threading. Media control works both ways. Six new services: SMS, Contacts, System Volume, Lock, Digitizer, Webcam (experimental). It also rewrites Remote Input, Presenter, Find My and Run Commands, and adds per-direction service toggles. Services went from 13 to 20.
- **PR #83**, network reliability. The key finding: after the move to SwiftNIO (Feb 2026), NIO's default 2048-byte UDP receive buffer cut off Android identity packets (about 2.5–3 KB). **Phone → Mac discovery was dead for about 10 months** and nobody noticed. Other fixes in #83:
  - broadcasts shrunk to fit under 1472 bytes;
  - a 10 s "knock" that re-checks mDNS results with backoff;
  - full keepalive settings, so a dead connection is noticed in about 25 s instead of about 10 min;
  - mDNS advertising retried after a failure;
  - every discarded UDP packet now logs why.
- **PR #84**: pins swift-nio and Sparkle for security fixes.
- Earlier in 2026 (#46–#67): SwiftNIO, protocol v8 plus mDNS, a pairing window, Citadel in place of NMSSH/OpenSSL, os.Logger, NWPathMonitor, SPM in place of Carthage, minimum macOS raised to 14, and a fix for the multi-device share extension.
- Outside this repo: a sibling Android app, "Soduto for Android", launched in April 2026. Some v4 features (coloured notification icons, instant Find My Phone, paged SMS) need it.

### In progress (open PRs)
- **PR #88** (2026-12-08, from a community member, written with Claude Code). It adds a full Bluetooth transport: KDE Connect's multiplexing protocol, IOBluetooth RFCOMM and SDP, Wi-Fi preferred with Bluetooth as fallback, and file transfer over Bluetooth. It also merges the dashboard windows into one. While testing it, the author found and fixed an Android-side bug, kdeconnect-android !818 (a stale RFCOMM listener that "shows as paired but unreachable").
- PR #25 (2023), Apple Music MPRIS. Stale, and replaced by #70.

### Stated roadmap
From the README "Roadmap → Quality of Life" list and the open `enhancement`/`planned` issues:
- Shortcuts app intents. A CLI tool (#76).
- Proximity Media (pause when you walk away), Proximity Lock, Lock on Disconnect.
- Menu bar widgets. "Shake to send".
- Sending Mac notifications to the phone.
- Focus/DND sync in both directions (#5, #78–80). This needs a new protocol plugin on both sides.
- Virtual HID tablet for the digitizer (#73). It needs a paid-account entitlement.
- Gallery view (#44), list view in the file browser (#30).
- Regex notification filters (#54), custom notification sound (#4).
- Sparkle update channels (#51), Homebrew tap (#15).
- Self-healing listeners (#81), thread-safety hardening (#69).

---

## 2. User-reported issues by theme

Counted across fork issues and open upstream issues. One issue can fall under two themes. "M" means the maintainer opened it as a task.

| Theme | Count | Representative links |
|---|---|---|
| Connection / discovery / pairing | 5 user + 2 M, plus PRs #67 #83 | [fork#27](https://github.com/sannidhyaroy/Soduto/issues/27) not discovered, 12 comments, never solved · [fork#82](https://github.com/sannidhyaroy/Soduto/issues/82) VPN exit node kills UDP listener · [fork#11](https://github.com/sannidhyaroy/Soduto/issues/11) sporadic drops · [fork#81](https://github.com/sannidhyaroy/Soduto/issues/81) (M) listener never retried |
| File transfer / sharing | 8 | [fork#24](https://github.com/sannidhyaroy/Soduto/issues/24) share ext sends to wrong device · [fork#63](https://github.com/sannidhyaroy/Soduto/issues/63) right-click "send to phone" · [up#22](https://github.com/soduto/Soduto/issues/22) choose download folder · [up#28](https://github.com/soduto/Soduto/issues/28) no "upload finished" notice (16 comments) |
| File browser (SFTP; Soduto has no File Provider) | 4 | [fork#40](https://github.com/sannidhyaroy/Soduto/issues/40) browser opens no window · [up#35](https://github.com/soduto/Soduto/issues/35) same · [fork#75](https://github.com/sannidhyaroy/Soduto/issues/75) stuck "Loading…" on a big Downloads folder · [fork#30](https://github.com/sannidhyaroy/Soduto/issues/30) list view |
| SMS / telephony | 2 | [up#14](https://github.com/soduto/Soduto/issues/14) can't send or receive SMS · [fork#30](https://github.com/sannidhyaroy/Soduto/issues/30) SMS banner shows weeks-old messages |
| Notifications | 7 user + 3 M | [fork#31](https://github.com/sannidhyaroy/Soduto/issues/31) only the last chat line shows · [up#36](https://github.com/soduto/Soduto/issues/36) every notification shown twice · [up#31](https://github.com/soduto/Soduto/issues/31) cancelled reply leaves a banner that can't be dismissed · [fork#4](https://github.com/sannidhyaroy/Soduto/issues/4) custom sound |
| Clipboard | 2 user + 1 M | [up#34](https://github.com/soduto/Soduto/issues/34) copying files in Finder turns into a text list · [up#21](https://github.com/soduto/Soduto/issues/21) turn clipboard sync off · [fork#71](https://github.com/sannidhyaroy/Soduto/issues/71) (M) per-direction toggles |
| Battery drain / wakes | 1 (23 comments, the longest technical thread) | [fork#13](https://github.com/sannidhyaroy/Soduto/issues/13) Mac woken about every minute overnight, 8% battery lost |
| macOS version / architecture | 3 | [up#38](https://github.com/soduto/Soduto/issues/38) end of Rosetta (macOS 27) kills the Intel-only official build · [up#13](https://github.com/soduto/Soduto/issues/13) no Apple Silicon build (18 comments) · [fork#40](https://github.com/sannidhyaroy/Soduto/issues/40) browser broken on Sequoia |
| Signing / Gatekeeper / install / updates / login item | 11 | [fork#72](https://github.com/sannidhyaroy/Soduto/issues/72) VirusTotal "MissingPlist" (not Developer ID) · [fork#74](https://github.com/sannidhyaroy/Soduto/issues/74) "why does it ask for Keychain?" · [fork#39](https://github.com/sannidhyaroy/Soduto/issues/39) and [fork#8](https://github.com/sannidhyaroy/Soduto/issues/8) launch at login can't be turned back on · [fork#20](https://github.com/sannidhyaroy/Soduto/issues/20) update error · [fork#9](https://github.com/sannidhyaroy/Soduto/issues/9) no menu bar icon · build failures [fork#26](https://github.com/sannidhyaroy/Soduto/issues/26), [up#20](https://github.com/soduto/Soduto/issues/20), [up#33](https://github.com/soduto/Soduto/issues/33) |
| Android-side limits | 3 | [fork#32](https://github.com/sannidhyaroy/Soduto/issues/32) Dismiss clears only the body (phone-side bug) · [fork#5](https://github.com/sannidhyaroy/Soduto/issues/5) DND needs an Android plugin · README "Limitations": Android 10 clipboard, Android 11 storage, Android 15 sensitive content |
| Feature requests | 13 | Bluetooth: [up#32](https://github.com/soduto/Soduto/issues/32), [fork#87](https://github.com/sannidhyaroy/Soduto/issues/87) (+PR #88) · CLI/scripting: [fork#76](https://github.com/sannidhyaroy/Soduto/issues/76) · battery % in menu bar: [up#10](https://github.com/soduto/Soduto/issues/10) (10 comments) · DND sync: [fork#5](https://github.com/sannidhyaroy/Soduto/issues/5) (18 comments) · media control [up#5](https://github.com/soduto/Soduto/issues/5) · run commands [fork#21](https://github.com/sannidhyaroy/Soduto/issues/21) · share menu [up#11](https://github.com/soduto/Soduto/issues/11) · Homebrew [fork#15](https://github.com/sannidhyaroy/Soduto/issues/15) · app icons [fork#17](https://github.com/sannidhyaroy/Soduto/issues/17) |
| "Is it maintained?" / project health | 6 | [up#2](https://github.com/soduto/Soduto/issues/2) (35 comments) · [up#30](https://github.com/soduto/Soduto/issues/30) (27 comments) · [fork#10](https://github.com/sannidhyaroy/Soduto/issues/10) · [up#24](https://github.com/soduto/Soduto/issues/24) "nobody knows this tool exists" |

The busiest threads are about whether the project is alive (35 and 27 comments), battery wakes (23), DND sync (18), Apple Silicon builds (18) and discovery failures (12). Feature gaps come after that.

---

## 3. Theme by theme: Pairfoil's position

### 3.1 Connection / discovery / pairing — partly handled, one shared bug
**Already handled:**
- *VPN route problem (fork#82).* Pairfoil sends to each interface's own subnet broadcast address. It falls back to `255.255.255.255` only when no broadcast interface exists (`Core/Network/UDPDiscoveryService.swift:330-358`). A failed `sendto` is logged and skipped; the socket is never closed (`UDPDiscoveryService.swift:458-490`). So the "VPN owns the broadcast route" failure can't kill the listener.
- *Packet size (Soduto PR #83).* The UDP receive buffer is 8192 bytes (`UDPDiscoveryService.swift:181`). That is above the ~3 KB Android identity. The outgoing UDP identity carries no capabilities (`Core/Models/DeviceInfo.swift:159-170`), so it stays far below the 1472-byte broadcast limit. Neither of #83's two size bugs applies.
- *Dead connections.* Keepalive is 30 s idle, then 3 probes 10 s apart (`Core/Network/SocketTLS.swift:124-133`). A dead link is noticed in about 60 s. ROADMAP says "about 35 s". Soduto now does about 25 s.
- *mDNS.* Browse and advertise failures are retried (`Core/Network/MDNSDiscovery.swift:113`, `:374-380`).
- *Wake and network changes.* After wake, Pairfoil redials and re-announces (`Core/Service/PairfoilService.swift:131-140`, `Core/Service/PairfoilService+Discovery.swift:114-127`).
- *Fallbacks Soduto lacks.* ARP-neighbour unicast, a subnet sweep, connect by IP, and Tailscale.

**Same bug as Soduto (fork#81):**
- If the UDP bind on 1716 fails, Pairfoil logs it, closes the socket and **never tries again** (`UDPDiscoveryService.swift:160-164`). `udpDiscovery.start()` is called only once, in `PairfoilService.swift:124`. The NWPathMonitor at `:135-140` only redials; it does not restart listeners. So Pairfoil is worse than Soduto here: Soduto at least restarts listeners on network change.
- TCP has the same gap. If every port from 1716 to 1764 is taken, the failure is only logged (`Core/Network/TCPListenerService.swift:39`).
- The realistic trigger is the official KDE Connect running on the same Mac. Pairfoil sets `SO_REUSEPORT` on UDP (`UDPDiscoveryService.swift:144`), so binding together may work. But unicast packets then reach only one of the two sockets, and nothing tells the user.

**Unsolved for everyone (fork#27):**
"My Mac is never discovered, but it works on the phone's hotspot." This is client isolation on the access point, or multicast filtering. Pairfoil's ARP and sweep don't help when the access point drops traffic between clients. Connect by IP is the only escape, and the user has to know to try it. No app explains this to the user.

### 3.2 File transfer / sharing — mostly handled
- Share extension with a device chooser when several phones are connected (`../PairfoilShare/ShareViewController.swift:26-40`). That covers fork#24, #37 and #53. Drop onto the window or popover also works. ROADMAP lists progress and multi-file sends.
- Received files get quarantined (`Features/Files/SharePlugin.swift:132`). Soduto doesn't do this.
- A completion notification exists (`SharePlugin.swift:352-386`). That covers up#28.
- **Gap: the download folder is fixed** at `URL.downloadsDirectory` (`SharePlugin.swift:126`). This is up#22. It's easy to add.
- **Gap: no Finder Services item** (no `NSServices` anywhere). This is fork#63 and up#11. A Services entry ("Send to Pixel") gives right-click access with no Finder Sync extension. The Soduto maintainer turned this down as too much work. It is cheap with `NSServices` plus `NSApp.servicesProvider`.

### 3.3 File browser — handled structurally
Soduto's separate "Soduto Files" app has broken more than once: the window doesn't appear (fork#40, up#35), it's slow on big folders (fork#75), and there's no list view (fork#30). Pairfoil mounts the phone in Finder through a local NFS server backed by SFTP or ADB (`Features/Files/PhoneDrive/NFS/PhoneNFSServer.swift`). It caches folder listings (`:274-278`) and file chunks (`:70`). So Finder supplies list view, sorting and the window, and that class of bug can't happen. One open question: how fast is a very large folder (thousands of files in Downloads) on first listing? That isn't measured, and it's worth a test.

### 3.4 SMS — handled
Pairfoil has a full Messages pane (`Features/Messages/`) with dual-SIM, contacts, and threads loaded in the background. Soduto only reached parity in v4.0.0. Soduto still sends only text (MMS in, text out). Check whether Pairfoil sends attachments. ROADMAP says it shows "photos and files" but doesn't say it sends them.

### 3.5 Notifications — mostly handled, two small gaps
- *Only the last chat line shows (fork#31, #6).* Pairfoil parses the conversation lines (`Features/Notifications/PhoneNotification.swift:23-30`) and threads banners (`NotificationPlugin.swift:524`).
- *Silent progress updates.* These refresh the banner quietly (`NotificationPlugin.swift:366-373`). That avoids Soduto's "Sending media…" alert spam, the reason behind fork#54.
- *Dismiss.* It sends `cancel` to the phone (`NotificationPlugin.swift:705-713`). The fork#32 problem is on the Android side and would affect Pairfoil the same way.
- *Reply after the phone left.* Pairfoil tells the user the reply wasn't sent (`NotificationPlugin.swift:683-688`). Soduto doesn't.
- *Android 15 sensitive content.* Pairfoil shows the adb fix in its own UI (`Features/Notifications/NotificationViews.swift:57`). Soduto only documents it in its README.
- **Possibly shared (up#36):** Android sends the same notification twice. Soduto now drops repeats by content hash. Pairfoil only removes repeats with the same `id` (`NotificationPlugin.swift:356-358`). Worth checking with a phone that does this.
- **Feature gaps:** the sound is always `.default` (`NotificationPlugin.swift:521`), which is fork#4. There's no per-app mute or filter on the Mac side, which is fork#54. Users can filter on the phone, but they look for it on the Mac.
- up#31 (cancelling an inline reply leaves a stuck banner) is untested in Pairfoil. It's worth a 2-minute manual check.

### 3.6 Clipboard — handled, one small gap
- Each device has a "send automatically" toggle (`Core/Models/PairedDevice.swift:17`, `Views/SettingsView.swift:379`). That answers up#21.
- Password-manager concealed or transient types are never sent (`Features/Clipboard/ClipboardPlugin.swift:37-46`).
- Echo guard and staleness check on `clipboard.connect` (`:117`, `:180-185`).
- **Small gap (up#34):** copying files in Finder sends their names to the phone as text, because `string(forType: .string)` returns the names (`ClipboardPlugin.swift:114`). The echo guard stops it from overwriting the Mac's clipboard. Even so, skipping copies whose pasteboard holds file URLs would be cleaner.

### 3.7 Battery drain / wakes — unmeasured, likely shared
fork#13 is the clearest power complaint: a wake about every 45–60 s overnight with Soduto running, against every 20–30 min without it. The official KDE Connect showed it too. The cause was never found.

Pairfoil's exposure:
- It announces every 45 s while any paired device is disconnected (`UDPDiscoveryService.swift:265-282`). That includes the "phone is out of the house" case and Power Nap dark wakes.
- Keepalive probes every 30 s on idle connections.
- Nothing checks Low Power Mode, battery state or dark wake.

README claims "0% idle CPU", but nobody has counted wakes. This hurts trust, and it's also a chance: a measured "doesn't wake your Mac" claim would set Pairfoil apart.

### 3.8 macOS version / architecture — handled
Pairfoil is universal and needs macOS 15 (ROADMAP "The app"). Soduto v4 needs macOS 14. up#38 (Rosetta going away in macOS 27) will strand everyone still on the official Intel-only Soduto 1.0.1 build. Those users are prime candidates to switch.

### 3.9 Signing / install / login item — mostly handled, one shared bug
- *Keychain prompts (fork#74).* Pairfoil keeps its identity as files in `~/Library/Application Support/Pairfoil` (mode 0700), not in the Keychain. It also removes a legacy keychain (`Core/Security/DeviceIdentity.swift:40-62`, `:91-92`).
- *Re-pairing certificate errors.* When Pairfoil must regenerate its identity, it also generates a **new device id** (`DeviceIdentity.swift:86-88`, `:96-101`). That avoids the trap in Soduto's README troubleshooting "SSL certificate errors after re-pairing": same id, new cert, the phone rejects it. Pairfoil is ahead here.
- *Updates.* Each update's signature is checked (`Updates/BundleSignature.swift`, `docs/signing.md`).
- *Homebrew.* A cask exists (README). That covers fork#15.
- Neither app is notarized. Soduto's FAQ explains why, and so does Pairfoil's README. fork#72 (VirusTotal) shows users will raise it.
- **Same bug as Soduto (fork#39, #8):** "launch at login can't be turned back on". `setLaunchAtLogin` calls `register()` and logs any failure (`ViewModels/SettingsViewModel.swift:95-111`). It doesn't handle `.requiresApproval`, and it never calls `SMAppService.openSystemSettingsLoginItems()`. If the user turned Pairfoil off in System Settings › Login Items, the toggle silently snaps back.

### 3.10 Android-side limits — handled through docs
ROADMAP "Not possible" covers the same ground as Soduto's README "Limitations": Android 10 clipboard, lock, notification icons, call answer. Soduto goes one step further with root or Xposed workarounds. Pairfoil's principle "never require anything extra on the phone" rules out Soduto's sibling Android app. That is a real difference: some Soduto v4 features (coloured icons, instant ring, paged SMS) can't be matched without a phone app.

### 3.11 Feature requests
| Request | Soduto | Pairfoil | Note |
|---|---|---|---|
| Bluetooth (up#32, fork#87, PR #88) | PR open, needs review | No | Requested in both repos. KDE's own Bluetooth is beta and flaky. PR #88 found and fixed an Android bug (!818). **Watch, don't build yet.** |
| Shortcuts / CLI (fork#76) | Roadmap, not started | ROADMAP "Coming next" (Shortcuts) | Neither has it. App Intents also cover scripting through `shortcuts run`. **Opportunity.** |
| Battery % in menu bar (up#10) | No | No. The menu bar shows a count and a connected/disconnected mark (`App/PairfoilApp.swift:84-90`). Battery is only in the popover (`Views/MenuBarView.swift:154`) | Cheap. Pairs with the planned battery alerts. |
| DND / Focus sync (fork#5, #78-80) | Research, needs a new plugin | No | Needs a phone-side plugin. **Out of scope** under Pairfoil's principle. |
| Media control | Yes (v4) | Yes, both ways | Parity. |
| Run commands (fork#21) | Yes | Yes, plus Mac Shortcuts from the phone | Pairfoil is ahead. |
| Digitizer (fork#66) | Yes (CGEvent; no HID without a paid entitlement) | ROADMAP "Later" | Soduto's notes show apps like Notes, Krita and Photoshop won't see pressure. Set expectations. |
| Lock-on-leave / proximity | Roadmap | Yes (`Features/Device/AwayLock.swift`) | Pairfoil is ahead. |
| Phone in Finder | No (separate browser app) | Yes | Pairfoil is ahead. |
| Tailscale / away from home | No | Yes | Pairfoil is ahead. fork#82 shows Soduto users run Tailscale. |
| Custom notification sound (fork#4) | No | No | Cheap. |
| Download folder (up#22) | Yes (the commenter says it exists) | No | Cheap. |
| Per-direction toggles (fork#71) | v4 | Clipboard only | Fine for now. |

---

## 4. Requests neither app does well (the openings)
1. **Diagnosing "my phone can't see my Mac".** fork#27 (12 comments, unsolved), fork#82, fork#11, up#2 threads. Both apps log well, but neither tells the user why.
2. **Proven low power while the Mac sleeps.** fork#13. Nobody has measured it.
3. **Scripting and automation.** fork#76. Both have it planned, neither has shipped.
4. **Bluetooth fallback.** Two repos ask for it. The only code so far is an unreviewed community PR.
5. **One-click "send to phone" in Finder's right-click menu.** fork#63, up#11. The Soduto maintainer declined it.
6. **Phone battery in the menu bar.** up#10 has been open since 2021.

---

## 5. Top 10 lessons and opportunities for Pairfoil (ranked)

1. **Make the listeners heal themselves (shared bug, high impact, small fix).** Retry UDP and TCP binds every ~10 s while either is down. Also restart them from the NWPathMonitor. Today `UDPDiscoveryService.swift:160-164` gives up for good. If 1716 is held by another process (for example the official KDE Connect), say so in the app. This is Soduto fork#81, and Pairfoil is worse off than Soduto here.
2. **Add a "Can't find your phone?" check people can read.** Show:
   - whether 1716/UDP and the TCP port are bound;
   - whether a VPN owns the default route or broadcast route;
   - whether the phone was seen on mDNS, UDP or ARP.

   Suggest connect by IP when the access point seems to isolate clients. This targets the most common unsolved complaint in both trackers (fork#27).
3. **Measure overnight wakes, then cut them.** Count Wake reasons in `pmset -g log` over a night, with Pairfoil and without it. Then back off the 45 s announcement (`UDPDiscoveryService.swift:274`) on battery power, during dark wake and in Low Power Mode, and after a phone has been gone a long time. If the numbers are good, publish them. It fits "Invisible until needed" and answers fork#13.
4. **Ship the Shortcuts actions already on the roadmap.** Send file, send text, ring phone, get battery. They also give headless scripting through `shortcuts run`, which covers fork#76's CLI request. Soduto has only planned this.
5. **Fix launch at login when it needs approval.** Detect `SMAppService.Status.requiresApproval` and open System Settings › Login Items with `SMAppService.openSystemSettingsLoginItems()`. Explain why the toggle didn't stick (`ViewModels/SettingsViewModel.swift:95-111`). Soduto got two reports (fork#39, #8).
6. **Add a Finder Services entry, "Send to ‹phone›".** Use `NSServices` and a services provider, with no Finder Sync extension. It gives the right-click send that users asked for in fork#63 and up#11, and that Soduto declined.
7. **Optional phone battery in the menu bar.** Show the percentage next to the icon, and ship it with the planned battery alerts. up#10 has 10 comments. The label code is already in `App/PairfoilApp.swift:87-90`.
8. **More control over notifications on the Mac:**
   - drop repeats by content within a short window, not only by `id` (up#36; `NotificationPlugin.swift:356`);
   - let users pick a notification sound (fork#4; `:521`);
   - let users mute an app from the Mac side (fork#54).
9. **Small file and clipboard asks:**
   - a download-folder setting (up#22; `SharePlugin.swift:126`);
   - don't send Finder file-name lists as clipboard text (up#34; `ClipboardPlugin.swift:114`).
10. **Guard against Soduto's slow failures: regressions and silence.**
    - Add a unit test that parses a real 3 KB Android identity datagram. Soduto lost phone → Mac discovery for 10 months to a buffer-size regression.
    - Keep releasing small and often. Soduto's 28-month gap produced its busiest threads ("is it dead?").
    - Watch Bluetooth through PR #88 and Android !818 before building it.

**Already ahead of Soduto; keep it that way:** phone in Finder, Tailscale, away-lock, quarantine on received files, Android 15 hint in the app, no Keychain prompts, new id on new identity, update signature check, and no extra app on the phone.
