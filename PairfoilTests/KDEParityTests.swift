//
//  KDEParityTests.swift
//  PairfoilTests
//
//  Cases KDE Connect's own tests cover (sendfiletest.cpp, SMS and mpris
//  helpers) that Pairfoil had no tests for.
//

import AppKit
import Foundation
import Testing
@testable import Pairfoil

// MARK: - File transfer

/// One at a time: they share the folder downloads land in. The folder is
/// their own, not the app's, so a running Pairfoil can't clear it under them.
@Suite(.serialized)
struct PayloadEdgeCaseTests {
    private static let incoming = FileManager.default.temporaryDirectory
        .appendingPathComponent("PairfoilEdgeIncoming-\(UUID().uuidString)", isDirectory: true)

    private func temporaryFile(bytes: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pairfoil-edge-\(UUID().uuidString).bin")
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 13) }).write(to: url)
        return url
    }

    /// Serves `file` and downloads it, announcing `announcedSize`.
    private func transfer(_ file: URL, announcedSize: @escaping @Sendable (Int64) -> Int64,
                          cancelAfterFirstChunk: Bool = false,
                          dropConnectionAfterFirstChunk: Bool = false) async -> Result<Data, Error> {
        let uploader = PayloadUploader()
        let once = Once()
        let handleBox = HandleBox()
        let result: Result<Data, Error> = await withCheckedContinuation { continuation in
            uploader.start(
                fileURL: file,
                expectedPeerFingerprint: DeviceIdentity.shared.certificateFingerprint,
                onReady: { offer in
                    handleBox.handle = PayloadDownloader.download(
                        host: "127.0.0.1",
                        port: offer.port,
                        size: announcedSize(offer.size),
                        expectedPeerFingerprint: DeviceIdentity.shared.certificateFingerprint,
                        into: Self.incoming,
                        onProgress: { _ in if cancelAfterFirstChunk { handleBox.handle?.cancel() } }
                    ) { result in
                        guard once.claim() else { return }
                        continuation.resume(returning: result.flatMap { url in
                            defer { try? FileManager.default.removeItem(at: url) }
                            return Result { try Data(contentsOf: url) }
                        })
                    }
                },
                // Cancelling the sender resets the connection, as a network
                // drop does.
                onProgress: { _ in if dropConnectionAfterFirstChunk { uploader.cancel() } },
                onComplete: { _ in }
            )
        }
        uploader.cancel()
        return result
    }

    @Test func readsAFileOfUnknownSizeToTheEnd() async throws {
        let file = try temporaryFile(bytes: 200 * 1024)
        defer { try? FileManager.default.removeItem(at: file) }
        let received = try await transfer(file, announcedSize: { _ in -1 }).get()
        #expect(received == (try Data(contentsOf: file)))
    }

    @Test func failsAFileOfUnknownSizeWhenTheConnectionDrops() async throws {
        let file = try temporaryFile(bytes: 8 * 1024 * 1024)
        defer { try? FileManager.default.removeItem(at: file) }
        let result = await transfer(file, announcedSize: { _ in -1 }, dropConnectionAfterFirstChunk: true)
        guard case .failure = result else {
            Issue.record("expected a failure, got \((try? result.get())?.count ?? -1) bytes")
            return
        }
    }

    @Test func sendsTheWholeFileASymlinkPointsTo() async throws {
        let file = try temporaryFile(bytes: 200 * 1024)
        let link = file.deletingLastPathComponent().appendingPathComponent("pairfoil-edge-link-\(UUID().uuidString).bin")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.removeItem(at: file)
        }
        let received = try await transfer(link, announcedSize: { $0 }).get()
        #expect(received == (try Data(contentsOf: file)))
    }

    @Test func makesAnEmptyFileWithoutATransfer() async throws {
        let result: Result<URL, Error> = await withCheckedContinuation { continuation in
            // Nothing listens on this port: a zero-byte file mustn't need one.
            PayloadDownloader.download(host: "127.0.0.1", port: 9, size: 0, expectedPeerFingerprint: nil,
                                       into: Self.incoming) {
                continuation.resume(returning: $0)
            }
        }
        let url = try result.get()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect((try Data(contentsOf: url)).isEmpty)
    }

    @Test func failsWhenThePhoneSendsLessThanAnnounced() async throws {
        let file = try temporaryFile(bytes: 64 * 1024)
        defer { try? FileManager.default.removeItem(at: file) }
        let result = await transfer(file, announcedSize: { $0 + 4096 })
        guard case .failure(PayloadError.peerClosedEarly) = result else {
            Issue.record("expected peerClosedEarly, got \(result)")
            return
        }
    }

    @Test func stopsWhenCancelled() async throws {
        let file = try temporaryFile(bytes: 8 * 1024 * 1024)
        defer { try? FileManager.default.removeItem(at: file) }
        let result = await transfer(file, announcedSize: { $0 }, cancelAfterFirstChunk: true)
        guard case .failure(PayloadError.cancelled) = result else {
            Issue.record("expected cancelled, got \(result)")
            return
        }
    }

    @Test func leavesNothingBehindWhenATransferFails() async throws {
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: Self.incoming.path)) ?? [])
        let file = try temporaryFile(bytes: 16 * 1024)
        defer { try? FileManager.default.removeItem(at: file) }
        _ = await transfer(file, announcedSize: { $0 + 1 })
        let after = Set((try? FileManager.default.contentsOfDirectory(atPath: Self.incoming.path)) ?? [])
        #expect(after.subtracting(before).isEmpty)
    }

    @Test func eachProcessDownloadsIntoItsOwnFolder() {
        let mine = PayloadDownloader.incomingDirectory
        #expect(mine.deletingLastPathComponent() == PayloadDownloader.incomingRoot)
        #expect(mine.lastPathComponent == String(getpid()))
    }

    /// Clearing leftovers at launch keeps what a Pairfoil still running is
    /// downloading, and drops what quit or crashed ones left.
    @Test func clearsOnlyLeftoversOfProcessesThatAreGone() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PairfoilIncomingRoot-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let running: pid_t = 4242, gone: pid_t = 4343
        for folder in [String(running), String(gone), String(getpid())] {
            let url = root.appendingPathComponent(folder, isDirectory: true)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try Data([1]).write(to: url.appendingPathComponent("partial"))
        }
        try Data([2]).write(to: root.appendingPathComponent("loose-from-an-older-version"))

        PayloadDownloader.removeLeftovers(in: root, isRunning: { $0 == running })

        #expect(try fm.contentsOfDirectory(atPath: root.path) == [String(running)])
        #expect(fm.fileExists(atPath: root.appendingPathComponent("\(running)/partial").path))
    }

    @Test func knowsThisProcessIsRunning() {
        #expect(PayloadDownloader.isProcessRunning(getpid()))
        #expect(PayloadDownloader.isProcessRunning(1)) // launchd: someone else's, still running
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool { lock.withLock { defer { claimed = true }; return !claimed } }
}

private final class HandleBox: @unchecked Sendable {
    var handle: PayloadDownloader.Handle?
}

// MARK: - Clipboard

struct ClipboardRuleTests {
    @Test func keepsTheLastThreeNewestFirst() {
        var history: [String] = []
        for text in ["a", "b", "c", "d"] { history = ClipboardPlugin.adding(text, to: history) }
        #expect(history == ["d", "c", "b"])
    }

    @Test func movesARepeatToTheFront() {
        #expect(ClipboardPlugin.adding("b", to: ["c", "b", "a"]) == ["b", "c", "a"])
    }

    @Test func doesNotSendBackWhatCameFromThePhone() {
        #expect(ClipboardPlugin.isEcho("from phone", lastReceived: "from phone", lastSent: "x"))
        #expect(ClipboardPlugin.isEcho("just sent", lastReceived: "x", lastSent: "just sent"))
        #expect(!ClipboardPlugin.isEcho("new copy", lastReceived: "x", lastSent: "y"))
    }

    /// The phone sends its clipboard back on connect, often this Mac's own
    /// copy: that isn't kept as something the phone sent.
    @Test func doesNotListTheMacsOwnCopiesAsThePhones() {
        let sent = [ClipboardPlugin.digest("copied on the Mac")]
        #expect(ClipboardPlugin.isFromThisMac("copied on the Mac", sentDigests: sent, onPasteboard: nil))
        #expect(ClipboardPlugin.isFromThisMac("on the clipboard", sentDigests: [], onPasteboard: "on the clipboard"))
        #expect(!ClipboardPlugin.isFromThisMac("copied on the phone", sentDigests: sent, onPasteboard: "other"))
        // Digests, never the text, are what's kept.
        #expect(!sent[0].contains("Mac"))
    }

    @Test func ignoresAPhoneClipOlderThanTheMacs() {
        #expect(ClipboardPlugin.isStale(connectTimestamp: 1_000, localChange: 2_000))
        #expect(!ClipboardPlugin.isStale(connectTimestamp: 3_000, localChange: 2_000))
        // A clip with no time can't be shown to be newer: KDE and Android
        // ignore it too.
        #expect(ClipboardPlugin.isStale(connectTimestamp: 0, localChange: 2_000))
        #expect(ClipboardPlugin.isStale(connectTimestamp: 0, localChange: 0))
    }

    @Test func sendsTheClipboardAndItsTimeOnConnect() throws {
        let packet = try #require(ClipboardPlugin.connectPacket(content: "hello", types: [.string], timestamp: 1_234))
        #expect(packet.type == "kdeconnect.clipboard.connect")
        #expect(packet.string(for: "content") == "hello")
        #expect(packet.int64(for: "timestamp") == 1_234)
    }

    @Test func sendsNothingPrivateOrEmptyOnConnect() {
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        #expect(ClipboardPlugin.connectPacket(content: "hunter2", types: [.string, concealed], timestamp: 1) == nil)
        #expect(ClipboardPlugin.connectPacket(content: "", types: [.string], timestamp: 1) == nil)
        #expect(ClipboardPlugin.connectPacket(content: nil, types: [], timestamp: 1) == nil)
    }

    @Test func keepsPasswordManagerCopiesOnTheMac() {
        #expect(ClipboardPlugin.isPrivate([.string, NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")]))
        #expect(ClipboardPlugin.isPrivate([.string, NSPasteboard.PasteboardType("org.nspasteboard.TransientType")]))
        #expect(ClipboardPlugin.isPrivate([.string, NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")]))
        #expect(ClipboardPlugin.isPrivate([.string, NSPasteboard.PasteboardType("com.agilebits.onepassword")]))
    }

    @Test func keepsCopiedOneTimeCodesOnTheMac() {
        let pasteboard = NSPasteboard(name: .init("PairfoilTests.oneTimeCode.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        NotificationPlugin.writeCode("482913", to: pasteboard)
        #expect(pasteboard.string(forType: .string) == "482913")
        #expect(ClipboardPlugin.isPrivate(pasteboard.types ?? []))
        #expect(Set(pasteboard.types ?? []).isSuperset(of: [
            NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
            NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
        ]))
    }

    @Test func sharesOrdinaryCopies() {
        #expect(!ClipboardPlugin.isPrivate([.string]))
        #expect(!ClipboardPlugin.isPrivate([.string, .html, NSPasteboard.PasteboardType("org.nspasteboard.source")]))
    }
}

// MARK: - Messages

struct SMSParityTests {
    private func message(at seconds: TimeInterval, attachment: String? = nil) -> SMSMessage {
        SMSMessage(body: "hi", addresses: ["+1"], date: Date(timeIntervalSince1970: seconds), type: 1, threadId: 1, read: true,
                   attachments: attachment.map { [SMSAttachment(partId: 1, mimeType: "image/jpeg", uniqueIdentifier: $0)] } ?? [])
    }

    @Test func asksForThePageBeforeTheOldestMessage() throws {
        let loaded = (0..<80).map { message(at: 1_000 + Double($0)) }
        let page = try #require(SMSPlugin.earlierPage(before: loaded.shuffled()))
        #expect(page.start == 1_000_000)
        #expect(page.count == 80)
        #expect(SMSPlugin.earlierPage(before: [message(at: 5)])?.count == 50)
        #expect(SMSPlugin.earlierPage(before: []) == nil)
    }

    @Test func readsGroupMessagesWithEveryAddress() throws {
        let raw: [String: Any] = [
            "_id": "42", "thread_id": 7, "date": 1_700_000_000_000, "type": 1, "read": 1, "event": 3,
            "body": "group hello",
            "addresses": [["address": "+911111111111"], ["address": "+912222222222"], ["address": "+913333333333"]],
        ]
        let message = try #require(SMSMessage.from(dictionary: raw))
        #expect(message.addresses == ["+911111111111", "+912222222222", "+913333333333"])
        #expect(message.phoneId == 42)
        #expect(message.threadId == 7)
    }

    @Test func readsAttachments() throws {
        let raw: [String: Any] = [
            "_id": 9, "thread_id": 3, "date": 1_700_000_000_000, "type": 1, "body": "",
            "addresses": [["address": "+1"]],
            "attachments": [["part_id": 12, "mime_type": "image/jpeg", "encoded_thumbnail": "aGk=", "unique_identifier": "PART_1.jpg"]],
        ]
        let attachment = try #require(SMSMessage.from(dictionary: raw)?.attachments.first)
        #expect(attachment.partId == 12)
        #expect(attachment.mimeType == "image/jpeg")
        #expect(attachment.uniqueIdentifier == "PART_1.jpg")
        #expect(attachment.encodedThumbnail == "aGk=")
    }

    @Test func attachesAFetchedFileInEveryConversation() {
        let url = URL(fileURLWithPath: "/tmp/PART_1.jpg")
        var first = SMSConversation(threadId: 1, addresses: ["+1"])
        first.messages = [message(at: 1, attachment: "PART_1.jpg")]
        var second = SMSConversation(threadId: 2, addresses: ["+2"])
        second.messages = [message(at: 2, attachment: "PART_2.jpg")]
        let threads = SMSPlugin.attaching(url, to: "PART_1.jpg", in: [1: first, 2: second])
        #expect(threads[1]?.messages.first?.attachments.first?.localURL == url)
        #expect(threads[2]?.messages.first?.attachments.first?.localURL == nil)
    }
}

// MARK: - Media

struct MediaPlayerChoiceTests {
    private func state(_ player: String, playing: Bool) -> NowPlaying {
        var state = NowPlaying()
        state.player = player
        state.title = player
        state.isPlaying = playing
        return state
    }

    @Test func followsThePlayerThatIsPlaying() {
        let states = ["Spotify": state("Spotify", playing: false), "YouTube": state("YouTube", playing: true)]
        #expect(MediaControlPlugin.playerToShow(chosen: nil, shown: "Spotify", states: states, order: ["Spotify", "YouTube"]) == "YouTube")
    }

    @Test func keepsShowingAPlayerWhileItPlays() {
        let states = ["Spotify": state("Spotify", playing: true), "YouTube": state("YouTube", playing: true)]
        #expect(MediaControlPlugin.playerToShow(chosen: nil, shown: "YouTube", states: states, order: ["Spotify", "YouTube"]) == "YouTube")
    }

    @Test func keepsTheChosenPlayerEvenWhenPaused() {
        let states = ["Spotify": state("Spotify", playing: false), "YouTube": state("YouTube", playing: true)]
        #expect(MediaControlPlugin.playerToShow(chosen: "Spotify", shown: "YouTube", states: states, order: ["Spotify", "YouTube"]) == "Spotify")
    }

    @Test func fallsBackToTheFirstPlayerWhenNothingPlays() {
        let states = ["Spotify": state("Spotify", playing: false), "YouTube": state("YouTube", playing: false)]
        #expect(MediaControlPlugin.playerToShow(chosen: nil, shown: nil, states: states, order: ["YouTube", "Spotify"]) == "YouTube")
        #expect(MediaControlPlugin.playerToShow(chosen: nil, shown: nil, states: [:], order: []) == nil)
    }
}

struct SendFileCheckTests {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pairfoil-send-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func sendsASymlinksTargetAndItsSize() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("photo.jpg")
        try Data(count: 100_000).write(to: file)
        let link = folder.appendingPathComponent("link.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)

        guard case .file(let target, let size) = SharePlugin.sendCheck(link) else {
            Issue.record("expected a file, got \(SharePlugin.sendCheck(link))")
            return
        }
        #expect(size == 100_000)
        #expect(target.resolvingSymlinksInPath() == file.resolvingSymlinksInPath())
        #expect(SharePlugin.sendCheck(file) == .file(file.resolvingSymlinksInPath(), size: 100_000))
    }

    @Test func seesFoldersAndPackagesAsFolders() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let package = folder.appendingPathComponent("Report.pages", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        let linkToFolder = folder.appendingPathComponent("shortcut")
        try FileManager.default.createSymbolicLink(at: linkToFolder, withDestinationURL: package)

        #expect(SharePlugin.sendCheck(folder) == .folder)
        #expect(SharePlugin.sendCheck(package) == .folder)
        #expect(SharePlugin.sendCheck(linkToFolder) == .folder)
    }

    @Test func skipsBrokenLinksAndMissingFiles() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let broken = folder.appendingPathComponent("broken")
        try FileManager.default.createSymbolicLink(at: broken, withDestinationURL: folder.appendingPathComponent("gone"))

        #expect(SharePlugin.sendCheck(broken) == .unreadable)
        #expect(SharePlugin.sendCheck(folder.appendingPathComponent("missing")) == .unreadable)
    }
}

struct ReceivedFileTests {
    @Test func marksReceivedFilesForGatekeeper() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pairfoil-quarantine-\(UUID().uuidString).txt")
        try Data("hi".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        Quarantine.mark(url, from: "Pixel 9")
        let length = getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0)
        #expect(length > 0)
    }

    @Test func marksTextAttachmentsForGatekeeper() throws {
        let payload = FileManager.default.temporaryDirectory.appendingPathComponent("pairfoil-attachment-\(UUID().uuidString).sh")
        try Data("echo hi\n".utf8).write(to: payload)
        #expect(!Quarantine.isSet(on: payload))

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pairfoil-attachments-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let stored = try SMSPlugin.storeAttachment(payload, as: "test-\(UUID().uuidString)", in: directory, from: "Pixel 9")
        #expect(stored.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL)
        #expect(Quarantine.isSet(on: stored))
    }

    @Test func opensOnlyWebAndMailLinks() {
        #expect(SharePlugin.openableSchemes == ["http", "https", "mailto"])
    }
}

struct PacketDecodingTests {
    private let samples = [
        #"{"id":1700000000000,"type":"kdeconnect.notification","body":{"id":"0|com.whatsapp|1|t|1","appName":"WhatsApp","isClearable":true,"silent":false,"time":"1700000000000","actions":["Reply","Mute"],"conversation":[{"sender":"A","content":"hi"}]},"payloadSize":4096,"payloadTransferInfo":{"port":1739}}"#,
        #"{"id":5,"type":"kdeconnect.battery","body":{"currentCharge":42,"isCharging":true,"thresholdEvent":0}}"#,
        #"{"id":6,"type":"kdeconnect.sms.messages","body":{"messages":[{"_id":9,"thread_id":3,"date":1700000000000,"type":2,"read":1,"body":"ok","addresses":[{"address":"+1"}]}],"version":2}}"#,
    ]

    @Test func readsTypedValues() throws {
        let notification = try NetworkPacket.unserialize(from: Data(samples[0].utf8))
        #expect(notification.type == "kdeconnect.notification")
        #expect(notification.id == 1_700_000_000_000)
        #expect(notification.payloadSize == 4096)
        #expect(notification.payloadPort == 1739)
        #expect(notification.string(for: "appName") == "WhatsApp")
        #expect(notification.bool(for: "isClearable"))
        #expect(!notification.bool(for: "silent", default: true))
        #expect(notification.int64(for: "time") == 1_700_000_000_000)
        #expect(notification.stringArray(for: "actions") == ["Reply", "Mute"])
        #expect(notification.objectArray(for: "conversation").first?["content"] as? String == "hi")

        let battery = try NetworkPacket.unserialize(from: Data(samples[1].utf8))
        #expect(battery.int(for: "currentCharge") == 42)
        #expect(battery.payloadSize == nil)
        #expect(battery.payloadPort == nil)

        let sms = try NetworkPacket.unserialize(from: Data(samples[2].utf8))
        #expect(sms.objectArray(for: "messages").first?["thread_id"] as? Int == 3)
    }

    /// Sends a packet and reads it back the way the peer would, as raw JSON.
    private func wire(_ packet: NetworkPacket) throws -> [String: Any] {
        let data = try packet.serialize()
        #expect(data.last == UInt8(ascii: "\n"))
        #expect(!data.dropLast().contains(UInt8(ascii: "\n")))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// A body received from the phone and sent on must keep its numbers as
    /// numbers: a 1 that came back as `true` is a different value to KDE.
    @Test func keepsNumbersAndBoolsApartWhenResent() throws {
        let json = #"{"id":1,"type":"x","body":{"one":1,"zero":0,"yes":true,"no":false,"half":0.5,"list":[1,true,0,false],"nested":{"read":1,"seen":true}}}"#
        let resent = try NetworkPacket.unserialize(from: Data(json.utf8)).serialize()
        let text = try #require(String(data: resent, encoding: .utf8))
        for fragment in [#""one":1"#, #""zero":0"#, #""yes":true"#, #""no":false"#, #""half":0.5"#,
                         #""read":1"#, #""seen":true"#, "[1,true,0,false]"] {
            #expect(text.contains(fragment), "\(fragment) missing from \(text)")
        }
    }

    @Test func writesSwiftBoolsAsBoolsAndIntsAsInts() throws {
        let packet = NetworkPacket(type: "x", body: ["flag": true, "off": false, "count": 1, "zero": 0,
                                                      "big": Int64.max, "small": Int64.min, "ratio": 12.5])
        let text = try #require(String(data: try packet.serialize(), encoding: .utf8))
        for fragment in [#""flag":true"#, #""off":false"#, #""count":1"#, #""zero":0"#,
                         "\"big\":\(Int64.max)", "\"small\":\(Int64.min)", #""ratio":12.5"#] {
            #expect(text.contains(fragment), "\(fragment) missing from \(text)")
        }
        let back = try NetworkPacket.unserialize(from: try packet.serialize())
        #expect(back.int64(for: "big") == Int64.max)
        #expect(back.int64(for: "small") == Int64.min)
        #expect(back.bool(for: "flag"))
        #expect(back.int(for: "count") == 1)
    }

    @Test func roundTripsNestedArraysAndObjects() throws {
        let packet = NetworkPacket(type: "x", body: [
            "addresses": [["address": "+15550100"], ["address": "+15550101"]],
            "matrix": [[1, 2], [3]],
            "inner": ["list": ["a", "b"], "deep": ["flag": false, "n": 7]],
            "empty": [String](),
            "missing": Optional<String>.none as Any,
        ])
        let body = try #require(try wire(packet)["body"] as? [String: Any])
        #expect((body["addresses"] as? [[String: String]])?.map { $0["address"] } == ["+15550100", "+15550101"])
        #expect(body["matrix"] as? [[Int]] == [[1, 2], [3]])
        let inner = try #require(body["inner"] as? [String: Any])
        #expect(inner["list"] as? [String] == ["a", "b"])
        let deep = try #require(inner["deep"] as? [String: Any])
        #expect((deep["flag"] as? NSNumber).map(CFGetTypeID) == CFBooleanGetTypeID())
        #expect((deep["n"] as? NSNumber).map(CFGetTypeID) != CFBooleanGetTypeID())
        #expect((body["empty"] as? [Any])?.isEmpty == true)
        #expect(body["missing"] is NSNull)
    }

    @Test func writesTheHeaderFields() throws {
        var plain = NetworkPacket(type: "kdeconnect.ping")
        plain.id = 1_733_650_000_123
        let json = try wire(plain)
        #expect((json["id"] as? NSNumber)?.int64Value == 1_733_650_000_123)
        #expect(json["type"] as? String == "kdeconnect.ping")
        #expect((json["body"] as? [String: Any])?.isEmpty == true)
        #expect(json["payloadSize"] == nil)
        #expect(json["payloadTransferInfo"] == nil)

        let offer = NetworkPacket(type: "kdeconnect.share.request", body: ["filename": "a.txt"],
                                  payloadSize: 5_000_000_000, payloadTransferInfo: ["port": 1739])
        let offered = try wire(offer)
        #expect((offered["payloadSize"] as? NSNumber)?.int64Value == 5_000_000_000)
        #expect((offered["payloadTransferInfo"] as? [String: Any])?["port"] as? Int == 1739)
        let back = try NetworkPacket.unserialize(from: try offer.serialize())
        #expect(back.payloadSize == 5_000_000_000)
        #expect(back.payloadPort == 1739)
        #expect(back.id == offer.id)
    }

    @Test func refusesNumbersJSONCannotHold() {
        #expect(throws: (any Error).self) { try NetworkPacket(type: "x", body: ["v": Double.nan]).serialize() }
        #expect(throws: (any Error).self) { try NetworkPacket(type: "x", body: ["v": [Double.infinity]]).serialize() }
    }

    @Test func acceptsAnIDSentAsText() throws {
        #expect(try NetworkPacket.unserialize(from: Data(#"{"id":"6","type":"x","body":{}}"#.utf8)).id == 6)
    }

    @Test func rejectsPacketsWithoutTheirFields() {
        #expect(throws: (any Error).self) { try NetworkPacket.unserialize(from: Data(#"{"type":"x","body":{}}"#.utf8)) }
        #expect(throws: (any Error).self) { try NetworkPacket.unserialize(from: Data(#"[1,2]"#.utf8)) }
    }
}
