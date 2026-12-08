# Review 14: SwiftUI views in Features/**

> **Correction (checked by hand):** finding 1 does not hold. On the current toolchain `Data.hashValue` covers bytes past the first 80 (two 200-byte buffers that differ only at byte 150 hash differently), so `ImageCache` keys don't collide in practice. Passing explicit keys is still tidier, but it isn't a bug.


Scope: every view in `Pairfoil/Features/**` at commit `156102a`:
- Messages: `MessagesPane`, `ConversationView` (with `MessageList`, `MessageComposer`, `MessageBubble`, `AttachmentView`, `MessageDate`), `NewMessageView` (`NewConversationView`, `SIMPicker`), `MenuBarMessages`
- Notifications: `NotificationsPane`, `NotificationViews`
- Files: `FilesPane` (`TransfersCard`, `PhoneDriveSection`, `TransferRow`)
- Calls: `CallCard` (the panel and its views)
- Commands: `CommandsPane` (`CommandEditor`)
- Input: `PresenterOverlay`

I also read the parts of `Pairfoil/Views/Components/*` and `DeviceViewModel` that these views depend on.

Read-only. Nothing was built or run. All line numbers are at `156102a`.

I did not repeat what reviews 4, 11 and 12 already cover. Where a finding builds on one of them, it says so. Already covered and not repeated:
- unstable `SMSMessage.id` (4 #1)
- `refreshMessages` on every visit, `openThread` on every arrow key (4 #7)
- base64 decode in `AttachmentView` (4 #10)
- the "Load Earlier" button with no end state (4 #13)
- `ContactBook.search` sorting (4 #13)
- Presenter overlay rebuilds and `NSScreen.main` (3 L2, 11 U14)
- the "Show More" duplicate and the Menu/contextMenu duplicate (11 U17)
- pasteboard helper (11 U5)
- unused `NotificationAppIcon.appName` (11 U20)
- TransfersCard footer (12 F15)
- `IconRow` (12 R3)

## Verdict

The views are small, readable and mostly idiomatic. They use a lazy `List` for threads and notifications, `ContentUnavailableView` for empty states, `ImageCache` for decoding, `.task(id:)` with cancellation for the sync wait, and `onGeometryChange` instead of `GeometryReader` hacks.

The real problems fall into three groups:
1. **Correctness bugs in small helpers:**
   - The image cache key can collide, so the wrong contact photo can appear.
   - Relative times never update.
   - The "weekday" label is wrong for messages almost a week old.
   - `CommandEditor` flips its title as you type.
2. **State placed too low:** Messages selection and search live in `@State` of a pane that is destroyed on every section switch and re-rooted through `AnyView` on every update.
3. **Per-row work in body:**
   - Contact lookups repeated per row and per keystroke.
   - Contact search sorted again on every hover.

Accessibility is the weakest area. Message bubbles don't say who sent them or when, thread rows aren't combined into one element, and group headers aren't marked as headers.

---

## Findings, ranked by impact

| # | Area | Finding | Effort | Conf. |
|---|---|---|---|---|
| 1 | ImageCache | Cache key from `Data.hashValue` collides, so wrong avatars and photos appear | S | High (mechanism), Med (frequency) |
| 2 | Messages | Selection and search die with the pane; a revisit jumps to the first thread and marks it read | S | High |
| 3 | Messages | `SavedSplitView` re-roots both panes through `AnyView` on every `MessagesPane` invalidation | M | Med |
| 4 | Messages | Search and rows redo contact lookups per row, per body and per keystroke | M | High (cost), Med (impact) |
| 5 | New message | `contacts.search` (a full sort) runs 2–3× per body, and body runs on every hover | S | High |
| 6 | Dates | `Text(date, format: .relative)` never updates ("now" stays "now") | S | High |
| 7 | Dates | `MessageDate` shows today's weekday name for a message from 6 days 23 h ago | S | High |
| 8 | Messages | The first sync sends `requestAllConversations` twice (empty-state `.task` and then `onAppear`) | S | High |
| 9 | Accessibility | Bubbles, thread rows, notification headers and the call card are poorly exposed to VoiceOver | S–M | High |
| 10 | Commands | `CommandEditor.isNew` is derived from the live fields, so the title flips as you type | S | High |
| 11 | New message | The draft is overwritten when a recipient with an existing thread is picked or removed | S | Med |
| 12 | CallCard | Blocking `setFrame(animate:)`, `NSScreen.main`, a user drag that gets undone, a full-size photo, no announcement | S | High |
| 13 | Conversation | `entries` rebuilt per body with `Calendar.current` and contact lookups per message | S–M | Med |
| 14 | Notifications | Several open reply fields each register `.defaultAction` and `.cancelAction` | S | Med |
| 15 | API | `Text + Text` (deprecated in the macOS 26 SDK) in `MessageDate.stamp` | S | Med |
| 16 | Style | Outgoing bubble uses `.tint` with white text, which has poor contrast with yellow, green or graphite accents | S | Med |
| 17 | Architecture | Views reach into singletons (`PairfoilService.shared`, `PhoneFilesController.shared`), and `@Bindable` is used where no binding is needed | S | High |
| 18 | Small | `CopyCodeButton` Task not cancelled, `SIMPicker` decodes JSON per label, suggestion rows keyed by offset, Cmd-N only reachable from one view | S | High |
| 19 | Localization | No string catalog. String-returning helpers bypass `LocalizedStringKey` | M | High (fact), decision needed |

### 1. Image cache keys collide, so the wrong photo can appear (High)
- **Where:**
  - `Views/Components/ImageCache.swift:19`: `"\(key ?? String(data.hashValue)):\(data.count):\(maxPixels)"`
  - Callers that pass no key:
    - `InitialsAvatar.image` (`DesignSystem.swift:61-63`), used for every contact photo
    - `NotificationAppIcon.image` (`NotificationViews.swift:78`), used for glyphs and notification sender photos (`NotificationsPane.swift:130-133`)
    - `DeviceViewModel.swift:163` (album art)
- **What:** Foundation's `Data.hash(into:)` hashes the count plus **at most the first 80 bytes**. That is by design in swift-foundation's `Data.swift`. So two different images with the same byte length and the same 80-byte prefix get the same cache key.
  - That prefix is very likely to match for contact photos. Android writes vCard photos as JPEGs from one encoder at one quality: SOI + APP0/JFIF is 20 bytes, and the first DQT quantisation table fills bytes 20–89. Both are identical for every photo.
  - The same applies to notification images that Pairfoil itself normalises to 128 px PNGs (`NotificationImages.normalized`): the signature, IHDR and any colour chunk are identical.
  - Only the byte length then tells them apart. With a few hundred 3–8 KB photos, a length collision is likely (birthday bound).
- **Why it matters:** The thread list, conversation header, call card and notification rows can show **another person's photo**. It is silent, and it persists until NSCache evicts the entry.
- **Fix:** Key by identity, not bytes:
  - contact photos by `contactId` (or the vCard UID plus timestamp)
  - notification images by the phone's `hash` that `NotificationImages` already keys files by
  - glyphs by package name
  - album art by the art URL

  As a fallback, hash the whole buffer: `Hasher` over all bytes, or `SHA256` when the data arrives off-main, stored next to the data. Also give the `NSCache` a `countLimit` (for example 500). Review 4's `PhoneNowPlaying` key note (4 #13) is a special case of this.
- **Effort:** S. **Confidence:** High on the mechanism, Medium on how often it shows up.

### 2. Messages selection and search are lost on every section switch (High, state)
- **Where:**
  - `MessagesPane.swift:13-14` (`@State selectedThreadId`, `searchText`)
  - `:102` (`if selectedThreadId == nil { selectedThreadId = device.smsThreads.first?.id }`)
  - `:104` (`markSelectedThreadRead()`)
  - `DeviceDetailView.swift:50-56` (the `switch section` destroys the pane)
- **What:** Going Overview → Messages → Files → Messages rebuilds `MessagesPane`, so:
  - the conversation you were reading is replaced by the newest thread;
  - the search is cleared;
  - the newest thread is **marked read immediately** if the window is key.

  If a text arrives in a different thread while you are on Overview, opening Messages lands on that thread and clears its unread dot before you have chosen it.
- **Fix:** Keep the selection in `DeviceViewModel`, as `requestedThreadId` already is: `var selectedThreadId: Int64?`. Alternatively, put `@SceneStorage("messages.selection.\(device.id)")` in the pane. Keep `searchText` there too, or deliberately reset it. Fall back to the first thread only when the stored ID no longer exists.
- **Effort:** S. **Confidence:** High.

### 3. Every `MessagesPane` update re-roots both split panes through `AnyView` (Medium-High, perf)
- **Where:** `Views/Components/SavedSplitView.swift:53-58,70-74`; `MessagesPane.swift:78-95`.
- **What:** `updateNSViewController` assigns a fresh `AnyView(...)` to **both** hosting controllers' `rootView` every time the parent body runs. The parent body (`MessagesPane`) depends on a lot:
  - `searchText` (every keystroke)
  - `selectedThreadId`
  - `isComposing`
  - `controlActiveState`
  - `device.smsThreads`, which during the initial "all conversations" stream republishes up to 20 times a second (the 50 ms throttle)
  - `device.contacts`
  - `requestedThreadId`
  - `composeRequests`

  So a keystroke in the search pill also re-roots the conversation pane. When composing, `NewConversationView` holds closures (`onSent`, `onCancel`), so SwiftUI can never prove it unchanged and re-runs its body on every update.
- **Why it matters:** Two full graph updates per change, hidden behind type erasure, in the busiest pane of the app. It is cheap per update, but it multiplies findings 4 and 13.
- **Fix:**
  - Split the list into its own `ThreadListColumn` view that owns `searchText` and reads the selection from the model (#2). `MessagesPane`'s body then depends only on `smsThreads.isEmpty`.
  - In `SavedSplitView`, build the panes once in `makeNSViewController`. Let them observe an `@Observable` model instead of being re-rooted. Or keep the re-rooting but skip it when an `Equatable` "inputs" value hasn't changed.
  - Long term, consider `NavigationSplitView`'s inner column or `HSplitView` plus `@AppStorage` width once macOS 15 honours `navigationSplitViewColumnWidth(ideal:)`. Today's `SavedSplitView` exists for a real reason (see its header).
- **Effort:** M. **Confidence:** Medium. The mechanism is certain, but the size of the cost was not measured. Profile with the SwiftUI instrument during a first sync.

### 4. Thread rows and search redo contact lookups (Medium, perf)
- **Where:**
  - `MessagesPane.swift:30-37` (`filteredThreads`, recomputed in `body` and again in `onMoveCommand` at `:215`)
  - `ThreadRow` `:284,297,312`
  - `DeviceViewModel.swift:232-277`
- **What:** Each lookup and its cost:
  - `title(for:)` costs, per address: `businessName` string parsing, `unique`, and `contacts.contact(for:)`. That last one does a digit filter, `isSameNumber` and a sort per candidate.
  - The search calls `title(for:)` for **every thread on every keystroke**, with no debounce.
  - Each visible row calls `title(for:)` **twice** (avatar and text), plus `photo(for:)` and `isSenderID` (two more lookups).
  - Each row also calls `unreadCount(for:)`, which walks every loaded message of the thread (`SMSConversation.swift:57-61`).
  - Rows receive the whole `SMSConversation`, messages included, so any change to a thread's messages invalidates its row.
- **Fix:** Have `DeviceViewModel` (or the app model's publish step) build a `[ThreadSummary]` whenever `smsThreads`, `contacts` or `readWatermarks` change:

  ```swift
  struct ThreadSummary: Identifiable, Equatable {
      let id: Int64; let title: String; let searchKey: String  // title + addresses + snippet, folded
      let snippet: String; let date: Date; let unread: Int
      let photoKey: String?; let isSenderID: Bool
  }
  ```

  `ThreadRow` then takes a `ThreadSummary` and is `Equatable`. Filtering becomes `searchKey.contains(foldedQuery)` over plain strings. Debounce the query by about 150 ms with `.task(id: searchText)`. This also replaces the separate per-thread unread caching suggested in review 4 #13.
- **Effort:** M. **Confidence:** High on the cost, Medium on how much users notice it (it grows with thousands of threads and contacts).

### 5. New message: contact search sorts every contact several times per hover (Medium, perf)
- **Where:** `NewMessageView.swift:33-35` (`suggestions` computed property), read at `:67`, `:124`, `:142` and `:178-179`; `:165` (`.onHover { highlighted = index }`).
- **What:** `suggestions` calls `ContactBook.search`, which sorts **all** contacts with `localizedCaseInsensitiveCompare` (`ContactBook.swift:57`). The body reads it at least twice (`!suggestions.isEmpty` and the `ForEach`). The body runs again on every keystroke, every arrow key, and **every hover change** in the suggestion list, because `highlighted` is `@State`. With about 2,000 contacts, that is two sorts of about 20k localized compares on each mouse move between rows.
- **Fix:** `@State private var suggestions: [...]`, updated in `.onChange(of: query, initial: true)` and `.onChange(of: device.contacts)`. Also pre-sort the book once (review 4 #13). Key the rows by `match.number`, not `\.offset` (`:142`).
- **Effort:** S. **Confidence:** High.

### 6. Relative times never update (Medium, correctness)
- **Where:**
  - `NotificationsPane.swift:153`: `Text(notification.date, format: .relative(presentation: .named))`
  - `FilesPane.swift:215` (in `TransferRow.detail`)
  - `Views/Main/OverviewPane.swift:356`
  - `DeviceViewModel.swift:185` ("Last seen …")
- **What:** A `FormatStyle` is applied once, when the body runs. Unlike `Text(_:style:)`, it doesn't tick. "now" or "2 min. ago" stays until some unrelated change redraws the row. A quiet notification list can say "now" for an hour.
- **Fix:** Add one shared `RelativeTimeText(date)` that wraps `TimelineView(.periodic(from: .now, by: 30))`. On macOS 15+, `Text(.now, format: .reference(to: date))` (the `SystemFormatStyle.DateReference` style) updates by itself. Check that its wording matches. Use it in all four places.
- **Effort:** S. **Confidence:** High.

### 7. `MessageDate` puts today's weekday on last week's messages (Medium, correctness)
- **Where:** `ConversationView.swift:374` and `:391`: `calendar.dateComponents([.day], from: date, to: .now).day < 7`.
- **What:** This counts elapsed 24-hour periods, not calendar days. Today is Monday 09:00 and a message is from last Monday 10:00: the elapsed time is 6 d 23 h, so `.day == 6`, and the label is "Monday", which reads as today. Clock-skewed dates in the future give negative values and also show a weekday.
- **Fix:** Compare the start of each day: `calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: .now)).day`, and show a weekday only for `2...6`. Fold `stamp` and `short` into one `dayLabel(_:)` (this also does 11 U17). Consider a cached `DateFormatter` with `doesRelativeDateFormatting = true` for "Today" and "Yesterday", which come out localized for free.
- **Effort:** S. **Confidence:** High.

### 8. The first sync asks the phone for every conversation twice (Medium, perf and network)
- **Where:** `MessagesPane.swift:68-75` (the empty state's `.task(id: syncAttempt)` calls `refreshMessages()`), then `:98-100` (the split view's `onAppear` calls `refreshMessages()` again).
- **What:** When the first thread arrives, `smsThreads.isEmpty` flips. The empty state is torn down and the split view appears, and its `onAppear` sends a second `requestAllConversations` while the first stream is still arriving. On Android that is one packet per thread, about 80–100 ms apart (see 4 #7), so the whole stream is sent twice.
- **Fix:** Move the request out of view lifecycle and into the model: once per connection, plus the explicit Sync button (4 #7). At least, drop the `onAppear` call, or guard it with "requested within the last N minutes".
- **Effort:** S. **Confidence:** High.

### 9. Accessibility gaps (Medium-High for VoiceOver users)
- **`MessageBubble`** (`ConversationView.swift:294-324`): VoiceOver reads only the text. It doesn't say who sent it (outgoing or incoming, or the group sender when `senderName` is nil because it isn't the first in a run) or when (`.help` isn't read as the label). Fix: `.accessibilityElement(children: .combine)` plus `.accessibilityLabel("\(isOutgoing ? "You" : sender ?? threadTitle): \(body)")` and `.accessibilityValue(date.formatted(...))`. Attachments: `.accessibilityLabel("\(kind) attachment")` and `.accessibilityHint("Opens")`.
- **`ThreadRow`** (`MessagesPane.swift:290-328`): the avatar dot, name, date and snippet are separate elements. Fix: `.accessibilityElement(children: .ignore)`, a label of "Name, unread, snippet", the date as the value, and `.accessibilityAction { select }`. Today the selection is driven by `.onTapGesture` (`:206`). Adding the explicit action removes any dependence on SwiftUI turning a tap gesture into AXPress.
- **Notification group header** (`NotificationsPane.swift:39-52`): add `.accessibilityAddTraits(.isHeader)` and `.accessibilityElement(children: .combine)` ("WhatsApp, 3"). Also give `NotificationRow` `.accessibilityElement(children: .contain)`, as `NotificationPreviewRow` already has.
- **Suggestion list** (`NewMessageView.swift:140-174`): the keyboard highlight isn't exposed. Add `.accessibilityAddTraits(index == highlighted ? .isSelected : [])`.
- **CallCard** (`CallCard.swift:137-172`): an incoming call is a non-activating panel, so VoiceOver users get no cue. Post `NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: "Incoming call from \(name)", .priority: NSAccessibilityPriorityLevel.high.rawValue])` when the panel is shown.
- **Effort:** S–M in total. **Confidence:** High.

### 10. `CommandEditor` title depends on what you type (Low-Medium, bug)
- **Where:** `CommandsPane.swift:111` (`isNew` is computed from the `@State command` being edited) and `:150`.
- **What:** A new command becomes "Edit Command" after the first keystroke. Clearing both fields of an existing one makes it "New Command". The title is also set with `.navigationTitle` on a sheet that has no navigation container, so on macOS it probably isn't shown at all. Then the sheet has no visible heading.
- **Fix:** Pass `isNew` in, or capture it in `init` (`let isNew = command.name.isEmpty && command.command.isEmpty`). Show it as a `Text(...).font(.headline)` at the top of the sheet.
- **Effort:** S. **Confidence:** High on the flip, Medium on the title being invisible.

### 11. New message: the draft is overwritten when the recipient changes (Low-Medium, state)
- **Where:** `ConversationView.swift:266-269` (`.onChange(of: thread?.threadId, initial: true) { draft = MessageDrafts.text(for: draftKey) }`) and `NewMessageView.swift:73` (passes `existingThread`, which changes when a recipient is picked or removed).
- **What:** If you type the text first and then pick a recipient you already text, the field is replaced by that thread's saved draft (usually empty). Removing the recipient (`:95-100`) swaps it back to the "new" draft. The text you typed survives only in `MessageDrafts` under another key, and resurfaces later in an unexpected place.
- **Fix:** On a key change, carry the current text over if the destination draft is empty, then clear the old key. Or keep the new-message composer on the "new" key until the message is sent.
- **Effort:** S. **Confidence:** Medium.

### 12. CallCard window handling (Medium)
- **Where:** `CallCard.swift:131,151,192-202`; `TelephonyPlugin.swift:67`.
- **What:**
  - `panel.setFrame(_:display:animate: true)` runs a **synchronous** animation loop on the main thread (about 0.2 s) on each phase change. `NSAnimationContext` with `animator()` is already used for the slide-in (`:166-171`); use it here as well.
  - `NSScreen.main` is the screen with the key window, not the one the user is looking at. Banners appear on the menu-bar screen (`NSScreen.screens.first`), or on the screen under the mouse with "Displays have separate Spaces". The same bug for Presenter is 3 L2.
  - `isMovableByWindowBackground = true` (`:151`), but every `update()` calls `place` again (`:131`). So a card the user dragged aside jumps back when the call is answered. Either remember a moved origin or turn dragging off.
  - The caller photo is `NSImage(data:)` at full size (`TelephonyPlugin.swift:67`). Pass `Data` and use `ImageCache` at 2× the 76 pt size.
  - `CallerAvatar` (`:325-374`) re-implements `InitialsAvatar` with a different gradient. Reuse `InitialsAvatar` and add the pulse ring as an overlay (see Shared components).
  - Doesn't follow screen changes (`NSApplication.didChangeScreenParametersNotification`).
- **Effort:** S. **Confidence:** High.

### 13. `MessageList.entries` work per body (Low-Medium, perf)
- **Where:** `ConversationView.swift:160-177`.
- **What:** O(n) per body evaluation. Each message calls `Calendar.current` (a fresh copy every access) and `isDate(inSameDayAs:)`. In groups it also calls `showsSender`, which calls `ContactBook.isSameNumber`, and `device.name(for:)`, which is a contact lookup. The body runs whenever the thread value changes, and, because `name(for:)` reads `device.contacts`, whenever any contact changes. After several "Load Earlier" pages (n in the thousands), that adds up during a contacts sync.
- **Fix:** Hoist `let calendar = Calendar.current`. Cache the sender name per address in a local dictionary inside the loop. Better: compute `entries` in the model next to `ThreadSummary` (#4), keyed by the thread's revision. Once 4 #1 (stable IDs) lands, the `Entry` IDs are stable and `LazyVStack` diffs cheaply.
- **Effort:** S (hoisting), M (in the model). **Confidence:** Medium.

### 14. Several notification reply fields fight over Return and Escape (Low-Medium)
- **Where:** `NotificationsPane.swift:180-193`.
- **What:** Each row keeps its own `isReplying`. Two open replies both register `.keyboardShortcut(.defaultAction)` and `.cancelAction`, so Return and Escape go to whichever SwiftUI picks, not to the focused row.
- **Fix:** Hold `replyingTo: PhoneNotification.ID?` in the pane, so only one reply is open at a time. Use `.onSubmit` and `.onExitCommand` on the field instead of window-wide shortcuts. The shared `InlineReplyField` (below) does this.
- **Effort:** S. **Confidence:** Medium.

### 15. Deprecated `Text + Text` (Low)
- **Where:** `ConversationView.swift:379`.
- **What:** Text concatenation with `+` is deprecated in the macOS 26 SDK, which the project builds with, since it uses `glassEffect`. It still works on 15.
- **Fix:** `Text("\(Text(day).fontWeight(.semibold)) \(time)")`.
- **Effort:** S. **Confidence:** Medium. Check for the warning in a build.

### 16. Outgoing bubbles take the accent colour (Low-Medium, accessibility)
- **Where:** `ConversationView.swift:312-315`; also the thread selection at `MessagesPane.swift:268-276`, which matches the system list behaviour and is fine.
- **What:** White text on `.tint` fails contrast for the yellow, green and graphite accents. Messages always uses its own blue.
- **Fix:** Use a fixed bubble colour (`Color(nsColor: .systemBlue)`), or pick the text colour from the accent's luminance. Honour `colorSchemeContrast == .increased` with a darker fill.
- **Effort:** S. **Confidence:** Medium.

### 17. Views reach into singletons (Low-Medium, testability)
- **Where:**
  - `CommandsPane.swift:45-47` (`PairfoilService.shared.runCommandPlugin.refreshShortcuts()` in `onChange`)
  - `FilesPane.swift:79` (`@Bindable private var files = PhoneFilesController.shared`: `@Bindable` isn't needed, since no `$files` is used)
  - `DeviceDetailView.swift:43` (`Permissions.shared`)
  - `MessagesPane.swift:10` (`@Bindable var device`, also never projected)
- **What:** Every other action goes through `DeviceViewModel`'s injected closures, which is what makes the `.mockConnectedPhone()` previews work. These calls bypass that. Toggling Shortcuts in a preview pokes the real service, and the Files preview reads the real mount state.
- **Fix:** Add `device.setShareShortcuts(_:)` and `device.driveState`/`device.mountDrive()` closures, or inject the controller through `@Environment`. Replace `@Bindable` with `let` where nothing is bound.
- **Effort:** S. **Confidence:** High.

### 18. Small items (Low)
- `CopyCodeButton` (`NotificationViews.swift:135-141`): the reset is an unstructured `Task` that is never cancelled. Two quick clicks make the second "Copied" vanish early. Use `.task(id: copiedAt) { try? await Task.sleep(...); copied = false }`. S.
- `SIMPicker.label` (`NewMessageView.swift:248-250` → `PhoneSIM.swift:34`) JSON-decodes the `@AppStorage` string on every call, two or three times per SIM per body. Decode once per body (`let names = SIMNames.decode(names)`). S.
- Suggestion rows use `id: \.offset` (`NewMessageView.swift:142`), so a row keeps its state when the list changes underneath it. Use `\.number`. S.
- `⌘N` (`ConversationView.swift:46`) exists only while a conversation is open: not in "No Conversation Selected", not on other sections, and not in the menu bar (`PairfoilCommands.swift:34` replaces `.newItem` with nothing). Put "New Message" in that `CommandGroup`, driven by a `FocusedValue` or `device.composeRequests`. S.
- `onExitCommand` (`NewMessageView.swift:137`) is on the To row only. Escape in the message field doesn't cancel a new message. Move it to the root `VStack`. S.
- Sending while scrolled up doesn't scroll to the bottom (`MessageList` has no `scrollPosition`). Messages does. Add `.scrollPosition(id:)` or a `ScrollViewReader` and scroll to the newest message ID on send. S.
- `NotificationsPane.groups` (`:18-23`) groups and sorts again on every body. n is small (the phone's shade), so it is fine. Move it to the view model if it ever grows.
- The drop target on the device page (`DeviceDetailView.swift:58-64`) also covers Messages. Dropping an image on a conversation sends it as a KDE share and switches to Files, which is surprising there. Disable it in Messages until MMS send exists (4, behaviour gaps).

### 19. Localization (decision)
- There is no `.xcstrings` file and no `String(localized:)` anywhere.
- Literals in `Text("…")` would localize automatically once a catalog exists. The many helpers that **return `String`** would not, because `Text(someString)` is verbatim:
  - `MessageDate` ("Today", "Yesterday")
  - `TransferRow.detail` (`FilesPane.swift:199-217`)
  - `PhoneDriveSection.title`/`detail` (`:124-144`)
  - `MenuBarMessages.preview` (with hand-made plurals)
  - `DeviceViewModel` status strings
- If localization is ever planned, make these return `LocalizedStringResource`, and use the catalog's plural variants instead of `count == 1 ? … : …`. If it isn't planned, say so in the README. **Effort:** M. **Confidence:** High.

---

## Duplication and proposed shared components

Where possible, these reuse what is already in `Views/Components`: `InitialsAvatar`, `SearchPill`, `GlassSection`, `PanelHeader`, `GroupCardBackground` and `glassRow()`.

| Component | Replaces | Lines saved (net) | Notes |
|---|---|---|---|
| **`RelativeTimeText(date)`** (new, `DesignSystem.swift`) | `NotificationsPane:153`, `OverviewPane:356`, `TransferRow.detail` date, "Last seen" | ~0 saved, fixes #6 | About 10 lines: a `TimelineView` plus a `Text`. |
| **`NotificationContent(notification, lineLimit:)`** (new, `NotificationViews.swift`) | The redacted, conversation or text branch plus "Show More" in `NotificationsPane:157-178` and `OverviewPane:363-373` | ~20 | Also removes the inconsistency where only the overview uses `joinedLines`. Folds in 11 U17's "Show More". |
| **`NotificationHeaderLine(icon:title:date:)`** | `NotificationsPane:137-156`, `OverviewPane:347-358`, `PopoverNotificationRow` title line | ~12 | Three slightly different headers (title-or-app, app plus title, time-only). Pick one rule. |
| **`InlineReplyField(placeholder:onSend:onCancel:)`** | `NotificationsPane:180-193`, `MenuBarView` `PopoverMessageRow:595-610` | ~20 | Owns trimming, focus on appear, `onSubmit`/`onExitCommand` (fixes #14). `MessageComposer` stays separate (SIM, multi-line). |
| **`InitialsAvatar` + `.ringing` overlay** | `CallCard.CallerAvatar:325-374` | ~30 | Give `InitialsAvatar` a `photo: Data?` (it already has one) and pass `Data` from Telephony (#12). Keep the pulse as a small `PulseRing` modifier (~15 lines). |
| **`String.isBlank`** | `ConversationView:274`, `NotificationsPane:190,222`, `MenuBarView:560`, `CommandsPane:113-114` | ~4 | Trivial, but it removes five spellings of the same check. |
| **`Bubble` style** (`.bubble(outgoing:)` modifier) | `ConversationView:310-316` and `:353-355` (17 pt continuous rect, `primary.opacity(0.08)`) | ~6 | Gives #16 one place to fix. |
| **`ThreadSummary` + `Equatable ThreadRow`** | `ThreadRow` lookups, `filteredThreads`, `MenuBarView`'s `recentUnreadThreads` preview | ~10 | Mainly perf (#4). The menu bar can reuse the same summaries. |
| **Design tokens** (`enum Metrics { radius.card 16, bubble 17, row 10, panel 20; inset.row EdgeInsets(…,trailing:10) }` and `ShapeStyle.strongSecondary` = `.primary.opacity(0.7)`) | Radii 8/10/14/16/17/20/32/100 across `Glass.swift:145`, `ConversationView:315,350,355`, `MessagesPane:272`, `NewMessageView:161,170`, `CallCard:288,319`; `.primary.opacity(0.7)` at `FilesPane:96,179`; `EdgeInsets(top:0,leading:0,bottom:0,trailing:10)` at `MessagesPane:195,202` | ~5 | Mostly consistency. `glassPanel(radius: 100)` at `CallCard:319` should be a capsule shape. |
| **`EmptyStateRow(text:systemImage:)`** | `CommandsPane:20-22`, plus the similar empty rows in `OverviewPane` | ~4 | Small; only worth it alongside 12 R3's `IconRow`. |

Total: about 110 lines net. The main value is the fixes the shared pieces carry: #6, #14, #16 and part of #4.

Don't merge:
- `MessageComposer` with the notification reply field. One is a multi-line composer with SIMs and drafts, the other is a one-line field.
- `TransfersCard` with `GlassSection`. The card's header row is interactive.

---

## Worth keeping

- **`ContentUnavailableView` with a syncing state** (`MessagesPane.swift:48-75`): it says "Syncing…" instead of "No Conversations" while the phone is still sending. The `.task(id: syncAttempt)` timeout is cancelled correctly when the view goes away.
- **`onGeometryChange` for the composer height** (`ConversationView.swift:61`) feeding `contentMargins`: the last bubble always clears the floating field, with no `GeometryReader` in the scroll content.
- **`defaultScrollAnchor(.bottom)` plus `.id(selectedThread.id)`:** a new thread opens at the newest message, and prepended pages keep their place.
- **`MessageDrafts`:** an unobserved, session-only draft store. Switching threads or sections doesn't lose half-typed text, and it costs no redraws (#11 is an edge case of the key switch).
- **`SavedSplitView`** exists for a documented reason (HSplitView can't restore widths). Fix how it updates (#3), not the idea.
- **`NotificationsPane`:**
  - a `List` used for swipe-to-dismiss;
  - cards drawn as `GroupCardBackground` so a swipe moves the whole card;
  - `.animation(value: notifications.map(\.id))` animates membership without comparing contents;
  - "Dismiss All" confirms because it also clears the phone.
- **`CopyCodeButton`'s accessibility label** spells the code digit by digit. Keep that when it moves.
- **`TransferRow`:** an unknown size gets an indeterminate bar and "Receiving", plus a double-click to open and a context menu.
- **CallCard:**
  - a non-activating panel with `acceptsFirstMouse`, so buttons work on the first click without stealing focus;
  - `.environment(\.appearsActive, true)`;
  - `Text(since, style: .timer)`, which ticks on its own;
  - the 2 s close delay that bridges ringing → talking;
  - reduce motion handled both in AppKit (`CallCard.reduceMotion`) and in SwiftUI (`CallerAvatar`).
- **`HoverBlurBar`** and **`noTopScrollEdge()`** are small, documented, and use `#available` fallbacks for 15 vs 26.
- **`SIMPicker`:** shown only with more than one SIM, with user-nameable SIMs. A good touch beyond KDE's own client.
- **`ImageCache` downsampling** with `kCGImageSourceCreateThumbnailFromImageAlways` at the drawn size. The design is right; only its key is wrong (#1).

## Suggested order

1. #1 (cache keys), #7 (weekday), #10 (editor title) and #8 (double request). Each is S and they are independent.
2. #2 (selection in the model), then #3 and #4 together (a `ThreadListColumn` with `ThreadSummary`).
3. #5, #6 with `RelativeTimeText`, and #9 (accessibility pass).
4. The shared components in the table, alongside 11 U17 and 12 R3.
