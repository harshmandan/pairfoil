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
    Messages/  Notifications/  Files/  Commands/  Calls/
  Resources/           files shipped in the app bundle
PairfoilShare/         the Share menu extension
PairfoilTests/  PairfoilUITests/
```

## What each folder is, and its KDE Connect equivalent

| Pairfoil | What it is | KDE Connect |
|---|---|---|
| `App/` | `PairfoilApp` (the scenes), menu commands, Dock presence, quitting on SIGTERM | `app/main.cpp`, `daemon/kdeconnectd.cpp` |
| `App/Updates/` | Checks the release feed, verifies and installs updates | none (KDE leaves this to the system) |
| `Core/NetworkPacket.swift`, `PacketType.swift`, `PairState.swift` | The packet, the packet type names, pairing states | `core/networkpacket.*`, `core/networkpackettypes.h`, `core/pairstate.h` |
| `Core/Device/` | `DeviceInfo` (identity packet, capabilities), `PairedDevice` (a trusted device we remember) | `core/deviceinfo.h`, `core/device.*` |
| `Core/Backends/Lan/` | UDP and mDNS discovery, the TCP listener, one TLS `DeviceConnection` per device (it also runs the pairing handshake), payload upload and download | `core/backends/lan/` (`lanlinkprovider`, `server`, `mdnsdiscovery`, `landevicelink`, `uploadjob`), `core/backends/pairinghandler.*`, `core/filetransferjob.*` |
| `Core/Backends/Tailscale/` | Finds paired phones on the tailnet | none |
| `Core/Security/` | Our key and certificate, the trusted-device store | `core/sslhelper.*`, `core/kdeconnectconfig.*` |
| `Core/Daemon/` | `PairfoilService`: owns discovery, connections and plugins, and routes packets. `AwayLock` locks the Mac when the phone leaves | `core/daemon.*`, `daemon/` |
| `Core/Plugins/` | `PairfoilPlugin`, the protocol every plugin follows | `core/kdeconnectplugin.*`, `core/pluginloader.*` |
| `Plugins/<Name>/` | One KDE plugin each, plus the Mac pieces it needs | `plugins/<name>/` |
| `UI/MainWindow/`, `UI/Components/`, `UI/ViewModels/` | The main window and what it shares | `app/` (`app/qml/`) |
| `UI/MenuBar/` | The menu bar icon and popover | `indicator/` |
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
| `Notifications/` | `plugins/notifications` | |
| `Ping/` | `plugins/ping` | |
| `Presenter/` | `plugins/presenter` | |
| `RunCommand/` | `plugins/runcommand` | |
| `Sftp/` | `plugins/sftp` | `PhoneDrive/` mounts the phone in Finder over a local NFS server, backed by SFTP or ADB |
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
