# Review 4: Messages, Notifications, Media, Calls, Clipboard, ViewModels/Views

Scope: `Pairfoil/Features/{Messages,Notifications,Media,Calls,Clipboard}`, `Pairfoil/ViewModels`, `Pairfoil/Views`, compared with `Vendor/kdeconnect-kde` (plugins/sms, contacts, notifications, mpris*, systemvolume, telephony, clipboard, smsapp).
Read-only review. Nothing was built or changed. Paths are relative to the repo root.

## Summary verdict

The architecture is sound. SMS parsing runs off the main thread and is batched (300 ms). Merges are O(n) with a key index. App-model updates are throttled (50 ms, latest), assign only on change, and re-sort threads only when the SMS revision changes. Array and Dictionary storage-identity fast paths keep most `==` checks O(1). Images are downsampled and cached. Contacts sync incrementally by timestamp. SMS paging matches KDE desktop.

The worst problems are a handful of concrete bugs:
- SMS message identity is unstable, which defeats all the diffing above.
- A one-time code (OTP) copied to the clipboard leaks into clipboard sync.
- Unpairing does not clean up the device's data.
- Call handling has holes (media can start playing during a call, and call state gets stuck after a disconnect).
- The Dock badge counts each text twice.

---

## Findings (ranked by severity)

### 1. SMS message identity changes every time the phone re-reports a message (High)
- **What:** `SMSMessage.id` is a fresh `UUID()` on every parse (`Pairfoil/Features/Messages/SMSMessage.swift:77,146`). `SMSPlugin.merging` replaces an existing message wholesale: `messages[index] = message` (`Pairfoil/Features/Messages/SMSPlugin.swift:344-345`, and the optimistic copy at `:351`). `MessageList` keys rows by `message-\(message.id)` (`Pairfoil/Features/Messages/ConversationView.swift:152`). `Equatable` includes `id`.
- **Why it matters:** The phone re-sends messages often: on every connect, every Messages pane visit (`requestAllConversations`), every thread open (newest 50), and every "Load Earlier". Each time:
  - every re-sent message gets a new identity;
  - `conversations` is republished even when nothing changed;
  - `revision` bumps, so all threads are re-sorted and `smsThreads` is reassigned;
  - the open conversation's `LazyVStack` sees all-new rows. That means a full rebuild, lost text selection and scroll jumps.

  It also defeats every "assign only if changed" guard in `PairfoilAppModel`. This is the main source of the update storm that the throttle exists to hide.
- **Fix:**
  - Make `id` stable and derived from the phone: `phoneKey` (`_id` plus milliseconds), with a UUID only for optimistic and ID-less messages.
  - When merging, keep the existing `id` and skip the write when the content is equal ignoring `id`.
  - In `publish`, don't assign `conversations[deviceId]` if no thread actually changed.
- **Effort:** S–M. **Confidence:** High.

### 2. Copied one-time codes leak into clipboard sync and clipboard managers (High, privacy)
- **What:** `NotificationPlugin.copyToPasteboard` writes a plain string (`Pairfoil/Features/Notifications/NotificationPlugin.swift:321-326`). This path is used for auto-copy (`:377-379`) and for the "Copy Code" action (`:629-632`). `ClipboardPlugin.checkPasteboard` polls the change count and broadcasts any non-private text (`Pairfoil/Features/Clipboard/ClipboardPlugin.swift:105-125`).
- **Why it matters:** An OTP from the phone is broadcast within about a second to every paired device with clipboard sync on (another phone, tablet or desktop). Clipboard-history apps also store it.
- **Fix:** Write the code with the `org.nspasteboard.ConcealedType` and `org.nspasteboard.TransientType` markers (`ClipboardPlugin.isPrivate` already skips those). Also, or instead, set `ClipboardPlugin.lastSentContent` and `lastChangeCount` through a shared helper. Consider a timed clear, for example after 90 s if the content is unchanged.
- **Effort:** S. **Confidence:** High.

### 3. Unpairing does not erase the device's data, and a phone-initiated unpair erases nothing (High, privacy)
- **What:** Only the Mac-side `PairfoilService.unpair` calls `contactsPlugin.forget` and `smsPlugin.forgetReadState` (`Pairfoil/Core/Service/PairfoilService+Pairing.swift:52-54`). When the phone unpairs (`Pairfoil/Core/Network/DeviceConnection.swift:568`) or asks to re-pair (`:546`), it only calls `TrustStore.remove`. Neither path removes:
  - SMS attachments (`Caches/PairfoilAttachments`, shared by all devices, never pruned: `SMSPlugin.swift:76-85`);
  - in-memory `smsPlugin.conversations[deviceId]`;
  - notification images (`Caches/Pairfoil/NotificationImages`);
  - app glyphs (`Caches/Pairfoil/AppGlyphs/<id>.plist`);
  - clipboard history (`UserDefaults pairfoil_received_clipboard`).

  `ContactsPlugin.swift:10-11` promises that contacts "are deleted when the device is unpaired".
- **Why it matters:** The contacts' vCards and photos, MMS media and the phone's clipboard history stay on disk after the phone revokes trust.
- **Fix:** Add one `forgetDevice(id)` that runs from a `TrustStore` removal hook, so every removal path triggers it. It should:
  - remove contacts and read state;
  - remove `conversations[id]`;
  - make the attachment folder per device and delete it;
  - delete the glyph plist;
  - drop `received[id]`;
  - remove that device's notification images (key the image files by device folder).
- **Effort:** M. **Confidence:** High.

### 4. CallMediaPauser can start music when a call rings (Medium-High)
- **What:** `callStarted` uses `NowPlayingReader.state()?.isPlaying ?? SystemAudio.isPlaying()` (`Pairfoil/Features/Calls/CallMediaPauser.swift:35`). It then presses the ⏯ toggle key (`:59-62`). `SystemAudio.isPlaying` is `kAudioDevicePropertyDeviceIsRunningSomewhere` (`Pairfoil/Features/Media/SystemAudio.swift:88-97`), which is true whenever any process holds the output open (a call app, a browser tab, a sound effect). The reader also returns nil both when it works and nothing is playing, and when it isn't working.
- **Why it matters:** A false "playing" result presses ⏯, which toggles the current Now Playing app. If nothing was playing, that starts playback during the call. Then, after the call, it gets pressed again. Also, if Pairfoil itself owns Now Playing (`PhoneNowPlaying`), ⏯ is routed to the phone. `MacMediaPlugin.perform` has the same weakness (`MacMediaPlugin.swift:107-109`).
- **Fix:**
  - Expose a three-state reader result: playing, not playing, or unknown.
  - Pause only when the result is a known "playing".
  - Prefer an explicit `MediaRemote.send(.pause)` and `.play`, which never toggle. Fall back to the toggle key only when the state is known.
  - Remember which app was paused, and resume only if that app is still the Now Playing app.
- **Effort:** S. **Confidence:** Medium.

### 5. Call state gets stuck when the phone disconnects mid-call (Medium)
- **What:** `TelephonyPlugin.onDisconnected` is empty (`Pairfoil/Features/Calls/TelephonyPlugin.swift:27`). Call teardown only happens on an `isCancel` packet (`:39-47`).
- **Why it matters:** If Wi-Fi drops or the phone leaves during ringing or a call, three things go wrong:
  - `CallMediaPauser.activeCalls` keeps the device, so media never resumes and later calls never pause.
  - `CallCard` keeps showing "ringing" or "on call".
  - The ringing banner stays.
- **Fix:** In `onDisconnected`, run the same path as a cancel: `CallMediaPauser.callEnded(deviceId)`, `CallCard.ended(deviceId:)`, and remove the ringing and talking banners. Optionally add a safety timeout of about 2 minutes for a card stuck on ringing.
- **Effort:** S. **Confidence:** High.

### 6. The Dock and menu-bar badge counts each incoming text twice (Medium)
- **What:** `waitingCount = notifications.count + unreadMessageCount` (`Pairfoil/ViewModels/PairfoilAppModel.swift:78-80`). The phone's Messages-app notification is mirrored into `notifications`, and the same text is unread in SMS.
- **Why it matters:** One text shows a badge of 2. A busy phone inflates the badge.
- **Fix:** Exclude notifications for which `SMSNotificationMatcher.isSMSApp(...)` is true while SMS sync is active (at least from the count). Or count one per matched thread.
- **Effort:** S. **Confidence:** Medium-High.

### 7. Too many requests to the phone for conversations (Medium, measurable)
- **What:**
  - `MessagesPane.onAppear` calls `device.refreshMessages()` → `requestAllConversations` every time the Messages pane is shown (`Pairfoil/Features/Messages/MessagesPane.swift:98-100`), on top of the request on connect (`SMSPlugin.swift:60-62`).
  - Every change of selection (including arrowing through the list) calls `openThread` → `requestConversation` for the newest 50 (`MessagesPane.swift:106-111`, `PairfoilAppModel.swift:278-281`).
- **Why it matters:** On Android, "all conversations" queries the latest message of every thread and sends one packet per thread, about 80–100 ms apart. With thousands of threads, that is minutes of traffic and parsing, and because of #1 every packet republishes. Arrowing past 20 threads sends 20 DB queries.
- **Fix:**
  - Request all conversations once per connection, plus the explicit Sync button. Optionally re-request only if the last one was more than N minutes ago.
  - Debounce `openThread` (about 300 ms) and skip it if the thread already holds at least 50 messages fetched since connect. KDE desktop serves from its cache first (`plugins/sms/requestconversationworker.cpp:44-70`).
- **Effort:** S. **Confidence:** High.

### 8. The main thread can block on the contacts queue (Medium)
- **What:** `TelephonyPlugin.handlePacket` runs on the main actor (`PairfoilService+Connections.swift:150-154`). It calls `contactsPlugin.contactNow`, which does `queue.sync` (`Pairfoil/Features/Messages/ContactsPlugin.swift:44-46`). That serial queue parses every vCard (with photos) in `loadFromDisk` and `store` (`:116-145`).
- **Why it matters:** A call arriving during the first contacts sync, or just after connect, freezes the UI until all vCards are parsed. That can take seconds for thousands of contacts with photos.
- **Fix:** Packets arrive on main, so use the main-published `books[deviceId]?.contact(for:)` (`contact(for:on:)`). Remove `contactNow`, or make it non-blocking.
- **Effort:** S. **Confidence:** Medium.

### 9. Silent notification updates re-post banners on every packet (Medium, perf)
- **What:** For `silent` updates, `updateDeliveredBanner` calls `getDeliveredNotifications` (an XPC call) and then re-adds the request (`NotificationPlugin.swift:370-372, 504-513`). The list is also re-sorted and republished per packet (`:355-360`).
- **Why it matters:** Progress, timer, navigation and media-style notifications update about once a second. Each update makes an NC round trip and a re-add, which on macOS can flash or re-present the banner, plus a publish to the app model.
- **Fix:** Coalesce per notification ID (for example, at most once every 5 s, last one wins). Skip the re-post when the title, text and image are unchanged. Insert into the sorted list instead of re-sorting.
- **Effort:** S. **Confidence:** Medium.

### 10. SMS thumbnails cost memory and are decoded on every redraw (Medium)
- **What:** `SMSAttachment.encodedThumbnail` keeps the phone's base64 string in every message for its whole life (`SMSMessage.swift:14,135`). `AttachmentView.thumbnail` runs `Data(base64Encoded:)` on every body evaluation before checking `ImageCache` (`ConversationView.swift:334-337`).
- **Why it matters:** An MMS-heavy thread holds tens of MB of base64 text (copied through merges). Every redraw decodes it again on the main thread.
- **Fix:**
  - Check the cache by `uniqueIdentifier` before decoding.
  - Better: decode once on `parseQueue` to `Data`, or write thumbnails to the attachment cache folder, and keep only a URL or key in the model.
- **Effort:** S–M. **Confidence:** High (cost), Medium (impact size).

### 11. Phone clipboard history is kept in plaintext UserDefaults (Medium, privacy)
- **What:** `received` is written to `UserDefaults` on every change (`Pairfoil/Features/Clipboard/ClipboardPlugin.swift:13-17`).
- **Why it matters:** Android clips often contain passwords or codes. They persist in `~/Library/Preferences/...plist` across launches and unpairs, and get backed up.
- **Fix:** Keep the history in memory only by default, or store it encrypted (Keychain) and make it opt-in. Clear it on unpair (#3).
- **Effort:** S. **Confidence:** High.

### 12. Failed and draft SMS are shown wrongly (Medium, UX)
- **What:** `isOutgoing` covers types 2, 4, 5 and 6 (`SMSMessage.swift:66-68`). A failed message (5) looks sent, and the optimistic copy is silently replaced by it (`SMSPlugin.swift:346-352`). A draft (3) renders as an incoming bubble and can count as unread.
- **Fix:** Add `isFailed` and `isPending` (4 and 6) states and show a failure badge with Retry. Hide drafts, or show them as such. Exclude type 3 from unread.
- **Effort:** S. **Confidence:** Medium-High.

### 13. Smaller bugs and inefficiencies (Low)
- **`ContactBook.search` re-sorts every contact on each keystroke** with a localized compare (`Pairfoil/Features/Messages/ContactBook.swift:57`). Pre-sort once when the book is built. Effort S.
- **`MacVolumePlugin.watch` never removes the listeners from the previous device.** Switching back to a device adds duplicate listeners (`Pairfoil/Features/Media/MacVolumePlugin.swift:112-120`). Keep the listener blocks and call `AudioObjectRemovePropertyListenerBlock`. Effort S.
- **`PhoneNowPlaying` caches art under the key `now-playing-<device>` plus the byte count** (`Pairfoil/Features/Media/PhoneNowPlaying.swift:91`). A new cover with the same byte size shows the old art. Use the default content-hash key, or the art URL. Effort S.
- **A message with no `date` gets `Date()` on each parse** (`SMSMessage.swift:119`). Its thread jumps to the top on every resync. Use `distantPast`, or drop the message. A missing `thread_id` becomes 0, which merges unrelated messages. Effort S.
- **"Load Earlier Messages" is always shown** and has no loading or end state (`ConversationView.swift:182`). Repeated taps send the same request. Track the in-flight request and "no more" (the reply added nothing older). KDE smsapp loads on scroll-to-top. Effort S.
- **`SMSReadStateStore.save()` JSON-encodes every watermark** and writes defaults under the lock on main, for every `markThreadRead` (`Pairfoil/Features/Messages/SMSReadStateStore.swift:109-116`). Debounce the write. Effort S.
- **`recentUnreadThreads` and `unreadCount(in:)` scan every message of every thread** on each menu-bar render (`Pairfoil/ViewModels/DeviceViewModel.swift:291-299`). Cache per-thread unread counts when `smsThreads` or `readWatermarks` change. Effort S.
- **`MenuBarView` reads the pasteboard whenever any window becomes key** (`Pairfoil/Views/MenuBarView.swift:112-119`). On recent macOS versions, programmatic pasteboard reads can trigger the pasteboard privacy alert. Read only when the popover opens, or use the pasteboard `detect…` APIs for the "is there text" check. Confidence Low-Medium.
- **The caller-photo temp file leaks when `UNNotificationAttachment` creation or add fails** (`TelephonyPlugin.swift:145-149`). Effort S.
- **`ContactsPlugin` refetch:** a vCard that never arrived is only refetched after an app restart, because `loadFromDisk` is skipped once `working[deviceId]` exists (`ContactsPlugin.swift:105-107,132`). Compare against the files that exist in `reconcile`. Effort S.

---

## Behaviour gaps vs KDE

| Area | KDE | Pairfoil | Note |
|---|---|---|---|
| SMS paging | `rangeStartTimestamp` = oldest loaded, `numberToRequest` = max(loaded, 50) (`plugins/sms/conversationsdbusinterface.cpp:175-187`) | Same (`SMSPlugin.swift:177-192`) | Good. |
| Send with attachments / MMS | `attachments[{fileName, base64EncodedFile, mimeType}]` (`plugins/sms/smsplugin.cpp:70-83`) | Not implemented | Add drag and drop or a paperclip in `MessageComposer`; cap the size (base64 inflates by about 1.33×). M. |
| Group send / new group | smsapp allows several recipients | Replying to an existing group works (all addresses are sent). `NewConversationView` takes only one recipient (`NewMessageView.swift:26,75`) | Allow several recipients. M. |
| subID | Sent when not −1 | Validated against the SIMs the phone reports now, and only when there is more than one | Good, more robust than KDE. |
| Conversation cache | Persistent cache, served first | Memory only. Every launch fetches everything again | Consider a small on-disk cache (latest message per thread plus watermarks) for an instant list. M–L. |
| Notification actions in banner | KDE adds the phone's actions to the desktop notification (`plugins/notifications/notification.cpp:136-141`) | Actions only in the in-app list | Register dynamic `UNNotificationCategory` sets per action list (cap and reuse them). M. |
| Dismiss sync | Explicit dismiss sends `cancel` | Same (the "Dismiss on Phone" action). Clearing a banner on the Mac doesn't dismiss on the phone | Optional setting: `.customDismissAction` plus handling `UNNotificationDismissActionIdentifier`. S. |
| Cancel ID prefix | Strips `org.kde.kdeconnect_tp::` on cancel (`notificationsplugin.cpp:41-43`) | Not stripped | Strip it before `removeLocally`. S. |
| silent | Updates an existing notification quietly | Same | Good (see #9 for throttling). |
| sendnotifications (Mac → phone) | Plugin exists | Not implemented, but `kdeconnect.notification` is advertised as outgoing (`Core/Models/DeviceInfo.swift:118`) | Stop advertising it, or implement Pairfoil's own events. S. |
| clipboard.connect on connect | Desktop sends its clip plus timestamp on connect | Received only, never sent | Send on connect when sync is on. S. |
| pausemusic | Pause or mute, resume only what it paused | Pause only (see #4, #5) | Fix #4 and #5. Optionally offer "mute instead". |
| mpris | Per-player state, album art via payload | Same, with art-URL staleness checks | Good. |

---

## What's good and should be kept
- **SMS pipeline:** parsing and disk checks run on `parseQueue`, and bursts are coalesced for 300 ms (`SMSPlugin.swift:258-323`). Merging is O(n), with a key index and a single sort (`:336-367`). Messages are deduplicated by `(_id, ms)`, which matches KDE's key.
- **SIM choice:** the SIM is validated against the phone's current connectivity report, which avoids messages the phone silently drops (`SMSPlugin.swift:215-229`).
- **Read state:** a monotonic per-thread watermark, persisted and covering same-millisecond ties (`SMSReadStateStore.swift`). It is a clean answer to Android not allowing "mark read" from KDE.
- **App model:** a 50 ms throttle with `latest: true`, assignment only on change, and re-sorting only on revision change (`PairfoilAppModel.swift:122-141, 306-374`). `@ObservationIgnored` closures. View-model instances are cached, so view state survives refreshes.
- **Images:** `ImageCache` downsamples with ImageIO to the drawn size. Notification images are validated (PNG only, at most 1 MB), normalised to 128 px off the main thread, and persisted by hash with pruning. `NotificationImageTracker` tokens stop late payloads from re-alerting or bringing back dismissed items.
- **Notifications:**
  - banner reconciliation after a resync (`removeDeliveredBanners`);
  - a "Reply Not Sent" notice when the phone is gone;
  - Android 15 redacted-content handling;
  - OTP extraction that skips amounts, years and card references, with regexes compiled once.
- **Contacts:** incremental sync by UID and timestamp, a 0700 directory, and filenames escaped per scalar. The number index handles a country code on only one side and short codes.
- **Attachments:** sanitised filenames, quarantine marks, and fetching on demand.
- **Media:**
  - per-player state, so the display doesn't flip between apps;
  - art is requested by URL and stale payloads are dropped;
  - the MediaRemoteAdapter lifeline wrapper stops orphaned perl processes;
  - TIFF artwork is converted to JPEG for Android;
  - this Mac is offered as one player with real volume.
- **Clipboard:** concealed, transient and 1Password types are respected. Polling runs only while needed, with timer tolerance and screen-sleep awareness. A stale `clipboard.connect` clip is ignored.

---

## Observation and update-storm verdict (ViewModels/Views)
- `DeviceViewModel` is `@Observable` with property-level tracking, and `PairfoilAppModel` pushes diffed values into it. The design is right.
- The remaining churn comes from #1 (identity changes make the diffs useless) and #7 (needless re-requests). Fix those two and the 50 ms throttle becomes a safety net rather than a necessity.
- **Large lists:** the thread list is a lazy `List`. The conversation is a `LazyVStack` whose `entries` are rebuilt in O(n) per body; that is fine for at most a few thousand messages. Paging keeps n bounded unless the user loads many pages.
- `MessagesPane.onChange(of: device.smsThreads)` does an O(threads) compare per update, which is fine. Per-row `title(for:)` and `photo(for:)` lookups only run for visible rows.
- **Main-thread image work:** decoding is small and cached, except #10 (base64 decode per render) and `PhoneNotification.imageData.didSet` → `isGlyph` (a 32×32 draw per packet, which is negligible).
