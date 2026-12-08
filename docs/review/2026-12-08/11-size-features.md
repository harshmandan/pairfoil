# Pairfoil LOC review: Features (excluding Files)

Scope: `Pairfoil/Features/{Calls,Clipboard,Commands,Device,Input,Media,Messages,Notifications}`, 45 Swift files.
This was a read-only review: nothing was edited, built or committed. Every claim below was checked against the code with grep across `Pairfoil/`, `PairfoilTests/`, `PairfoilUITests/` and `PairfoilShare/`.

**Line counts.** "Code" means lines that are not blank and not comments. This area has **6,472 code lines and 1,057 comment lines**. The counter treats `///` doc comments as comments, which may be why this is higher than the ~5.8k figure in the brief.

Per file, largest first: NotificationPlugin 690, ConversationView 349, InputSynthesizer 338, SMSPlugin 325, CallCard 321, MessagesPane 300, RunCommandPlugin 268, NowPlayingReader 236, ClipboardPlugin 226, NewMessageView 223, NotificationsPane 218, MediaControlPlugin 200, NotificationImages 200, ContactBook 195. Everything else is under 150.

## Key fact that drives several cuts

`PairfoilService` is `@MainActor`. It calls every plugin callback on the main thread: `onConnected`, `onDisconnected`, `onConnectionReplaced`, `handlePacket` and `handlePayload*` (`PairfoilService+Connections.swift:151-160, 205-217, 257-275`).

It also routes each packet only to the plugins whose `supportedPacketTypes` contain its type (`:152`).

Two consequences:
- `guard packet.type == X` at the top of a single-type plugin can never fail.
- The `DispatchQueue.main.async`, `Task { @MainActor }` and `NSLock` code inside those callbacks only works around the protocol not being `@MainActor`.

---

## 1. Dead code (behaviour-preserving)

| # | Where | What | Lines | Risk | Conf. |
|---|---|---|---|---|---|
| D1 | `Device/LockDevicePlugin.swift:16-38,47-51` | `isLocked` is published but never read anywhere. `requestState` has no callers. `handlePacket`, `onDisconnected` and `onConnectionReplaced` exist only to maintain that dead state. Keep `lock()` and set `supportedPacketTypes = []`. The incoming `PacketType.lock` capability at `DeviceInfo.swift:90` (Core) can then go too. | ~18 | low | high |
| D2 | `Media/RemoteVolumePlugin.swift:108-114` | `setMuted(sinkName:…)` has 0 callers. | 7 | none | high |
| D3 | `Device/BatteryPlugin.swift:12-18,78,85` | `thresholdBatteryEvent` is stored and never read (the review confirms this). Without it, the explicit init is the same as the memberwise one. Note: review item "battery low alert" would need it back. | ~9 | none | high |
| D4 | `Messages/ContactsPlugin.swift:38-41` | `contact(for:on:)` has 0 callers. `TelephonyPlugin` uses `contactNow`, and the UI reads `books` directly. | 4 | none | high |
| D5 | `Messages/SMSMessage.swift:36,78,89,102` (+ `SMSPlugin.swift:239`) | `SMSMessage.event` is parsed and stored but never read. | ~4 | none | high |
| D6 | `Device/PingPlugin.swift:41-46` | The `message:` parameter of `sendPing` is never passed. The only caller is `PairfoilService+Pairing.swift:71`. | 3 | none | high |
| D7 | `Notifications/NotificationPlugin.swift:20-24` | `notificationRequest` and `notificationReply` are listed in `supportedPacketTypes`, but `handlePacket` returns early for anything except `notification` (`:335`). They are routed and then dropped. | 2 | none | high |
| D8 | `Media/NowPlayingReader.swift:59,95-99,265` | The artwork `mimeType` is stored and returned, but the only consumer, `MacMediaPlugin.swift:155`, uses only `.data`. `phoneReadable` keeps its tuple because tests use it. | ~3 | none | high |
| D9 | single-type plugins: FindMyPhone:19, Ping:18, Mousepad:34, Presenter:35, MacVolume:49, MacMedia:60, Clipboard:157, Notification:335 | Standalone `guard packet.type == X else { return }` can never fail, because the dispatcher already filters by type (`+Connections.swift:152`). The guards merged with `let deviceId` are only shortened. | ~8 | low (defensive) | high |
| D10 | Mousepad:11-17, Presenter:12-16, RunCommand:12-18, SMSPlugin:13-22, ContactsPlugin:18-24, MacVolume:17-22, MacMedia:21-25, Telephony:16 | `static let xType = PacketType.x` aliases, plus computed `var supportedPacketTypes { [...] }`. Nothing outside the files uses the aliases (grep returns 0). `PacketType` already names every packet "once". | ~30 | none | high |
| D11 | 11 plugins (`init() {}` in Telephony, Contacts, Mousepad, Presenter, Ping, FindMyPhone, Lock, Connectivity, MacVolume, MediaControl, RemoteVolume) | Empty explicit initializers. | 11 | none | high |
| D12 | 12 empty `onConnected {}` / `onDisconnected {}` stubs (Telephony×2, Ping×2, FindMyPhone×2, Contacts, SMS, Mousepad, Presenter, Lock, Connectivity), plus 2 in Files/SharePlugin | Add empty defaults in the `PairfoilPlugin` extension. These are protocol requirements, so defaults still dispatch dynamically. The warning at `PluginProtocol.swift:20-23` doesn't apply to them. Net, after adding the 2 defaults. | ~10 | none | high |
| D13 | 7 copies of `/// Its state belongs to the device… \n func onConnectionReplaced(...) {}` (Connectivity, Lock, Presenter, RemoteVolume, MediaControl, SMS, Contacts) | Replace with a `DeviceScopedPlugin` marker protocol whose extension supplies the no-op. Net. | ~9 | low | med |
| **Dead subtotal** | | | **~118** | | |

### Used only by tests (the app never calls them; the tests would need small edits)

| # | Where | What | Lines | Risk |
|---|---|---|---|---|
| T1 | `Commands/RunCommandPlugin.swift:21,215-217,267-271,284-286,305-312` | `commandLogs` and `appendLog`, plus their three `main.async` log blocks. No view shows them: the only reader is `PairfoilTests.swift:434`. | ~20 | low |
| T2 | `Notifications/NotificationImages.swift:61-68,100-109` | `store(_:deviceId:hash:)` and `removeAll()` are used only by `NotificationImagesTests`. Production calls `normalized` and `keep`. | ~14 | low |
| T3 | `Messages/SMSPlugin.swift:329-331` | The single-message `merging(_:into:)` overload (tests only). | 3 | none |
| T4 | `Messages/SMSReadStateStore.swift:93-95` | `isRead(deviceId:message:)` (tests only). | 3 | none |
| T5 | `Messages/ContactBook.swift:33` | `isEmpty` (tests only). | 1 | none |
| **Test-only subtotal** | | | **~41** | |

---

## 2. Duplication across plugins

| # | Where | What | Lines saved (net) | Risk | Conf. |
|---|---|---|---|---|---|
| U1 | `NotificationPlugin.swift:44-127` | Category setup: about 70 code lines of one-off `UNNotificationAction`/`UNNotificationCategory` constants. Replace with three shared actions, a local `category(id, actions)` helper and one array literal (~16 lines). Also make the 5 action-ID string literals (repeated at `:602,611,629,704`) constants. | ~50 | none | high |
| U2 | `NotificationPlugin.swift:692-713` vs `:250-258`, `:310-318` | The delegate builds the reply and dismiss packets again instead of calling the plugin's own `reply`/`dismiss` (or a `sendReply(replyId:…)` helper). | ~10 | low | high |
| U3 | `NotificationPlugin.swift:558-561` and `:566-569` | The same four-condition "still wanted" guard appears twice in `post()`. Use a local closure. | ~4 | none | high |
| U4 | Ping:23-38, Notification:736-744, Telephony:89-94 (app-wide also SharePlugin ×3, ShareInbox, Pairing, UpdateController) | `UNMutableNotificationContent` + `UNNotificationRequest` + `add` + error log. Add a `Banner.post(id:title:body:sound:)` helper. About 12 lines here, ~25 app-wide. | ~12 | low | high |
| U5 | Clipboard:193-195, 208-210, 244-246; Notification:321-326; ConversationView:118-119; NotificationsPane:215-216 | `clearContents` + `setString` (+ `lastChangeCount`). Add a `Pasteboard.copy(_:)` helper and a private `write(_:)` in Clipboard. | ~8 | none | high |
| U6 | `PhoneNotification.packageName` (PhoneNotification:37-41), `NativeNotificationFilter.isWhatsApp` (:35-38), `SMSNotificationMatcher.isSMSApp` (:32-35) | Three parsers of Android's notification key `user\|pkg\|id\|tag\|uid`, each with slightly different validation. Parse once. | ~6 | low (unifying the validation changes behaviour on malformed keys) | high |
| U7 | `MediaControlPlugin.swift:213-237`, `:93-96`/`:171-174`, `:112-121` | (a) `sendAction`, `setVolume` and `setPosition` each add the current player and send; use one `send(_ body:)` helper (~8). (b) The `requestNowPlaying` packet is built twice (~3). (c) Ten `if packet.body[k] != nil { state.x = … }` lines; use a key-path table for the bools and ints (~6). | ~17 | none | high |
| U8 | `SystemAudio.swift:14-98`, `MacVolumePlugin.swift:72,89`, `MacMediaPlugin.swift:128` | Five functions repeat the `AudioObjectGetPropertyData` boilerplate, and three 5-line address builders are identical except for the selector. Add a generic `get<T>(object, selector, scope)` and `address(selector, scope)`, plus a `volumePercent` helper (the percent expression appears 3 times). | ~20 | low | high |
| U9 | `NowPlayingReader.swift:104-111,116-124,246-251,185/193` | Three `Process()` setups for `/usr/bin/perl script framework …`; use one factory. `parse()` computes `app` twice. | ~9 | none | high |
| U10 | `PhoneNowPlaying.swift:98-104,115-120,127-133` | The same six MPRemoteCommands are listed three times: enable, disable and add targets. One table of `(command, action, isEnabled(track))`. | ~8 | low | high |
| U11 | `RunCommandPlugin.swift:108-138` | `addCommand`, `removeCommand` and `updateCommand` are the same lock+mutate+save+sendConfig. Use one `edit(_:connection:)`. | ~12 | none | high |
| U12 | `ClipboardPlugin.swift:172-177,183-190,255-262` | Two consecutive `if packet.type == clipboardConnect`, the timestamp branch and the broadcast packet build can be folded. `Int64(Date()…*1000)` appears 4 times; make it a `nowMillis` helper (clarity, 0 lines). | ~6 | none | high |
| U13 | `InputSynthesizer.swift:116-128,168-192,71-73` | The second click of a double-click is a hand copy of `postMouseEvent` with `clickState`. The modifier press/release is 8 near-identical lines; use a loop over `[(flag, key)]`. Also the one-line `isAccessibilityTrusted` wrapper, and `?? false` on a non-optional `bool(for:)`. | ~9 | none | high |
| U14 | `PresenterOverlay.swift` | `PresenterDotView` computes `x - dot/2` then adds `dot/2` back. `currentPosition` only forwards `dotPosition`. Every method is tagged `@MainActor` instead of the class. | ~8 | none | high |
| U15 | `CallMediaPauser.swift:59-63`, `MacMediaPlugin.swift:120-124` | "Press the media key, else `MediaRemote` fallback" exists twice. | ~3 | low | med |
| U16 | `CallCard.swift:56-73` | `ringing` and `talking` share a 4-line prologue. | ~3 | none | high |
| U17 | UI: CommandsPane:83-102 (Menu and contextMenu repeat Run/Edit/Delete), NotificationsPane:162-177 ("Show More" button twice), ConversationView:367-395 (`MessageDate.stamp` and `.short` repeat the today/yesterday/weekday logic), MessagesPane:159 / NewMessageView:47 / SMSNotificationMatcher:50 (same "one-to-one thread with this number" filter) | Small shared view builders and helpers. | ~15 | none | high |
| U18 | SMSMessage:76-98, SMSAttachment:18-31 (`id` can be computed), SMSConversation:16-20, SignalStrength (Connectivity:15-18), RemoteCommand:15-19, ThreadReadWatermark:20-23 (move `init?(newestOf:)` to an extension) | Hand-written inits that match what Swift synthesizes. SMSMessage needs `var id = UUID()`. | ~53 | low (compiler-checked) | high |
| U19 | `ConnectivityReportPlugin.swift:36,49,69-70` | `signalStrength` is derivable from `subscriptions` (max strength). | ~4 | low | high |
| U20 | `NotificationViews.swift:73` | `NotificationAppIcon.appName` is never read in `body`. 3 call sites pass it. | ~1 | none | high |
| **Duplication / over-engineering subtotal** | | | **~258** | | |

## 3. Medium-risk cuts (structural; change timing or threading semantics)

| # | What | Lines | Risk |
|---|---|---|---|
| M1 | Make `PairfoilPlugin` `@MainActor`, which matches reality. This removes the `NSLock` in Presenter (and its 3 `Task` hops), the Telephony `Task @MainActor` hops ×3, the FindMyPhone hop, the Battery `main.async` ×2, the Clipboard `main.async` ×4, the SMSPlugin `main.async` ×2 (`:103`, `:247`) and many `@unchecked Sendable`. Battery `:62` relies on the deferral (it checks `isDeviceConnected` after a tick) and must stay deferred. | ~35 | med |
| M2 | Battery, MacVolume, MacMedia, RunCommand and Notification each keep their own `[deviceId: DeviceConnection]` with an identity-checked remove. Iterate the service's verified connections instead, or share a tiny `ConnectionSet` helper. | ~15 | med |
| M3 | MediaControlPlugin keeps 7 per-device dictionaries, and `onDisconnected` clears 6 of them. Fold them into one per-device struct. | ~8 | med |
| **Medium subtotal** | | **~58** | |

## 4. Optional: feature removals (these change behaviour; not counted above)

| # | Feature | Why it's questionable | Lines |
|---|---|---|---|
| O1 | `RemoteVolumePlugin`: the Mac controls a peer's sinks | Android never accepts `systemvolume.request` and never sends `kdeconnect.systemvolume` (review `1-plugins.md:19-21`). It only works with KDE desktop peers. Removing it means deleting the 86-line file plus the `setPhoneVolume` sink branch (`PairfoilService.swift:213-215`), the AppModel sink branch and publisher (`PairfoilAppModel.swift:129,360-367`) and 2 capabilities. Phone volume already goes through mpris `setVolume`. | ~100 |
| O2 | `LockDevicePlugin`: locking the peer | Android has no lock plugin; only desktop peers can be locked. Counts the lines left after D1, plus the `DeviceAction.lock` UI and service wiring. | ~30 beyond D1 |
| O3 | `mousepad.echo {isAck:true}` reply (`MousepadPlugin.swift:39-46`) | KDE's mousepad never sends an echo, and this one lacks the key fields that KDE's own receiver requires (review `1-plugins.md:52`). Drop it, plus its outgoing capability. | ~8 |
| **Optional subtotal** | | | **~140** |

## 5. Comments

- 1,057 comment lines (16% of the area). Most explain *why*: protocol quirks, Android behaviour, threading. They're good and should stay.
- Comments that only restate the code: about **25-30 lines**. Examples:
  - InputSynthesizer:70,75,116,120,168,188 ("First click", "Press modifiers", …)
  - Mousepad:22,36,39
  - RemoteVolume:36,57,74
  - LockDevice:18,40
  - SMSPlugin:235
  - Clipboard:116
  - MediaControl:53,56
  - Notification:582 ("UNUserNotificationCenterDelegate")
  - RemoteCommand:5 ("Data model representing…")
- Xcode file-header boilerplate (`//\n//  X.swift\n//  Pairfoil\n//`) takes about **150 lines** across 41 files. It adds no information, but it's comment-only, so deleting it doesn't change the code count.

## 6. Size compared with KDE Connect desktop

KDE counts are code lines in the cpp/h/mm files of `Vendor/kdeconnect-kde/plugins/*`, excluding the Windows, X11, Wayland, Pulse and Solid backends. QML is noted separately. KDE also leans on Qt and KF libraries (KContacts, KPeople, KNotifications, D-Bus) that Pairfoil has to write itself, so parity or a modest excess is expected.

| Function | Pairfoil | KDE | Comment |
|---|---|---|---|
| battery (both directions) | 139 (Plugin 94 + MacBattery 45) | 237 | smaller |
| clipboard | 226 | 365 | smaller |
| connectivity report | 50 | 122 | smaller |
| contacts (+ vCard parsing, number matching) | 336 | 185 | KDE delegates vCard parsing and lookup to KContacts/KPeople |
| find my phone + ring this device | 137 | 155 + 65 QML | smaller |
| lock device | 31 | 130 | smaller |
| ping | 35 | 52 | smaller |
| mousepad (incl. momentum scroller) | 371 | 315 (macOS backend 220) | +18%, for the inertial scrolling |
| presenter | 123 | 113 + 122 QML | smaller |
| Mac as media player (mpriscontrol) | 380 + shared SystemAudio | 500 | smaller |
| phone's player (mprisremote) + macOS Now Playing | 328 | 1,237 | much smaller |
| Mac volume (systemvolume) | 196 | 437 | smaller |
| remote volume | 86 | 80 | same |
| telephony + pause media | 173 (+ CallCard UI 321) | 220 | same; the floating call card is extra |
| **notifications** | **1,099** (+ 338 views) | **627** | **1.75×**. Adds: image pipeline and on-disk cache, glyph detection and cache, OTP detection, WhatsApp de-dupe, banner reconciliation and image-wait tokens, and the app-wide notification delegate (pairing, updates, calls, Messages routing). |
| SMS plugin + models | 716 | 533 | +34% (read-state store, attachment cache, batching) |
| Messages UI | 872 | 1,524 C++ + 945 QML (smsapp) | much smaller |
| run command (+ Shortcuts, output streaming) | 296 (+141 pane) | 191 (+193 QML) | same |

## Totals

| Bucket | Lines | Share of 6,472 |
|---|---|---|
| Safe (none/low risk): dead code (~118) + test-only code (~41) + duplication and over-engineering (~258) | **~417** | ~6.4% |
| Medium-risk structural cuts | **~58** | ~0.9% |
| Optional feature removals (desktop-peer-only features, malformed echo) | **~140** | ~2.2% |
| Comments only restating code (not code) | ~28 | — |
| Xcode header boilerplate (not code) | ~150 | — |

About half of the safe savings come from four mechanical changes:
- the notification-category table (U1, ~50 lines);
- dropping hand-written inits that Swift synthesizes (U18, ~53);
- the packet-type alias, empty-init and empty-stub boilerplate (D10–D13, ~60);
- the SystemAudio and MediaControl helpers (U7–U8, ~37).

## Verdict

This area is not bloated. For nearly every plugin, Pairfoil is the same size as or smaller than KDE's desktop implementation with the other platforms' backends removed. It also re-implements things KDE gets from KF libraries: vCard parsing, number matching, notification images and Now Playing.

The safe trim is about 6–7% (~420 of ~6,500 code lines). That is ordinary Swift boilerplate (synthesizable inits, empty protocol stubs, redundant type aliases, a verbose category setup), not wasted subsystems. Real dead state is small: lock state, battery threshold, `SMSMessage.event`, `contact(for:on:)`, `setMuted`, and test-only helpers.

The one outlier is notifications, at 1.75× KDE's size. That size buys real features (images, OTP codes, WhatsApp de-duplication, banner sync), and about 70 lines of it are the category table and duplicated delegate code that can go safely.

Beyond the safe trim:
- Making the plugin protocol `@MainActor` would remove a layer of locks and main-thread hops (~35 lines, medium risk).
- Dropping the two desktop-only features (remote volume, lock) would save about 130 lines more.

Even with every bucket applied, the area shrinks by about 10%, not by a large fraction.

### Cross-area notes (outside this area, seen while checking)

- `DeviceInfo.defaultIncomingCapabilities` / `defaultOutgoingCapabilities` (Core) repeat by hand what the plugins' `supportedPacketTypes` already declare. The incoming list could be derived from them.
- Outgoing `notification` is advertised but never sent (review `1-plugins.md:79`).
- `NotificationPlugin` is also the app-wide `UNUserNotificationCenterDelegate`, handling pairing, updates, telephony and Messages routing. Splitting it out is organisational and wouldn't save lines.
