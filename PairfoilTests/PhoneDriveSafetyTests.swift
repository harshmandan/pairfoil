//
//  PhoneDriveSafetyTests.swift
//  PairfoilTests
//
//  What the phone drive must never do: lose a copy without saying so, erase
//  a folder by renaming onto it, send zeros for what it couldn't read, or
//  show a file as it was before it changed. Spoken over loopback RPC with
//  the stand-in phone of PhoneNFSServerTests; nothing is mounted.
//

import Foundation
import Testing
@testable import Pairfoil

private func waitUntil(seconds: Double = 10, _ condition: () async throws -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("timed out")
}

/// Runs a blocking RPC off the Swift concurrency pool, which the server needs.
private func inBackground<T: Sendable>(_ work: @escaping @Sendable () throws -> T) -> Task<T, Error> {
    Task {
        try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread { continuation.resume(with: Result { try work() }) }
        }
    }
}

private func leftovers(_ phone: FakePhone) async -> [String] {
    await phone.files.keys.filter { PhoneUpload.isTemporaryName(($0 as NSString).lastPathComponent) }
}

private nonisolated final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var unfinishedNames: [String] = [], failedNames: [String] = []
    func record(_ event: PhoneNFSServer.UploadEvent) {
        lock.withLock {
            switch event {
            case .count: break
            case .failed(let name, _): failedNames.append(name)
            case .unfinished(let names): unfinishedNames += names
            }
        }
    }
    var unfinished: [String] { lock.withLock { unfinishedNames } }
    var failed: [String] { lock.withLock { failedNames } }
}

// MARK: - Taking the drive away

@Suite(.serialized, .timeLimit(.minutes(1))) struct NFSEjectTests {
    @Test func aCopyJustBeforeAnEjectStillArrives() async throws {
        let mounted = try await MountedServer.start()
        let events = Events()
        await mounted.server.setObserver { events.record($0) }
        await mounted.phone.setStreamsUploads(true)
        let handle = try #require(try mounted.create("photo.jpg").handle)
        #expect(try mounted.write(handle, Data("photo".utf8)) == NFSTest.ok)

        await mounted.server.driveUnmounted(cleanly: true)
        await mounted.server.finishUploads(within: .seconds(10))
        await mounted.stop()
        #expect(await mounted.phone.files["/sdcard/photo.jpg"] == Data("photo".utf8))
        #expect(events.unfinished.isEmpty && events.failed.isEmpty)
        #expect(await leftovers(mounted.phone).isEmpty)
    }

    /// The wait is limited, and what didn't make it is named. Nothing of it
    /// stays on the phone once `stop` returns, since the session closes next.
    @Test func whatDoesntFinishInTimeIsReportedAndCleanedUp() async throws {
        let mounted = try await MountedServer.start()
        let events = Events()
        await mounted.server.setObserver { events.record($0) }
        await mounted.phone.setStreamsUploads(true)
        await mounted.phone.setHoldWrites(true)
        let handle = try #require(try mounted.create("hello.txt").handle)
        #expect(try mounted.write(handle, Data("new".utf8)) == NFSTest.ok)
        try await waitUntil { !(await mounted.phone.uploadWrites.isEmpty) }

        await mounted.server.driveUnmounted(cleanly: true)
        let started = Date()
        await mounted.server.finishUploads(within: .milliseconds(300))
        #expect(Date().timeIntervalSince(started) < 3)
        let stopping = Task { await mounted.stop() }
        try await Task.sleep(for: .milliseconds(100))
        await mounted.phone.releaseWrites()
        await stopping.value
        #expect(events.unfinished == ["hello.txt"])
        #expect(await mounted.phone.files == ["/sdcard/hello.txt": Data("hello from the phone\n".utf8)])
    }

    @Test func anUnreachablePhoneIsntWaitedFor() async throws {
        let mounted = try await MountedServer.start()
        await mounted.phone.setHoldUploads(true)
        let handle = try #require(try mounted.create("a.bin").handle)
        #expect(try mounted.write(handle, Data("a".utf8)) == NFSTest.ok)
        let started = Date()
        await mounted.server.finishUploads(within: .seconds(30), while: { false })
        #expect(Date().timeIntervalSince(started) < 3)
        await mounted.phone.releaseUploads()
        await mounted.stop()
    }

    /// A forced unmount can cut Finder off halfway through a file: half a
    /// file must not replace the phone's whole one.
    @Test func aFileCutOffByAForcedUnmountKeepsItsEarlierVersion() async throws {
        let mounted = try await MountedServer.start()
        let events = Events()
        await mounted.server.setObserver { events.record($0) }
        await mounted.phone.setStreamsUploads(true)
        let handle = try #require(try mounted.create("hello.txt").handle)
        #expect(try mounted.write(handle, Data("half".utf8)) == NFSTest.ok)
        await mounted.server.driveUnmounted(cleanly: false)
        await mounted.server.finishUploads(within: .seconds(10))
        await mounted.stop()
        #expect(events.unfinished == ["hello.txt"])
        #expect(await mounted.phone.files == ["/sdcard/hello.txt": Data("hello from the phone\n".utf8)])
    }

    /// Quitting waits for uploads, but a file still being written isn't done
    /// just because everything written so far was sent.
    @Test func finishingDoesntPutAHalfWrittenFileInPlace() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        await mounted.phone.setStreamsUploads(true)
        let handle = try #require(try mounted.create("hello.txt").handle)
        let finishing = Task { await mounted.server.finishUploads() }
        for index in 0..<8 {
            #expect(try mounted.write(handle, Data([UInt8(index)]), at: UInt64(index)) == NFSTest.ok)
            try await Task.sleep(for: .milliseconds(150))
            #expect(await mounted.phone.changes.isEmpty)
        }
        await finishing.value
        #expect(await mounted.phone.files["/sdcard/hello.txt"] == Data(0..<8))
    }

    @Test func eachServerStagesInItsOwnFolderAndSweepsOnlyLeftovers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilStaging-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let mine = PhoneNFSServer.stagingName(process: 100), other = PhoneNFSServer.stagingName(process: 200)
        #expect(mine != PhoneNFSServer.stagingName(process: 100))
        for name in [mine, other] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data("old".utf8).write(to: root.appendingPathComponent(UUID().uuidString)) // as earlier versions left them
        PhoneNFSServer.sweepStaging(root, isRunning: { $0 == 100 })
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [mine])
    }
}

// MARK: - Renaming

@Suite(.serialized, .timeLimit(.minutes(1))) struct NFSRenameTests {
    @Test func aRenameNeverErasesAFolder() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        for folder in ["/sdcard/A", "/sdcard/Full", "/sdcard/Empty"] { await mounted.phone.add(folder: folder) }
        await mounted.phone.add("/sdcard/A/in.txt", Data("in".utf8))
        await mounted.phone.add("/sdcard/Full/keep.txt", Data("keep".utf8))

        #expect(try mounted.rename("A", to: "Full") == NFSTest.notEmpty)
        #expect(try mounted.rename("hello.txt", to: "Full") == NFSTest.isDirectory)
        #expect(try mounted.rename("A", to: "hello.txt") == NFSTest.notDirectory)
        #expect(try mounted.remove("Full", directory: true) == NFSTest.notEmpty)
        #expect(try mounted.remove("Full") == NFSTest.isDirectory)
        #expect(await mounted.phone.changes.isEmpty)

        #expect(try mounted.rename("A", to: "Empty") == NFSTest.ok)
        // One step on the phone: the target was never deleted by itself.
        #expect(await mounted.phone.changes == ["move /sdcard/A /sdcard/Empty"])
        #expect(try mounted.lookup("in.txt", in: mounted.handle("Empty")) == NFSTest.ok)
        #expect(try mounted.lookup("A") == NFSTest.noEntry)
    }

    @Test func aRefusedRenameKeepsTheTarget() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        await mounted.phone.add("/sdcard/b.txt", Data("b".utf8))
        await mounted.phone.setFailMoves(true)
        #expect(try mounted.rename("hello.txt", to: "b.txt") == NFSTest.io)
        #expect(await mounted.phone.files["/sdcard/b.txt"] == Data("b".utf8))
        #expect(try mounted.read(try mounted.handle("b.txt")) == Data("b".utf8))
    }

    /// Both files were read, so both are cached; the target then has the
    /// source's contents, and its old handle reaches neither.
    @Test func theTargetsCachedContentsGo() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        await mounted.phone.add("/sdcard/b.txt", Data("bbbbbbbbbbbbbbbbbbbbb".utf8)) // as long as hello.txt
        let target = try mounted.handle("b.txt")
        _ = try mounted.read(target)
        _ = try mounted.read(try mounted.handle("hello.txt"))
        #expect(try mounted.rename("hello.txt", to: "b.txt") == NFSTest.ok)
        #expect(try mounted.read(try mounted.handle("b.txt")) == Data("hello from the phone\n".utf8))
        #expect(try mounted.nfs(1) { $0.opaque(target) }.status == NFSTest.stale)
    }

    /// The target was still uploading: its old contents must not land on top
    /// of the file that replaced it.
    @Test func aReplacedUploadNeverLands() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        await mounted.phone.setStreamsUploads(true)
        await mounted.phone.add("/sdcard/b.txt", Data("b".utf8))
        let handle = try #require(try mounted.create("b.txt").handle)
        #expect(try mounted.write(handle, Data("newer b".utf8)) == NFSTest.ok)
        #expect(try mounted.rename("hello.txt", to: "b.txt") == NFSTest.ok)
        try await Task.sleep(for: .seconds(3)) // past the idle wait
        #expect(await mounted.phone.files == ["/sdcard/b.txt": Data("hello from the phone\n".utf8)])
    }

    /// A folder renamed while a file in it is on its way: the file follows.
    @Test func uploadsFollowTheirFolder() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        await mounted.phone.setStreamsUploads(true)
        await mounted.phone.add(folder: "/sdcard/Old")
        let folder = try mounted.handle("Old")
        let handle = try #require(try mounted.create("a.bin", in: folder).handle)
        #expect(try mounted.write(handle, Data("first".utf8)) == NFSTest.ok)
        #expect(try mounted.create(".DS_Store", in: folder).status == NFSTest.ok)
        try await waitUntil { !(await mounted.phone.uploadWrites.isEmpty) }
        #expect(try mounted.rename("Old", to: "New") == NFSTest.ok)
        #expect(try mounted.write(handle, Data("second".utf8), at: 5) == NFSTest.ok)

        try await waitUntil { await mounted.phone.files["/sdcard/New/a.bin"] == Data("firstsecond".utf8) }
        #expect(await leftovers(mounted.phone).isEmpty)
        #expect(await mounted.phone.directories == ["/sdcard", "/sdcard/New"])
        // Finder's own files for the folder too.
        #expect(try mounted.lookup(".DS_Store", in: mounted.handle("New")) == NFSTest.ok)
        #expect(FileManager.default.fileExists(atPath: mounted.metadata.appendingPathComponent("sdcard/New/.DS_Store").path))
        #expect(!FileManager.default.fileExists(atPath: mounted.metadata.appendingPathComponent("sdcard/Old").path))
    }

    /// Saved as "x.tmp", renamed, and at once saved as "x.tmp" again, as many
    /// programs do: the two uploads may not share a temporary file.
    @Test func twoUploadsNeverShareATemporaryFile() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        await mounted.phone.setStreamsUploads(true)
        let first = try #require(try mounted.create("x.tmp").handle)
        #expect(try mounted.write(first, Data("first version".utf8)) == NFSTest.ok)
        try await waitUntil { await mounted.phone.uploadWrites.count == 1 }
        #expect(try mounted.rename("x.tmp", to: "x") == NFSTest.ok)
        let second = try #require(try mounted.create("x.tmp").handle)
        #expect(try mounted.write(second, Data("second".utf8)) == NFSTest.ok)
        try await waitUntil { await mounted.phone.uploadWrites.count == 2 }
        #expect(Set(await mounted.phone.uploadWrites.map(\.path)).count == 2)
        try await waitUntil { await mounted.phone.changes.count == 2 }
        #expect(await mounted.phone.files["/sdcard/x"] == Data("first version".utf8))
        #expect(await mounted.phone.files["/sdcard/x.tmp"] == Data("second".utf8))
    }
}

// MARK: - Changing part of a file

@Suite(.serialized, .timeLimit(.minutes(1))) struct NFSPartialWriteTests {
    @Test func aPhoneThatCantSayIsntAnEmptyFile() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        let handle = try mounted.handle("hello.txt")
        await mounted.phone.setInfoFailure(.failure("dropped"))
        #expect(try mounted.write(handle, Data("H".utf8)) == NFSTest.io)
        await mounted.phone.setInfoFailure(nil)
        #expect(try mounted.write(handle, Data("H".utf8)) == NFSTest.ok)
        try await waitUntil { await mounted.phone.files["/sdcard/hello.txt"] == Data("Hello from the phone\n".utf8) }
    }

    /// The listing is out of date: the size comes from what was fetched.
    @Test func theSizeIsWhatWasFetched() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        let handle = try mounted.handle("hello.txt")
        await mounted.phone.add("/sdcard/hello.txt", Data("hello again from the phone\n".utf8))
        #expect(try mounted.write(handle, Data("H".utf8)) == NFSTest.ok)
        #expect(try mounted.read(handle) == Data("Hello again from the phone\n".utf8))
    }

    @Test func parallelWritesShareOneCopy() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        let handle = try mounted.handle("hello.txt")
        await mounted.phone.setHoldAnswers(true)
        let second = try RPCTestClient(port: mounted.port)
        let one = inBackground { try mounted.write(handle, Data("H".utf8)) }
        let two = inBackground { try mounted.write(handle, Data("F".utf8), at: 6, on: second) }
        try await waitUntil { await mounted.phone.heldAnswerCount >= 1 }
        try await Task.sleep(for: .milliseconds(200))
        await mounted.phone.releaseAnswers()
        #expect(try await one.value == NFSTest.ok)
        #expect(try await two.value == NFSTest.ok)
        #expect(await mounted.phone.downloadCount == 1)
        try await waitUntil { await mounted.phone.files["/sdcard/hello.txt"] == Data("Hello From the phone\n".utf8) }
    }

    /// Finder replaces a file by truncating it. That must work again after a
    /// copy of it failed.
    @Test func overwritingAfterAFailedCopyWorks() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        let events = Events()
        await mounted.server.setObserver { events.record($0) }
        await mounted.phone.setFailFinishing(true)
        let handle = try mounted.handle("hello.txt")
        #expect(try mounted.truncate(handle, to: 0) == NFSTest.ok)
        #expect(try mounted.write(handle, Data("one".utf8)) == NFSTest.ok)
        try await waitUntil { events.failed == ["hello.txt"] }
        #expect(try mounted.write(handle, Data("more".utf8)) == NFSTest.io)

        await mounted.phone.setFailFinishing(false)
        #expect(try mounted.truncate(handle, to: 0) == NFSTest.ok)
        #expect(try mounted.write(handle, Data("two".utf8)) == NFSTest.ok)
        try await waitUntil { await mounted.phone.files["/sdcard/hello.txt"] == Data("two".utf8) }
    }
}

// MARK: - Changes on the phone, and listings

@Suite(.serialized, .timeLimit(.minutes(1))) struct NFSFreshnessTests {
    private static let earlier = Date(timeIntervalSince1970: 1_700_000_000)

    /// Same size, new date: the cached contents and the open handle go.
    @Test func aFileChangedOnThePhoneReadsAsItIsNow() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        await mounted.phone.add("/sdcard/note.txt", Data("old".utf8), modified: Self.earlier)
        let handle = try mounted.handle("note.txt")
        #expect(try mounted.read(handle) == Data("old".utf8))
        await mounted.phone.add("/sdcard/note.txt", Data("new".utf8), modified: Self.earlier + 60)
        #expect(try mounted.read(handle) == Data("old".utf8)) // nothing has said so yet

        try await Task.sleep(for: .seconds(5.2)) // the listing is refreshed once it's 5 s old
        _ = try mounted.lookup("note.txt")
        try await waitUntil { try mounted.read(handle) == Data("new".utf8) }
        #expect(await mounted.phone.invalidated.contains("/sdcard/note.txt"))
    }

    /// A listing read before a file was deleted but answered after: the file
    /// must not come back.
    @Test func aListingInFlightDoesntBringBackADeletedFile() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        await mounted.phone.add("/sdcard/gone.txt", Data("x".utf8))
        #expect(try mounted.lookup("gone.txt") == NFSTest.ok)
        try await Task.sleep(for: .seconds(5.2))
        await mounted.phone.setHoldAnswers(true)
        _ = try mounted.lookup("hello.txt") // refreshes in the background
        try await waitUntil { await mounted.phone.heldAnswerCount == 1 }
        #expect(try mounted.remove("gone.txt") == NFSTest.ok)
        #expect(try mounted.mkdir("Made") == NFSTest.ok)
        await mounted.phone.releaseAnswers()
        try await Task.sleep(for: .milliseconds(300))
        #expect(try mounted.lookup("gone.txt") == NFSTest.noEntry)
        #expect(try mounted.lookup("Made") == NFSTest.ok)
    }

    @Test func copyingManyFilesListsTheFolderOnce() async throws {
        let mounted = try await MountedServer.start()
        defer { Task { await mounted.stop() } }
        await mounted.phone.setStreamsUploads(true)
        #expect(try mounted.lookup("hello.txt") == NFSTest.ok)
        for index in 0..<30 {
            let handle = try #require(try mounted.create("f\(index)").handle)
            #expect(try mounted.write(handle, Data([UInt8(index)])) == NFSTest.ok)
            #expect(try mounted.lookup("f\(index)") == NFSTest.ok)
        }
        try await waitUntil { await mounted.phone.changes.count == 30 }
        for index in 0..<30 { #expect(try mounted.lookup("f\(index)") == NFSTest.ok) }
        #expect(await mounted.phone.listCount == 1)
        // The Mac's own uploads don't count as changes on the phone.
        #expect(try mounted.read(try mounted.handle("f7")) == Data([7]))
        #expect(try mounted.remove("f7") == NFSTest.ok)
        #expect(await mounted.phone.files["/sdcard/f7"] == nil)
    }
}

// MARK: - Mounting

@MainActor
@Suite(.timeLimit(.minutes(1))) struct DriveStepsTests {
    /// A drive whose steps wait to be let through.
    @MainActor private final class Drive {
        var isWanted = false, isMounted = false
        var log: [DriveSteps.Step] = []
        var running = 0
        var gate: CheckedContinuation<Void, Never>?
        var mountFails = false
        lazy var steps = DriveSteps(next: { [unowned self] _ in
            isWanted == isMounted ? nil : (isWanted ? .mount : .unmount)
        }, perform: { [unowned self] step, _ in
            log.append(step)
            running += 1
            #expect(running == 1, "two steps at once")
            await withCheckedContinuation { gate = $0 }
            running -= 1
            if step == .mount, mountFails { return false }
            isMounted = step == .mount
            return true
        })

        func letThrough() async throws {
            try await waitUntil { gate != nil }
            gate?.resume()
            gate = nil
        }
    }

    @Test func turnedOffWhileMountingIsUnmountedAgain() async throws {
        let drive = Drive()
        drive.isWanted = true
        let task = drive.steps.update("a")
        try await waitUntil { drive.gate != nil }
        drive.isWanted = false
        drive.steps.update("a")
        try await drive.letThrough()
        try await drive.letThrough()
        await task.value
        #expect(drive.log == [.mount, .unmount])
        #expect(!drive.isMounted)
    }

    @Test func offAndOnAgainWhileUnmountingMountsAfterwards() async throws {
        let drive = Drive()
        drive.isMounted = true
        let task = drive.steps.update("a")
        try await waitUntil { drive.gate != nil }
        drive.isWanted = true
        drive.steps.update("a")
        try await drive.letThrough()
        try await drive.letThrough()
        await task.value
        #expect(drive.log == [.unmount, .mount])
        #expect(drive.isMounted)
    }

    @Test func aFailedMountIsTriedAgainOnlyWhenSomethingChanges() async throws {
        let drive = Drive()
        drive.isWanted = true
        drive.mountFails = true
        let task = drive.steps.update("a")
        try await drive.letThrough()
        await task.value
        #expect(drive.log == [.mount])
        drive.mountFails = false
        let again = drive.steps.update("a")
        try await drive.letThrough()
        await again.value
        #expect(drive.isMounted)
    }

    @Test func phonesWithOneNameGetTheirOwnDrives() {
        let one = ["b": "Pixel 9"]
        #expect(PhoneMount.driveName(for: "b", paired: one, inUse: []) == "Pixel 9")
        let two = ["a": "pixel 9", "b": "Pixel 9", "c": "Galaxy"]
        #expect(PhoneMount.driveName(for: "a", paired: two, inUse: []) == "pixel 9")
        #expect(PhoneMount.driveName(for: "b", paired: two, inUse: []) == "Pixel 9 2")
        #expect(PhoneMount.driveName(for: "c", paired: two, inUse: ["Pixel 9"]) == "Galaxy")
        // "b" had the name before "a" was paired.
        #expect(PhoneMount.driveName(for: "a", paired: two, inUse: ["Pixel 9"]) == "pixel 9 2")
    }
}
