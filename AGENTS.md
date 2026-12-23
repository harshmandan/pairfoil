# AGENTS.md

Instructions for coding agents (and people) working on Pairfoil.

## What this is

Pairfoil is a native macOS app (Swift 6, SwiftUI, macOS 15+) that speaks the
KDE Connect protocol, so an Android phone running the stock KDE Connect app
works with a Mac: notifications, texts, files, clipboard, media, calls, remote
input, the phone as a drive in Finder. There is no Pairfoil app on the phone.

- Licence: GPL-2.0. See "Dependencies" before adding any.
- Distribution: self-signed ("Pairfoil Self-Signed"), not notarised, own updater
  (`updates/latest.json` + GitHub releases). No Apple team ID, so no App Groups,
  provisioning profiles or data-protection keychain.

## Where things are

Read `docs/ARCHITECTURE.md` first. The source mirrors KDE Connect's tree:

- `Pairfoil/Core/`: protocol. `Backends/Lan` (sockets, TLS via `TLSStream`,
  discovery, payloads), `Daemon` (`PairfoilService` and its extensions),
  `Security` (identity, trust store), `Plugins/` (plugin protocol, `PluginCatalog`).
- `Pairfoil/Plugins/<Name>/`: one folder per KDE plugin, named like KDE's.
- `Pairfoil/UI/`: SwiftUI (main window, menu bar in two styles under
  `MenuBar/` and `MenuBar/Glass/`, Photos, Settings, Messages, components,
  view models).
- `Pairfoil/App/`: app shell, updater, App Intents, widgets bridge.
- `PairfoilShare/`, `PairfoilWidgets/`, `Shared/`: extensions and code they share.
- `Vendor/kdeconnect-kde`: KDE Connect desktop source (submodule, reference only).
  Update with `git submodule update --remote Vendor/kdeconnect-kde`.
- `docs/review/2026-12-08/`: the last full review and roadmap.

## Build and test

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild test -project Pairfoil.xcodeproj -scheme Pairfoil \
  -destination 'platform=macOS' -only-testing:PairfoilTests \
  -parallel-testing-enabled NO
```

- Always pass `-only-testing:PairfoilTests`. Use your own `-derivedDataPath`
  when several builds run at once, and delete it afterwards.
- Keep `-parallel-testing-enabled NO` for a full run, as CI does: in parallel
  the tests starve each other and about ten stall for 20 seconds and fail.
  One at a time takes about two minutes.
- Timing tests can fail under heavy load in a full run; rerun them alone
  before treating them as real failures: `CallMediaPauserTests`,
  `ReceivedFilePreviewTests`, `UIStateTests`, `EmptyStateTests`,
  `PhoneMountHostNameTests`.
- Opt-in suites, skipped unless their variable is set (prefix with
  `TEST_RUNNER_` for xcodebuild): `PAIRFOIL_SNAPSHOT_DIR` (UI snapshots),
  `PAIRFOIL_MARKETING_DIR`, `PAIRFOIL_README_DIR`, `PAIRFOIL_MOUNT_TEST`
  (mounts a real NFS drive), `PAIRFOIL_SFTP_LIVE`, `PAIRFOIL_UPDATE*`.
- New Swift files need no project edits (folder-synchronised groups).
- Command-line builds don't fill `Localizable.xcstrings`; building once in
  Xcode does.
- To look at the menu or the Photos viewer in a running debug build without
  taking focus, use the `PairfoilDebugGlassMenu` distributed notification
  (see docs/ARCHITECTURE.md) and capture the window with
  `screencapture -x -o -l <window id>`. Capturing Pairfoil's own windows with
  ScreenCaptureKit from tests needs no permission; running `screencapture`
  from a test does, and prompts the person.
- When restarting the app, stop it by its path, not `pkill -x Pairfoil`: that
  also stops a test run's copy of the app.

## Hard rules

- **Never take focus from the person using the Mac.** Don't run UI tests
  (`PAIRFOIL_UI_TESTS`), don't set `PAIRFOIL_SNAPSHOT_FRONT`, don't open or
  activate the app, and never call `NSApp.activate`/`makeKeyAndOrderFront` in
  test code. Snapshot suites capture behind other windows by default. The
  one exception is `scripts/ui-catalogue.sh`, the design catalogue, which
  captures in front (focus and hover must look real); say so before running it.
- **Don't trigger privacy prompts from Pairfoil's own process** (e.g. reading
  inside the mounted phone drive). Finder reads the drive, not Pairfoil.
- **Dependencies:** none today. Anything added must be GPL-2.0 compatible.
  Apache-2.0 and OpenSSL-licensed code are not (that's why TLS 1.3 via
  SwiftNIO SSL / BoringSSL was rejected). Ask before adding a package.
- **Protocol:** stay compatible with stock KDE Connect Android and KDE desktop.
  Check packet fields against `Vendor/kdeconnect-kde` and kdeconnect-android
  before changing them. Keep the advertised capabilities equal to what plugins
  handle and send (a test enforces this; update `PluginCatalog` too).
- **Privacy:** nothing from the phone (messages, clipboard, contacts) goes into
  logs. Anything stored per device must be erased by `forget(deviceId:)` on unpair.
- **Swift 6 mode** with strict concurrency. Plugins run on the main actor;
  network types are `nonisolated`; parsing and file IO stay off the main thread.
  Every `nonisolated(unsafe)` needs a comment saying why it's safe.
- **Signing:** don't change release signing. Debug builds may use a local,
  git-ignored `Config/Debug.local.xcconfig`; never commit it.

## Style

- Comments explain why, not what. Plain words, short sentences.
- User-facing text: `String(localized:)` / `LocalizedStringKey`; don't localise
  data from the phone or log messages.
- Match the existing UI components (`UI/Components`: `Glass`, `Metrics`,
  `MenuRow`, `RelativeTimeText`, `DeviceStatusLine`, `PageHeader`) instead of
  new one-offs.
- The glass menu, the classic menu and the main window show the same
  states. Change one, check the other two; put a decision they share in one
  function (e.g. `NotificationListState`).
- Add tests for logic you change; prefer pure functions that tests can reach.

## Git

- Branch off `main`; never commit to `main` directly. One logical change per
  commit, plain-word subjects. No AI or co-author attribution lines.
- Ported work keeps its original author (`git commit --author=… --date=…`) and
  names the upstream commit in the message.
- Don't push, open PRs or merge unless asked. PRs merge with merge commits
  (not squash), so authorship survives.
