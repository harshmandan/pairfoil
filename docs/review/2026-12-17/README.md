# Review of main, 17 December 2026

Commit a6c5574. Seven reviewers read the code: six by area, one for duplicates
across the whole app. Nothing was built or run in the app, and nothing was
tested with a phone.

**[C]** = the main claim was checked a second time against the code.
**[R]** = one reviewer's reading only; confirm before fixing.

## Outcome

Fixed the same day, with `perf/faster-transfers` merged and its own bug fixed (a received file
could be deleted before its background move). Tested by unit tests and screen captures, not with a
phone. Left as they are:

- The drive's fetch queue stays apart from `RequestGate`: they order requests differently.
- The classic menu shows a pause and ends it, but has no item to start one. Owner's decision.
- RCS: the same words again, after a dismissal made while the Mac was disconnected, are still taken
  for a resend.

To try with a phone: eject right after a large copy (SFTP and ADB), pairing while Add Phone is open,
switching Wi-Fi to Tailscale during a send, the clipboard after time apart.

Paths are under `Pairfoil/`. Line numbers are for a6c5574.

## Fix first: lost files, freezes, wrong recipient

1. **[C] Cancelling a file being sent freezes the app.** `Plugins/Share/SharePlugin.swift:571`.
   `cancelTransfer` calls `uploader.cancel()` while holding `lock`; its completion takes the
   same `NSLock`. Also reached by unpairing mid-send. A small program with the same pattern
   deadlocks. Fix: take the uploader out under the lock, cancel after (as `cancelUploader`
   does), and map `PayloadError.cancelled` to `.cancelled` at :482. Add a test.
2. **[C] Ejecting the drive soon after a copy loses the file.** `Plugins/Sftp/PhoneDrive/NFS/PhoneNFSServer.swift:284`,
   `PhoneFilesController.swift:175,390`. `stop()` cancels uploads and deletes the staged copy,
   with no notice. Only quitting waits. Fix: a time-limited `finishUploads()` on unmount and
   eject, then report what didn't finish.
3. **[C] Renaming onto a non-empty folder erases that folder on the phone.** `PhoneNFSServer.swift:1017`,
   `PhoneFileTransport.swift:349`, `ADBTransport.swift:425`. Should fail with `notEmpty`. Whether
   macOS blocks this first is not checked. For files, the target is deleted before the move.
4. **[C] A failed read is treated as an empty file.** `PhoneNFSServer.swift:1205`. `try? await info(path)`
   in `stage()`: an in-place edit during a short drop can upload zeros plus the edit. Fix: accept
   only "no such file"; share one staging task per path; take the size from `fstat`.
5. **[C] A file changed on the phone reads back as the old version.** `PhoneNFSServer.swift:475,800`.
   Cached chunks are dropped only on changes made from the Mac. Fix: drop them, and the open
   handle, when size or date changes in `store`/`info`.
6. **[C] A text to A and B can go to the group A, B and C.** `Plugins/Sms/SMSConversation.swift:47`.
   `isWith` allows one extra address and callers take the first match. Fix: one shared lookup
   that prefers an exact match.
7. **[C] Page state carries over between two connected phones.** `UI/MainWindow/MainWindowView.swift:166`.
   No `.id(device.id)` on `DeviceDetailView`. Photos may never load for the second phone; a draft
   for one can show, and be sent, under the other when the thread IDs match or both have a new
   message open. Fix: add the `.id`.

## Other bugs, medium

### Connection and pairing
- **[C]** Pairing is lost if the connection is swapped midway. `Core/Daemon/PairfoilService+Connections.swift:104`,
  `Core/Backends/Lan/DeviceConnection.swift:497`. The new connection starts as not paired. Add Phone
  repeats a thorough announcement while open (`UI/Components/PairingViews.swift:65`). Carry the state
  over when the certificate matches, and don't announce while pairing.
- **[C]** Redial prefers the last address seen over UDP to the one last connected.
  `PairfoilService+Discovery.swift:286,317`.
- **[R]** An unverified connection claiming a paired phone's ID counts as connected, so Pairfoil stops
  looking for the real one. `PairfoilService+Discovery.swift:14`.
- **[C]** The phone's last IP address stays stored after unpairing. `UDPDiscoveryService.swift:48,281`.

### Says "sent" when nothing was
- **[C]** Shortcuts (SMS, ring, text, file, clipboard) and the Services menu report success when the
  plugin is off for that phone. `App/Intents/PhoneIntents.swift:28,150-264`, `App/ServicesProvider.swift:88`.
  File drops in the window do nothing with Share off (`DeviceDetailView.swift:83`); **[R]** so do drops on both menus
  and the icon. Fix: service actions return a refusal that every caller shows.

### Updater
- **[C]** Cancel during "Verifying…" still installs. `App/Updates/UpdateInstaller.swift:88`.
- **[C]** Don't Quit leaves it on "Installing…" and the relaunch helper running.
  `App/Updates/UpdateController.swift:155`.

### Clipboard, commands, input, media
- **[C]** A copy made while the phone is away is sent with an old time, so the phone can ignore it or
  overwrite it. `Plugins/Clipboard/ClipboardPlugin.swift:79,206`.
- **[C]** The echo check never expires, so sending the same text again later is dropped. Same file, :165, :265.
- **[C]** Short commands can lose their output. `Plugins/RunCommand/RunCommandPlugin.swift:312`. The same
  pattern lost all output in 41 of 300 reviewer runs.
- **[C]** The mouse button stays down if the phone drops mid-drag. `Plugins/Mousepad/InputSynthesizer.swift:152`.
- **[C]** A closed phone player can stay on screen. `Plugins/MprisRemote/MediaControlPlugin.swift:187`.
- **[R]** Phone album art may crash the app if MediaPlayer asks for it off the main thread.
  `Plugins/MprisRemote/PhoneNowPlaying.swift:97`. Fix: mark the handler `@Sendable`.
- **[R]** One phone leaving mid-send stalls every other send, up to 60 s a file. `SharePlugin.swift:344,497`.

### Messages, contacts, notifications
- **[C]** Long non-ASCII contact names are cut off: quoted-printable soft line breaks aren't joined.
  `Plugins/Contacts/ContactBook.swift:144,212`.
- **[C]** RCS: someone's reply is dropped if it matches text you just sent. `Plugins/Sms/RCSChat.swift:158`.
- **[R]** RCS: the same message twice in a row is kept once (`RCSChatStore.swift:106`), and an SMS from one
  person can delete the same words from another (:121).
- **[R]** A quick repost while a picture loads can cancel the banner and sound.
  `Plugins/Notifications/NotificationPlugin.swift:468`.
- **[R]** Sent text may reappear after New Message to someone you already text.
  `UI/Messages/MessageComposer.swift:194`. Needs a check in the app.

### Phone drive
- **[C]** After a rename, the target's cached chunks and staged copy aren't cleared. `PhoneNFSServer.swift:991`.
  **[R]** Renaming a folder leaves its children's uploads aimed at the old one. Fix: one `movePath(from:to:)`.
- **[R]** A listing already in flight is stored after a change, so deleted files can return. :462, :590.
- **[R]** With ADB chosen but unreachable, copies fail instead of falling back to SFTP. `ADBTransport.swift:391`.
- **[C]** Turning the drive off while it mounts leaves it mounted. `PhoneFilesController.swift:364`.
  **[R]** Off and on quickly deletes the new server's staging folder.
- **[C]** Two phones with the same name get the same mount folder. `PhoneMount.swift:67`.
- **[R]** Overwriting a file whose copy failed keeps failing. `PhoneNFSServer.swift:717,888`.
- **[R]** Without `posix-rename`, a failed replace can lose both versions. `PhoneFileTransport.swift:335`.

### Window and menu
- **[C]** Adding a photo folder while Photos is open doesn't list it, and an old refresh clears the new
  one's task. `Plugins/Sftp/RecentPhotos/PhotoGallery.swift:111,147`.
- **[C]** Share Files names and opens the wrong folder when the phone has its own. `UI/Files/FilesPane.swift:21`.
- **[C]** Restore Defaults misses a phone's "Show in Finder"; **[R]** the ADB address can come back.
  `UI/Settings/SettingsReset.swift:45`, `FilesSettings.swift:118`.
- **[R]** Failed video downloads show no error in the viewer. `UI/Photos/PhotoViewer.swift:307`.
- **[C]** The menu bar battery isn't tracked if its setting was turned on after launch.
  `UI/MenuBar/Glass/GlassMenuController.swift:121,216`.
- **[R]** The menu stays open over an app opened without a click (⌘Tab). :476.
- **[R]** Glass covers the menu bar when the bar auto-hides. :32.

## Performance

- **[C]** Both menus are built whichever style is chosen. `GlassMenuController.swift:197,379`. **[R]** A probe
  showed hidden panels still redraw and tick, so playing media costs work with no menu open. CPU not measured.
- **[C]** Copying many files relists the folder for each one. `PhoneNFSServer.swift:930,985,1348`. Patch the
  cached listing instead.
- **[C]** Received files saved to another volume are copied on the main thread. `SharePlugin.swift:258`.
  Fixed in 04ba37a on `perf/faster-transfers`, which isn't merged.
- **[C]** Photo thumbnails are read from disk in the view body. `UI/Photos/PhotoViews.swift:22,104`.
- **[R]** RCS merging redoes contact lookups per chat and per thread on the main thread. `RCSThreads.swift:91`.
- **[R]** Contact search sorts the whole address book per keystroke. `ContactBook.swift:57`.
- **[R]** Opening a photo makes a TIFF on the main actor (`RecentPhotos.swift:293`); a `CIContext` is made per
  rotated thumbnail (`PhotoThumbnailer.swift:168`).
- **[R]** `tailscale` runs with its setting off. `PairfoilService+Discovery.swift:124,360`.
- **[R]** Volume listeners keep working with no phone connected. `MacVolumePlugin.swift:125`.
- **[R]** The viewer may keep every photo seen in memory. `PhotoViewer.swift:278`.

## Duplicates and logic to centralise (best value first)

1. **Classic and Glass menus, about 250-300 lines.** Tabs, shown and drop device, tints, clipboard, phone
   search, section filtering, hide, reply, clear, quick actions, hover pills. `MenuBarView.swift:47-368`,
   `GlassMenuView.swift:212-690`, `PopoverActivity.swift:38-220`, `PopoverDevice.swift:188-257`,
   `GlassMenuCards.swift:473-537`. One `@Observable` menu model; keep the rows and cards separate.
   Needs catalogue captures of both menus.
2. **"Can this phone do this now?"** One check that returns a refusal. Fixes the false "sent" bugs.
3. **Received-files folder.** One side-effect-free `DownloadFolder.destination(for:)` for saving, the Share
   Files page and Photos.
4. **Per-phone settings keys.** Each owner declares its keys; `SettingsReset` uses them; a test checks none is missed.
5. **Image shrinking, about 60 lines.** The ImageIO block is in at least seven files. One `ImageScaler` in `Core/Utils`.
6. **Running tools, about 60 lines.** Seven copies, only one with a timeout. One `Subprocess.run`.
7. **Staged outgoing files.** Three places, no common cleanup. **[C]** "Shortcut Sends" copies are never swept.
8. **Links.** Shortcuts opens a lone link on the phone; Services sends it as text. One `share(text:to:)`.
9. **Low battery.** **[C]** `<= 20` in the ring, `< 20` in the status line. **[C]** The ring always says Wi-Fi, even on Tailscale.
10. **Smaller:** banner posting, notification key parsing (3 copies), bind-retry timer (2), share hand-off
    names (2), phone-picker alert (2), screen lock (2), folder panels (2), SIM list (2), photo availability (5).

## Unused code

**[C]** No references in the app, tests, extensions or Shared: `GlassGroup`, `glassProminentButton`, `PairRequestPanel`,
`GlassCountBadge`, `GlassTitleRow`, `HaloMaskImage`, `PopoverHoverButton`, `PopoverCopyCodeButton`,
`PhoneHeader`, the `MenuBarLabel` view (keep the image cache in its file), `shownPhotos`,
`MacRinger.isPreviewing`, `SettingsReset.hasDefaults`.

**[R]** Also: the non-compact `GlassQuickActions` path, the `HaloBackdrop` view body, `MoreButtonStyle`'s two
equal branches, `TransfersCard.limit`, the Mute and Dismiss banner actions, `connectingDeviceIds`.

## Low

- **[C]** A malformed JPEG can crash the thumbnailer: `length > 0` should be `>= 2`. `PhotoThumbnailer.swift:148`.
- **[C]** Ringing restores volume on whatever output is current at the end. `MacRinger.swift:39`.
- **[C]** An observer for desktop changes is on the wrong centre and never fires. `GlassMenuController.swift:466`.
- **[C]** Control-click in Phone Pointer may also send a tap. `PhonePointerPanel.swift:93,120`.
- **[C]** Notification IDs are logged. `NotificationPlugin.swift:851`.
- **[C]** "Photos Are Off" names the setting differently from Settings (title there: **[R]**). `PhotosPane.swift:28`.
- **[R]** A declined pairing says "Waiting…" for up to 30 s. `PairfoilAppModel.swift:296`.
- **[R]** A renamed phone keeps its old name offline. `DeviceConnection.swift:477`.
- **[R]** Updates don't check the minimum macOS. `UpdateInstaller.swift:189`.
- **[R]** A refused SFTP login is asked twice. `PhoneFileTransport.swift:168`.
- **[R]** Opening a photo can join a cancelled fetch and do nothing. `PhotoLibrary.swift:358`.
- **[R]** A failed RCS reply clears the text. `ConversationView.swift:60`.
- **[R]** An unfinished incoming batch never closes. `SharePlugin.swift:167`.
- **[R]** Share-menu items are lost if the phone takes over 4 s to return at launch. `ShareInbox.swift:72`.
- **[R]** The 1 s limit on banner pictures may not hold. `ReceivedFilePreview.swift:24`.
- **[R]** A hidden duplicate notification can stay hidden. `NotificationDeduper.swift:50`.
- **[R]** Arrow keys stick with two phones transferring. `PopoverActivity.swift:236`.
- **[R]** The menu reopens on the last enlarged photo. `PopoverPhotos.swift:23`.

## Looked at and sound

TLS stream and certificate pinning, payload limits, received-file names, update signature checks, NFS access
checks, SMS merge and resync, device data removal on unpair (apart from the IP address above).
