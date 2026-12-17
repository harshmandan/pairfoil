# 7. Feature completeness: Pairfoil vs Soduto (sannidhyaroy fork, v4.0.0)

Scope: read-only comparison. Soduto paths are relative to the checkout at
`/private/tmp/claude-501/s/857386860120/scratchpad/ext/soduto` (prefixed `S:`).
Pairfoil paths are relative to `/Users/harsh/Developer/pairfoil` (prefixed `P:`).
KDE reference: `P:Vendor/kdeconnect-kde`.

Short version: both apps cover nearly the same KDE Connect protocol surface.
Soduto goes wider on the protocol (digitizer, Mac-to-phone remote input, lock
service, remote commands, loop/shuffle, battery alerts). Pairfoil goes deeper on
the Android-phone experience (Finder drive, Tailscale, call card, away-lock,
Shortcuts, read state, tests). The one gap worth fixing first is the pairing
verification code: Soduto shows KDE's 8-character code, Pairfoil shows a
32-byte certificate fingerprint that the phone's pairing dialog does not show.

---

## 1. Plugin-by-plugin table

Legend: Full / Partial / Missing / N/A. "In" = Mac receives, "Out" = Mac sends.

| Plugin (KDE name) | Soduto | Pairfoil | Notes |
|---|---|---|---|
| battery | **Full**. In + Out (Mac battery sent). Low-battery notification from `thresholdEvent` or critical charge. `S:Soduto/Services/BatteryService.swift:73-88,155-175` | **Full, no alerts**. In + Out (Mac battery via IOKit). Parses `thresholdEvent` but does not alert. `P:Pairfoil/Features/Device/BatteryPlugin.swift:78,111-115`, `P:Pairfoil/Features/Device/MacBattery.swift:22` | Battery alerts are on Pairfoil's "Coming next" list (`P:ROADMAP.md`). |
| clipboard / clipboard.connect | **Full**. Sends `clipboard.connect` with timestamp on connect. `S:Soduto/Services/ClipboardService.swift:52-57,90` | **Partial**. Receives both, honours connect timestamp, sends `clipboard` on change. Never sends `clipboard.connect`, though it advertises it. `P:Pairfoil/Features/Clipboard/ClipboardPlugin.swift:133-149,172-184,250-262`, `P:Pairfoil/Core/Models/DeviceInfo.swift:123` | Both text only. Pairfoil adds "last 3 copies from phone". |
| connectivity_report | **Full** (In). `S:Soduto/Services/ConnectivityReportService.swift:46-47` | **Full** (In), dual-SIM aware. `P:Pairfoil/Features/Device/ConnectivityReportPlugin.swift:53-72` | Pairfoil drops non-integer keys (line 60); spec says keys are arbitrary strings. Fine for Android. |
| contacts | **Full** (read-only mirror). `S:Soduto/Services/ContactsService.swift:43-57` | **Full** (incremental by timestamp). `P:Pairfoil/Features/Messages/ContactsPlugin.swift:24,58,113` | Equivalent. |
| findmyphone (ring phone) | **Full**. `S:Soduto/Services/FindMyService.swift:36-70` | **Full**. `P:Pairfoil/Features/Device/FindMyPhonePlugin.swift:25-29` | |
| findthisdevice (phone rings Mac) | **Full** + window to stop. `S:Soduto/UI/Controllers/FindMyWindowController.swift` | **Full** (toggle ring). `P:Pairfoil/Features/Device/MacRinger.swift`, `FindMyPhonePlugin.swift:18-22` | |
| mousepad (phone drives Mac) | **Full**, echo copies request fields. `S:Soduto/Services/RemoteInputService.swift:47-82` | **Full** with inertial scroll; echo is malformed (see section 4). `P:Pairfoil/Features/Input/MousepadPlugin.swift:21-47`, `InputSynthesizer.swift` | |
| remotekeyboard / remotecontrol (Mac drives phone) | **Full**. CGEventTap captures Mac keyboard and mouse, hides cursor, Esc to stop. `S:Soduto/Services/RemoteControlService.swift:23-40,149-292`, `S:Soduto/UI/Views/RemoteControlView.swift` (954 lines) | **Missing**. Roadmap "Later". | Needs KDE Connect's Remote Keyboard IME (keys) or Mouse Receiver accessibility service (pointer) on the phone. |
| mpriscontrol (Mac controls phone media) | **Full**: player list, select player, seek, volume, loop, shuffle, album art, exposes phone player to macOS Now Playing. `S:Soduto/Services/MediaPlayerService.swift:141-148,317-331`, `S:Soduto/UI/Models/DeviceDashboardModel.swift:154-158` | **Full minus loop/shuffle**: player list + choice, SetPosition, volume, album art payload, macOS Now Playing. `P:Pairfoil/Features/Media/MediaControlPlugin.swift:85-90,151-193,232`, `PhoneNowPlaying.swift:104` | Pairfoil has no `setLoopStatus`/`setShuffle`. |
| mprisremote (phone controls Mac media) | **Full** (MediaRemote via mediaremote-adapter, "experimental"). `S:Soduto/Services/MediaPlayerService.swift:254-267` | **Full** (MediaRemote via bundled mediaremote-adapter, album art payloads, Seek and SetPosition). `P:Pairfoil/Features/Media/MacMediaPlugin.swift:67-90,129-168` | Same private-API approach. |
| notifications (phone to Mac) | **Full**: reply, actions, dismiss, icons, OTP copy and auto-copy. `S:Soduto/Services/NotificationsService.swift:366-371`, `S:Soduto/UI/UserNotificationManager.swift:175-279` | **Full**: reply, actions, dismiss, images, OTP copy/auto-copy, grouped list in window, WhatsApp de-dupe. `P:Pairfoil/Features/Notifications/NotificationPlugin.swift`, `OneTimeCode.swift`, `NativeNotificationFilter.swift` | |
| sendnotifications (Mac to phone) | **Missing** (roadmap unchecked, `S:README.md:79`) | **Missing**, but **advertised** (see section 4). `P:Pairfoil/Core/Models/DeviceInfo.swift:75-77,118` | macOS gives no API to read other apps' notifications. |
| ping | **Full** both ways. `S:Soduto/Services/PingService.swift:70-71` | **Full** both ways. `P:Pairfoil/Features/Device/PingPlugin.swift` | |
| presenter | **Full**, laser-pointer overlay panel. `S:Soduto/Services/PresenterService.swift:273-322` | **Full**, laser-pointer overlay. `P:Pairfoil/Features/Input/PresenterPlugin.swift`, `PresenterOverlay.swift` | |
| runcommand (phone runs Mac commands) | **Full**, per-command shell, editor. Runs inside the app sandbox via `Process`, so commands inherit sandbox limits. `S:Soduto/Services/RunCommandService.swift:54-65,267`, `S:Soduto/UI/Views/ShellEditorView.swift` | **Full** + runs macOS Shortcuts, returns `runcommand.output`, unsandboxed. `P:Pairfoil/Features/Commands/RunCommandPlugin.swift:80,250,272-287` | |
| remotecommands (Mac runs peer's commands) | **Full** (outgoing `runcommand.request`). `S:Soduto/Services/RunCommandService.swift:60-65` | **Missing**. | Only useful with KDE desktop peers; Android exposes no commands. |
| sftp | **Full** via separate "Soduto Files" browser app (see 2.6). `S:Soduto/Services/SftpService.swift:47-48,122-217` | **Full** via phone mounted as a Finder drive (NFS on loopback, read/write, multiPaths volumes, ADB alternative). `P:Pairfoil/Features/Files/SftpPlugin.swift:85-103`, `PhoneDrive/NFS/PhoneNFSServer.swift`, `PhoneDrive/NFS/PhoneMount.swift` | Pairfoil's approach is far better (see 2.6). |
| share | **Full**: files, text, URL, multi-file batches with `numberOfFiles`, progress HUD, menu-bar-icon drop, Share extension. `S:Soduto/Services/ShareService.swift:164-171,200-208`, `S:Soduto/AppDelegate.swift:173-238` | **Full**: same, plus cancel both ways, unknown-size files, received files quarantined. `P:Pairfoil/Features/Files/SharePlugin.swift:179,273-277`, `ShareInbox.swift` | Soduto does not set the quarantine attribute (no match for "quarantine" in its sources). |
| sms | **Full**: v2 threads, history, attachments (receive), new conversation, conversation search, dual-SIM picker. `S:Soduto/Services/SMSService.swift:136-150`, `S:Soduto/UI/Views/SMS/*` | **Full**: same, plus SIM naming, read state, "Load earlier", photos from contacts, menu-bar unread. `P:Pairfoil/Features/Messages/SMSPlugin.swift`, `MessagesPane.swift:227`, `SMSReadStateStore.swift` | Neither sends MMS attachments (`attachments` in `sms.request`). |
| systemvolume / remotesystemvolume | **Full** both ways, multi-sink list UI. `S:Soduto/Services/SystemVolumeService.swift:91-103` | **Full** both ways (Mac reports one sink). `P:Pairfoil/Features/Media/MacVolumePlugin.swift:83-93`, `RemoteVolumePlugin.swift:95-110` | |
| telephony | **Full**: call notifications with Mute action, pause Mac media on call. `S:Soduto/Services/TelephonyService.swift:69-70`, `S:Soduto/UI/UserNotificationManager.swift:175` | **Full+**: floating call card with photo, Silence, on-call timer, pause/resume Mac media. `P:Pairfoil/Features/Calls/CallCard.swift`, `TelephonyPlugin.swift:110,139`, `CallMediaPauser.swift` | |
| lockdevice | **Full** both ways: shows peer lock state, locks/unlocks peer, reports Mac lock state and accepts lock requests. `S:Soduto/Services/LockService.swift:72-147` | **Partial**: reads peer state, sends lock request (UI only if peer advertises `lock.request`). Does not report or accept for the Mac. `P:Pairfoil/Features/Device/LockDevicePlugin.swift:33-51`, `P:Pairfoil/ViewModels/PairfoilAppModel.swift:248` | KDE Connect for Android has no lock plugin, so this only matters for Linux/Windows peers. |
| digitizer (drawing tablet) | **Full** (In). CGEvent tablet subtype with pressure. `S:Soduto/Services/DigitizerService.swift:28-38,88-106` | **Missing**. Roadmap "Later". | Pressure only reaches apps that read CGEvent tablet fields. |
| screensaver-inhibit | Missing | Missing | |
| pausemusic | Full (call pause) | Full (`CallMediaPauser.swift`) | |
| bigscreen / virtualmonitor / shareinputdevices | Missing | Missing | Not useful with Android peers. |
| webcam (non-KDE, custom `kdeconnect.webcam.*`) | **Experimental**, needs a Soduto sibling phone app. Always advertised. `S:Soduto/Services/WebcamService.swift:59-67`, `S:README.md:156` | N/A by principle (stock KDE Connect only, `P:PRODUCT.md`). | |

### 1.1 Advertised identity capabilities

Pairfoil (static sets, `P:Pairfoil/Core/Models/DeviceInfo.swift:73-156`):

- Incoming: ping, notification, notification.request, notification.reply, clipboard, clipboard.connect, battery, mpris, mpris.request, systemvolume, systemvolume.request, lock, connectivity_report, telephony, share.request, share.request.update, mousepad.request, presenter, sms.messages, sms.attachment_file, contacts.response_uids_timestamps, contacts.response_vcards, sftp, runcommand.request, findmyphone.request.
- Outgoing: ping, notification, notification.request, notification.reply, notification.action, clipboard, clipboard.connect, battery, mpris.request, mpris, findmyphone.request, systemvolume.request, systemvolume, lock.request, share.request, mousepad.keyboardstate, mousepad.echo, sms.request, sftp.request, sms.request_conversations, sms.request_conversation, sms.request_attachment, contacts.request_all_uids_timestamps, contacts.request_vcards_by_uid, telephony.request_mute, runcommand, runcommand.output.

Soduto (computed per service, follows user toggles; `S:Soduto/Services/*`):

- Adds over Pairfoil: incoming `lock.request`, `mousepad.keyboardstate`, `runcommand` (list), `digitizer.session`, `digitizer`, `battery.request`, `webcam.stream_status`; outgoing `lock`, `mousepad.request`, `runcommand.request`, `share.request.update`, `battery.request`, `connectivity_report.request`, `webcam.*`.
- Lacks vs Pairfoil: `notification` outgoing and `notification.request/reply` incoming (correct: it has no sendnotifications), `runcommand.output`.
- Soduto removes capabilities when the user turns a service direction off (e.g. `ClipboardService.swift:52-57`). Pairfoil always advertises everything and filters per device later (clipboard and notifications only).

---

## 2. Non-plugin features

| Area | Soduto | Pairfoil |
|---|---|---|
| UDP discovery | Yes. `S:Soduto/Core/BroadcastIdentity.swift:65`, broadcast only at start, network change, Cmd+R (`S:Soduto/UI/Controllers/StatusBarMenuController.swift:183`) | Yes. `P:Pairfoil/Core/Network/UDPDiscoveryService.swift` |
| mDNS | Browse + advertise (NWBrowser, DNSService). `S:Soduto/Core/MDNSBrowseService.swift:36`, `MDNSAdvertisementService.swift:35-54` | Browse + advertise, TXT id/name/type/protocol. `P:Pairfoil/Core/Network/MDNSDiscovery.swift:22,110,334` |
| Bluetooth | No | No |
| Manual / remote | None found (no connect-by-IP) | Connect by IP or Tailscale name; Tailscale peer discovery. `P:Pairfoil/Core/Network/TailscaleDiscovery.swift` |
| Protocol version | 8; accepts peers >= 6 (`S:Soduto/Core/ConnectionProvider.swift:31,306-308`) | 8; rejects < 8 (`P:Pairfoil/Core/Models/DeviceInfo.swift:201,229`) |
| TLS | SwiftNIO + NIOSSL (BoringSSL), STARTTLS handler, TLS 1.2 min (TLS 1.3 capable). `S:Soduto/Core/Network/STARTTLSHandler.swift:210`, `Connection.swift:726` | Main link: SecureTransport (`SSLCreateContext`, deprecated, TLS 1.2 only). Payloads: Network.framework TLS 1.2+. `P:Pairfoil/Core/Network/DeviceConnection.swift:323-341`, `PayloadTransfer.swift:103` |
| Handshake checks | Checks `targetDeviceId`/`targetProtocolVersion` (`S:Soduto/Core/ConnectionProvider.swift:335-350`) and post-TLS id/version match (`Connection.swift:791-803`) | Neither check; relies on fingerprint pinning (`P:Pairfoil/Core/Network/DeviceConnection.swift:299-311,450-452,491-510`) |
| Pairing UX | Pairing window listing nearby devices, 8-char verification code "XXXX XXXX", welcome window. `S:Soduto/UI/Views/PairingView.swift:28,202-205`, `S:Soduto/Core/CertificateUtils.swift:225-245`, `WelcomeWindowController.swift` | Popover card + actionable notification; shows full SHA-256 cert fingerprint, ±30 min timestamp check, 30 s timeout, re-pair after phone reset. `P:Pairfoil/Views/MenuBarView.swift:345-371`, `P:Pairfoil/Core/Service/PairfoilService+Pairing.swift:87`, `DeviceConnection.swift:515-586` |
| Multiple devices | Yes (device list, dashboard sidebar) | Yes (sidebar per phone, Share chooser) |
| Own name / type | Name = Mac name, not editable or sanitised; type user-selectable (`S:Soduto/Core/Configuration/Configuration.swift:272-290`) | Name editable but not sanitised or capped at 32 (`P:Pairfoil/ViewModels/SettingsViewModel.swift:57-62`); type hard-coded `laptop` (`P:Pairfoil/Core/Security/DeviceIdentity.swift:280`) |
| Finder integration | "Soduto Files": a separate sandboxed AppKit file-browser app (tabs, thumbnails, copy/move/delete/new folder) over SFTP via Citadel. Main app opens an `sftp://user:password@ip:port/path` URL with it. Not a File Provider. Host key `acceptAnything()`. Registers itself for every `sftp://` URL. `S:Soduto Files/SftpFileSystem.swift:53-58,279-284`, `S:Soduto/Services/SftpService.swift:153-167,208-217`, `S:Soduto Files/Info.plist:28-31` | Phone mounted as a real Finder volume: own NFSv3 server on loopback + `mount_nfs`, no admin password, lazy reads with read-ahead, buffered writes, host key pinned (TOFU), multiPaths as folders, optional ADB transport, auto-unmount and crash cleanup. `P:Pairfoil/Features/Files/PhoneDrive/NFS/PhoneNFSServer.swift:1-15`, `PhoneMount.swift:1-13`, `SSH/SSHConnection.swift:24,486`, `ADBTransport.swift` |
| Share extension | "Soduto Share" with device picker and Touch Bar scrubber; hand-off via app group + Darwin notification. `S:Soduto Share/Controllers/ShareExtensionController*.swift`, `S:Soduto/AppDelegate.swift:83,173` | "PairfoilShare" with chooser. `P:PairfoilShare/ShareViewController.swift`, `ShareHandoff.swift` |
| Drop to send | On the status-bar icon itself (`S:Soduto/UI/Controllers/StatusBarMenuController.swift:57,134-180`) | On the open popover and device window (`P:Pairfoil/Views/MenuBarView.swift:84`, `Views/Main/DeviceDetailView.swift:59`); uses `MenuBarExtra` (`P:Pairfoil/App/PairfoilApp.swift:84`) |
| Services menu | None | None |
| Shortcuts / App Intents | None (roadmap, `S:README.md:146`) | None (roadmap "Coming next"); phone can run Mac Shortcuts |
| Widgets | None (roadmap, `S:README.md:151`) | None (roadmap "Later") |
| Menu bar UI | NSMenu with per-device submenus of service actions (`S:Soduto/UI/Views/DeviceMenu.swift`, `ServiceActionMenuItem.swift`) | SwiftUI popover with status, actions, messages, count badge (`P:Pairfoil/Views/MenuBarView.swift`) |
| Main window | Several windows: SwiftUI Dashboard (sidebar, media players with wave seek bar, volume sinks), SMS, Remote Control, Run Commands, Find My, Device Info, Preferences | One window with sidebar per phone: Overview, Messages, Notifications, Files, Commands (`P:Pairfoil/Views/Main/MainWindowView.swift:12-33`); Dock badge (`P:Pairfoil/App/DockPresence.swift:66`) |
| Notifications UX | UNUserNotification with reply, actions, OTP copy, call Mute | Same, plus in-app list grouped by app, images, WhatsApp de-dupe, call card |
| SMS app UX | Conversation list with search, detail, compose, new conversation, SIM badge | Messages pane with search, compose, new conversation, SIM picker and names, read state, attachments |
| Updater | Sparkle 2, EdDSA key, appcast at soduto.thenoton.com, checks every 12 h (`S:Soduto/Info.plist:37-46`, `S:Soduto/UpdateManager.swift`) | Custom: JSON feed (`P:updates/latest.json`), SHA-256 + same-certificate check (`P:Pairfoil/Updates/BundleSignature.swift`, `P:docs/signing.md`) |
| Launch at login | `SMAppService.mainApp` on 13+, legacy `SodutoLauncher` helper (`S:Soduto/Core/Configuration/Configuration.swift:333-369`) | `SMAppService.mainApp` (`P:Pairfoil/ViewModels/SettingsViewModel.swift:91-96`) |
| Localisation | English only; 49 `NSLocalizedString` calls; `knownRegions` en/Base (`S:Soduto.xcodeproj/project.pbxproj:1147`) | English only; `STRING_CATALOGS = YES` but no `.xcstrings` file |
| Accessibility | 0 explicit accessibility modifiers | 19 explicit modifiers; Reduce Motion setting (`P:Pairfoil/Views/Components/MotionPreference.swift`) |
| Minimum macOS | 14.0 (v3.1.1 for 11-13) (`S:README.md:46`) | 15.0 (`P:PRODUCT.md`) |
| Sandbox | App, Files and Share all sandboxed; hardened runtime (`S:Soduto/Soduto.entitlements`) | Main app not sandboxed; Share extension sandboxed |
| Dependencies | swift-nio, swift-nio-ssl, swift-certificates, Citadel (SSH), Sparkle, mediaremote-adapter | None (own SSH/SFTP, NFS, TLS glue); bundles mediaremote-adapter script |
| Distribution | DMG on GitHub; signed with a free "Apple Development" cert, not notarized; GPG-signed SHA-256 file; no Homebrew; not App Store (`S:README.md:58-68,512-518`) | DMG/zip per arch on GitHub; self-signed "Pairfoil Self-Signed" cert, not notarized; Homebrew tap `harshmandan/pairfoil/pairfoil` (`P:ROADMAP.md`, `P:docs/signing.md`) |
| Tests | 1 file, 104 lines (`S:SodutoTests/SodutoTests.swift`) | 19 files incl. parity, parsing, updater, snapshots (`P:PairfoilTests/`) |

---

## 3. Gaps

### 3.1 Soduto has, Pairfoil lacks (ranked by value)

1. **Pairing verification code.** Soduto computes KDE's code: SHA-256 over both public keys (DER, larger first) plus the pair timestamp as a decimal string, first 8 hex chars (`S:Soduto/Core/CertificateUtils.swift:225-263`, `S:Soduto/Core/DefaultPairingHandler.swift:126-131,243`; KDE: `P:Vendor/kdeconnect-kde/core/backends/pairinghandler.cpp:188-208`). Pairfoil shows the peer's full SHA-256 certificate fingerprint and tells the user the phone shows "the same key" (`P:Pairfoil/Views/MenuBarView.swift:360-371`). Android's pairing prompt shows the 8-char code, not that fingerprint, so users can't easily compare. *What it takes:* keep the request/accept timestamp on `DeviceConnection`; extract SubjectPublicKeyInfo DER from both certificates (Qt's `publicKey().toDer()` is SPKI, not the raw key from `SecKeyCopyExternalRepresentation`); show the code in the popover card and the notification. Small (about 50 lines plus a test against a KDE vector).
2. **Battery alerts.** Soduto notifies on `thresholdEvent == 1` or critical charge, once per level, and clears on charge (`S:Soduto/Services/BatteryService.swift:155-175`). Pairfoil already parses `thresholdEvent` (`P:Pairfoil/Features/Device/BatteryPlugin.swift:78`). *Takes:* a notification plus de-dupe state, and an optional "fully charged" alert. Small.
3. **Control the phone from the Mac (remote keyboard and mouse).** Soduto uses a CGEventTap on keyboard, mouse and scroll, hides and centres the cursor, Esc to stop, and maps keys to `key`/`specialKey` (`S:Soduto/Services/RemoteControlService.swift:149-292`, `S:Soduto/UI/Views/RemoteControlView.swift`). *Takes:* outgoing `mousepad.request`, incoming `mousepad.keyboardstate`/`echo`, Accessibility (already granted for input), a capture window. Keys need KDE Connect's Remote Keyboard IME on the phone; pointer needs its Mouse Receiver accessibility service. Medium.
4. **Initial clipboard sync on connect.** Soduto sends `clipboard.connect` with the last local change time (`S:Soduto/Services/ClipboardService.swift:90`). Pairfoil advertises it but never sends it. *Takes:* send in `onConnected` when sync is on. Trivial.
5. **Loop and shuffle for phone players.** `S:Soduto/UI/Models/DeviceDashboardModel.swift:154-158`, `PlayerRowView.swift:453`. *Takes:* parse `loopStatus`/`shuffle`, send `setLoopStatus`/`setShuffle`. Small.
6. **Drawing tablet (digitizer).** CGEvent mouse events with tablet-point subtype and pressure (`S:Soduto/Services/DigitizerService.swift:28-38`). Works in apps that read CGEvent tablet fields (Preview, Markup, Pixelmator Pro). *Takes:* new plugin, session handling, coordinate mapping. Medium; niche.
7. **Drop onto the menu bar icon itself.** `S:Soduto/UI/Controllers/StatusBarMenuController.swift:57,134-180`. Pairfoil uses `MenuBarExtra`, which has no drag target on the icon. *Takes:* an `NSStatusItem` button drag destination, which may mean leaving `MenuBarExtra`. Medium for a small win.
8. **Per-service on/off switches that also change advertised capabilities.** Soduto's preferences toggle each service's incoming and outgoing side (`S:Soduto/UI/Controllers/ServicePreferencesViewController.swift`). Pairfoil has per-device toggles for clipboard and notifications only (`P:Pairfoil/Core/Models/PairedDevice.swift:17-18`). Medium.
9. **Selectable device type.** `S:Soduto/Core/Configuration/Configuration.swift:276-290`. Pairfoil always says `laptop`. Better: detect desktop Macs (no internal battery) automatically. Trivial.
10. **macOS 14 support.** Soduto runs on Sonoma; Pairfoil needs Sequoia. Cost depends on 15-only API use. Unknown effort.
11. **Lock service for the Mac** (report the Mac's lock state, accept lock requests) and **remote commands** (run a peer's commands). `S:Soduto/Services/LockService.swift:72-121`, `RunCommandService.swift:60-65`. Only matter with Linux/Windows KDE peers. Low.
12. **App sandbox and hardened runtime.** Real hardening, but it conflicts with Pairfoil's `mount_nfs`, `adb`, Shortcuts and unsandboxed commands. Not recommended.
13. **Webcam.** Needs a custom phone app; excluded by Pairfoil's principle. Skip.

### 3.2 Pairfoil has, Soduto lacks

- Phone as a real Finder drive (NFS, read/write, lazy reads, ADB mode, host-key pinning). Soduto's file browser is a separate app, passes the SFTP password in a URL, accepts any host key and claims all `sftp://` URLs.
- Works away from home: Tailscale discovery and connect-by-IP/hostname. Soduto has no manual connect.
- Away-lock: lock the Mac when the phone leaves (`P:Pairfoil/Features/Device/AwayLock.swift`). Soduto lists it as unchecked roadmap (`S:README.md:149`).
- Incoming-call card with photo, Silence and on-call timer.
- Phone can run Mac Shortcuts; commands run outside a sandbox, so they can touch user files.
- WhatsApp de-duplication and click-through to WhatsApp for Mac.
- SMS read state, SIM naming, menu-bar unread messages.
- Received files get the quarantine attribute.
- SFTP connects to the connection's address, not the packet's `ip` (`P:Pairfoil/Features/Files/SftpPlugin.swift:98-101`), and uses `multiPaths`/`pathNames`. Soduto ignores `multiPaths` and trusts `ip`.
- Editable device name; menu bar count; Dock badge; one main window.
- Homebrew cask; no third-party dependencies; small download.
- A real test suite.

---

## 4. Protocol behaviour: where Pairfoil differs from protocol.md

Ordered by impact.

1. **No pairing verification key.** The spec says the prompt "may include" an 8-char code (protocol.md "Device Pairing"); Android and KDE desktop show it. Pairfoil shows a different value (see 3.1 #1). `P:Pairfoil/Views/MenuBarView.swift:360-371`.
2. **Capabilities advertised but not implemented.**
   - Outgoing `kdeconnect.notification` and incoming `kdeconnect.notification.request` and `kdeconnect.notification.reply` belong to KDE's *sendnotifications* plugin (`P:Vendor/kdeconnect-kde/plugins/sendnotifications/*.json`). Pairfoil never sends `notification` and ignores the other two (`P:Pairfoil/Features/Notifications/NotificationPlugin.swift:20-24,334-335`). Android may enable its "Receive notifications" plugin for the Mac and send requests that go nowhere. Remove them from `P:Pairfoil/Core/Models/DeviceInfo.swift:75-77,118`.
   - Outgoing `kdeconnect.clipboard.connect` is advertised (line 123) but never sent.
3. **`kdeconnect.mousepad.echo` is malformed.** Spec: the echo repeats the request fields plus `isAck`. Pairfoil sends only `{isAck: true}` (`P:Pairfoil/Features/Input/MousepadPlugin.swift:40-45`). KDE's receiver drops an echo without `key` (`P:Vendor/kdeconnect-kde/plugins/remotekeyboard/remotekeyboardplugin.cpp:64`). Soduto echoes the request (`S:Soduto/Services/RemoteInputService.swift:72,449`). Low impact today (Android's mouse pad doesn't ask for acks), but cheap to fix.
4. **Handshake checks missing.** Spec: the receiver checks `targetDeviceId`/`targetProtocolVersion` and aborts on mismatch; after TLS, `deviceId` and `protocolVersion` must match the pre-TLS identity. Pairfoil does neither (`P:Pairfoil/Core/Network/DeviceConnection.swift:299-311,450-452`). Paired devices stay safe through fingerprint pinning (`DeviceConnection.swift:491-510`), but an unpaired peer can switch ids mid-handshake. Soduto implements both (`S:Soduto/Core/ConnectionProvider.swift:335-350`, `S:Soduto/Core/Connection.swift:791-803`).
5. **Own `deviceName` not sanitised.** Spec: 1-32 chars, none of `"',;:.!?()[]<>`. Pairfoil sends the Mac name or the user's text after trimming only (`P:Pairfoil/ViewModels/SettingsViewModel.swift:57-62`, `P:Pairfoil/Core/Security/DeviceIdentity.swift:83-85`), though it sanitises incoming names (`DeviceInfo.swift:209-214`). Apply `cleanName` on save and at startup. (Soduto doesn't either.)
6. **`deviceType` always `laptop`** (`P:Pairfoil/Core/Security/DeviceIdentity.swift:280`). iMac, Mac mini and Mac Studio show a laptop icon on the phone.
7. **Protocol 7 peers rejected.** Spec allows 7 or 8; Pairfoil requires 8 (`P:Pairfoil/Core/Models/DeviceInfo.swift:201,229`). Only very old KDE Connect builds are affected. Deliberate is fine, but say so in docs.
8. **`connectivity_report` keys.** Spec: arbitrary unique strings. Pairfoil keeps only keys that parse as `Int64` (`P:Pairfoil/Features/Device/ConnectivityReportPlugin.swift:60`). Android sends integer subscription ids, so no visible bug.
9. **TLS stack.** Not a spec issue: the main channel uses deprecated SecureTransport, which tops out at TLS 1.2 (`P:Pairfoil/Core/Network/DeviceConnection.swift:323-329`). Payloads already use Network.framework. Worth planning a move before Apple removes SecureTransport.

Behaviour that matches the spec (checked): pair-request timestamp required and within ±30 min, accept carries no timestamp (`DeviceConnection.swift:515-586`); mDNS service `_kdeconnect._udp` with `id` and `protocol` TXT (`MDNSDiscovery.swift:22,334`); MPRIS `SetPosition` in ms and `Seek` in µs (`MacMediaPlugin.swift:86-90`); album art payload flow (`MediaControlPlugin.swift:151-193`, `MacMediaPlugin.swift:168`); clipboard.connect stale check (`ClipboardPlugin.swift:172-184`); share `numberOfFiles`/`totalPayloadSize`/`creationTime`/`lastModified` (`SharePlugin.swift:273-277`); `sftp` `errorMessage` and `multiPaths` (`SftpPlugin.swift:89-101`); `battery` `thresholdEvent` sent (`BatteryPlugin.swift:115`).

Notes on protocol.md itself: it is the upstream KDE reference, not Soduto-specific. Two typos to watch if anyone codes from it: the `kdeconnect.sms.request` example uses `base64EncodeFile` while the field list says `base64EncodedFile`; the `share.request` example uses `payloadInfo` instead of `payloadTransferInfo`. The verification-key text says "alphabetical order", but KDE actually hashes the larger DER blob first.
