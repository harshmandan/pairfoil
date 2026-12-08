# Review 13: App shell UI (Views, ViewModels, App)

Read-only review of commit `156102a`. Nothing was built, run or changed. All `file:line` references are at that commit, with paths relative to `Pairfoil/`.

Scope: `App/**`, `ViewModels/**` (PairfoilAppModel, DeviceViewModel, SettingsViewModel, Permissions), `Views/**` (MenuBarView, MenuBarIcon, SettingsView, Main/*, Components/*).

Earlier reviews already cover some of this ground, and I don't repeat their findings here:
- Review 4 §13: `recentUnreadThreads` scans; `MenuBarView` reads the pasteboard on window-key. I extend the pasteboard point in #11.
- Review 4 #6: `waitingCount` counts each text twice. Here I look at the same property's cost, in #1.
- Review 12: V1–V17 and R2/R3. These are line cuts: dead parameters, fingerprint ×3, hero page ×2, album art ×2, status ×3, icon row ×3.
- Review 5: no String Catalog; general VoiceOver work.

I checked every finding below against the code at `156102a`. Where a claim depends on SwiftUI runtime behaviour I couldn't confirm without running the app, I say so.

---

## Summary

The shell is in good shape:
- It uses stock controls, a grouped `Form` for Settings, and a `NavigationSplitView` sidebar.
- `@Observable` is used throughout, with view models cached per device.
- Reduce Motion is handled in one central place, and unpairing is always confirmed through one shared modifier.
- Icon-only buttons almost all carry labels.

The problems are of three kinds.

1. **Observation scope.** Several of the largest view bodies read fast-changing device state directly: transfer progress, notification arrays, and `waitingCount`. The model throttles at 50 ms. During a transfer, each tick therefore re-evaluates up to five whole view trees: the App's scene body, `MainWindowView`, `DeviceSidebar`, `OverviewPane` and `MenuBarView`. Only one row in each actually changed.
2. **State bugs where a view owns or mirrors something the model should own.** Examples: the per-phone ADB settings re-apply on every visit and on every keystroke; the pairing timeout runs only while one particular page is visible; the Settings device list never refreshes; navigation is spread over five channels.
3. **Duplication and size.** Two files are over 600 lines. The same status, drop-target, pair-request and permission-prompt UI is built three or four times, each with slightly different rules.

---

## Findings, ranked by impact

### 1. `waitingCount` is read at the two roots, so every notification change rebuilds the App scene and the main window root (High, perf)
- **What:**
  - `PairfoilApp.body` reads `appModel.waitingCount` and `connectedDevices` to draw the menu bar icon (`App/PairfoilApp.swift:88-89`).
  - `MainWindowView.body` reads it again, for the Dock badge (`Views/Main/MainWindowView.swift:122`).
  - `waitingCount` is a computed reduce over every connected device's whole `notifications` array plus `unreadMessageCount` (`ViewModels/PairfoilAppModel.swift:78-80`). Observation therefore tracks the arrays themselves, not just the count.
- **Why it matters:** Any change to any notification invalidates both bodies. That includes a progress notification updating its text, or an image arriving. The App body then re-runs three things:
  - It rebuilds every scene description (MenuBarExtra, Window, Settings, Commands).
  - It calls `installWindowOpener()`.
  - It creates a new `NSImage` with a drawing handler (`Views/MenuBarIcon.swift:18-28`), so the status item's image is replaced even when the count is unchanged.

  `MainWindowView`'s body re-runs too. It rebuilds the `NavigationSplitView`, maps `connectedDevices.map(\.id)` for the `onChange` at `:135`, and re-diffs the sidebar and detail.
- **Fix:**
  1. Make `waitingCount` a stored property of `PairfoilAppModel`. Assign it at the end of `updateDevicePluginStates()` and `rebuildDeviceLists()`, only when it changes. (This is also where to fix the double counting from review 4 #6.)
  2. Call `DockPresence.setBadge` from that same assignment, and delete the `onChange` at `MainWindowView.swift:122`.
  3. Move the menu bar label into a small `struct MenuBarLabel: View` that reads only `waitingCount` and `connectedDevices.isEmpty`. Cache the two to twenty possible images in a dictionary keyed by `(count clamped to 10, isConnected)`.
- **Effort:** S. **Confidence:** High on the invalidation scope, because Observation tracks per body. Medium on how much it costs in practice.

### 2. The menu bar popover is one 420-line body that observes everything on the device (High, perf)
- **What:** `MenuBarView.body` (`Views/MenuBarView.swift:31-115`) builds the device card, actions, activity, now playing and nearby sections through `private func`s. A `private func` returning a view is not a separate view, so all of their reads are tracked by one body:
  - `device.transfers` (`:225`): changes at about 20 Hz during a transfer.
  - `notifications`, `unreadMessageCount`, `smsThreads` through `recentUnreadThreads` (`:203`).
  - `albumArt` and the `nowPlaying*` properties.
  - battery and network.
  - `appModel.quickReplyDrafts` (through `draftBinding`, `:275-277`).
  - `UpdateController.shared.availableRelease` (`:67`).

  The popover is kept alive between openings; the comment at `:110` says so. Its hosting view stays subscribed while it is closed.
- **Why it matters:** A transfer progress tick re-evaluates the whole popover. That means re-running `recentUnreadThreads`, which scans every message in every thread (review 4 §13), plus `title(for:)` contact lookups and the `MenuBarMessages.preview` builds. This happens even while the popover is hidden.
  - Not verified: whether AppKit defers rendering for an ordered-out `MenuBarExtra` window. Body evaluation still happens, because Observation invalidation doesn't check visibility. Confirm with the SwiftUI Instruments template, or with `let _ = Self._printChanges()`.
- **Fix:** Turn each section into its own `struct` that takes a `DeviceViewModel`:
  - `PopoverDeviceHeader`
  - `PopoverActions`
  - `PopoverNotifications`
  - `PopoverUnreadMessages`
  - `PopoverTransferRow`
  - `PopoverNowPlaying`

  Each then invalidates on its own. Store `activeTransfer` (the first `.transferring` item) on `DeviceViewModel`, so that only `PopoverTransferRow` reads `transfers`. Together with #1, a progress tick then touches one row.
- **Effort:** M. This is mostly moving code. It is the same work as splitting the file in #20. **Confidence:** High.

### 3. The sidebar and Overview re-evaluate whole lists on every transfer tick (Medium-High, perf)
- **What:**
  - `DeviceSidebar.body` builds every row inline (`Views/Main/MainWindowView.swift:206-257`). Its badges call `device.activeTransferCount`, which runs `transfers.filter` on each call (`ViewModels/DeviceViewModel.swift:170-172`), plus `notifications.count`. The badge is built once per child section, and again in `pendingCount` (`:280-292`). So all paired devices' rows are re-diffed whenever any device's `transfers` array is replaced.
  - `OverviewPane.body` reads `device.transfers.count` for its "Show All" condition (`Views/Main/OverviewPane.swift:67`). It also reads notifications and `hasNowPlaying` (`:26`, `:31`). A progress tick therefore rebuilds the header, the notification rows and their `NotificationQuickActions` and swipe actions. Only `TransfersCard` needed to change.
- **Fix:**
  - Extract `DeviceSidebarRow(device:folded:)`, so each device's row tracks only its own device.
  - Make `activeTransferCount` a stored property, set in `updateDevicePluginStates` when it changes.
  - In `OverviewPane`, move the Files `PanelHeader`, `TransfersCard` and the footer into a `FilesPanel(device:)` struct. Review 12 F15 already wants that footer moved into `TransfersCard`.
- **Effort:** S–M. **Confidence:** High.

### 4. The per-phone ADB settings re-apply every time Settings › Files opens, and on every keystroke (High, bug)
- **What:** `PhoneFilesSection` (`Views/SettingsView.swift:68-123`) has two problems.
  - It mirrors controller state into `@State` (`method`, `address`) and seeds them in `.onAppear` (`:118-121`). Seeding changes the value from its initial `.sftp` and `""`, which fires the `.onChange` handlers at `:81` and `:85`. Those call `files.setMethod` and `files.setADBAddress`, and both run `reconfigure` (`Features/Files/PhoneDrive/PhoneFilesController.swift:155-174`). `reconfigure` clears `adbProblem`, builds a new `ADBTransport`, and calls `router.setADB(...)` on the live mount.
  - The address `TextField` also calls `setADBAddress` on every keystroke. Typing `192.168.1.20:37123` builds about 18 transports. It also writes partial addresses to defaults, which flashes and clears "Enter the address and port…" while you type.
- **Why it matters:** Just opening Settings can swap the transport under a mounted phone drive. Typing reconnects ADB repeatedly to half-typed addresses. There are also two sources of truth, which go stale if anything else changes the method.
- **Fix:**
  - **Picker:** Bind it straight to the controller with `Binding(get: { files.method(for: id) }, set: { files.setMethod($0, for: id) })`. Have `setMethod` return early when the value is unchanged.
  - **Address:** Keep `@State` for the text, seeded with `State(initialValue:)` in `init`. Commit it on submit and on focus loss, using `@FocusState` plus `onChange(of: isFocused)`, never on each keystroke. Add the same "unchanged" guard to `setADBAddress`.
- **Effort:** S. **Confidence:** High.

### 5. Relative times are computed once into strings and never update (Medium, correctness)
- **What:** `Date.formatted(.relative(presentation: .named))` is computed into a `String` in five places:
  - `ViewModels/DeviceViewModel.swift:185` ("Last seen …", shown in the sidebar and on the offline page)
  - `Views/Main/OverviewPane.swift:356` (notification age)
  - `Views/SettingsView.swift:225` ("Last checked …")
  - `Views/SettingsView.swift:386` ("Last connected …")
  - `Features/Files/FilesPane.swift:215`

  Nothing schedules a redraw.
- **Why it matters:** "Last seen 2 minutes ago" stays on screen for hours on an offline device, because nothing else on that page changes. On the Overview, ages happen to refresh only because of the churn in #3. Once #3 is fixed, they will freeze there too.
- **Fix:** Add one component:

  ```swift
  struct RelativeTime: View {
      let date: Date
      var body: some View {
          TimelineView(.periodic(from: .now, by: 60)) { _ in
              Text(date, format: .relative(presentation: .named))
          }
      }
  }
  ```

  Use it in all five places. `statusLine` becomes a view rather than a `String`. `LabeledContent` can take a view for its value.
- **Effort:** S. About 15 lines added, 5 call sites changed. **Confidence:** High.

### 6. Navigation state is spread over five channels kept in sync by `onChange` ping-pong (Medium, state design)
- **What:** Where the main window is pointing is held in five places:
  - `MainWindowView.selection` (`@State`, `MainWindowView.swift:76`)
  - `appModel.selectedDeviceId`
  - `appModel.sectionRequest`, an event stored as state that the view clears (`:177-181`)
  - `device.requestedThreadId`, cleared by MessagesPane
  - `device.composeRequests`, a counter used as an event (`DeviceViewModel.swift:64-67`)

  `MainWindowView` reconciles them with four `onChange` handlers (`:123-140`), and `DeviceSidebar` adds a fifth (`:251-255`). Two of them write each other's source (`selection` ↔ `selectedDeviceId`).

  Every entry point builds its own request:
  - the popover's `open(_:on:)` (`MenuBarView.swift:280-283`)
  - `openMessages` (`PairfoilAppModel.swift:403-412`)
  - `onSelectSection` closures
  - the ⌘K command, which sets `isShowingConnectByIP` after `openWindow`
- **Why it matters:**
  - The order of updates decides the outcome. For example, if `sectionRequest` is applied on `onAppear` before `selectedDeviceId` has propagated, `onChange(of: selectedDeviceId)` can then reset `selection` to `.device(id)` and lose the section.
  - Section selection isn't restored when the window is reopened.
  - Every new deep link (App Intents, review 5 #1) would add a sixth path.
- **Fix:**
  - Hold one `@Observable` navigation state: `var route: SidebarItem?`, `var pendingThreadId: Int64?`, `var pendingCompose: Bool`, plus one API, `func show(_ section: DeviceSection, of deviceId: String, thread: Int64? = nil)`.
  - Bind `List(selection:)` to `route` directly and derive `selectedDeviceId` from it.
  - Persist `route` with `@SceneStorage`, through a `RawRepresentable` wrapper.
  - Replace the counter and the requested ID with one optional "pending action" that MessagesPane consumes.
- **Effort:** M. **Confidence:** Medium. The ping-pong risk comes from reading the code; I haven't reproduced it.

### 7. The pairing timeout runs only while the Nearby page is visible, and is a view mutating the model (Medium, bug)
- **What:** `isAwaitingPairing` is set by `DeviceViewModel.pair()` (`ViewModels/DeviceViewModel.swift:199-202`). It is cleared after 30 s only by `NearbyDeviceView`'s `.task(id:)` (`Views/Main/DeviceDetailView.swift:170-175`). Two other places start pairing:
  - the popover's Nearby card (`MenuBarView.swift:428`)
  - the sidebar's Nearby row
- **Why it matters:** If pairing starts from the popover, or the user navigates away, a phone that ignores the request leaves "Waiting…" spinning in the popover and sidebar indefinitely. The flag is only reset when the device's status changes (`PairfoilAppModel.swift:150-153`).
- **Fix:** Move the timeout into `DeviceViewModel.pair()`. Keep a `@ObservationIgnored var pairingTimeout: Task<Void, Never>?`, cancel it on status change or a new request, and drop the `.task` from the view.
- **Effort:** S. **Confidence:** High.

### 8. Settings › Devices, Files and Permissions don't notice pairing changes made while Settings is open (Medium, bug)
- **What:** `SettingsViewModel.pairedDevices` reloads only in three cases: `refresh()` (called from `SettingsView.onAppear`), `unpair`, and the toggle bindings (`ViewModels/SettingsViewModel.swift:48-88`). It subscribes to `tailscaleStatus` (`:41-44`) but not to `TrustStore.shared.$pairedDevices`.
- **Why it matters:**
  - A phone paired, or unpaired from the phone, while Settings is open doesn't appear or disappear.
  - The toggles of a device the phone unpaired keep writing to a trust entry that is gone.
  - "Last connected" is a snapshot.
- **Fix:** Add `TrustStore.shared.$pairedDevices.receive(on: .main).sink { [weak self] _ in self?.reloadPairedDevices() }`. `binding(_:for:)` can then stop calling `reloadPairedDevices()` itself.
- **Effort:** S. **Confidence:** High.

### 9. The device name in Settings is saved only on Return (Medium, UX bug)
- **What:** `GeneralSettings` seeds `@State name` in the `TextField`'s `onAppear` and saves only in `.onSubmit` (`Views/SettingsView.swift:247-249`). The footer says "Press Return to save."
- **Why it matters:** Several common actions silently drop the edit: switching tab, closing Settings, or clicking a toggle. Native macOS settings commit on focus loss. Separately, the `onAppear` re-seed overwrites a pending edit if the row is re-created.
- **Fix:** Add `@FocusState` and commit on `onChange(of: isFocused)` when focus leaves the field, and in `.onDisappear`. Seed with `State(initialValue:)`. Remove the "Press Return" footer.
- **Effort:** S. **Confidence:** High.

### 10. The volume slider only sends on mouse-drag end; keyboard and VoiceOver changes are dropped (Medium, a11y bug)
- **What:** `NowPlayingPanel` sends `device.setVolume` only from `onEditingChanged(false)` (`Views/Main/OverviewPane.swift:293-297`).
- **Why it matters:** VoiceOver increments, and arrow keys on a focused slider, change `draftVolume` without an editing begin or end. The phone never receives the change, and the next model update moves the slider back.
- **Fix:** Add `.onChange(of: draftVolume) { if !isEditingVolume { device.setVolume(draftVolume) } }`. Optionally coalesce it with a 150 ms `Task.sleep` in a `.task(id: draftVolume)`.
- **Effort:** S. **Confidence:** Medium. That `onEditingChanged` isn't sent for accessibility increments is from memory; verify with VoiceOver.

### 11. The popover's clipboard read is broader than it needs to be (Medium, privacy and perf; extends review 4 §13)
- **What:** The `didBecomeKeyNotification` subscription has `object: nil` (`Views/MenuBarView.swift:112-114`). The pasteboard is therefore read whenever any window becomes key: the main window, Settings, Software Update, sheets and NSOpenPanel. It is read in full each time, even when the clipboard hasn't changed.
- **Fix:**
  - Filter to the popover's own window: capture it with a small `NSViewRepresentable` window accessor, or compare `($0.object as? NSWindow)?.contentView` with the hosting view.
  - Keep `NSPasteboard.general.changeCount` and skip the read when it hasn't changed. Reading `changeCount` doesn't count as reading contents for macOS's pasteboard privacy prompt.
  - On macOS 15.4+ and 26, use `NSPasteboard.general.detect…` for the enable/disable check, and read the string only to build the help text.
- **Effort:** S. **Confidence:** Medium.

### 12. "Announce on open" only happens on the first open (Low-Medium, bug)
- **What:** `refreshDiscovery(thorough: false)` sits in `.onAppear` (`Views/MenuBarView.swift:106-109`). The comment four lines below says `onAppear` runs only once, because the popover is kept. So the routine announcement goes out on the first open only. Only the clipboard read was moved to the per-open hook.
- **Fix:** Call both from the per-open hook that #11 filters to the popover window.
- **Effort:** S. **Confidence:** High, given the code's own comment.

### 13. `DockPresence` relies on views appearing, timers and one window that bypasses it (Medium-Low, macOS correctness)
- **What:**
  - Only `MainWindowView` and `SettingsView` call `windowOpened` and `windowClosed` (`MainWindowView.swift:117-121`, `SettingsView.swift:35-39`).
  - The Software Update window is a plain `NSWindow` (`Updates/UpdateController.swift:188-203`) and never calls either:
    - Opened while Pairfoil is an accessory app, it has no Dock icon and no menu bar, so it is easily lost behind other windows.
    - If the main window closes first, the 0.3 s check (`App/DockPresence.swift:48-51`) sees the update window and stays `.regular`. When the update window then closes, nothing switches back, and a Dock icon with no windows remains.
  - The badge is re-applied by guessing at timings: 0.5, 1.5 and 3 s (`:29-31`).
- **Fix:**
  - Have `DockPresence` observe `NSWindow.didBecomeKeyNotification` and `NSWindow.willCloseNotification` globally, ignoring `NSPanel`. It then decides from the actual window list, and no view needs to call it.
  - Keep the `didBecomeActive` badge refresh and drop the timed retries if testing allows.
- **Effort:** S–M. **Confidence:** Medium.

### 14. The `.animation` for the drop overlay sits on the whole device page (Low-Medium, perf and UX)
- **What:** `.animation(.easeOut(duration: 0.15), value: isDropTargeted)` is attached to `connectedContent` (`Views/Main/DeviceDetailView.swift:72`). The drop handler calls `onSelectSection(.files)` in the same update in which `isDropTargeted` flips back (`:59-65`). The pane swap, from Messages to Files for example, is therefore animated as a 0.15 s cross-fade of two large trees.
- **Fix:** Scope the animation to the overlay, as `.overlay { … }.animation(…, value: isDropTargeted)`, or put the flag change inside `withAnimation`.
- **Effort:** S. **Confidence:** Medium.

### 15. Removing the `.sidebar` command group drops ⌃⌘S (Low, macOS convention)
- **What:** `CommandGroup(replacing: .sidebar) {}` (`App/PairfoilCommands.swift:38`) removes "Show/Hide Sidebar" together with its standard ⌃⌘S shortcut. The main window is a `NavigationSplitView`, and macOS users expect that shortcut.
- **Fix:** Keep the `.sidebar` group. That brings back a View menu holding only the sidebar toggle, which is the usual layout for an app like Mail. If no View menu is a hard rule, at least give the toolbar's sidebar toggle a `.keyboardShortcut("s", modifiers: [.control, .command])`.
- **Effort:** S. **Confidence:** High that it is removed; the impact is low.

### 16. Content runs under a transparent toolbar on macOS 15 (Low-Medium, legibility; verify)
- **What:** `.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)` is applied on every page (`Views/Main/DeviceDetailView.swift:37`). On macOS 26 the scroll-edge effect keeps the toolbar readable. On macOS 15 there is no edge effect: list text scrolls straight under the toolbar buttons, and with Increase Contrast or Reduce Transparency nothing separates them.
- **Fix:** Apply it only `if #available(macOS 26, *)`, using a small `View` extension like those in `Glass.swift`.
- **Effort:** S. **Confidence:** Low-Medium. Check on a macOS 15 machine.

### 17. The popover's menu rows don't behave like a menu for keyboard and VoiceOver users (Low-Medium, a11y)
- **What:**
  - `MenuRow` puts "⌘Q" or "⌘," in a trailing `Text` (`Views/MenuBarView.swift:635-663`), so VoiceOver reads the glyphs.
  - The highlight is driven only by hover (`:633`, `:672`). Keyboard focus never shows it, and arrow keys don't move between rows as they do in a menu.
  - The hover text uses a fixed `.white`/`.white.opacity(0.8)` (`:649,662,667`). This isn't the system's selected-menu-item colour.
- **Fix:**
  - Give each row `.accessibilityLabel(title)` and `.accessibilityValue(detail ?? "")`, and hide the shortcut text from accessibility. The `.keyboardShortcut` is announced already.
  - Draw the highlight on `isHovering || isFocused`, using `@FocusState` and `.focusable()`.
  - Use `Color(nsColor: .selectedMenuItemTextColor)`.
- **Effort:** S–M. **Confidence:** Medium.

### 18. `PermissionRow` merges its action into one accessibility element (Low-Medium, a11y)
- **What:** `.accessibilityElement(children: .combine)` (`Views/SettingsView.swift:588`) also swallows the trailing action. That action is a Button, or in Permissions and onboarding the `PhoneDriveToggle` switch. VoiceOver then reads one long element, and the switch's state and toggle action become hard to reach.
- **Fix:** Use `.contain`, and add `.accessibilityLabel` and `.accessibilityValue(statusText)` to the text group only.
- **Effort:** S. **Confidence:** Medium.

### 19. Smaller state and correctness issues (Low)

| # | Where | What | Fix | Eff. | Conf. |
|---|---|---|---|---|---|
| a | `DeviceDetailView.swift:433-446` | `ConnectByIPSheet.connect()` starts an unstructured `Task` that isn't cancelled on Cancel or dismiss. It then writes `@State` and calls `dismiss()` on a view that may be gone. | Keep the `Task` and cancel it in `onDisappear`, or drive it with `.task(id: pendingAddress)`. | S | High |
| b | `OverviewPane.swift:251-253` | The player `Picker` selection falls back to `""`, which no tag has. SwiftUI logs "selection is invalid" and the picker shows blank. | Make it `Binding<String?>` with `.tag(Optional($0))`. | S | High |
| c | `OverviewPane.swift:220` | The received-clipboard list is keyed by `\.offset`. Each new clip shifts every row's identity. | Key it by `"\(index)-\(text.hashValue)"`, or store items with IDs in the model. | S | High (impact tiny) |
| d | `MainWindowView.swift:238` | `.badge(Text(""))` puts an empty badge on every Nearby row. | `.badge(device.isAwaitingPairing ? Text("Waiting…") : nil)`. | S | Medium |
| e | `MainWindowView.swift:341` | The `DeviceLabel` accessibility label replaces the badge, so VoiceOver never hears the folded device's pending count. | Add `.accessibilityValue(pending > 0 ? "\(pending) waiting" : "")`. | S | Medium |
| f | `Components/ImageCache.swift:19` | The default cache key is `data.hashValue` plus the count. Foundation's `Data` hash covers only the first 80 bytes. Two same-size images with identical headers (same encoder and dimensions) collide. Every `InitialsAvatar.body` also re-derives the key (`DesignSystem.swift:61-63`). | Use a full-content hash (`Hasher` over all bytes, computed once off-body), or require callers to pass a stable key. Give the `NSCache` a `totalCostLimit`. | S | Medium |
| g | `DeviceDetailView.swift:223-224,263` | `OnboardingView` stores `appModel` and never uses it. It reads `DeviceIdentity.shared.deviceName`, which isn't observable, so a rename in Settings isn't shown. | Drop `appModel`. Read the name from `SettingsViewModel.shared.deviceName`. | S | High |
| h | `DeviceDetailView.swift:13,28,183` | `DeviceDetailView` and `OfflineDeviceView` take the whole `PairfoilAppModel` only to call `refreshDiscovery()`. | Pass an `onLookAgain: () -> Void` closure. | S | High |
| i | `ViewModels/DeviceViewModel.swift:177-180` | `statusLine`'s `.connected` branch is dead. Both callers use it only when the device isn't connected (`MainWindowView.swift:346`, `DeviceDetailView.swift:195`). | Delete the branch, or fold it into the shared status model (D2). | S | High |
| j | `DeviceDetailView.swift:12,131`, `OverviewPane.swift:13,241`, `SettingsView.swift:46,232,365,407` | `@Bindable` where no `$` projection is used. It's harmless, but suggests bindings that don't exist. | Use `let`. | S | High |
| k | `App/PairfoilApp.swift:82` | `let _ = installWindowOpener()` is a side effect in the Scene body and runs on every App body evaluation (see #1). It's guarded, so it's correct. | After #1 the App body rarely re-runs, so keep it, but say in its comment why it is in `body`. | — | — |
| l | `Views/MenuBarView.swift:446-452` | `closePopover()` closes whatever `NSApp.keyWindow` was at click time. If `dismiss()` (which is unreliable in `MenuBarExtra`) already moved key status, it can close the wrong window. | Close the popover's own window, captured as in #11. | S | Low-Medium |
| m | `DeviceAction.swift:65-73`, `FilesPane.swift:59` | `FilePicker` uses `runModal()`, an app-modal panel, even from the main window. | Use `beginSheetModal(for:)` when a key main window exists, or SwiftUI `.fileImporter` on the page. | S | Medium |

### 20. Massive files and misplaced types (Medium, maintainability)

| File | Lines | Split |
|---|---|---|
| `Views/MenuBarView.swift` | 701 | Keep `MenuBarView` as layout only, about 100 lines. Move the section structs from #2 to `Views/MenuBar/PopoverSections.swift`, and the rows (`MenuRow`, `PopoverNotificationRow`, `PopoverMessageRow`, `ActionTile`, `PopoverCard`) to `Views/MenuBar/PopoverRows.swift`. |
| `Views/SettingsView.swift` | 617 | One file per tab: `Settings/GeneralSettings.swift` (with `TailscaleSection`), `DevicesSettings.swift`, `FilesSettings.swift`, `PermissionsSettings.swift`, `AboutSettings.swift`. `PairfoilCredits` belongs in `App/`, because `PairfoilCommands` uses it. `PermissionRow`, `MacPermissionRows` and `PhoneDriveToggle` are shared with onboarding, so they belong in `Components/Permissions.swift`. |
| `Views/Main/DeviceDetailView.swift` | 447 | 7 types. Move `PermissionBanner` to Components, and `PairRequestSheet` and `ConnectByIPSheet` to `Main/Sheets.swift`. `OnboardingView` gets its own file. |
| `Views/Main/OverviewPane.swift` | 420 | Move `ClipboardMenu` and `ReceivedClipboardList` to `Features/Clipboard`, and `NowPlayingPanel` to `Features/Media`. Each feature then owns its own UI, as Messages and Files already do. |

Effort M, mostly mechanical. Confidence High.

### 21. Strings and magic numbers (Low; localisation status is in review 5)

**Strings.** Even after a String Catalog is added (`LOCALIZATION_PREFERS_STRING_CATALOGS = YES` is already set, but no `.xcstrings` file exists), these shared components take `String` and call `Text(String)`. That overload is verbatim, so none of their call-site literals would be extracted:
- `MenuRow.title` (`MenuBarView.swift:624`)
- `PermissionRow.title` and `detail` (`SettingsView.swift:561-562`)
- `PanelHeader`, `StatusPill`, `GlassSection`, `GlassCircleButton` (`Glass.swift:84,212,231,273`)
- `PermissionBanner.message` (`DeviceDetailView.swift:107`)
- `DeviceSection.title` (`MainWindowView.swift:17`)
- `DeviceAction.title`, `menuTitle` and `help` (`DeviceAction.swift`)
- `MenuBarIcon`'s accessibility description

Fix: change these parameters to `LocalizedStringKey`, or `LocalizedStringResource` for the enums, before adding the catalog. Effort M.

**Magic numbers.** These are all inline:
- corner radii 6, 10, 12, 16, 20 (only 20 is named, in `GlassMetrics`, and its only use is as a default)
- popover width 340
- page widths 380, 400, 420, 460, 600, 680, 760
- Settings frame 560×460
- row indent 36 (×2)

`.font(.callout).foregroundStyle(.secondary)` appears 11 times, and `.font(.caption).foregroundStyle(.secondary)` 10 times.

Fix: add a `Metrics` enum (radii, widths, indents) and two `Text` styles, `.footnoteStyle()` and `.captionStyle()`. Effort S.

---

## Duplication (new; complements review 12 V9/V11/V12/V14/R2/R3)

| # | Copies | What differs | Shared piece | Est. lines saved |
|---|---|---|---|---|
| D1 | Drop-to-send: `MenuBarView.swift:84-104` and `DeviceDetailView.swift:59-72` + `DropOverlay` (`:78-102`) | Both filter `isFileURL` and call `sendFiles`; the overlays differ (dashed outline vs blurred page). | `.sendFilesDropTarget(to: device, style: .outline/.page, onSent:)` modifier | ~20 |
| D2 | Device status, **4 copies**: `MenuBarView.swift:145-171`, `OverviewPane.swift:111-123`, `MainWindowView.swift:345-351`, `DeviceViewModel.statusLine` | The rules disagree. A low battery is red only on the Overview. The duplicate network is removed only in the sidebar. Wi-Fi is assumed whenever the connection isn't Tailscale. The order varies. | `DeviceViewModel.statusItems: [DeviceStatusItem]` (kind, text, symbol, tint), rendered by `DeviceStatusLine(style: .pills / .compact / .text)`. Settles review 12 R2's design question by making the model decide order and colour. | ~30 |
| D3 | Pair request: popover card `MenuBarView.swift:346-390` and `PairRequestSheet` `DeviceDetailView.swift:315-368` | The copy, the fingerprint block and the Decline/Pair buttons are the same; only the layout and the hero differ. | `PairRequestPrompt(request:, compact:)` holding the fingerprint (V9's `FingerprintText`) and the buttons | ~25 |
| D4 | "Permission missing", **3 visual idioms**: `PermissionBanner` (×2, `MainWindowView.swift:148`, `DeviceDetailView.swift:43`), `RemoteInputRow` card (`OverviewPane.swift:388-413`), `PermissionRow` (Settings, onboarding) | The button text changes between "Turn On…", "Allow…" and "Open Settings…". So does the description. | One `PermissionPrompt` descriptor per `Permissions` case (title, why, symbol, action title, action), defined next to `Permissions` and rendered by `PermissionRow` or `PermissionBanner`. The copy then matches everywhere. | ~30 |
| D5 | Popover row chrome: `MenuRow`, `PopoverNotificationRow`, `PopoverMessageRow`, the transfer row (`MenuBarView.swift:226-244`) | Four copies of padding, hover and indent. | `PopoverRow(indented:) { … }` container. It goes with V14. | ~15 |
| D6 | Full-page device states: `NearbyDeviceView`, `OfflineDeviceView`, `PairRequestSheet` | Hero, title, subtitle, body copy, buttons. | `DeviceStatePage(type:title:subtitle:) { actions }`, extending V11 to the sheet | ~15 (beyond V11) |
| D7 | `Show All` links: `OverviewPane.swift:33-34,68-69` | — | `PanelHeader(title, showAll: action)` convenience | ~4 |

Total: roughly 140 lines saved, and, more usefully, one rule each for status, permissions and pairing.

---

## Worth keeping

- **Diffed pushes into the per-device `@Observable` models.** Assign-only-on-change (`PairfoilAppModel.swift:372-374`), view models cached by ID, and closures marked `@ObservationIgnored`. This design is right; findings #1–#3 are about the views' observation scope, not the model.
  - Toolchains with the Swift 6.2 Observation macro may already skip notifying for equal values. Keep the helper anyway: it's explicit, and doesn't depend on the toolchain.
- **`MotionPreferenceModifier`** (`Components/MotionPreference.swift`). One environment value combines the app's setting with the system's, and `transaction.disablesAnimations` neutralises the implicit `.animation` modifiers below it. `StaggeredEntrance` respects it too.
- **`DeviceAction`.** Titles, symbols, help and availability are defined once and used by the popover, the Overview, the sidebar menu and the Device menu. Extend the same idea to status (D2) and permissions (D4).
- **`unpairConfirmation`.** The same confirmation everywhere, in 25 lines.
- **`Permissions`.** It reads live from the system APIs, re-checks on `didBecomeActive`, uses the accessibility distributed notification, and keeps a TN3179-style local-network probe open until access is granted.
- **The Glass layer** (`Glass.swift`). Liquid Glass on macOS 26 and materials on macOS 15 behind one set of modifiers. Materials handle Reduce Transparency themselves.
- **Accessibility basics.** Icon-only buttons use `Button(title, systemImage:)` with `.labelStyle(.iconOnly)`, and decorative symbols are `.accessibilityHidden`.
- **Others:**
  - `SavedSplitView`, which works around a real `HSplitView` limitation and hands the needed environment on.
  - `MenuBarIcon`'s template drawing.
  - The `MainWindowPreviews.swift` workaround, which is documented.
- **Settings uses stock controls throughout.** `TabView` with `Tab`, a grouped `Form`, `LabeledContent`, and toggles with subtitles. It needs no custom controls.

---

## Proposed shared components

| Component | Replaces | New lines (approx.) | Notes |
|---|---|---|---|
| `RelativeTime(date)` | 5 frozen `.formatted(.relative)` strings (#5) | 12 | `TimelineView(.periodic(by: 60))` |
| `MenuBarLabel` + image cache | App-body icon drawing (#1) | 20 | Reads only `waitingCount` and `connectedDevices.isEmpty` |
| `DeviceSidebarRow`, `FilesPanel`, `Popover*` section structs | Inline sections in big bodies (#2, #3) | ~0 net (moved code) | Smaller invalidation scope |
| `DeviceStatusItem` + `DeviceStatusLine(style:)` | D2: 4 copies | 45 | Model decides order and colour |
| `PermissionPrompt` + existing `PermissionRow` / `PermissionBanner` | D4: 3 idioms | 40 | Lives beside `Permissions` |
| `PairRequestPrompt` + `FingerprintText` | D3 + V9 | 35 | |
| `DeviceStatePage` | D6 + V11 | 30 | |
| `.sendFilesDropTarget(to:style:)` | D1 | 30 | |
| `PopoverRow` | D5 + V14 | 20 | |
| `Metrics` + `.footnoteStyle()` / `.captionStyle()` | #21 magic numbers, 21 style pairs | 25 | Remove `GlassMetrics` |
| `NavigationState` (`route`, `pendingThread`, `show(_:of:thread:)`) | #6: five navigation channels | 40 | Plus `@SceneStorage` restore |

### Suggested order
1. #4, #7, #8 and #9. These are small, user-visible bugs.
2. #1–#3. They need the stored `waitingCount`, `activeTransferCount` and `activeTransfer`, and the section split, which also delivers #20 for MenuBarView.
3. #5, then D2 and D4. These pin down rules that currently disagree.
4. #6, navigation. Do this before App Intents adds more entry points.
