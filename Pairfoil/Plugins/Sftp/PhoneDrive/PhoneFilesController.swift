//
//  PhoneFilesController.swift
//  Pairfoil
//
//  Mounts each connected phone as a drive in Finder (see PhoneMount), serving
//  it over SFTP, or ADB when the user chose it and it's reachable.
//

import AppKit
import Foundation
import UserNotifications

enum PhoneFilesMethod: String, CaseIterable, Identifiable {
    case sftp
    case adb

    var id: String { rawValue }
    var title: String {
        switch self {
        case .sftp: String(localized: "KDE Connect (SFTP)")
        case .adb: String(localized: "ADB (wireless debugging)")
        }
    }
}

@MainActor
@Observable
final class PhoneFilesController {
    static let shared = PhoneFilesController()

    private static let enabledKey = "pairfoil_files_enabled"

    /// Mounts connected phones as drives. Off until the user turns it on:
    /// once a drive is mounted, macOS may ask whether Pairfoil can access
    /// files on a network volume, and that question should follow the
    /// user's own choice, not appear as Pairfoil starts.
    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            syncMounts()
        }
    }

    /// When ADB is chosen but can't be used, why; SFTP is used meanwhile.
    private(set) var adbProblem: [String: String] = [:]
    /// Why a phone couldn't be mounted, if it couldn't.
    private(set) var mountError: [String: String] = [:]
    /// Phones currently mounted.
    private(set) var mountedDevices = Set<String>()
    /// Phones being mounted right now.
    private(set) var mountingDevices = Set<String>()
    /// How many files are on their way to each phone's drive.
    private(set) var uploadingCount: [String: Int] = [:]
    /// Phones whose drive was ejected (in Finder or in Pairfoil). They stay
    /// unmounted until mounted again by hand or the phone reconnects.
    private(set) var ejectedDevices = Set<String>()

    enum DriveState: Equatable {
        /// Show phones in Finder is off.
        case turnedOff
        /// The phone's own Phone Files switch is off: no drive, by SFTP or ADB.
        case phoneFilesOff
        /// Phone Files is on, for photos say, but the phone's Show in Finder
        /// switch is off.
        case hiddenFromFinder
        case notConnected, mounting, mounted, ejected, failed(String)
    }

    #if DEBUG
    /// Demo data: shows a phone's drive as mounted, without mounting anything.
    func showDemoDrive(for deviceId: String) {
        connected.insert(deviceId)
        mountedDevices.insert(deviceId)
    }
    #endif

    func driveState(for deviceId: String) -> DriveState {
        if !isEnabled { return .turnedOff }
        if !isAllowed(deviceId) { return .phoneFilesOff }
        if !showsInFinder(deviceId) { return .hiddenFromFinder }
        if mountedDevices.contains(deviceId) { return .mounted }
        if mountingDevices.contains(deviceId) { return .mounting }
        if !connected.contains(deviceId) { return .notConnected }
        if ejectedDevices.contains(deviceId) { return .ejected }
        if let error = mountError[deviceId] { return .failed(error) }
        return .mounting
    }

    private var paired: [String: String] = [:]
    private var connected = Set<String>()
    /// Paired phones whose Phone Files switch is off. The drive is that
    /// plugin's, whichever way it reaches the phone, so ADB obeys it too.
    private var filesOff = Set<String>()

    /// Whether the phone's Phone Files switch lets it have a drive.
    func isAllowed(_ deviceId: String) -> Bool { !filesOff.contains(deviceId) }
    /// When each phone last disconnected. Its drive stays mounted this long, so
    /// a phone switching networks (Wi-Fi to Tailscale, say) doesn't lose it.
    private var disconnectedAt: [String: Date] = [:]
    private static let reconnectGrace: TimeInterval = 30
    private var routers: [String: PhoneFilesRouter] = [:]
    private var mounts: [String: PhoneMount] = [:] {
        didSet { updateEjectCheck() }
    }
    /// A backup for the unmount notification, which can be missed. It runs
    /// only while a drive is mounted.
    private var ejectCheck: Task<Void, Never>?
    private var started = false

    /// Drives that are out of Finder but still finishing uploads.
    private var closing: [String: PhoneMount] = [:]
    /// The names of the drives that are mounted, mounting or closing.
    private var driveNames: [String: String] = [:]
    /// Unpaired phones whose files on the Mac go once their drive has stopped.
    private var forgetting: [String: DeviceStorage] = [:]
    /// Mounts and unmounts each phone's drive, one step at a time.
    @ObservationIgnored
    private lazy var drives = DriveSteps(
        next: { [unowned self] in nextStep(for: $0) },
        perform: { [unowned self] in await perform($0, for: $1) })
    /// How long a drive that's taken away may go on sending what was copied
    /// to it. Nothing waits for it but the next mount of the same phone.
    private static let finishLimit: Duration = .seconds(180)

    private var sleepObserver: NSObjectProtocol?

    private init() {
        let saved = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool
        isEnabled = Self.isEnabledAtLaunch(saved: saved, mountedBefore: saved == nil && Self.hasMountedBefore(in: .standard))
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    for router in PhoneFilesController.shared.routers.values {
                        Task { await router.dropSession() }
                    }
                }
            }
    }

    /// Whether the drive is on at launch. The setting is saved only when
    /// it's changed, and it used to be on by default, so a missing setting
    /// means either a new install (off now) or someone who never changed
    /// the old default (still on, if a drive was ever mounted).
    nonisolated static func isEnabledAtLaunch(saved: Bool?, mountedBefore: Bool) -> Bool {
        saved ?? mountedBefore
    }

    /// Whether this Mac has had a phone drive. PhoneMount makes the Mounts
    /// folder before its first mount and never removes it; the drive's
    /// server makes Finder Metadata the first time Finder saves anything
    /// there. Neither exists until a drive has been mounted.
    nonisolated static func hasMountedBefore(in storage: DeviceStorage) -> Bool {
        [storage.mountsRoot, storage.finderMetadataRoot]
            .contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    func start() {
        guard !started else { return }
        started = true
        PhoneMount.cleanUpStaleMounts()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let files = PhoneFilesController.shared
                // One that's closing may not be out of Finder yet.
                for mount in Array(files.mounts.values) + Array(files.closing.values) { mount.unmountNow() }
            }
        }
        // Notice a drive ejected in Finder (or by anything else), so Pairfoil
        // stops its server and shows it as ejected instead of mounted. The
        // check reads the mount table, not the drive.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PhoneFilesController.shared.checkForEjectedDrives() }
        }
    }

    private func updateEjectCheck() {
        if mounts.isEmpty {
            ejectCheck?.cancel()
            ejectCheck = nil
        } else if ejectCheck == nil {
            ejectCheck = Task { [weak self] in
                while !Task.isCancelled {
                    // A backup only (the unmount notification catches most
                    // ejects), so it can be seldom.
                    try? await Task.sleep(for: .seconds(60), tolerance: .seconds(10))
                    self?.checkForEjectedDrives()
                }
            }
        }
    }

    private func checkForEjectedDrives() {
        for (deviceId, mount) in mounts where !PhoneMount.isMounted(mount.mountPoint) {
            PairfoilLog("[Files] \(mount.name) was ejected")
            mounts.removeValue(forKey: deviceId)
            mountedDevices.remove(deviceId)
            ejectedDevices.insert(deviceId)
            closing[deviceId] = mount
            drives.update(deviceId)
        }
    }

    /// Ejects the phone's drive; it stays ejected until mounted again or the phone reconnects.
    func eject(_ deviceId: String) {
        ejectedDevices.insert(deviceId)
        drives.update(deviceId)
    }

    /// Mounts the phone's drive again, e.g. after it was ejected in Finder.
    func mountAgain(_ deviceId: String) {
        ejectedDevices.remove(deviceId)
        mountError[deviceId] = nil
        drives.update(deviceId)
    }

    // MARK: - Settings per phone

    /// Moves when a phone's Show in Finder switch changes, so views reading
    /// it redraw; the switch itself is in the defaults.
    private(set) var finderRevision = 0

    /// Whether the phone gets a drive. On unless turned off, and apart from
    /// Phone Files' other uses: photos still load with it off. Kept under
    /// a key ending in the device ID, so unpairing clears it.
    func showsInFinder(_ deviceId: String) -> Bool {
        _ = finderRevision
        return UserDefaults.standard.object(forKey: "pairfoil_files_finder_\(deviceId)") as? Bool ?? true
    }

    func setShowsInFinder(_ shows: Bool, for deviceId: String) {
        UserDefaults.standard.set(shows, forKey: "pairfoil_files_finder_\(deviceId)")
        finderRevision += 1
        if shows { ejectedDevices.remove(deviceId) }
        syncMounts()
    }

    func method(for deviceId: String) -> PhoneFilesMethod {
        UserDefaults.standard.string(forKey: "pairfoil_files_method_\(deviceId)").flatMap(PhoneFilesMethod.init) ?? .sftp
    }

    func setMethod(_ method: PhoneFilesMethod, for deviceId: String) {
        UserDefaults.standard.set(method.rawValue, forKey: "pairfoil_files_method_\(deviceId)")
        reconfigure(deviceId)
    }

    func adbAddress(for deviceId: String) -> String {
        UserDefaults.standard.string(forKey: "pairfoil_files_adb_\(deviceId)") ?? ""
    }

    func setADBAddress(_ address: String, for deviceId: String) {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        UserDefaults.standard.set(trimmed, forKey: "pairfoil_files_adb_\(deviceId)")
        reconfigure(deviceId)
    }

    var isADBInstalled: Bool { ADBTransport.executable != nil }

    private func reconfigure(_ deviceId: String) {
        adbProblem[deviceId] = nil
        guard let router = routers[deviceId] else { return }
        let adb = adbTransport(for: deviceId)
        Task { await router.setADB(adb) }
    }

    private func adbTransport(for deviceId: String) -> ADBTransport? {
        guard method(for: deviceId) == .adb else { return nil }
        let address = adbAddress(for: deviceId)
        guard address.contains(":") else {
            adbProblem[deviceId] = String(localized: "Enter the address and port from Wireless debugging.")
            return nil
        }
        guard isADBInstalled else {
            adbProblem[deviceId] = ADBError.notInstalled.localizedDescription
            return nil
        }
        return ADBTransport(address: address)
    }

    fileprivate func reportADB(_ deviceId: String, problem: String?) {
        if adbProblem[deviceId] != problem { adbProblem[deviceId] = problem }
    }

    // MARK: - Devices

    /// Called whenever the device list changes.
    func update(paired newPaired: [String: String], connected newConnected: Set<String>, filesOff newFilesOff: Set<String> = []) {
        guard newPaired != paired || newConnected != connected || newFilesOff != filesOff else { return }
        filesOff = newFilesOff
        for deviceId in paired.keys where newPaired[deviceId] == nil {
            // Unpaired: forget its server's pinned key too.
            UserDefaults.standard.removeObject(forKey: SFTPTransport.hostKeyDefaultsKey(deviceId))
            routers.removeValue(forKey: deviceId)
        }
        // A phone that disconnected gets its drive back automatically next time.
        ejectedDevices.subtract(connected.subtracting(newConnected))
        for deviceId in connected.subtracting(newConnected) {
            disconnectedAt[deviceId] = .now
            // The drive stays mounted for a short disconnect, but its file session
            // is likely dead: close it so Finder gets an error straight away rather
            // than waiting on the phone. It reopens when the phone is back.
            if let router = routers[deviceId] { Task { await router.close() } }
        }
        for deviceId in newConnected { disconnectedAt[deviceId] = nil }
        paired = newPaired
        connected = newConnected
        syncMounts()
    }

    /// The phone was unpaired (PairfoilService.forgetDevice): its drive is
    /// unmounted and its file session closed now, without waiting for uploads, not when the device list
    /// next changes, and what's kept for it on disk goes once its server has
    /// stopped writing there. Its settings are in the defaults, which the
    /// service clears.
    func forget(_ deviceId: String, storage: DeviceStorage) {
        paired[deviceId] = nil
        connected.remove(deviceId)
        disconnectedAt[deviceId] = nil
        ejectedDevices.remove(deviceId)
        adbProblem[deviceId] = nil
        mountError[deviceId] = nil
        mountedDevices.remove(deviceId)
        uploadingCount[deviceId] = nil
        // A drive closes its session itself, once its uploads have cleaned up.
        let hasDrive = mounts[deviceId] != nil || closing[deviceId] != nil || mountingDevices.contains(deviceId)
        if let router = routers.removeValue(forKey: deviceId), !hasDrive { Task { await router.close() } }
        forgetting[deviceId] = storage
        drives.update(deviceId)
    }

    /// Mounts connected, paired phones and unmounts the rest.
    private func syncMounts() {
        let lingering = lingeringDevices()
        if !lingering.isEmpty {
            Task {
                try? await Task.sleep(for: .seconds(Self.reconnectGrace))
                syncMounts()
            }
        }
        for deviceId in wantedDevices().union(mounts.keys) { drives.update(deviceId) }
    }

    /// A drive that's already mounted outlives a short disconnect.
    private func lingeringDevices() -> Set<String> {
        Set(disconnectedAt.compactMap { deviceId, date in
            mounts[deviceId] != nil && Date.now.timeIntervalSince(date) < Self.reconnectGrace ? deviceId : nil
        })
    }

    private func wantedDevices() -> Set<String> {
        Self.wantedMounts(isEnabled: isEnabled, connected: connected.union(lingeringDevices()), paired: Set(paired.keys),
                          ejected: ejectedDevices, filesOff: filesOff,
                          notInFinder: Set(paired.keys.filter { !showsInFinder($0) }))
    }

    /// What the phone's drive needs now, if anything.
    private func nextStep(for deviceId: String) -> DriveSteps.Step? {
        if closing[deviceId] != nil { return .close }
        let isWanted = forgetting[deviceId] == nil && wantedDevices().contains(deviceId)
        if let mount = mounts[deviceId] {
            // A phone that was renamed gets a drive with its new name.
            return isWanted && PhoneMount.mountName(mount.phoneName) == PhoneMount.mountName(paired[deviceId]) ? nil : .unmount
        }
        if forgetting[deviceId] != nil { return .forget }
        return isWanted ? .mount : nil
    }

    private func perform(_ step: DriveSteps.Step, for deviceId: String) async -> Bool {
        switch step {
        case .mount: return await mount(deviceId)
        case .unmount: await unmount(deviceId)
        case .close: await finishAndClose(deviceId)
        case .forget: await removeFiles(of: deviceId)
        }
        return true
    }

    /// The phones that should have a drive: connected (or just gone) and
    /// paired, with Show phones in Finder on, their Phone Files and Show
    /// in Finder switches on, and not ejected.
    nonisolated static func wantedMounts(isEnabled: Bool, connected: Set<String>, paired: Set<String>,
                                         ejected: Set<String>, filesOff: Set<String>,
                                         notInFinder: Set<String> = []) -> Set<String> {
        guard isEnabled else { return [] }
        return connected.intersection(paired).subtracting(ejected).subtracting(filesOff).subtracting(notInFinder)
    }

    private func router(for deviceId: String) -> PhoneFilesRouter {
        if let router = routers[deviceId] { return router }
        let router = PhoneFilesRouter(
            deviceId: deviceId,
            sftp: SFTPTransport(deviceId: deviceId, plugin: PairfoilService.shared.sftpPlugin),
            adb: adbTransport(for: deviceId)
        )
        routers[deviceId] = router
        return router
    }

    private func mount(_ deviceId: String) async -> Bool {
        guard let name = paired[deviceId] else { return false }
        mountingDevices.insert(deviceId)
        defer { mountingDevices.remove(deviceId) }

        let driveName = PhoneMount.driveName(for: deviceId, paired: paired, inUse: Set(driveNames.values))
        driveNames[deviceId] = driveName
        let mount = PhoneMount(deviceId: deviceId, phoneName: name, driveName: driveName, router: router(for: deviceId))
        await mount.observeUploads { event in
            Task { @MainActor in PhoneFilesController.shared.uploadEvent(event, deviceId: deviceId, drive: driveName) }
        }
        do {
            try await mount.mount()
        } catch {
            driveNames[deviceId] = nil
            PairfoilLog("[Files] \(error.localizedDescription)")
            if paired[deviceId] != nil { mountError[deviceId] = error.localizedDescription }
            return false
        }
        // It may not be wanted any more: unpaired, ejected or turned off
        // while it was mounting. The next step then unmounts it again.
        mounts[deviceId] = mount
        mountedDevices.insert(deviceId)
        mountError[deviceId] = nil
        // Disconnected meanwhile: starts the wait for it to come back.
        if !connected.contains(deviceId) { syncMounts() }
        return true
    }

    private func unmount(_ deviceId: String) async {
        guard let mount = mounts.removeValue(forKey: deviceId) else { return }
        mountedDevices.remove(deviceId)
        closing[deviceId] = mount
        await mount.unmount()
    }

    /// Lets a drive that's out of Finder finish its uploads, then stops it.
    private func finishAndClose(_ deviceId: String) async {
        guard let mount = closing[deviceId] else { return }
        await mount.close(finishingFor: Self.finishLimit) {
            await PhoneFilesController.shared.connected.contains(deviceId)
        }
        closing[deviceId] = nil
        driveNames[deviceId] = nil
        uploadingCount[deviceId] = nil
    }

    private func removeFiles(of deviceId: String) async {
        guard let storage = forgetting.removeValue(forKey: deviceId) else { return }
        try? FileManager.default.removeItem(at: storage.finderMetadataRoot
            .appendingPathComponent(DeviceStorage.folderName(for: deviceId), isDirectory: true))
        try? FileManager.default.removeItem(at: storage.driveStaging(for: deviceId))
    }

    private func uploadEvent(_ event: PhoneNFSServer.UploadEvent, deviceId: String, drive: String) {
        switch event {
        case .count(let count):
            uploadingCount[deviceId] = count > 0 ? count : nil
        case .failed(let name, let reason):
            // Finder may have finished with the file already, so this is
            // the only place the failure shows.
            notify(deviceId, title: String(localized: "Couldn't Copy \(name) to \(drive)"),
                   body: String(localized: "The phone kept its earlier version, if it had one. \(reason)"))
        case .unfinished(let names):
            let reason = String(localized: "The drive was disconnected before the copy finished.")
            if names.count == 1 { return uploadEvent(.failed(name: names[0], reason: reason), deviceId: deviceId, drive: drive) }
            // One banner, however many files: ejecting can cut off hundreds.
            let shown = names.prefix(5) + (names.count > 5 ? [String(localized: "\(names.count - 5) more")] : [])
            notify(deviceId, title: String(localized: "Couldn't Copy \(names.count) Files to \(drive)"),
                   body: String(localized: "\(reason) The phone kept any earlier versions of \(shown.formatted(.list(type: .and)))."))
        }
    }

    private func notify(_ deviceId: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = ["deviceId": deviceId]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Asked when Pairfoil is about to quit. Quitting mid-upload would leave
    /// the phone without the file (its earlier version stays, but the new one
    /// is lost), so while files are still going it asks first, and quits by
    /// itself once they're done.
    func shouldTerminate() -> NSApplication.TerminateReply {
        // An ejected drive may still be finishing its files.
        let busy = mounts.merging(closing) { mounted, _ in mounted }.filter { (uploadingCount[$0.key] ?? 0) > 0 }
        guard !busy.isEmpty else { return .terminateNow }
        let files = busy.keys.reduce(0) { $0 + (uploadingCount[$1] ?? 0) }
        let drives = busy.values.map(\.name).sorted().formatted(.list(type: .and))

        let finishing = Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                for mount in busy.values { group.addTask { await mount.finishUploads() } }
            }
            // Ends the alert below, if it's still up.
            if !Task.isCancelled { NSApp.abortModal() }
        }
        let alert = NSAlert()
        alert.messageText = files == 1 ? String(localized: "Finishing a Copy to \(drives)") : String(localized: "Finishing \(files) Copies to \(drives)")
        alert.informativeText = String(localized: "Pairfoil quits by itself as soon as they're done. If you quit now, the phone keeps what it had before these copies.")
        alert.addButton(withTitle: String(localized: "Don't Quit"))
        alert.addButton(withTitle: String(localized: "Quit Now"))
        let response = alert.runModal()
        switch response {
        case .abort:
            return .terminateNow
        case .alertSecondButtonReturn:
            finishing.cancel()
            return .terminateNow
        default:
            // The uploads carry on as before.
            finishing.cancel()
            return .terminateCancel
        }
    }

    /// Opens the phone's drive in Finder, so that Finder, not Pairfoil,
    /// reads it (see FinderOpener). On another thread: Pairfoil's main
    /// thread must never wait on the drive, because answering the drive can
    /// need the main thread (e.g. to fetch SFTP login details).
    func showInFinder(_ deviceId: String) {
        guard let path = mounts[deviceId]?.mountPoint.path else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            FinderOpener.open(path)
        }
    }
}

/// Takes each phone's drive to where it should be, one step at a time.
/// Mounting and unmounting take seconds, and the phone can leave, or the
/// person change their mind, in between: so nothing is queued, and what's
/// needed is asked again after every step. Phones don't wait for each other.
@MainActor
final class DriveSteps {
    enum Step { case mount, unmount, close, forget }

    private let next: @MainActor (String) -> Step?
    private let perform: @MainActor (Step, String) async -> Bool
    private var running: [String: Task<Void, Never>] = [:]
    /// Phones something changed for while a step was running.
    private var changed = Set<String>()

    /// `next` says what a phone's drive needs now; `perform` does it, and
    /// returns false if it failed and shouldn't be tried again by itself.
    init(next: @escaping @MainActor (String) -> Step?, perform: @escaping @MainActor (Step, String) async -> Bool) {
        self.next = next
        self.perform = perform
    }

    /// Something changed that may affect the phone's drive.
    @discardableResult
    func update(_ deviceId: String) -> Task<Void, Never> {
        if let task = running[deviceId] {
            changed.insert(deviceId)
            return task
        }
        let task = Task {
            while let step = next(deviceId) {
                changed.remove(deviceId)
                if await !perform(step, deviceId), !changed.contains(deviceId) { break }
            }
            changed.remove(deviceId)
            running[deviceId] = nil
        }
        running[deviceId] = task
        return task
    }
}

/// Picks SFTP or ADB for each request. If ADB was chosen but stops answering
/// (its port changes whenever wireless debugging restarts), it falls back to
/// SFTP and says why in Settings.
actor PhoneFilesRouter {
    private let deviceId: String
    private let sftp: SFTPTransport
    private var adb: ADBTransport?

    init(deviceId: String, sftp: SFTPTransport, adb: ADBTransport?) {
        self.deviceId = deviceId
        self.sftp = sftp
        self.adb = adb
    }

    /// Before sleep: the phone's file server won't keep the session, and
    /// after wake the first request would wait for it to time out, past what
    /// Finder waits before it says the server isn't responding.
    func dropSession() async {
        await sftp.close()
    }

    /// Both of them, since reads can switch from one to the other.
    func invalidate(_ path: String) async {
        await sftp.invalidate(path)
        await adb?.invalidate(path)
    }

    func setADB(_ transport: ADBTransport?) async {
        let old = adb
        adb = transport
        // Settings cleared the problem when it reconfigured.
        reported = nil
        // Stops its reads still copying and deletes their files.
        await old?.close()
    }

    func run<T: Sendable>(_ operation: @Sendable (any PhoneFileTransport) async throws -> T) async throws -> T {
        if let adb {
            do {
                let result = try await operation(adb)
                report(nil)
                return result
            } catch let error as ADBError {
                if case .failed = error { throw error }
                report(String(localized: "\(error.localizedDescription) Using KDE Connect instead.",
                              comment: "After why ADB failed for the phone drive"))
            }
        }
        return try await operation(sftp)
    }

    /// What Settings was last told, so only a change goes to the main actor.
    private var reported: String??

    /// Tells Settings about ADB trouble, without waiting. Waiting for the
    /// main actor after every operation put each 128 KB read behind whatever
    /// the main thread was doing, and while it was busy unmounting at quit,
    /// reads stalled until the NFS timeout.
    private func report(_ problem: String?) {
        guard reported != .some(problem) else { return }
        reported = .some(problem)
        let deviceId = deviceId
        Task { @MainActor in PhoneFilesController.shared.reportADB(deviceId, problem: problem) }
    }

    func close() async {
        await sftp.close()
        await adb?.close()
    }
}

