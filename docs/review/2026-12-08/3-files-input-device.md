# Review 3: Files, Input, Commands, Device

Scope: `Pairfoil/Features/Files/**`, `Features/Input/**`, `Features/Commands/**`, `Features/Device/**`, plus the shared code they lean on (`Core/Network/PayloadTransfer.swift`, `SafeFilename` in `Core/Network/SocketTLS.swift`, payload fetch in `Core/Service/PairfoilService+Connections.swift`). Compared with `Vendor/kdeconnect-kde/plugins/{share,sftp,mousepad,presenter,runcommand,remotecommands,remotekeyboard,battery,findthisdevice,lockdevice,connectivity-report}`.

Read only. Nothing was built or run, so the performance claims are from reading the code. Each one says how to measure it.

Build facts that matter below: the app is **not sandboxed** (`ENABLE_APP_SANDBOX = NO` for the app, YES for the Share extension). `SWIFT_APPROACHABLE_CONCURRENCY = YES` and default isolation is MainActor.

---

## 1. Ranked findings

Severity: High = data loss, security, or a common feature broken. Medium = real bug in a less common path, or a cost you can measure. Low = hardening or polish.

### H1. The NFS server has no client check, and it does not validate names. A local process can write `._*` files anywhere in the user's home.
- **Where:** `Features/Files/PhoneDrive/NFS/RPCServer.swift:146-160,185-195` (credentials read and thrown away). `PhoneNFSServer.swift:658-680` (CREATE), `682-697` (MKDIR), `725-765` (RENAME), `491-512` (LOOKUP): `name` is never checked. `PhoneNFSServer.swift:315-318` `metadataURL` appends the raw path. `864-873` `stage` opens it with `O_RDWR`.
- **What:** Anything that can open a TCP connection to 127.0.0.1 can speak NFS to the drive. That includes another user on the Mac, or any sandboxed app with `network.client`. It can call MNT to get the root handle, then read, write, rename and delete the phone's files. Names are joined as they come (`joinPath(real, name)`). Take a CREATE in the volume folder with the name `../../../../../../Users/<u>/Library/X/._p`. The last path component starts with `._`, so `stage` treats it as Finder metadata. It creates and opens `metadataDirectory + "storage/emulated/0/../../…/._p"`, and the kernel resolves the `..`. WRITE then fills the file and READ reads it back. On the ADB route, `..` and `/` in names go to `mv`/`rm -rf` running as the `shell` user, which reaches more than SFTP does.
- **Why it matters:** This crosses a privilege boundary: other users, or sandboxed apps reaching the user's files and phone. The macOS kernel client never sends `/` or `..` in CREATE, so rejecting them costs nothing.
- **Fix:**
  - (a) In every procedure that takes a name, reject the empty string, `.`, `..`, anything containing `/` or `\0`, and anything over 255 bytes. `nfs3` has `NFS3ERR_INVAL` and `ACCES` for this.
  - (b) In `metadataURL`, call `standardizedFileURL` and check that the result still has `metadataDirectory` as a prefix.
  - (c) Check the AUTH_SYS credential: flavor 1, and uid equal to `getuid()`. Also require a source port below 1024, since `mount_nfs` uses `resvport` by default. Both can be spoofed: macOS has let unprivileged processes bind low ports since 10.14. So this only stops casual misuse.
  - (d) Make the export path secret: `/<name>-<random 128-bit>`, passed only to `mount_nfs`. MNT for any other path fails.
  - A full fix means no TCP surface at all (FSKit; see section 2).
- **Effort:** S for (a), (b) and (d). M for real peer authentication. **Confidence:** High that the server is unauthenticated and names are unchecked. Medium on how far the `._` traversal reaches; it is worth a 10-line proof-of-concept test.

### H2. Big copies to the phone can fail in Finder while the upload is still running. On failure or quit, the phone keeps a truncated file.
- **Where:** `PhoneNFSServer.swift:638-656` (WRITE stages locally and answers UNSTABLE). `845-850` COMMIT calls `flush`, which waits for the whole upload at `904-945`. Mount options are at `PhoneMount.swift:74-80`: `soft,timeo=100,retrans=5`, which the comment describes as giving up after about 50 s. `SFTPClient.swift:366-372` opens the destination with `TRUNCATE`. `PhoneFilesController.swift:97-101` force-unmounts at quit without flushing.
- **What:** A Finder copy writes the whole file into a temp file on the Mac. Nothing goes to the phone until COMMIT, or until 4 s pass with no writes. COMMIT then waits for the entire SFTP upload. A soft mount gives up on an RPC after its retries, so a file that takes longer than about a minute to upload (roughly 1 GB or more at 20 MB/s) returns ETIMEDOUT or EIO to Finder. The upload carries on behind it.
- **Three more problems on the same path:**
  - Staging needs a second full copy on the Mac's disk.
  - The upload truncates the existing phone file first. If the upload fails, or Pairfoil quits (`unmountNow` drops staged data), the user is left with a partial file on the phone.
  - Editing one byte of an existing large file (`stage(keepContents:)` at `881-885`) downloads the whole file inside a single WRITE RPC. That hits the same timeout.
- **Why it matters:** Copying a video to the phone is the main use of the drive.
- **Fix:**
  - Stream the writes. SFTP v3 supports WRITE at any offset, so open the remote file when the first WRITE arrives (a temp name, `.<name>.pairfoil-part`). Forward each NFS WRITE as SFTP WRITEs, keeping a bounded window in flight. On COMMIT, wait only for the outstanding window. On close or idle, rename over the target: SFTP v3 rename fails if the target exists, so remove it first or use `posix-rename@openssh.com` if the server offers it.
  - For partial edits, open the file without TRUNC and write in place. Drop the full download.
  - At quit, return `.terminateLater` from `applicationShouldTerminate` while uploads finish, with a progress UI or a timeout.
- **Effort:** M–L. **Confidence:** Medium. Confirm by copying a 3 GB file over Wi-Fi and over Tailscale.

### H3. A deleted or stopped staged file closes the fd that a running upload or download still uses. The fd number can be reused, so the wrong file's bytes can reach the phone.
- **Where:** `PhoneNFSServer.swift:108-111` (`Staged.deinit` closes the fd and deletes the file). The upload `Task` at `920-927` captures only `descriptor` (an `Int32`), not the `Staged` object. `stage` downloads into the raw fd at `883`. `staged.removeValue` is at `711` (REMOVE) and in `stop()` at `159-164`.
- **What:** Delete a file in Finder, or eject or disconnect, while it is uploading. The `Staged` object is freed and its fd closed while `SFTPClient.upload` is still running `pread(fd, …)`. If another file is opened meanwhile, say the next staged file or a metadata file, it can get the same fd number. The upload then sends that file's contents under the first name.
- **Fix:** Capture the `Staged` object in the upload and download tasks so it stays alive, and close the fd only when the last user lets go. Cancel the upload task in REMOVE and `stop()`.
- **Effort:** S. **Confidence:** Medium-high on the mechanism. The window is narrow.

### H4. Sending a symlink sends a silently truncated file
- **Where:** `SharePlugin.swift:173,196`, `PayloadTransfer.swift:242-243`. All three use `FileManager.attributesOfItem(atPath:)`, which does not follow symlinks.
- **What:** For a symlink, the "size" is the length of the link's target path, for example 40 bytes. The uploader reads exactly that many bytes of the real file and reports success. The phone saves a 40-byte file.
- **Fix:** Resolve first (`url.resolvingSymlinksInPath()`), or read `URLResourceValues.fileSize` from the resolved URL. In `PayloadUploader.stream`, also fail if EOF arrives before `size` bytes, or if bytes are left over after `size`.
- **Effort:** S. **Confidence:** High.

### M1. Dropped folders and packages are sent as broken files
- **Where:** `Views/Main/DeviceDetailView.swift:59-64`, `Views/MenuBarView.swift:84-88` → `SharePlugin.sendFiles` (`SharePlugin.swift:157-185`). `ShareInbox` skips folders (`ShareInbox.swift:130-134`), but drag-and-drop does not.
- **What:** A folder, or a package such as `.app`, `.pages` or `.rtfd`, gets the size of the directory entry. `FileHandle.read` fails with EISDIR, and the transfer ends with "Peer closed early". The phone may be left with an empty file of that name.
- **Fix:** Filter directories as ShareInbox does. Better, expand a folder into its files: Android keeps only file names, so say that in the UI. Or zip packages before sending. Show the same "Folders were skipped" note.
- **Effort:** S (filter), M (expand or zip). **Confidence:** High.

### M2. A download of unknown size counts a network error as success
- **Where:** `Core/Network/PayloadTransfer.swift:527-531`.
- **What:** For `payloadSize == -1`, `guard isComplete || receiveError != nil` returns `.success` on any error, including a reset or a stall after reconnect. A truncated file is saved and reported as received.
- **Fix:** Succeed only when `isComplete && receiveError == nil`. Otherwise fail with `peerClosedEarly`.
- **Effort:** S. **Confidence:** High.

### M3. Remote keyboard: emoji break, shortcuts hit the wrong key, and key-ups are missing. Inherited from upstream.
- **Where:** `Features/Input/InputSynthesizer.swift:162-193`. This is a faithful port of `plugins/mousepad/macosremoteinput.mm` (≈ lines 100-170).
- **What:**
  - (a) Text is sent one UTF-16 unit per event (`for char in key.utf16`, `stringLength: 1`). An emoji or other non-BMP character is split into two lone surrogates.
  - (b) Each character is a keyDown with no keyUp.
  - (c) `virtualKey: 0` is the A key. When the phone sends `ctrl`/`super` with `key = "c"`, apps that read key codes for shortcuts see ⌘A or ⌃A instead of ⌘C. In practice "copy" from the phone's keyboard can select all.
  - (d) Modifiers are posted as separate key events to `cghidEventTap`, while the text goes to `cgSessionEventTap`. Ordering across the two taps is not guaranteed, so a modifier can land after the character.
- **Fix:**
  - Send text per grapheme (or in runs of up to 20 UTF-16 units) with the right `stringLength`, as a down/up pair.
  - When any modifier is set and the key is a single character, map it to a virtual key code through the current layout (build a reverse table from `UCKeyTranslate` with `TISCopyCurrentKeyboardLayoutInputSource`).
  - Set `event.flags` (`.maskCommand` and so on) on the key events themselves rather than sending separate modifier presses.
  - Post everything to one tap.
- **Effort:** S–M. **Confidence:** High for (a) and (c). Medium for the impact of (d).

### M4. Remote input runs on the main actor
- **Where:** `Core/Service/PairfoilService+Connections.swift:150-160` sends every packet through `Task { @MainActor … }`. `InputSynthesizer.handlePacket` also calls `AXIsProcessTrusted()` for every packet (`InputSynthesizer.swift:78`).
- **What:** Pointer moves arrive at 60–120 Hz and wait behind SwiftUI layout and SMS syncs on the main thread. The result is jitter and lag. KDE uses a Qt event loop too, but its daemon has no heavy UI.
- **Fix:** Route `kdeconnect.mousepad.request` and `presenter` to a dedicated serial queue at `.userInteractive` before the MainActor hop. Cache the trust check and refresh it every few seconds, or on `NSWorkspace` activation.
- **Effort:** M (dispatch plumbing). **Confidence:** Medium. Measure the time from packet to `CGEvent.post` with signposts while the Messages pane is loading.

### M5. ADB transport: duplicate full-file streams, leaked streams and temp files, and 2 processes per operation
- **Where:** `Features/Files/PhoneDrive/ADBTransport.swift:239-265`, `103-115`, `304`.
- **What:**
  - (a) `stream(for:)` awaits `info(path)` before inserting into `streams`. Because of actor reentrancy, the NFS server's 4 parallel chunk fetches for one file each start their own `adb exec-out cat` of the whole file.
  - (b) An evicted stream is deleted from disk, but its `cat` keeps running to the end, possibly gigabytes, into an unlinked file.
  - (c) `close()` does nothing, so temp copies under `$TMPDIR/PairfoilADBReads` stay until reboot.
  - (d) `ensureConnected()` runs `adb get-state` before every command, so each `stat` or `ls` costs two process spawns, roughly 20–50 ms each.
- **Fix:** Keep `streams[path]` as an in-flight `Task`, set before the first `await`. Keep the `Process` and `terminate()` it on evict, invalidate and close. Remove the cache directory in `close()`. Trust `isConnected` for a few seconds, or detect `device offline` from the command's own stderr, which `shell()` already does.
- **Effort:** S–M. **Confidence:** High for (a)–(c).

### M6. `PhoneFilesRouter.run` hops to the main actor on every ADB operation
- **Where:** `PhoneFilesController.swift:308-325`.
- **What:** `await report(nil)` runs `MainActor.run` after every successful ADB call, so each 128 KB NFS read waits on the main thread. During `unmountNow()` at quit (`PhoneFilesController.swift:97-101`, a synchronous `unmount` on the main thread), the kernel may flush through the server, which then waits on the blocked main actor until the NFS timeout.
- **Fix:** Track the last reported value inside the actor. Report only on change, with a fire-and-forget `Task { @MainActor … }`.
- **Effort:** S. **Confidence:** High on the hop. Medium on the quit stall.

### M7. NFS: every LOOKUP rescans the disk, does a linear search, and READDIR re-sorts on every page
- **Where:** `PhoneNFSServer.swift:273-292` `listing()` calls `merged()` (`340-348`), which calls `loadSavedMetadata()` (`320-337`). That is a `contentsOfDirectory` scan on disk for every LOOKUP, REMOVE, RENAME, CREATE, READDIR and RMDIR. `lookup` at `491-512` uses `first(where:)`. `readdir` at `767-809` sorts with `localizedStandardCompare` on every page.
- **What:** Opening a folder of 5,000 photos means about 5,000 LOOKUPs and GETATTRs plus dozens of READDIRPLUS pages. That is O(n²) comparisons, about 5,000 directory scans, and many large localized sorts. READDIR cookies are indexes into a list that a background refresh can reorder between pages (`listingFresh = 5 s`), which can skip or repeat entries.
- **Fix:** Cache per folder: `byName: [String: RemoteFile]` plus a pre-sorted array, rebuilt only in `store()`. Load the saved metadata once per folder, not on every call. Use a per-listing generation number as the cookie verifier, and return `NFS3ERR_BAD_COOKIE` when it changes.
- **Effort:** S–M. **Confidence:** High that the work happens. Medium on how much it costs. Use Instruments Time Profiler while browsing DCIM.

### M8. Quadratic buffer handling in the SSH and SFTP read paths, and a Task per SFTP request
- **Where:** `SSH/SSHSocket.swift:108-127`: up to 1 MB is received, then `buffer.removeFirst(count)` runs for each SSH packet. `SSH/SFTPClient.swift:171-178`: `takeFrame` calls `removeFirst` again. `SFTPClient.swift:203-212`: a new `Task` per request just to write.
- **What:** `Data.removeFirst(n)` moves the rest of the buffer. A 1 MB receive split into about 32 SSH packets copies roughly 16 MB to consume 1 MB, and SFTP framing adds the same again. At 30–60 MB/s that is visible CPU.
- **Fix:** Keep a read offset into the buffer and compact it only when the offset passes half its size. Or use a deque of `Data` chunks. In `request`, store the continuation and then `await connection.write` inline, since the actor already serializes it. That saves a Task allocation and an actor hop per 32 KB.
- **Effort:** S. **Confidence:** Medium. Profile a 1 GB read.

### M9. SFTPTransport retries operations that are not safe to repeat, retries after cancellation, and races on open handles
- **Where:** `PhoneDrive/PhoneFileTransport.swift:100-113`, `149-164`.
- **What:**
  - `perform` reconnects and repeats the operation on any error that is not an `SFTPError`. That includes `CancellationError`, and operations like rename, upload and `removeRecursively`, which may already have taken effect.
  - In `read`, two concurrent first reads of one path each open a handle; one leaks on the phone.
  - Evicting the 12th handle closes it while another in-flight read of that path may still be using it. That read fails, and Finder shows an I/O error.
- **Fix:** Rethrow `CancellationError`. Retry only list, stat and read. Store an in-flight open `Task` per path. Count users per handle, or don't evict a handle that has reads in flight.
- **Effort:** S. **Confidence:** High.

### M10. SFTP upload correctness is not checked
- **Where:** `PhoneFileTransport.swift:172-177` (no size check; the ADB transport does one at `ADBTransport.swift:280-281`). `SFTPClient.swift:375-406` keeps 64 out-of-order WRITEs in flight.
- **What:** KDE desktop mounts with `sshfs -s` (`plugins/sftp/mounter.cpp:97`). Its comment says the flag "fixes a bug where file chunks are sent out of order and get corrupted". Pairfoil's pipelined writes are standard SFTP and should be fine with modern Apache MINA, but nothing would catch corruption.
- **Fix:** After upload, compare `info(path).size` with `size`. Add an opt-in live test that uploads 50 MB of random data, reads it back and compares the hash, across a few Android and KDE Connect versions (`PairfoilTests/SFTPLiveTests.swift` already exists).
- **Effort:** S. **Confidence:** Low-medium that corruption happens. High that the check is missing.

### M11. Share payload throughput: one 64 KiB chunk at a time, with semaphore-blocked threads
- **Where:** `PayloadTransfer.swift:37` (`chunkSize = 64 KiB`), `319-343` (send one chunk, wait for `.contentProcessed`, read the next), `498-526` (the receive loop works the same way). `SharePlugin.swift:259-304` also blocks a thread on a semaphore with no deadline (`.distantFuture`), though the uploader does time out.
- **What:** Fine on fast Wi-Fi. Over Tailscale or relays, each 64 KB pays a thread hop plus a semaphore wake. Every transfer also holds 1–2 GCD threads blocked.
- **Fix:** Use 512 KiB–1 MiB chunks and keep 2–4 sends queued on the `NWConnection` (it buffers), with a small bounded counter. Or use `DispatchIO` and `NWConnection` callbacks without semaphores.
- **Effort:** S (chunk size and window), M (async rewrite). **Confidence:** Medium. Compare a 2 GB transfer before and after.

### M12. Received file names: truncation counts characters, not bytes; bidi overrides are kept; and two same-name files can lose one
- **Where:**
  - `Core/Network/SocketTLS.swift:174-178`: `prefix(150)` counts Characters. 150 CJK characters is 450 bytes and 150 emoji is about 600, so APFS's 255-byte limit is exceeded and `moveItem` fails.
  - `SocketTLS.swift:166`: U+202E and similar bidi controls are not removed, so a name like `invoice<RLO>fdp.app` displays as `invoice.ppa.pdf`. Quarantine (`UpdateInstaller.swift:209`) limits the damage.
  - `SharePlugin.swift:126-131` + `PairfoilService+Connections.swift:207-209`: `uniqueURL` checks, then `moveItem` happens later (TOCTOU). Two files with the same name arriving at once pick the same target, so the second move fails. The service then deletes the temp payload, and that file is lost.
- **Fix:**
  - Truncate by UTF-8 byte count on grapheme boundaries.
  - Strip `\u{202A}-\u{202E}` and `\u{2066}-\u{2069}`.
  - Loop on `moveItem`, catching `NSFileWriteFileExistsError` and trying the next " (n)" name. Or use `renamex_np(..., RENAME_EXCL)`.
- **Effort:** S. **Confidence:** High.

### M13. Share is missing several KDE behaviours
- **Where:** `SharePlugin.swift:118-154`. Compare `plugins/share/shareplugin.cpp:122-139,237-251`.
- **What:**
  - Pairfoil ignores `creationTime` and `lastModified`, so received photos get today's date.
  - It ignores `open`.
  - KDE accepts any packet with `filename` (`np.hasPayload() || np.has("filename")`). Pairfoil requires `payloadTransferInfo`, so an empty file announced without a port is dropped silently.
  - `speedBytesPerSec` (`TransferItem.swift:31`) is never set, so there is no speed or ETA.
- **Fix:** Set the file dates with `setAttributes([.modificationDate, .creationDate])`. Honour `open` for quarantined files, or show an "Open" action. Handle the no-payload case by creating an empty file. Compute speed in the progress callback.
- **Effort:** S. **Confidence:** High.

### M14. ShareInbox lets any process make Pairfoil send a file (confused deputy)
- **Where:** `Features/Files/ShareInbox.swift:58-72,128-136`.
- **What:** The hand-off is a named pasteboard plus a distributed notification. Any local process, sandboxed or not, can write `kind=file, path=~/.ssh/id_ed25519` and post the notification. Pairfoil is not sandboxed, so it reads the file and sends it to the connected phone. A sandboxed app can therefore get files it cannot read itself copied to the user's phone.
- **Fix:** Have the extension pass security-scoped bookmark data instead of paths. A sandboxed caller can only create a bookmark for files it can access. Then resolve it with `.withSecurityScope`. Or stage through an App Group container and accept only files inside it.
- **Effort:** M. **Confidence:** High on the mechanism. The impact is limited because the data only goes to the user's own paired device.

### L1. Runcommand output handling and config spread
- **Where:** `Features/Commands/RunCommandPlugin.swift:260-279`, `108-138`, `296-303`, `247-256`.
- **What:**
  - (a) Each `availableData` chunk is decoded alone. A chunk that splits a multi-byte UTF-8 character is dropped entirely, and a line split across chunks becomes two lines.
  - (b) There is no rate or size limit. `yes` or a verbose build floods the phone with packets and the main thread with `appendLog`. KDE sends 5 lines per packet.
  - (c) Adding, editing or deleting a command sends the new list only to the device shown in the UI. Commands are global, so other connected phones keep a stale list.
  - (d) `stop` sends SIGTERM to `/bin/sh` only. Its children (`sh -c 'sleep 999; …'`) keep running.
  - (e) Commands run with the GUI app's minimal PATH, so Homebrew tools are not found.
  - (f) KDE keeps commands per device; Pairfoil shares one list across all paired phones. Any paired phone can run every command.
- **Fix:**
  - Keep a byte buffer per pipe, split on `\n`, and flush in batches of 5 lines or every 100 ms.
  - Cap the total forwarded output at about 64 KB per run.
  - Send the config to `connections.values`.
  - Start the process in its own process group (`posix_spawnattr_setpgroup`) and `kill(-pgid, SIGTERM)`.
  - Optionally run through `$SHELL -lc`.
  - Consider letting the user limit each command to certain devices.
- **Effort:** S each. **Confidence:** High.
- **Good, keep:** Shortcuts run as `/usr/bin/shortcuts run <name>` with no shell, so a shortcut name cannot inject commands. The phone can only pick a key, never the command text. Sharing Shortcuts is off by default. `canAddCommand=false`.

### L2. Presenter overlay is rebuilt on every packet and uses the wrong screen
- **Where:** `Features/Input/PresenterOverlay.swift:22-34,46-70`, `PresenterPlugin.swift:52`.
- **What:**
  - Every packet replaces the `NSHostingView` root view and creates a new `Timer`.
  - After 0.5 s idle the window is destroyed and rebuilt on the next gesture. KDE hides it the same way, but reuses its view while active.
  - `NSScreen.main` is the screen with the key window, not the one showing the presentation. With Keynote on a projector and Pairfoil's window on the laptop, the dot appears on the laptop.
  - The window frame never follows screen changes.
- **Fix:** Keep one window. Drive the dot from an `@Observable` position, or move a `CALayer` directly. Use the screen under the mouse cursor, or the screen of the frontmost app's main window, and make it a setting. Hide with `orderOut` without freeing the window.
- **Effort:** S. **Confidence:** High.

### L3. NFS write path overheads
- **Where:** `PhoneNFSServer.swift:890-902`, `980-1008`.
- **What:**
  - `touch()` starts a `Task` that sleeps 4 s on every WRITE. A 4 GB copy at 256 KB per WRITE leaves about 16,000 sleeping tasks.
  - `ChunkCache.remove(path:)` scans every key with string concatenation on every WRITE, and `put` finds the LRU victim with `min` (O(n)).
  - The header comments say 512 KB chunks; `chunkSize` is 128 KB (`:9`, `:44`, `:548`).
- **Fix:** Use one debounce task per `Staged` that is reset, not stacked. Key the cache as `[path: [index: entry]]` with an LRU list. Fix the comments.
- **Effort:** S. **Confidence:** High.

### L4. `fsstat` reports 1 TB free
- **Where:** `PhoneNFSServer.swift:811-820`.
- **What:** Finder starts copies that the phone cannot hold. Because of H2, the error appears only at the end, after the whole file has been staged.
- **Fix:** Use `statvfs@openssh.com` if the server lists it in its extensions; Apache MINA supports it. Over ADB, use `df`. Cache the answer for about 30 s.
- **Effort:** M. **Confidence:** Medium on server support.

### L5. Mount lifecycle races and a leaked session
- **Where:** `PhoneFilesController.swift:200-220,254-269`.
- **What:**
  - A `mount()` that finishes after the phone disconnected, or after the user turned Files off, is stored anyway. It stays mounted until the next sync.
  - On unpair, `routers.removeValue` drops the router without `close()`, so the SSH socket stays open. `unmount()` then finds no router to close.
  - The pinned SFTP host key is removed only on unpair. A reinstalled KDE Connect app gets `hostKeyMismatch` with no reset button.
- **Fix:** Re-check `wanted` after `await mount.mount()`. Close the router before removing it. Add a "Forget this phone's file server key" action.
- **Effort:** S. **Confidence:** High.

### L6. Device plugins
- **MacRinger:** `MacRinger.swift:38-43,63-66` saves volume and mute, then restores them to whatever device is the default when ringing stops. If headphones were plugged in meanwhile, the wrong device is changed. Fix: keep the `AudioDeviceID` that was saved. S, High.
- **Battery:** the phone's `thresholdEvent` (low battery) is parsed and stored (`BatteryPlugin.swift:78`) but never used. KDE desktop shows a "battery low" notification. Values above 100 are not clamped on the live path, only when reloaded from storage. S, High.
- **LockDevice:** only `kdeconnect.lock` is handled. KDE's lockdevice plugin also takes `lock.request` from the phone ("lock this computer") and reports `isLocked`. `AwayLock` already has a working `SACLockScreenImmediate` path, so most of the work exists. S–M.
- **AwayLock:** fine as a convenience. Say in Settings that it is based on presence on the local network, not a security boundary. Note that `Task.sleep(for:)` runs on the continuous clock, so after the Mac wakes the timer fires right away. That is harmless, because wake usually needs a password anyway.

### L7. Feature gaps against the KDE plugins (not bugs)
- `remotekeyboard`, Mac → phone typing: not implemented. The phone's mousepad `keyboardstate` is sent, but no outgoing `mousepad.request` capability (`Core/Models/DeviceInfo.swift:116-156`).
- `remotecommands`, running the phone's commands from the Mac: not implemented.
- `runcommand` `setup` (the phone's "add command" button): ignored. It is declared off via `canAddCommand=false`, which is fine.
- `share.request.update` is subscribed but its content is ignored. Fine for now. A phone batch could use it to show "file 3 of 10".

---

## 2. Is a loopback NFS server the right way to show the phone in Finder?

**Short answer: yes for now. It is the most practical choice for a macOS 15 deployment target, and it is the approach FUSE-T and `rclone nfsmount` use. Keep it, fix H1–H3 and M7, and plan an FSKit backend for later.**

| Option | Streaming / partial reads | Install friction | Robustness | Effort | Notes |
|---|---|---|---|---|---|
| **Loopback NFSv3 (current)** | Yes (READ at any offset; Pairfoil's read-ahead is good) | None. `mount_nfs` needs no admin | Kernel soft-mount timeouts and "server not responding" dialogs; local TCP attack surface (H1) | Done | Same design as FUSE-T. Write semantics are the weak spot (H2). |
| **File Provider (`NSFileProviderReplicatedExtension`)** | Mostly whole-file: a file is materialized before open. Partial-content fetching exists in newer SDKs; check whether the target OS has it | None. Shows under Locations; sandboxed extension | Very good: no kernel hangs, Finder shows progress, files can be evicted, works offline | L: enumerators plus change tracking. The phone has no change feed, so you must poll. The extension needs XPC to the app for SFTP credentials. Items live under `~/Library/CloudStorage` | Good for "sync a few folders". Poor for "browse a 200 GB phone and play videos". |
| **FSKit (macOS 15.4+)** | Yes (a real VFS) | The user must enable the extension in System Settings › File System Extensions | Good, and no TCP surface | M–L | The first FSKit releases targeted block-device file systems. Check whether the current SDK's URL or path resources support a network-backed volume before committing. Needs a newer minimum OS than 15.0. |
| **macFUSE + sshfs (what KDE does on Linux)** | Yes | High: a kext needs reduced security on Apple Silicon, plus a third-party install | sshfs is mature | S | Not acceptable for a consumer app. macFUSE's FSKit backend has the same OS limits as FSKit. |

Recommendation:
1. Keep NFS. Fix name validation and auth (H1), write-through uploads with atomic rename (H2), and fd lifetime (H3).
2. Hide the transport behind a protocol. `PhoneFileTransport` already serves as the backend interface; the NFS layer is the "frontend". Then an FSKit frontend can be added later and reuse `SFTPTransport`, `ADBTransport`, the chunk cache and the read-ahead logic as they are.
3. Don't adopt File Provider unless "offline copies of DCIM" becomes a product goal.

---

## 3. What is good and should be kept

- **Untrusted input handling:** `SafeFilename.sanitize`/`uniqueURL` and their tests (`PairfoilTests.swift:267-280`). Quarantine on received files. The `http/https/mailto` allow-list for received URLs, which matches KDE. Pairfoil also refuses other schemes without opening them.
- **Payload TLS:** Network.framework TLS, pinned to the paired fingerprint on both sides (`PayloadTransfer.swift:96-125`), with a clear `certificateMismatch` error. One receiver per offer, a 30 s accept timeout, and a stall timeout.
- **Multi-file sends:** batch announcement (`numberOfFiles`/`totalPayloadSize`), which fixed Android keeping only the last file, plus a re-announce when the phone switches networks mid-send. Thoughtful.
- **Own SSH stack:** curve25519, AES-GCM only, strict-kex (Terrapin), and host-key signature checking. The host key is pinned on first use, which is stronger than KDE desktop's `StrictHostKeyChecking=no` (`mounter.cpp:100`). Writes are serialized across channel packets. `connectionDropTime = 8` avoids Finder's "Disconnect All" dialog.
- **SFTP client:** pipelined reads and writes (64 × 32 KB), `pread`/`pwrite` at offsets, and short-read handling.
- **NFS server:**
  - Adaptive read-ahead that does nothing for one-off reads (previews) and grows for sequential reads.
  - A fetch limiter that lets urgent reads skip ahead of prefetch.
  - Listing reuse plus stale-while-revalidate.
  - Stable file IDs across mounts, so thumbnails stay cached.
  - Finder metadata kept on the Mac, so the phone is not littered with `._` files.
  - Soft mount.
  - The lifeline watcher process that unmounts after a crash. Clever and cheap.
  - A local-only Bonjour name for a readable server name.
  - `cleanUpStaleMounts` respects another running Pairfoil instance.
- **ADB:** single-quote escaping is correct. `stat -c` output parses with `maxSplits` so a `|` in a name is safe.
- **Input:** a momentum scroller with proper scroll and momentum phases. Apps glide naturally, which is better than upstream's single wheel event. Pointer moves are posted as moved/dragged events with deltas and kept on screen. Pointer tracking avoids lag from reading the position back. `wheelDelta` clamps values (no Int32 trap).
- **Device:** the battery is event-driven through `IOPSNotificationCreateRunLoopSource` (no polling) and sent only on change. The last phone battery is shown until a fresh report. Ringing restores volume and mute and has a 60 s timeout. AwayLock's "Mac changed networks" heuristic avoids false locks.

---

## 4. Tests worth adding

There are no unit tests today for XDR or RPC, the NFS procedures, `ChunkCache`, SFTP framing, `PayloadDownloader` edge cases, or `InputSynthesizer` text mapping. Cheap, high-value tests:
1. NFS: build CREATE, LOOKUP and RENAME requests with `..`, `/`, empty and over-255-byte names and check they are rejected (guards H1). Check that the READDIR cookie stays stable after a listing refresh.
2. `XDRReader`/`RPCServer`: fragmented records, oversized lengths, and wrong credentials.
3. `SFTPClient.takeFrame` and `SSHSocket.fill` with frames split at every byte boundary (guards M8 refactors).
4. `PayloadDownloader` with size -1 plus a mid-stream reset must fail (M2). Uploading a symlink must send the target's full size (H4).
5. `SafeFilename`: 200 CJK characters and 100 emoji must fit in 255 bytes. RLO must be stripped (M12).
6. `InputSynthesizer`: split the text-to-events mapping into a pure function and test emoji, combining marks, and ctrl+c mapping to the 'c' keycode with the Command or Control flag (M3).
7. Live SFTP (already gated): a 50 MB random upload must read back with a matching hash (M10).
