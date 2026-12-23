# Architecture

Pairfoil's source is laid out like KDE Connect's, so a file here has an obvious
counterpart in `Vendor/kdeconnect-kde`. When you change how a plugin behaves,
read the KDE plugin of the same name first.

## The tree

```
Pairfoil/
  App/                 app entry, menus, Dock, quitting
    Updates/           the built-in updater
  Core/                the protocol: packets, pairing, connections
    Backends/Lan/      Wi-Fi: discovery, TLS connections, payloads
    Backends/Tailscale/
    Daemon/            PairfoilService, the one object that owns every connection
    Device/            who a device is and what we remember about it
    Plugins/           the plugin protocol
    Security/          our identity and certificate, trusted devices
    Utils/
  Plugins/<Name>/      one folder per KDE Connect plugin
  UI/                  everything you see
    ViewModels/        state the views read
    Components/        shared views and styles
    MainWindow/  MenuBar/  Settings/
    Messages/  Notifications/  Files/  Commands/  Calls/  Remote/
  Resources/           files shipped in the app bundle
PairfoilShare/         the Share menu extension
PairfoilWidgets/       desktop widgets, and Control Center controls on macOS 26
Shared/                code built into both the app and PairfoilWidgets
PairfoilTests/  PairfoilUITests/
```

## What each folder is, and its KDE Connect equivalent

| Pairfoil | What it is | KDE Connect |
|---|---|---|
| `App/` | `PairfoilApp` (the scenes), menu commands, Dock presence, quitting on SIGTERM | `app/main.cpp`, `daemon/kdeconnectd.cpp` |
| `App/Updates/` | Checks the release feed, verifies and installs updates | none (KDE leaves this to the system) |
| `App/Widgets/` | Writes the widgets' snapshot and carries out their buttons | none |
| `Core/NetworkPacket.swift`, `PacketType.swift`, `PairState.swift` | The packet, the packet type names, pairing states | `core/networkpacket.*`, `core/networkpackettypes.h`, `core/pairstate.h` |
| `Core/Device/` | `DeviceInfo` (identity packet, capabilities), `PairedDevice` (a trusted device we remember) | `core/deviceinfo.h`, `core/device.*` |
| `Core/Backends/Lan/` | UDP and mDNS discovery, the TCP listener, one TLS `DeviceConnection` per device (it also runs the pairing handshake), payload upload and download | `core/backends/lan/` (`lanlinkprovider`, `server`, `mdnsdiscovery`, `landevicelink`, `uploadjob`), `core/backends/pairinghandler.*`, `core/filetransferjob.*` |
| `Core/Backends/Tailscale/` | Finds paired phones on the tailnet | none |
| `Core/Security/` | Our key and certificate, the trusted-device store | `core/sslhelper.*`, `core/kdeconnectconfig.*` |
| `Core/Daemon/` | `PairfoilService`: owns discovery, connections and plugins, and routes packets. `AwayLock` locks the Mac when the phone leaves | `core/daemon.*`, `daemon/` |
| `Core/Plugins/` | `PairfoilPlugin`, the protocol every plugin follows | `core/kdeconnectplugin.*`, `core/pluginloader.*` |
| `Plugins/<Name>/` | One KDE plugin each, plus the Mac pieces it needs | `plugins/<name>/` |
| `UI/MainWindow/`, `UI/Components/`, `UI/ViewModels/` | The main window and what it shares | `app/` (`app/qml/`) |
| `UI/MenuBar/` | The menu bar icon and its menu, in two styles (see "The menu bar menu") | `indicator/` |
| `UI/Photos/` | The Photos page and the large viewer | none |
| `UI/Messages/` | Conversations and compose | `smsapp/` |
| `UI/Settings/` | The Settings window, one file per tab | `app/qml/Settings.qml`, `app/qml/PluginSettings.qml` |
| `UI/Notifications/`, `Files/`, `Commands/`, `Calls/` | The main window's pages for those plugins | the plugin pages in `app/qml/` |

Plugin folder names are KDE's, in UpperCamelCase:

| Pairfoil | KDE Connect | Notes |
|---|---|---|
| `Battery/` | `plugins/battery` | |
| `Clipboard/` | `plugins/clipboard` | |
| `ConnectivityReport/` | `plugins/connectivity-report` | |
| `Contacts/` | `plugins/contacts` | |
| `FindMyPhone/` | `plugins/findmyphone` | also rings this Mac when the phone asks (`MacRinger`, KDE's `plugins/findthisdevice`) |
| `Mousepad/` | `plugins/mousepad` | |
| `MprisControl/` | `plugins/mpriscontrol` | the phone controls what plays on the Mac |
| `MprisRemote/` | `plugins/mprisremote` | the Mac controls what plays on the phone |
| `Notifications/` | `plugins/notifications` | `HiddenTextAccess` lets KDE Connect read text Android 15 hides (and texts with codes, on Android 17), over adb, from the window in `UI/Notifications/HiddenTextWindow.swift` |
| `Ping/` | `plugins/ping` | |
| `Presenter/` | `plugins/presenter` | |
| `RemoteControl/` | `plugins/remotecontrol` | moves the phone's pointer through KDE Connect's mouse receiver there; the panel is `UI/Remote/` |
| `RemoteKeyboard/` | `plugins/remotekeyboard` | types on the phone through KDE Connect's keyboard there; the panel is `UI/Remote/` |
| `RunCommand/` | `plugins/runcommand` | |
| `Sftp/` | `plugins/sftp` | `PhoneDrive/` mounts the phone in Finder over a local NFS server, backed by SFTP or ADB. `RecentPhotos/` reads the camera roll for the menu and the Photos page |
| `Share/` | `plugins/share` | |
| `Sms/` | `plugins/sms` | |
| `SystemVolume/` | `plugins/systemvolume` | |
| `Telephony/` | `plugins/telephony` | also pauses Mac media during a call (KDE's `plugins/pausemusic`) |

## How a packet flows

1. **Backend.** `UDPDiscoveryService`, `MDNSDiscovery` or `TailscaleDiscovery`
   finds the phone. `TCPListenerService` accepts it, or Pairfoil dials out.
   Either way a `DeviceConnection` does the identity exchange and TLS, then
   reads packets on its own queue (see [The TLS layer](#the-tls-layer)).
2. **Daemon.** `DeviceConnection` calls its delegate, `PairfoilService`
   (`Core/Daemon/PairfoilService+Connections.swift`). The service hops to the
   main actor and hands the packet to every plugin whose `supportedPacketTypes`
   contains its type. If the packet announces a payload, the service fetches it
   with `PayloadTransfer` and calls the plugin's payload hooks.
3. **Plugin.** The plugin updates its own state, usually `@Published`
   properties keyed by device ID, or acts on the Mac (posts a notification,
   moves the mouse). To reply it calls `connection.send(packet:)`.
4. **View model.** `PairfoilAppModel` listens to the plugins' `objectWillChange`,
   throttled to 50 ms, and copies what changed into each device's
   `DeviceViewModel` (`updateDevicePluginStates`). Assigning only on change
   keeps redraws down.
5. **View.** SwiftUI views read the `@Observable` view models and redraw.

Going the other way, a view calls a `DeviceViewModel` method, which calls
the service (`PairfoilService+DeviceActions.swift`), which calls the plugin,
which sends a packet.

## The TLS layer

KDE Connect sends a plaintext identity line first, then starts TLS on the
same TCP connection with the roles inverted: the side that dialled is the
TLS server, the side that accepted is the TLS client
(`lanlinkprovider.cpp`, `tcpSocketConnected` and `tcpPacketReceived`).
`DeviceConnection` reads the identity line from a raw socket
(`SocketTLS.readLine`, which stops at the newline so the handshake bytes stay
in the socket) and then hands the socket to a `TLSStream`
(`Core/Backends/Lan/TLSStream.swift`): handshake, read, write, close.
`DeviceConnection` doesn't know which TLS library is underneath.

The one implementation is `SecureTransportTLSStream`, on Apple's
SecureTransport: TLS 1.2, which is as far as SecureTransport goes. Apple
deprecated it in macOS 10.15, so its warnings are kept to that one file and
nothing else calls the `SSL*` API. Why SecureTransport:

- **Not Network.framework.** It can't start TLS partway through a
  connection or swap the roles, and KDE Connect does both. (Payload
  transfers are TLS from their first byte, in the usual roles, so they do
  use Network.framework: `PayloadTransfer.swift`.)
- **Not SwiftNIO SSL.** It would bring TLS 1.3, but SwiftNIO and SwiftNIO
  SSL are Apache-2.0 and the BoringSSL they bundle carries OpenSSL-licensed
  code, neither of which sits with Pairfoil's GPL-2.0. And KDE Connect for
  Android stops at TLS 1.2 today, so 1.3 would rarely be negotiated. If a
  TLS 1.3 stack is wanted later, it goes behind `TLSStream` without
  `DeviceConnection` changing.

The stream presents this Mac's self-signed certificate, requires the
peer's, and accepts any certificate during the handshake: whether the peer
is the paired device is decided afterwards, from the certificate's SHA-256
fingerprint and the identity sent inside TLS
(`DeviceConnection.checkTrustStatus`). A paired device ID with another
certificate is not trusted and the user is warned; an unpaired peer gets
only identity and pair packets until pairing pins its fingerprint. The
negotiated version and cipher are logged once per connection, and Settings ›
Devices shows the version of each connected device.

## Threading

- The app target's default isolation is the main actor
  (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`). Anything not marked otherwise,
  including views, view models, `PairfoilService` and the plugin protocol,
  runs on the main thread.
- Network and protocol types are `nonisolated`: everything in
  `Core/Backends/`, `NetworkPacket`, `PacketType`, `DeviceInfo` and the
  `Core/Security/` types. Each connection, listener and discovery service has
  its own dispatch queue and reports back through a delegate. The service
  hops to the main actor before touching plugins.
- Keep slow work off the main thread. Today that is: socket and TLS I/O,
  payload transfers, the phone drive (`Plugins/Sftp/PhoneDrive`: NFS, SSH,
  SFTP, ADB), reading what's playing on the Mac (`NowPlayingReader`),
  decoding notification images and app icons, parsing SMS and vCards, and
  sending shared files. Each uses its own queue and hands results back on the
  main actor.
- A few plugins (`MacMediaPlugin`, `MacVolumePlugin`, `SftpPlugin`) are
  `nonisolated` classes because they keep state on a private queue. Their
  protocol methods are still called from the main actor.
- Value types that are made or read off the main thread (parsed packets,
  SMS messages and conversations, Tailscale status, phone-drive files) are
  `nonisolated` and `Sendable`.
- System callbacks don't always come on the main thread. UserNotifications
  calls its delegate and completion handlers on its own queue, so those
  closures are marked `@Sendable` and hop to the main actor themselves, and
  `NotificationPlugin` uses the async `didReceive` so Swift runs it on the
  main actor. A closure written in main-actor code and handed to an API that
  isn't annotated for concurrency is taken to be main-actor code; in Swift 6
  mode it traps if the API calls it elsewhere.
- The app, share extension and both test targets build in Swift 6 mode, so
  a data race is a compile error and a closure that runs off the actor it was
  written for traps at run time. Use `nonisolated(unsafe)` only with a comment
  saying what makes it safe (a lock, a single queue, a happens-before edge).

## Settings and where they're kept

The Settings window has one file per tab in `UI/Settings/`: General,
Devices (a list, and a page per phone), Notifications, Files, Network,
Permissions, About. A setting lives in one of three places:

- **For the whole Mac**: a `pairfoil_*` key in the standard defaults, read
  where it acts (`@AppStorage` in the views). General, Notifications,
  Files, Network and About hold these.
- **Per phone, in its pairing**: `PairedDevice` in the trust store. The
  plugin switches (`pluginStates`, by KDE plugin name) and each plugin's
  own options: clipboard sending (`isClipboardSyncEnabled` on disk),
  `sendsPasswordManagerCopies`, `keepsClipboardHistory`,
  `opensLinksAutomatically`, `savesInDeviceFolder`. A missing field reads
  as its default, so older pairings need no migration. They go with the
  pairing.
- **Per phone, in the defaults**: keys ending in `_<deviceId>`, which
  `PairfoilService.removeStoredDefaults` finds by name on unpair. The Run
  Command list (`pairfoil_remote_commands_<id>`), Shortcuts choice
  (`pairfoil_share_shortcuts_<id>`) and built-ins
  (`pairfoil_builtin_commands_<id>`), the received-files folder
  (`pairfoil_received_folder_bookmark_<id>`, `…_path_<id>`), the drive's
  method and ADB address, and photo folders.

A switch is the only gate for what it names. Lock This Mac (`lockdevice`)
decides whether a phone may lock this Mac, and the Run Command built-ins
follow the plugin that does the same thing (`BuiltInCommand.requiredPlugin`:
Lock Mac needs `lockdevice`, the sound ones `systemvolume`, Play/pause
`mpriscontrol`). The phone drive needs both Show phones in Finder and the
phone's `sftp` switch, whichever transport it uses.

`SettingsMigration` runs at launch, before the plugins read anything, and
does nothing once its old keys are gone:

- `pairfoil_phone_can_lock` (the old global "Let your phone lock this
  Mac"): if false, `lockdevice` is turned off for every paired phone.
- `pairfoil_remote_commands`, `pairfoil_share_shortcuts`,
  `pairfoil_builtin_commands` (one list for all phones): copied to every
  paired phone that has none of its own. A phone paired later starts with
  no commands and the default built-ins.

Restore Defaults (`SettingsReset`) is per tab and per phone. It removes
the tab's keys, or resets the phone's options and plugin switches; it never
touches pairings, this Mac's name and identity, a phone's own commands, or
what's kept from phones (filters, muted apps, chats).

## The menu bar menu

`GlassMenuController` owns the status item and opens one of two menus,
chosen in Settings › General › Menu Bar › Menu Style
(`pairfoil_menu_style`):

- **Glass** (`UI/MenuBar/Glass/`): Notification Center's look, a stack of
  Liquid Glass cards in a borderless, non-activating panel. The soft blur
  behind it is a `CALayer` mask on the material's own layer
  (`HaloBackdrop.swift`).
  Two fingers to the right on a card dismiss it (`GlassCardSwipe.swift`): the
  panel takes the swipe out of its scroll events before the scroll view sees
  them, and hands it to the card under the pointer.
- **Classic** (`MenuBarView`, `Popover*.swift`): a menu bar menu in the
  system's glass, in a scroll view when it's taller than the screen. Rows
  share the glass cards' hover pills and states.

Only the chosen style is built, ahead of its first opening, and nothing in
it ticks, scans or searches while it's closed (`\.isOffScreen`). What both
do is written once: `MenuModel` (tabs, the phone shown, dropping files,
opening and closing), `MenuSections` (messages and notifications) and
`MenuQuickActions`. Each style only draws it.

Both close on a Space change, sleep, a click outside and another app
coming to the front, and start each opening with replies closed and long
lists folded. The phone's status
shows as separate stats or as one ring (`pairfoil_menu_status_style`).

The two menus and the main window show the same states (loading, empty,
paused). Where one decision covers all three, it's a function they share,
such as `NotificationListState`, so a state fixed in one isn't missed in
another.

In debug builds a distributed notification, `PairfoilDebugGlassMenu`,
drives the menu without anyone's focus moving: `open`, `show`, `hide`,
`all` (show every notification), `hover`/`unhover`, `photo`/`unphoto` (the
Photos page opens its first photo), `sizes` and `layers` (logged).

## Photos

The phone's photos on the Mac, read over the same SFTP server as the Finder
drive, whether or not the drive is on: the menu's strip of the newest 12,
and each phone's Photos page in the main window
(`Plugins/Sftp/RecentPhotos/`, `UI/MenuBar/PopoverPhotos.swift`,
`UI/Photos/`). KDE Connect has no packet for a camera roll.

- **Gates.** Off until Settings › General › Menu Bar › "Show Recent
  Photos" is on (the
  stored key is still `pairfoil_menubar_recent_photos`). Only while the
  phone is connected and its `sftp` plugin switch is on; the sidebar's
  Photos row follows both. Over Tailscale both wait for a "Load Anyway",
  since the phone may be on mobile data.
- **Folders.** Chosen per phone (Settings › Devices › the phone › Phone
  Files › Photo folders, or the
  page's album menu), kept relative to a storage volume under
  `pairfoil_photos_folders_<device>`, so unpairing removes it with the
  device's other defaults. Camera (`DCIM/Camera`) and Screenshots to start
  with; Screenshots stands for both `Pictures/Screenshots` and
  `DCIM/Screenshots`. The sheet offers what it finds under `DCIM`,
  `Pictures` and `Movies` plus Download and WhatsApp's folders, and any
  other folder by browsing the phone. Per phone rather than in General,
  since every maker files photos differently. Each chosen folder is an
  album; All is all of them. A volume that is itself DCIM (older Android's
  shared folders) is handled.
- **Session.** `PhotoLibrary` (an actor, one per phone, shared by the strip,
  the page and the folder sheet) has an `SFTPTransport` of its own, so
  closing it never cuts the drive's session, and closes it 20 s after its
  last use. Not ADB: its reads stream the whole file.
- **Listing.** A folder is stat'ed first; its listing (READDIR, which
  carries each entry's size and date) is reused while the folder's date
  hasn't moved, for up to 10 minutes in case the phone's storage layer
  doesn't move folder dates. Kept as `PhonePhoto` (path, size, date, kind)
  and subfolder names only. A long listing reports its count as replies
  come, and stops between replies if the page closes. Hidden names
  (`.trashed-…`, `.pending-…`) are skipped.
- **Thumbnails.** A JPEG's first 64 KB hold its EXIF thumbnail, which
  `PhotoThumbnailer` parses by hand (IFD1, turned by IFD0's orientation).
  Anything else up to 8 MB (PNG screenshots, HEIC) is fetched whole for a
  thumbnail and then deleted; larger files and videos get a placeholder.
  At most three at a time go to the phone, newest request first
  (`RequestGate`), so on a fast scroll the cells on screen go first and a
  cell scrolled away before its turn costs nothing; a whole-file fetch
  whose every waiter gave up is cancelled.
- **The page.** A `LazyVGrid` under pinned date headings (Today, Yesterday,
  weekdays for the last week, then months; `PhotoSections`). The grid holds
  300 photos and grows by 300 as its end comes into view (`PhotoPaging`),
  so a 20,000-photo album isn't laid out at once. Column count is worked
  out from the width so the arrow keys know a row. Selection as in Finder
  (`PhotoSelection`). Copy, Save, Open and Quick Look fetch the photos
  whole, one after another, with progress by bytes and a Cancel that stops
  the download under way (`PhotoBatch`; `SFTPClient.download` checks for
  cancellation). Dragging several at once needs macOS 26
  (`dragContainer`); on 15 a drag carries one photo. Space or a
  double-click shows one large (`PhotoViewer`), fetching only that one; a
  video downloads only on Play. Drops on the page don't send files back to
  the phone.
- **Opening one.** The thumbnail flies into the viewer and back: one
  picture (`MovingPhoto`) animates its frame between the cell's frame and
  the viewer's photo area, both measured on the page. A
  `matchedGeometryEffect` from a cell of the lazy grid cross-faded instead
  of moving, so the flight is driven directly. The viewer's carousel (a
  paging scroll view) is made at once, hidden under the flight, and shown
  once it lands, so it's already on the right page. The page runs under the
  floating sidebar on macOS 26: the carousel and the flight both start at
  the sidebar's edge.
- **Cache.** `Caches/Pairfoil/Photos/<device>/`: `Thumbnails/` and, once
  someone copies, saves, opens, views or drags one, whole photos in
  `Files/`. Separate caps for every phone together, least recently used
  first: 256 MB of thumbnails (about 10,000) and 512 MB of whole photos.
  Apart, so one video opened can't push out a whole roll of thumbnails,
  each of which costs the phone a read to make again. The file just
  fetched is never the one dropped. Out of Spotlight. Removed when the
  phone is unpaired (`forgetDevice`) and when the setting is turned off.
- **When.** The strip: each time the menu opens, at most every 30 s, and
  on its Refresh button. The page: when it opens and on Refresh (⌘R).
  Nothing runs in the background; closing the page stops its listing and
  thumbnail loads. A Copy or Save already started finishes.

## Widgets

`PairfoilWidgets` is a WidgetKit extension embedded in the app: phone battery
(small), unread texts with the latest sender (small, medium), and now playing
with play/pause and next (medium). On macOS 26 it also offers two Control
Center and menu bar controls, Ring Phone and Play/Pause Phone, behind
`#available(macOS 26, *)`; on macOS 15 the bundle has the widgets only.

A widget extension must be sandboxed, and without an Apple team ID there's
no App Group to share a container with it. So:

- **Data goes app → widget as a file.** `WidgetBridge` (`App/Widgets/`)
  writes `~/Library/Application Support/Pairfoil/Widgets/snapshot.json`
  (format in `Shared/WidgetSnapshot.swift`: device name, battery, unread count
  and latest sender, now playing, time written; no message text) and calls
  `WidgetCenter.shared.reloadAllTimelines()`. The extension reads it through
  a read-only `temporary-exception.files.home-relative-path` entitlement for
  that one folder. Temporary exceptions are plain entitlements: they need no
  provisioning profile, so self-signing keeps them. Writing into the
  extension's own container instead would need the app to reach into another
  app's container, which macOS 14 and later guard with a privacy prompt.
- **Reloads are throttled.** A battery-only change waits until 30 seconds
  have passed since the last reload; a text, a track change, or the phone
  connecting or leaving reloads at once (`WidgetReloadThrottle`).
- **Buttons go widget → app as distributed notifications**
  (`WidgetShared.Command`), with the device ID as the object, since a
  sandboxed sender can't attach userInfo. The Shortcuts actions in
  `App/Intents` can't run in the extension: they need the phone connection,
  which lives in the app. Any process can post these notifications, so only
  harmless actions (play/pause, next, ring) are allowed.
- The extension shows "Open Pairfoil" when Pairfoil isn't running, as the
  snapshot would be stale.

To drop the widgets, remove the `PairfoilWidgets` target and folder, `Shared/`,
`App/Widgets/`, the `WidgetBridge` calls in `PairfoilApp` and
`PairfoilAppModel`, and the extension from `scripts/release.sh`.

### Testing by hand

WidgetKit only offers widgets from an app that Launch Services has
registered, so this needs the installed app.

1. Build Release (or `scripts/release.sh`) and copy `Pairfoil.app` to
   `/Applications`, replacing the old copy. Remove other copies (build
   folders, DerivedData) so only one Pairfoil is registered.
2. Open Pairfoil once and connect the phone.
3. Check the extension registered: `pluginkit -m -v -i com.harshmandan.Pairfoil.Widgets`
   should list it. If not, `pluginkit -a /Applications/Pairfoil.app/Contents/PlugIns/PairfoilWidgets.appex`.
4. Right-click the desktop › Edit Widgets, search "Pairfoil", and add Phone
   Battery, Unread Texts and Phone Now Playing.
5. Check the battery, the unread count and latest sender (send yourself a
   text), and the track. Play/pause and next must act on the phone.
6. Quit Pairfoil: within 15 minutes the widgets say to open it.
7. macOS 26: Control Center › Edit Controls (or System Settings › Menu Bar),
   add Ring Phone and Play/Pause Phone, and try both.
8. If a widget shows nothing: `log stream --predicate 'subsystem == "com.apple.chronod" OR process == "PairfoilWidgets"'`,
   and look for sandbox denials with `log stream --predicate 'sender == "Sandbox"' | grep PairfoilWidgets`.

## Text and translation

- Words the user sees are localisable. A literal passed to `Text`, `Button`,
  `Label` and other SwiftUI views already is; a component that takes words
  takes a `LocalizedStringKey` (or `LocalizedStringResource` where it also
  needs the words as a `String`). Words built in code, and those handed to
  AppKit or UserNotifications, use `String(localized:)`.
- Names, messages and anything else that comes from the phone are shown
  as they are, and log messages stay in English.
- The compiler extracts the strings (`SWIFT_EMIT_LOC_STRINGS`) and Xcode
  adds them to `Pairfoil/Resources/Localizable.xcstrings` (and the Share
  extension's own catalog) when it builds. The catalog is English only for
  now.

## Adding a plugin

1. Read the KDE plugin in `Vendor/kdeconnect-kde/plugins/<name>/`, including
   its `.json` for the packet types it sends and receives.
2. Make `Pairfoil/Plugins/<Name>/` and put `<Name>Plugin.swift` in it,
   conforming to `PairfoilPlugin`. Put any Mac-side helpers in the same folder.
   The Xcode project picks up new files by itself.
3. Add the packet type names to `Core/PacketType.swift`, and to
   `DeviceInfo.defaultIncomingCapabilities` and `defaultOutgoingCapabilities`
   in `Core/Device/DeviceInfo.swift`. The phone only sends types we list.
4. Create the plugin in `PairfoilService` and add it to `plugins`
   (`Core/Daemon/PairfoilService.swift`).
5. If it has state to show, make it an `ObservableObject`, add its
   `objectWillChange` to the list in `PairfoilAppModel`, copy its state into
   `DeviceViewModel` in `updateDevicePluginStates`, and put its views under
   `UI/`.
6. If it keeps anything per device, in memory or on disk, implement
   `forget(deviceId:)` to drop it, and put files under a root from
   `DeviceStorage`. `PairfoilService.forgetDevice` calls it whenever a device
   leaves the trust store, however it was unpaired.
7. Add tests in `PairfoilTests/` for anything that can run without a phone,
   such as parsing its packets.
