# Pairfoil: macOS native system integrations

Scope: what Pairfoil already hooks into on macOS, and what it could add. Read-only review of `/Users/harsh/Developer/pairfoil` at `deef926` (branch `review/kde-parity`).

## Ground facts that shape every proposal

- **Deployment target: macOS 15.0** (`MACOSX_DEPLOYMENT_TARGET = 15.0`). Built with Xcode 26 SDK; 8 `#available(macOS 26…)` checks already exist for Liquid Glass.
- **Main app is not sandboxed** (`ENABLE_APP_SANDBOX = NO`). The Share extension is sandboxed (`YES`). No `.entitlements` files in the repo. `LSUIElement = YES`.
- **Signing: one self-signed cert ("Pairfoil Self-Signed"), no Apple team ID, no provisioning profiles, not notarised** (`docs/signing.md`). Consequences:
  - Any capability that needs a **provisioning profile / restricted entitlement is out**: Communication Notifications, Time Sensitive (probably; see below), data-protection keychain / `keychain-access-groups`, iCloud, Push, Network Extension, System Extensions, Camera extensions that need Developer ID approval, Associated Domains.
  - **App Groups with a team-ID prefix can't be used**: there is no team ID. On macOS 15+ a `group.`-style container without a profile triggers a TCC "access data from other apps" prompt or fails. Pairfoil already works around this for the Share extension with **named pasteboards + `DistributedNotificationCenter`** (`PairfoilShare/ShareHandoff.swift`, `Features/Files/ShareInbox.swift`). Any new extension (widgets, controls, Finder Sync) needs the same trick or a sandbox temporary-exception entitlement (allowed outside the Mac App Store, no profile needed).
  - Plain entitlements that need no profile (sandbox, temporary exceptions, `com.apple.security.*`) are fine with self-signing.
  - Because the cert is stable, TCC grants and login-keychain ACLs survive updates (this is why it was introduced). Source builds signed ad hoc do not get that.
- **Protocol contract:** stock KDE Connect Android only. Any "integration" must map to a packet the phone already speaks.

## 1. Inventory: what Pairfoil already integrates with

| System surface | Status | Where |
|---|---|---|
| User Notifications (banners, actions, inline text reply, thread grouping, time-sensitive for calls, pairing requests, update notices, received files/text/links) | Done | `Features/Notifications/NotificationPlugin.swift` (`UNTextInputNotificationAction`, `UNNotificationCategory`, `threadIdentifier`), `Features/Calls/TelephonyPlugin.swift` (`interruptionLevel = .timeSensitive`, caller photo attachment), `Features/Files/SharePlugin.swift`, `ShareInbox.swift`, `PairfoilService+Pairing.swift`, `Updates/UpdateController.swift` |
| One-time-code copy from notifications | Done | `Features/Notifications/OneTimeCode.swift` |
| Duplicate suppression vs. native apps (WhatsApp) | Done | `NativeNotificationFilter.swift` |
| Now Playing (phone media shown in Mac Control Center / media keys) | Done | `Features/Media/PhoneNowPlaying.swift` (`MPNowPlayingInfoCenter`, `MPRemoteCommandCenter`) |
| Reading the Mac's Now Playing (private MediaRemote via bundled perl adapter) | Done | `Features/Media/NowPlayingReader.swift`, `MacMediaPlugin.swift`, `Resources/mediaremote-adapter.pl`, `Vendor/MediaRemoteAdapter` |
| Mac system volume to/from phone | Done | `Features/Media/SystemAudio.swift`, `MacVolumePlugin.swift` |
| Pause Mac media during calls | Done | `Features/Calls/CallMediaPauser.swift` |
| Share extension (Share › Pairfoil) | Done | `PairfoilShare/` (sandboxed, files/images/movies/text/URL) |
| Login item | Done | `ViewModels/SettingsViewModel.swift` (`SMAppService.mainApp`) |
| Menu bar extra + Dock badge / dock presence | Done | `App/PairfoilApp.swift` (`MenuBarExtra`), `App/DockPresence.swift` (`dockTile`, activation policy) |
| Mac battery to phone (IOKit power sources, change callbacks) | Done | `Features/Device/MacBattery.swift` |
| Sleep/wake, screen sleep, session active/resign | Done | `Core/Service/PairfoilService.swift` (`didWakeNotification`), `Features/Clipboard/ClipboardPlugin.swift` (`screensDidSleep`, `sessionDidResignActive`) |
| Network path monitoring | Done | `NWPathMonitor` in `PairfoilService.swift`, `MDNSDiscovery.swift`, `AwayLock.swift` |
| Bonjour discovery | Done | `MDNSDiscovery.swift`, `NSBonjourServices` in Info.plist |
| Lock Mac when phone leaves | Done | `Features/Device/AwayLock.swift` |
| Accessibility / CGEvent input synthesis (remote input, presenter) | Done | `Features/Input/InputSynthesizer.swift`, `Permissions.swift` (`AXIsProcessTrusted`) |
| Laser-pointer overlay (all Spaces, full-screen auxiliary) | Done | `Features/Input/PresenterOverlay.swift` |
| Floating call card (all Spaces) | Done | `Features/Calls/CallCard.swift` |
| Phone storage in Finder (loopback NFS server + `mount`, no kext/File Provider) | Done | `Features/Files/PhoneDrive/NFS/*` |
| Shortcuts *as a consumer* (phone runs Mac shortcuts via `/usr/bin/shortcuts`) and shell/osascript commands | Done | `Features/Commands/RunCommandPlugin.swift`, `RemoteCommand.swift` |
| Clipboard (NSPasteboard) both ways | Done | `ClipboardPlugin.swift` |
| Liquid Glass on macOS 26, materials on 15 | Done | `Views/Components/Glass.swift` (`glassEffect`), `AppIcon.icon` (Icon Composer) |
| Permissions page with System Settings deep links | Done | `ViewModels/Permissions.swift` |
| Accessibility labels | Partial | `accessibilityLabel` in ~10 view files (56 `accessibility*` uses total) |
| Keyboard shortcuts | Partial | 22 `.keyboardShortcut` uses, in-app only |
| Identity storage | Files, not Keychain | `Core/Security/DeviceIdentity.swift`: PKCS#12 + PEM in `~/Library/Application Support/Pairfoil`, passphrase in `identity.pass` next to it; imported memory-only |

**Not used anywhere:** App Intents, WidgetKit, ControlWidget, CoreSpotlight, NSUserActivity, Focus filters (`SetFocusFilterIntent`), Services menu (`NSServices`), URL schemes (`CFBundleURLTypes`), AppleScript dictionary, Quick Look (`QLPreviewPanel`), Finder Sync, File Provider, Contacts.framework, CallKit, ScreenCaptureKit, IOPMAssertion, Keychain items, Intents (`INSendMessageIntent`), localisation (only `en`/`Base`, no `.xcstrings`).

## 2. Proposals (ranked by value / effort)

Legend: Effort S = days, M = 1-2 weeks, L = more. "KDE backing" is what the phone already supports.

### 1. App Intents + Shortcuts actions (and Spotlight actions on macOS 26) — **M**, top pick
- **Value:** "Send file to phone", "Send text/URL to phone", "Send SMS to <contact>", "Ring my phone", "Get phone battery", "Get now playing / play-pause phone media", "Send clipboard to phone", "Mount/eject phone drive". Usable from Shortcuts, Automations, keyboard shortcuts, Raycast-style launchers, and on macOS 26 directly from Spotlight (Spotlight can run App Intents and App Shortcuts). Already on ROADMAP "Coming next".
- **API:** `AppIntent`, `AppEntity` (device, contact, conversation), `AppShortcutsProvider` (macOS 13+). Spotlight actions + `@Parameter` quick-keys: macOS 26. Interactive snippets: macOS 26 only, gate with `#available`. `IndexedEntity` (macOS 15) gives Spotlight entity search for free.
- **KDE backing:** `kdeconnect.share.request`, `kdeconnect.sms.request`, `kdeconnect.findmyphone.request`, `kdeconnect.battery`, `kdeconnect.mpris.request`, `kdeconnect.clipboard`, `kdeconnect.sftp.request`. All already implemented as plugins.
- **Signing:** No entitlement. Intents compiled into the main (unsandboxed) app, so they run in-process with the live connection; no IPC needed. Discovery depends on Launch Services registration of the `/Applications` copy; ad-hoc/self-signed should work but **not verified**: forum reports of intents not showing are about build location and duplicate copies, not signing. Siri voice invocation of App Shortcuts is not available on macOS (DTS statement).
- **Note:** This one intent layer is the foundation for #3 (widgets), #4 (controls) and #6 (Focus filter). Build it first.

### 2. `sms:` URL handler + Services menu "Send to Phone" — **S**
- **Value:** Click an `sms:` link (web pages, Contacts "Message" via a chosen app) and Pairfoil opens New Message prefilled. Services menu: select text anywhere → "Send to Phone" / "Text to…"; select files in Finder → "Send to Phone" (Services also appear in Finder's right-click "Quick Actions"/Services and can get a global keyboard shortcut in System Settings › Keyboard).
- **API:** `CFBundleURLTypes` + `onOpenURL`/`NSAppleEventManager` (all versions). `NSServices` Info.plist entries + `NSApp.servicesProvider` (all versions). Optionally a `pairfoil://` scheme for actions (ring, send clipboard) for launcher tools.
- **KDE backing:** `kdeconnect.sms.request`, `kdeconnect.share.request`.
- **Signing:** None. Main app unsandboxed. Run `NSUpdateDynamicServices()` after install. Note `pairfoil://` actions must not do anything destructive without confirmation, since any web page can open a URL.

### 3. Quick Look and better received-file notifications — **S**
- **Value:** Space-bar preview of received files and SMS attachments in Files/Messages panes; image thumbnail in the "File Received" banner; "Show in Finder" / "Open" actions on the banner.
- **API:** `QLPreviewPanel` (AppKit, macOS 10.6) or SwiftUI `.quickLookPreview` (macOS 11). `UNNotificationAttachment` for thumbnails.
- **KDE backing:** `kdeconnect.share.request` payloads, `kdeconnect.sms.attachment_file`.
- **Signing:** None. Mind quarantine: Pairfoil quarantines received files, and Quick Look honours that safely.

### 4. Widgets: battery, unread texts, now playing (interactive) — **M/L**
- **Value:** Desktop / Notification Center widgets for each phone: charge + charging, signal, unread SMS count with latest sender, phone now playing with play/pause/next buttons, "Ring" button. ROADMAP "Later".
- **API:** WidgetKit desktop widgets macOS 14+; interactive `Button(intent:)` / `Toggle(intent:)` macOS 14+. Widget extension is a separate, **mandatorily sandboxed** process.
- **KDE backing:** `kdeconnect.battery`, `kdeconnect.connectivity_report`, `kdeconnect.sms.messages`, `kdeconnect.mpris`, `kdeconnect.findmyphone.request`.
- **Signing (main risk):** Widget needs data from the app. No team ID means no proper App Group; macOS 15 changed group-container rules and forum reports show widgets failing to launch with mismatched groups. Options: (a) sandbox temporary-exception read-only entitlement on a path under the app's Application Support, written by the app as a small JSON snapshot, then `WidgetCenter.shared.reloadTimelines` from the app; (b) interactive buttons run the `AppIntent` in the app process (`openAppWhenRun` false but intent declared in app target with `@available` widget conformance), so buttons don't need data access. **Unverified** whether WidgetKit lists extensions from a self-signed, non-notarised app reliably; prototype before committing. Also weigh "Small is a feature": an extension adds size and a process.

### 5. Control Center / menu bar controls (macOS 26) — **S once #1 and #4 exist**
- **Value:** Controls in Control Center or the menu bar: "Ring Phone" button, "Send Clipboard" button, "Phone media play/pause", "Mirror notifications" toggle, "Mount phone" toggle.
- **API:** `ControlWidget`, `ControlWidgetButton`, `ControlWidgetToggle` with `AppIntent`; on macOS **26+ only** (confirmed: Tahoe added third-party Control Center/menu bar controls). Lives in the same widget extension as #4. Known Tahoe bug: third-party controls sometimes missing from the gallery until the widget gallery is opened.
- **KDE backing:** same packets as #1.
- **Signing:** same extension constraints as #4. Gate behind `#available(macOS 26, *)`; app still targets 15.

### 6. Focus filter: mute phone notification mirroring per Focus — **S/M**
- **Value:** In "Work" Focus, mirror only messages, or nothing; in "Sleep", stop banners and clipboard sync. Users configure it in System Settings › Focus › Focus Filters › Pairfoil.
- **API:** `SetFocusFilterIntent` (App Intents, macOS 13+). Parameters e.g. "Mirror notifications: All / Messages and calls / None", "Device".
- **KDE backing:** Local only (filter `kdeconnect.notification` before posting). **Syncing Do Not Disturb to the phone is not possible**: no KDE packet for DND. Reading the current Focus via `INFocusStatusCenter` needs the Communication Notifications capability (profile) → not available.
- **Signing:** None for the filter intent itself.

### 7. Contacts.framework matching to Mac contacts — **S/M**
- **Value:** Names and photos for numbers when the phone contacts plugin is off or slow; Mac contacts are often richer. "Add to Contacts" / "Open in Contacts" for unknown numbers.
- **API:** `CNContactStore` (macOS 10.11), `NSContactsUsageDescription` (TCC prompt). `CNContactViewController` not on macOS; use `addressbook://` URL or `CNContactVCardSerialization`.
- **KDE backing:** complements `kdeconnect.contacts.response_vcards` (`Features/Messages/ContactBook.swift` already normalises numbers by trailing digits; reuse that index).
- **Signing:** None (unsandboxed). Make it opt-in (privacy principle).

### 8. Spotlight indexing of SMS and contacts — **M**
- **Value:** Find a text from Spotlight; opens the conversation. ROADMAP "Later". Pairs with "Search all your messages" (Coming next).
- **API:** `CSSearchableIndex` / `CSSearchableItem` (macOS 10.13), open via `NSUserActivity` / `CSSearchableItemActionType` continuation; or `IndexedEntity` App Intents entities (macOS 15). 
- **KDE backing:** `kdeconnect.sms.messages` (requires keeping messages locally, which ROADMAP lists as "Later": "Keep messages on the Mac").
- **Signing:** None. Privacy: index lives in the user's Spotlight store; must delete domain on unpair (`deleteSearchableItems(withDomainIdentifiers:)`), make it opt-in, and exclude OTP messages.

### 9. Keep display awake while presenting (screensaver-inhibit parity) — **S**
- **Value:** Mac doesn't dim/sleep while the phone is driving a presentation or remote input, or optionally while a phone is connected (KDE desktop has "screensaver-inhibit").
- **API:** `IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep…)` or `ProcessInfo.beginActivity(options: .idleDisplaySleepDisabled)`.
- **KDE backing:** desktop plugin `screensaver-inhibit` (no packets; local behaviour), triggered by `kdeconnect.presenter` / `kdeconnect.mousepad.request` activity.
- **Signing:** None.

### 10. Notification polish (within signing limits) — **S**
- **Value:** Battery alerts (ROADMAP), `summaryArgument` so stacked groups read "3 more from WhatsApp", `relevanceScore`, "Mark as read" action on SMS banners, `UNNotificationAttachment` sender photo for every message (calls already do it).
- **API:** UserNotifications (macOS 10.14+, `summaryArgument` 12+, `relevanceScore` 12+).
- **Not possible:** Communication notifications (`INSendMessageIntent` donation, sender avatar replacing the app icon, Focus breakthrough per person) need the `com.apple.developer.usernotifications.communication` entitlement, which needs a provisioning profile → **blocked without a paid account**. Time Sensitive: on iOS it needs `com.apple.developer.usernotifications.time-sensitive`; on macOS Pairfoil already sets `.timeSensitive` for calls without it. **Unverified** whether macOS honours it without the entitlement; check that calls actually break through a Focus.
- **KDE backing:** `kdeconnect.battery` (thresholds), `kdeconnect.sms.request` / notification reply.

### 11. Keychain for the identity passphrase — **S**
- **Value:** Today `identity.pass` sits next to the encrypted PKCS#12 in Application Support, so the encryption protects nothing from another process running as the user. Moving the passphrase (only) into the **file-based login keychain** with an ACL bound to the app's designated requirement keeps other apps from reading it silently.
- **API:** `SecItemAdd` with `kSecClassGenericPassword` (legacy login keychain). **Not** `kSecUseDataProtectionKeychain`: that needs `keychain-access-groups` / a team ID.
- **Signing:** Works because the self-signed cert gives a stable designated requirement; ad-hoc source builds would see a keychain prompt after each rebuild (the reason the old code stopped using a keychain). Keep a file fallback for ad-hoc builds.

### 12. Accessibility (VoiceOver) audit — **S/M**
- **Value:** Product principle "Native, not ported". Add `accessibilityLabel`/`Value` for battery and signal glyphs, unread badges, message bubbles (sender, time, read state), call card (announce incoming call with `NSAccessibility.post(… .announcementRequested)`), `accessibilityRotor` for conversations, `.accessibilityAction` for reply/dismiss on notification rows, keyboard navigation in the popover. Test with VoiceOver and Accessibility Inspector.
- **API:** SwiftUI accessibility modifiers (macOS 11+, rotors 12+).
- **Signing:** None.

### 13. Localisation — **M** (mostly translation work)
- **Value:** KDE Connect users are heavily non-English. Only `en`/`Base` in `knownRegions`; no String Catalog. Many strings are interpolated (`"Text Received from \(deviceName)"`), which SwiftUI `Text` localises automatically but `UNMutableNotificationContent.title = "…"` does not.
- **API:** String Catalogs (`.xcstrings`, Xcode 15+), `String(localized:)`, `LocalizedStringResource` (also required for App Intent titles). `LOCALIZATION_PREFERS_STRING_CATALOGS = YES` already set.
- **Signing:** None.

### 14. Finder integration beyond the NFS drive — **M**, lower priority
- **Finder Sync extension** (macOS 10.10): a "Send to <phone>" toolbar button and context-menu item in Finder. Sandboxed extension, IPC via the existing pasteboard/distributed-notification handoff. Users must enable it in System Settings › Login Items & Extensions. Mostly duplicated by Share menu + Services (#2), so do #2 first.
- **File Provider** (`NSFileProviderReplicatedExtension`, macOS 11+): would replace the NFS mount with a native "Locations" entry, on-demand download badges, no mount/eject. **Not recommended**: needs a sandboxed extension with an App Group shared with the app (team-ID problem), is reported to be unreliable without Developer ID signing, and the current NFS approach already works with no admin or extension. Revisit only if a paid account appears.

### 15. Type on the phone from the Mac keyboard — **M** (already on ROADMAP)
- **Value:** Mac keyboard as the phone's keyboard; a Services/Shortcut "Type clipboard on phone".
- **API:** local `NSEvent` monitor in a focused window (no Accessibility needed when only Pairfoil's window captures keys); global capture would need Input Monitoring TCC.
- **KDE backing:** `kdeconnect.mousepad.request` with `key`/`specialKey` sent *to* the phone (KDE desktop "remotekeyboard"/"remotecontrol"; Android's RemoteKeyboard IME must be enabled by the user). Pairfoil does not currently advertise outgoing `mousepad.request`.

### 16. Stage Manager / Spaces / full-screen awareness — **S**, small
- Call card and laser overlay already use `.canJoinAllSpaces` + `.fullScreenAuxiliary`. Remaining: don't show the call card while screen sharing/presenting full-screen (check `CGWindowListCopyWindowInfo` or a "Do not disturb while presenting" toggle) and respect "Reduce Transparency" in custom glass. Low value.

### 17. Liquid Glass / macOS 26 design — **ongoing, S per item**
- Already adopted (`glassEffect`, Icon Composer icon, fallbacks on 15). Remaining candidates: `GlassEffectContainer` + `glassEffectID` morphing in the popover, `.buttonStyle(.glass)`, toolbar `ToolbarSpacer`, scroll-edge effects in Messages, new `tabViewStyle` sidebar behaviour. Verify each against macOS 15 fallback. Low risk.

### 18. Photos import of received pictures — **S**, optional
- "Save received photos to Photos" toggle. `PHPhotoLibrary.performChanges` (macOS 10.15), `NSPhotoLibraryAddUsageDescription`. Unsandboxed, no entitlement. KDE backing: `kdeconnect.share.request`.

## 3. Not possible or not worth it (with reasons)

| Idea | Why not |
|---|---|
| CallKit / native incoming-call UI | `CXProvider` is not available to native macOS apps (Mac Catalyst / iOS only); LiveCommunicationKit likewise lists Mac Catalyst only. Call audio stays on the phone and KDE can only mute the ringer. The existing floating `CallCard` is the right answer. |
| Communication notifications with avatars (`INSendMessageIntent`) | Needs a profile-backed entitlement. Blocked by self-signing. |
| Reading Focus state / syncing DND to the phone | `INFocusStatusCenter` needs the same entitlement; KDE has no DND packet. Use the Focus filter (#6) locally. |
| Integrating with Messages.app | No public API to add a transport to Messages. |
| Live Activities on Mac | macOS 26 shows iPhone Live Activities via iPhone Mirroring only; no Mac API for third-party apps. |
| Handoff / Universal Clipboard proper | Apple-ID/iCloud-based, Apple devices only. Keep KDE clipboard; a small "Copied from <phone>" HUD is the only UX gain. Images unsupported by KDE clipboard. |
| Phone as webcam (Continuity Camera-like) | No KDE packet. A Camera Extension (CoreMediaIO, macOS 12.3+) would need a phone-side stream the stock app doesn't send; system extension activation also wants Developer ID. Worth a doc note instead: Android 14+ has a built-in USB webcam mode that macOS sees as a normal UVC camera. |
| Phone as second display (KDE `virtualmonitor`) | KDE's plugin makes the *desktop* run an RDP server (krdp) and the phone connect with an RDP client. On Mac that needs a virtual display (only private `CGVirtualDisplay` API) plus an RDP/VNC server; huge scope. Not recommended. |
| "Take photo on phone" | KDE's `kdeconnect.photo` plugin was removed from desktop KDE Connect (commit `cdcf44efa` in the submodule). **Unsure** whether the Android app still answers it; don't build on it. |
| Lock the phone from the Mac | Android KDE Connect has no lock handler (ROADMAP agrees). `LockDevicePlugin` exists but can't work against stock Android. |
| Mac notifications to the phone (`sendnotifications`) | macOS offers no API to read other apps' notifications. |
| Mac App Store-only features (iCloud sync of settings, CloudKit) | Need provisioning; off-principle anyway (local-only). |

## 4. Suggested order

1. App Intents layer (#1) with Shortcuts and Spotlight actions.
2. Quick wins in parallel: `sms:` handler + Services menu (#2), Quick Look + notification polish incl. battery alerts (#3, #10), display-sleep assertion (#9), Keychain passphrase (#11).
3. Focus filter (#6) on top of #1.
4. Prototype a widget extension under self-signing (#4); if it registers reliably, add Controls for macOS 26 (#5).
5. Contacts matching (#7), then local message store + Spotlight (#8).
6. Continuous: accessibility (#12), localisation (#13), Liquid Glass refinements (#17).

## Uncertainties flagged

- Whether WidgetKit/ControlWidget extensions register reliably from a self-signed, non-notarised app with no team ID. Prototype first.
- Whether App Intents metadata is picked up for a self-signed build without issue (likely yes; reports of failure relate to build location/duplicates).
- Whether `.timeSensitive` is honoured on macOS without the time-sensitive entitlement.
- Whether stock Android KDE Connect still handles `kdeconnect.photo.request`.

## Sources
- [MacStories: third-party controls in Tahoe Control Center](https://www.macstories.net/stories/mystery-solved-why-third-party-apps-vanished-from-the-macs-control-center/)
- [iDownloadBlog: macOS Tahoe third-party Control Center controls](https://www.idownloadblog.com/2025/06/11/apple-macos-tahoe-control-center-customizable-controls-third-party-mac-iphone-apps/)
- [Apple: ControlWidget](https://developer.apple.com/documentation/swiftui/controlwidget.md)
- [Apple Forums: App Groups and ad-hoc signing](https://developer.apple.com/forums/thread/776087)
- [Apple Forums: macOS widgets won't launch with app group set](https://developer.apple.com/forums/thread/758478)
- [Apple Forums: invalid entitlements with app group on macOS](https://developer.apple.com/forums/thread/775022)
- [Apple: CXProvider platforms](https://developer.apple.com/documentation/callkit/cxprovider.md)
- [Apple: LiveCommunicationKit](https://developer.apple.com/documentation/livecommunicationkit.md)
- [Apple Forums: App Intents not appearing in macOS Shortcuts](https://developer.apple.com/forums/thread/743121)
- [Apple Forums: AppIntent and AppShortcut in a macOS app](https://developer.apple.com/forums/thread/764609)
- [Apple: supported capabilities (macOS)](https://developer.apple.com/help/account/reference/supported-capabilities-macos)
