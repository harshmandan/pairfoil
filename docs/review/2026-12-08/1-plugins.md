# Pairfoil plugin surface and completeness audit

Scope: every plugin in `Vendor/kdeconnect-kde/plugins` (pinned 2026-12-08), compared with Pairfoil's code and the
identity it advertises (`Pairfoil/Core/Models/DeviceInfo.swift:73-156`). Where it mattered, I checked the phone side
against kdeconnect-android `master` (plugin sources fetched via the invent.kde.org API). Read-only: nothing in the repo was built or changed.

Confidence: high where the text says "verified" or cites code. Medium where it depends on Android behaviour I only read
and did not run.

## 0. What the phone actually runs (kdeconnect-android master)

Android plugin directories: battery, clipboard, connectivityreport, contacts, digitizer, findmyphone, findremotedevice,
inputdevicesreceiver, mousepad, mousereceiver, mpris, mprisreceiver, notifications, ping, presenter,
receivenotifications, remotekeyboard, remotekeyboardime, runcommand, sftp, share, sms, systemvolume, telephony.

Facts from those sources that change the picture:
- **No lockdevice plugin.** Locking the phone only works with desktop peers (ROADMAP already says so).
- **No clipboard.file.** Android clipboard handles text only (`clipboard`, `clipboard.connect`).
- **systemvolume on Android only *receives* `kdeconnect.systemvolume`** (desktop sinks) and sends `.request`. It never
  accepts `systemvolume.request`. So `RemoteVolumePlugin` (Mac controlling "phone sinks") only does anything with a KDE
  desktop peer. The phone's media volume is set through mpris `setVolume` (`PairfoilService.swift:205-215`), which works.
- **mousereceiver**: accepts `mousepad.request` (singleclick, doubleclick, middleclick, rightclick, forwardclick, backclick,
  singlehold, singlerelease, scroll, dx/dy, x/y). The Mac can drive the phone's pointer, which is KDE's `remotecontrol`.
- **remotekeyboard**: accepts `mousepad.request` key events. It sends `mousepad.echo` (with isAck plus the key fields) and `mousepad.keyboardstate`.
  The Mac can type on the phone, which is KDE's `remotekeyboard`.
- **inputdevicesreceiver**: KDE's `shareinputdevices` peer. It accepts `shareinputdevices.request` (startEdge/deltax/deltay)
  and `mousepad.request`, and sends `shareinputdevices` (releaseDeltax/releaseDeltay) when the pointer leaves the phone.
- **digitizer**: the phone *sends* `digitizer.session` and `digitizer` (drawing-tablet mode). It accepts nothing.
- **receivenotifications**: accepts `kdeconnect.notification` (needs ticker, appName, id; optional silent, payload icon)
  and sends `notification.request {request:true}`. This is the phone side of KDE's `sendnotifications`.
- **sms request** accepts `attachments` (MMS send) as well as `addresses`, `messageBody`, `subID`, `version`.
- **telephony** sends `contactName = phoneNumber` when the phone has no contacts permission.
- **connectivity_report** entries can carry `name` (carrier) and `slot`, as well as `networkType` and `signalStrength`.
- **mpris (phone controlling desktop)** reads `loopStatus`, `shuffle`, `rate`, `canStop`, `url`, `supportAlbumArtPayload`
  and `fallbackPlayer` as well as the basics. **mprisreceiver (phone's players)** also sends `canFastForward` and `canRewind`.

## 1. Plugin table

Legend: Full / Partial / Missing / N/A (not possible or not meaningful on macOS, or the Android peer has no counterpart).

| KDE plugin | KDE packet types (in / out) | Pairfoil status | What's missing or wrong | Pairfoil refs |
|---|---|---|---|---|
| battery | in battery / out battery | **Partial** | Mac→phone is complete (`batteryQuantity` and `thresholdEvent` too). Phone→Mac: `thresholdEvent` is parsed and stored, then never used. There is no low-battery notification. KDE posts "%1: Low Battery" when thresholdEvent==1 and the phone isn't charging (`batteryplugin.cpp:90-109`). | `Features/Device/BatteryPlugin.swift:78,85`; ROADMAP "Battery alerts" |
| clipboard | in/out clipboard, clipboard.connect, clipboard.file | **Partial** | (1) **Pairfoil never sends `clipboard.connect`** on connect. KDE sends `{content, timestamp}` from `connected()` (`clipboardplugin.cpp:40-43,149-159`). Pairfoil advertises it as outgoing (`DeviceInfo.swift:123`) but only handles it incoming (`ClipboardPlugin.swift:133-149`). Result: after a reconnect the phone has a stale Mac clipboard until the next copy. (2) It accepts a connect packet with timestamp 0 (`isStale` returns false for 0, `ClipboardPlugin.swift:236-238`). KDE ignores those. (3) `clipboard.file` (images/files) is absent. That is desktop↔desktop only, since Android has no clipboard.file. (4) KDE's "share passwords" option corresponds to Pairfoil's concealed-type filter. Fine. | `Features/Clipboard/ClipboardPlugin.swift` |
| connectivity-report | in connectivity_report | **Mostly full** | Ignores the per-SIM `name` (carrier) and `slot`. KDE sorts by slot and exposes the name. Pairfoil labels SIMs "SIM n" (`PhoneSIM.swift:35`). | `Features/Device/ConnectivityReportPlugin.swift:58-65` |
| contacts | in response_uids_timestamps, response_vcards / out request_all_uids_timestamps, request_vcards_by_uid | **Full** | Handles incremental timestamps, deletions and vCard parsing. | `Features/Messages/ContactsPlugin.swift:90-129` |
| digitizer | in digitizer.session, digitizer | **Missing** | The phone as a drawing tablet. macOS would need a virtual tablet (no public API for pressure events without a driver). On ROADMAP "Later". | — |
| findmyphone | out findmyphone.request | **Full** | Empty body, matches KDE. | `Features/Device/FindMyPhonePlugin.swift:25-29` |
| findthisdevice | in findmyphone.request | **Full** | `MacRinger` toggles. KDE also unmutes the sink and plays at 100%. I didn't check whether MacRinger forces volume or unmutes (low risk). | `FindMyPhonePlugin.swift:18-22`, `Features/Device/MacRinger.swift` |
| lockdevice | in/out lock.request, lock | **Partial (desktop peers only)** | Mac→peer `setLocked` works. Missing: `lockResult` is ignored (KDE shows success/failure). `requestState`/`requestLocked` is never called (`LockDevicePlugin.swift:48`), so `isLocked` is dead state. A lockResult-only packet would set `isLocked=false` (`:37`). The Mac doesn't accept `lock.request`, so another KDE desktop can't lock this Mac (low value). Android has no lock plugin, and the UI gates on the peer's capabilities (`PairfoilAppModel.swift:248`). | `Features/Device/LockDevicePlugin.swift` |
| mmtelephony | in telephony, request_mute / out telephony | **N/A** | Linux ModemManager. A Mac has no modem. | — |
| mousepad (phone → Mac) | in mousepad.request / out mousepad.keyboardstate | **Full** | Field set and specialKey map match KDE's macOS implementation exactly (`macosremoteinput.mm:17-50`). Two small deviations: `keyboardstate {state:true}` is sent even without Accessibility permission (`MousepadPlugin.swift:22-28`); KDE sends `hasKeyboardSupport()`. Pairfoil also answers `sendAck` with `mousepad.echo {isAck:true}` **without the key fields** (`MousepadPlugin.swift:40-45`). KDE's own receiver rejects an echo without `key` (`remotekeyboardplugin.cpp:64`), and KDE's mousepad never sends echo at all. Harmless, but malformed. | `Features/Input/MousepadPlugin.swift`, `Features/Input/InputSynthesizer.swift:32-160` |
| mpriscontrol (Mac players → phone) | in mpris.request / out mpris | **Partial** | One synthetic player (`MacMediaPlugin.swift:65-70`). Handles action, SetPosition, Seek, setVolume, albumArtUrl and payload art. It does not send `loopStatus`, `shuffle`, `rate`, `canStop` or `url`, and ignores `setLoopStatus`/`setShuffle`. Android reads all of these (shows repeat/shuffle buttons only when they're present). KDE's macOS mpriscontrol is also minimal (`supportAlbumArtPayload=false`), so Pairfoil is already ahead of upstream on macOS. | `Features/Media/MacMediaPlugin.swift:60-170` |
| mprisremote (phone players → Mac) | in mpris / out mpris.request | **Full (minor gaps)** | Handles per-player state, playerList, album art via payload, SetPosition and setVolume. Ignores `canFastForward`/`canRewind` (sent by Android mprisreceiver), loopStatus, shuffle and rate. | `Features/Media/MediaControlPlugin.swift:81-237` |
| notifications (phone → Mac) | in notification / out notification.request, .reply, .action | **Full** | Reads id, isCancel, silent, appName, title, text, ticker, groupName, conversation, actions, requestReplyId, time, isClearable and payloadHash (with image de-dup). Sends request, cancel, reply (requestReplyId+message) and action (key+action), matching KDE field names. `onlyOnce` and `requestAnswer` are no longer sent by Android master (verified). No per-app mute/filter. | `Features/Notifications/NotificationPlugin.swift:177-430`, `Core/Service/PairfoilService+Connections.swift:165-185` |
| pausemusic | in telephony | **Partial** | Pauses on ringing and talking, with auto-resume (`CallMediaPauser.swift`). Missing KDE options: "only when talking" (`conditionTalking`), "mute instead of pause" (`actionMute`), and the resume toggle (`pausemusicplugin.cpp:33-50`). | `Features/Calls/CallMediaPauser.swift` |
| ping | in/out ping | **Full** | `message` both ways. | `Features/Device/PingPlugin.swift` |
| presenter | in presenter | **Full** | dx/dy with aspect ratio, `stop`. KDE also auto-hides after 500 ms idle and offers pointer styles. Not checked in depth. | `Features/Input/PresenterPlugin.swift`, `PresenterOverlay.swift` |
| remotecommands (run phone's commands) | in runcommand / out runcommand.request | **N/A** | Android doesn't host commands. Not advertised, correctly. | — |
| remotecontrol (Mac drives phone pointer) | out mousepad.request | **Missing** | Android `mousereceiver` accepts it. That needs outgoing `mousepad.request` plus a UI (drag area or "capture pointer"). | — |
| remotekeyboard (type on phone from Mac) | in mousepad.echo, keyboardstate / out mousepad.request | **Missing** | Android `remotekeyboard` accepts key, specialKey, modifiers and sendAck, and replies with echo/keyboardstate. On ROADMAP "Later". Needs outgoing `mousepad.request` and incoming `mousepad.echo` + `mousepad.keyboardstate`. | — |
| remotesystemvolume (Mac controls peer sinks) | in systemvolume / out systemvolume.request | **Full, desktop peers only** | Works against KDE desktop. Android never accepts `systemvolume.request`, so it's inert with phones. | `Features/Media/RemoteVolumePlugin.swift` |
| runcommand (phone runs Mac commands) | in runcommand.request / out runcommand, runcommand.output | **Mostly full** | requestCommandList, key, stop, output streaming and finished/exitCode all present, plus Shortcuts. `canAddCommand=false`, and `setup` is ignored (`RunCommandPlugin.swift:178-180`). KDE answers `setup` by opening its config. Pairfoil could open the Commands pane instead. | `Features/Commands/RunCommandPlugin.swift:90-295` |
| screensaver-inhibit | (no packets) | **Missing (low value)** | KDE inhibits the screensaver while a device is connected. On macOS that would be an IOPMAssertion. Arguably undesirable. | — |
| sendnotifications (Mac → phone) | in notification.request / out notification | **N/A, but over-advertised** | macOS can't read other apps' notifications (ROADMAP "Not possible"). Pairfoil still **advertises outgoing `kdeconnect.notification`** (`DeviceInfo.swift:118`) and **incoming `notification.request`/`.reply`** (`DeviceInfo.swift:76-77`). `NotificationPlugin.handlePacket` returns early for anything that isn't `notification` (`NotificationPlugin.swift:335`). Android loads ReceiveNotificationsPlugin, sends a request, and gets nothing back. | `DeviceInfo.swift:76-77,118-120` |
| sftp | in sftp / out sftp.request | **Full** | startBrowsing; reads user, password, port (int or string), path, multiPaths, pathNames and errorMessage. `serverRunning:false` is ignored (`SftpPlugin.swift:104`). KDE unmounts on it. Pairfoil's drive should tear down or re-request. | `Features/Files/SftpPlugin.swift:85-134`, `Features/Files/PhoneDrive/*` |
| share | in share.request / out share.request, share.request.update | **Partial** | Out: filename, creationTime, lastModified, open:false, numberOfFiles, totalPayloadSize, text and url are all sent. In: text goes to the clipboard, url opens (http/https/mailto), files go to Downloads. Ignored on receive: `lastModified`/`creationTime` (KDE sets the file times, `shareplugin.cpp:122-139`), `open` (KDE opens the file; skipping it may be a deliberate safety choice), and `numberOfFiles`/`totalPayloadSize`, so there is no batch progress. The download folder is fixed to `~/Downloads` (`SharePlugin.swift:126`); KDE has `incoming_path`. `share.request.update` is advertised incoming but just falls through (harmless). | `Features/Files/SharePlugin.swift:34-160,260-340` |
| shareinputdevices (Mac pointer flows onto phone) | in shareinputdevices / out mousepad.request, shareinputdevices.request | **Missing** | Android `inputdevicesreceiver` supports it. The Mac would capture the pointer at a screen edge (CGEventTap plus Accessibility) and stream `mousepad.request`. | — |
| shareinputdevicesremote | in mousepad.request, shareinputdevices.request / out shareinputdevices | **N/A** | Reverse direction. Android doesn't send it. | — |
| sms | in sms.messages, attachment_file / out sms.request, request_conversations, request_conversation, request_attachment | **Partial** | request_conversations, request_conversation (threadID, rangeStartTimestamp, numberToRequest, with paging), request_attachment (part_id, unique_identifier) and send (version 2, addresses, messageBody, subID) are present. **Missing: sending MMS attachments** (`attachments: [{fileName, base64EncodedFile, mimeType}]`, `smsplugin.cpp:70-82`; Android supports it). Message fields read: _id, body, event, type, thread_id, read, sub_id, date, addresses, and attachments (part_id, mime_type, encoded_thumbnail, unique_identifier). | `Features/Messages/SMSPlugin.swift:150-235`, `SMSMessage.swift:100-157` |
| systemvolume (phone controls Mac) | in systemvolume.request / out systemvolume | **Partial** | Exposes one sink named `default` (`MacVolumePlugin.swift:20`) with volume/muted. KDE's macOS backend lists **every output device**, and `enabled:true` switches the default output (`systemvolumeplugin-macos.cpp:289-353,448`). Pairfoil ignores `enabled`. The file comment claiming parity with desktop KDE on macOS is inaccurate (`MacVolumePlugin.swift:6-8`). | `Features/Media/MacVolumePlugin.swift` |
| telephony | in telephony / out telephony.request_mute | **Full** | ringing, talking, missedCall, sms, isCancel (string "true" tolerated), contactName, phoneNumber, phoneThumbnail, and mute ringer. Quirk: Android sets `contactName = phoneNumber` without contacts permission, so Pairfoil treats the number as a contact name (`TelephonyPlugin.swift:52-58`, `isContact: name != nil`). Cosmetic. | `Features/Calls/TelephonyPlugin.swift` |
| virtualmonitor | in/out virtualmonitor, .request | **N/A** | Needs krfb/VNC on Linux. Android has no plugin. | — |

### Capability-advertisement mismatches (DeviceInfo.swift)

| Capability | Direction | Problem |
|---|---|---|
| `kdeconnect.notification` | outgoing (`:118`) | Never sent. Makes Android load ReceiveNotifications. |
| `kdeconnect.notification.request`, `.notification.reply` | incoming (`:76-77`) | Not handled (`NotificationPlugin.swift:335`). |
| `kdeconnect.clipboard.connect` | outgoing (`:123`) | Never sent (see clipboard). |
| `kdeconnect.share.request.update` | incoming (`:97`) | Accepted, no effect (harmless). |
| `kdeconnect.mousepad.echo` | outgoing (`:141`) | Sent malformed: no `key` (see mousepad). |
| `kdeconnect.lock` | incoming (`:90`) | Handled, but the state is never requested or shown. |
| `kdeconnect.systemvolume`, `systemvolume.request` (out) | — | Only meaningful with desktop peers. Fine to keep. |
| *not advertised*: `mousepad.request` (out), `mousepad.echo`/`keyboardstate` (in), `shareinputdevices*`, `digitizer*` | — | Consistent with the features being missing. |

I found nothing that Pairfoil handles but doesn't advertise.
`PairfoilService+Connections.swift` dispatches by `supportedPacketTypes` and doesn't filter by the advertised set. That's harmless.

## 2. Core protocol vs `Vendor/kdeconnect-kde/core`

| Area | Status | Notes |
|---|---|---|
| Identity fields | Full | deviceId, deviceName, deviceType, protocolVersion=8, incoming/outgoingCapabilities, and tcpPort on UDP. targetDeviceId/targetProtocolVersion on the TCP connection packet match `deviceinfo.h:118-146` (`DeviceInfo.swift:158-196`). ID and name validation mirror KDE (`:198-214`). |
| deviceType | Minor gap | Always `.laptop` (`DeviceIdentity.swift:280`). KDE detects desktop vs laptop (`kdeconnectconfig.cpp:110-160`). A Mac mini/iMac/Studio shows as a laptop on the phone. |
| Pairing: timestamp | Full | Requests carry a seconds timestamp. Incoming requests are checked against clock skew, and accepts carry no timestamp (`DeviceConnection.swift:514-640`). There's a 30 s timeout. |
| Pairing: **verification key** | **Missing / mislabelled** | KDE and Android show an 8-hex-char key: SHA-256(larger pubkey DER ‖ smaller pubkey DER ‖ timestamp), first 8 hex digits uppercased (`backends/pairinghandler.cpp:188-209`). Pairfoil never computes it. Its pairing notification shows the **first 23 chars of the certificate fingerprint labelled "Verification Key"** (`PairfoilService+Pairing.swift:81-82`). The in-app sheet shows the full cert fingerprint (`DeviceDetailView.swift:332-345`). The user cannot compare what the phone shows with what the Mac shows. High-value fix. |
| Cert pinning after pair | Full | Fingerprint pinned (`DeviceConnection.swift:488-505`). |
| UDP discovery (1716) | Full | Plus direct "reach out" on failed outbound connections, as upstream does. |
| mDNS `_kdeconnect._udp` | Full | Publishes TXT id, name, type and protocol, same as KDE (`MDNSDiscovery.swift:333-348`). |
| Tailscale discovery | Extra | Not in KDE. |
| Bluetooth backend | **Missing** | KDE has `core/backends/bluetooth` (RFCOMM plus a multiplexing protocol) and Android supports it. Low value on Mac. IOBluetooth RFCOMM is possible but a lot of work. Note only. |
| Loopback backend | N/A | Test only. |
| Payload transfer | Full | TLS payload sockets on 1739-1764 (`PayloadTransfer.swift:21-24`), size −1 and 0 handled, and fingerprint checked on payload TLS (`PairfoilService+Connections.swift:186-200`). |
| Per-device plugin enable/disable | **Missing** | KDE lets every plugin be turned off per device (and only loads plugins whose packet types intersect the peer's capabilities). Pairfoil runs every plugin for every paired device. The only per-device switches are clipboard and notifications (`PairedDevice.swift:17-18`, `SettingsView.swift:379-383`). Security/UX relevance: any paired phone can always move the mouse and type (with Accessibility granted), run the configured commands, ring the Mac and push files. There's no way to turn off remote input or run-command for one phone. |
| Per-device plugin config | Mostly missing | KDE stores per-device config for share (incoming path), runcommand (commands), pausemusic, findthisdevice (ringtone), clipboard (autoShare, sendPassword) and sendnotifications (filters). Pairfoil's settings are global (e.g. `RunCommandPlugin.swift:26`). |

## 3. Features missing entirely, ranked by value for a Mac user

1. **Pairing verification key** (8-char code matching the phone). It's a correctness and security UX bug more than a feature (`PairfoilService+Pairing.swift:81-82`). Small effort.
2. **Per-device plugin switches**, at least for remote input, run command, receive files and find-my-device. Medium effort. Security value.
3. **Send `clipboard.connect` on connect** so the phone has the Mac clipboard after a reconnect. Tiny effort.
4. **Low-battery notification** from `thresholdEvent` (data already parsed, `BatteryPlugin.swift:78`). Tiny. Already on ROADMAP.
5. **Type on the phone from the Mac keyboard** (remotekeyboard). The Android side exists. Medium. On ROADMAP.
6. **Send MMS / picture messages** from Messages (`attachments` with base64). Medium.
7. **Pick the Mac's audio output from the phone**: list all CoreAudio outputs as sinks and honour `enabled`, as KDE macOS does. Small to medium.
8. **Share received: keep file dates and choose a download folder.** Small.
9. **Control the phone's pointer from the Mac** (remotecontrol → Android mousereceiver), and **share the Mac's mouse and keyboard with the phone at a screen edge** (shareinputdevices → inputdevicesreceiver). Medium to large. Niche but distinctive.
10. **Pause-during-calls options** (only when talking, mute instead of pause). Small.
11. **Repeat, shuffle and rate for the Mac player shown on the phone**, and canFastForward/canRewind for phone players. Small, but depends on what MediaRemote exposes.
12. **Phone as a drawing tablet** (digitizer). Large. macOS has no public virtual-tablet API.
13. **Bluetooth link.** Large, low value.
14. Screensaver inhibit. Low or negative value.

Not possible or N/A: sendnotifications (macOS can't read notifications), mmtelephony, virtualmonitor (no Android peer),
remotecommands (Android hosts no commands), locking the phone (no Android plugin).

## 4. Small protocol hygiene fixes

- Stop advertising outgoing `notification` and incoming `notification.request`/`.reply` (`DeviceInfo.swift:76-77,118`).
- Make the `mousepad.echo` reply carry the original key fields, or drop the echo (`MousepadPlugin.swift:40-45`). Send keyboardstate `false` without Accessibility.
- Ignore `clipboard.connect` with timestamp 0, as KDE and Android do (`ClipboardPlugin.swift:236`).
- LockDevice: handle `lockResult`, and only update `isLocked` when the key is present (`LockDevicePlugin.swift:37`).
- SFTP: act on `serverRunning:false` (`SftpPlugin.swift:104`).
- deviceType: `desktop` for non-portable Macs (`DeviceIdentity.swift:280`).
- Telephony: treat `contactName == phoneNumber` as "no contact" (`TelephonyPlugin.swift:52-58`).
- Connectivity: use the carrier `name` as the default SIM label (`ConnectivityReportPlugin.swift:61-64`, `PhoneSIM.swift:35`).
- Fix the misleading comment in `MacVolumePlugin.swift:6-8`.
