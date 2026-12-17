//
//  ShareSendTests.swift
//  PairfoilTests
//
//  Cancelling, unpairing and a phone that leaves, while files are on their
//  way in either direction. Nothing here puts up a banner: the plugin's
//  notifications are collected instead.
//

import Foundation
import Testing
import UserNotifications
@testable import Pairfoil

@MainActor
struct ShareSendTests {
    private final class Banners {
        var requests: [UNNotificationRequest] = []
    }

    private let banners = Banners()

    private func makePlugin(batchIdleLimit: Duration = .seconds(60)) -> SharePlugin {
        SharePlugin(batchIdleLimit: batchIdleLimit) { [banners] in banners.requests.append($0) }
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pairfoil-share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func files(_ names: [String], in root: URL) throws -> [URL] {
        try names.map {
            let url = root.appendingPathComponent($0)
            try Data("hello".utf8).write(to: url)
            return url
        }
    }

    private func waitUntil(_ limit: Duration = .seconds(15), _ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + limit
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// A connection nobody answers on: an upload offered over it waits.
    private func silentConnection() -> DeviceConnection {
        DeviceConnection(host: "127.0.0.1", port: 1, isOutgoing: true)
    }

    private func target(_ id: String, wait: TimeInterval = 0.3, connection: DeviceConnection?) -> SharePlugin.SendTarget {
        SharePlugin.SendTarget(deviceId: id, deviceName: "Pixel", currentConnection: { _ in connection },
                               phoneStorage: { nil }, reconnectWait: wait)
    }

    // MARK: - Sending

    /// The cancel used to take a lock it already held, and never came back.
    /// It's called off the main thread so that it would fail here, not hang.
    @Test func cancellingAFileBeingSentReturnsAndEndsItAsCancelled() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let plugin = makePlugin()
        plugin.send(try files(["a.txt"], in: root), to: target("phone", connection: silentConnection()))
        #expect(try await waitUntil { plugin.transfers.count == 1 })
        let row = try #require(plugin.transfers.first)
        // Long enough for the upload to be waiting for the phone.
        try await Task.sleep(for: .milliseconds(300))

        let returned = OnceFlag()
        Thread.detachNewThread {
            plugin.cancelTransfer(id: row.id)
            _ = returned.take()
        }
        #expect(try await waitUntil { plugin.transfers.first?.status == .cancelled })
        #expect(!returned.take(), "cancelTransfer didn't return")
        // The upload's own failure lands later and changes nothing.
        try await Task.sleep(for: .milliseconds(200))
        #expect(plugin.transfers.first?.status == .cancelled)
    }

    @Test func theFirstEndCounts() {
        func item() -> TransferItem {
            TransferItem(deviceId: "phone", deviceName: "Pixel", filename: "a", totalBytes: 5, direction: .outgoing, status: .transferring)
        }
        var cancelledFirst = item()
        cancelledFirst.end(.cancelled)
        cancelledFirst.end(.failed("reset"))
        cancelledFirst.complete(bytes: 5)
        #expect(cancelledFirst.status == .cancelled)
        var failedFirst = item()
        failedFirst.end(TransferStatus(failure: PayloadError.cancelled))
        failedFirst.end(.cancelled)
        #expect(failedFirst.status == .cancelled)
        var done = item()
        done.complete(bytes: 5)
        done.end(.cancelled)
        #expect(done.status == .completed)
    }

    @Test func aPhoneThatLeftEndsTheWholeSendAndListsEveryFile() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let plugin = makePlugin()
        let started = ContinuousClock.now
        plugin.send(try files(["a", "b", "c", "d"], in: root), to: target("phone", connection: nil))
        #expect(try await waitUntil { plugin.transfers.filter { $0.status != .transferring }.count == 4 })
        #expect(ContinuousClock.now - started < .seconds(10))
        #expect(plugin.transfers.allSatisfy { $0.status == .failed(ShareRefusal.disconnected(name: "Pixel").title) })
    }

    @Test func onlyAPhoneThatIsGoneOrSilentEndsTheRest() {
        #expect(SharePlugin.endsSend(SharePlugin.SendProblem.phoneGone(name: "Pixel")))
        #expect(SharePlugin.endsSend(PayloadError.connectionTimeout))
        #expect(!SharePlugin.endsSend(PayloadError.socketFailure(ECONNRESET)))
        #expect(!SharePlugin.endsSend(PayloadError.cancelled))
    }

    /// Changing from Wi-Fi to Tailscale: gone for a moment, then back on
    /// another connection.
    @Test func waitsForAPhoneThatIsReconnecting() async throws {
        let plugin = makePlugin(), connection = silentConnection(), back = Date().addingTimeInterval(0.6)
        let target = SharePlugin.SendTarget(deviceId: "phone", deviceName: "Pixel",
                                            currentConnection: { _ in Date() > back ? connection : nil },
                                            phoneStorage: { nil }, reconnectWait: 10)
        let found = await Task.detached { plugin.liveConnection(of: target, job: SendJob()) }.value
        #expect(found === connection)
    }

    @Test func onePhoneDoesNotHoldUpAnother() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let plugin = makePlugin()
        let urls = try files(["a"], in: root)
        plugin.send(urls, to: target("gone", wait: 60, connection: nil))
        plugin.send(urls, to: target("here", wait: 0, connection: nil))
        #expect(try await waitUntil { plugin.transfers.contains { $0.deviceId == "here" && $0.status != .transferring } })
        #expect(plugin.transfers.first { $0.deviceId == "gone" }?.status == .transferring)
        plugin.forget(deviceId: "gone")
    }

    @Test func unpairingStopsTheSendAndLeavesNoRows() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let plugin = makePlugin()
        plugin.send(try files(["a", "b", "c"], in: root), to: target("phone", wait: 60, connection: nil))
        #expect(try await waitUntil { plugin.transfers.count == 1 })
        plugin.forget(deviceId: "phone")
        #expect(plugin.transfers.isEmpty)
        try await Task.sleep(for: .milliseconds(600))
        #expect(plugin.transfers.isEmpty)
    }

    // MARK: - Receiving

    private func packet(_ name: String, files: Int = 1) -> NetworkPacket {
        NetworkPacket(type: PacketType.shareRequest, body: ["filename": name, "numberOfFiles": files, "totalPayloadSize": 5 * files],
                      payloadSize: 5, payloadTransferInfo: ["port": 1739])
    }

    /// Announces a file and hands over its finished download.
    private func receive(_ packet: NetworkPacket, with plugin: SharePlugin, in root: URL) throws {
        let download = root.appendingPathComponent(UUID().uuidString)
        try Data("photo".utf8).write(to: download)
        plugin.downloaded(download, packet: packet, deviceId: "phone", deviceName: "Pixel", into: root.appendingPathComponent("Received"))
    }

    private func receivedFolder(in root: URL) throws -> URL {
        let url = root.appendingPathComponent("Received", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aReceivedFileIsSavedAndToldAbout() async throws {
        let root = try folder(), received = try receivedFolder(in: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let plugin = makePlugin(), packet = packet("a.txt")
        plugin.announced(packet, deviceId: "phone", deviceName: "Pixel")
        try receive(packet, with: plugin, in: root)
        #expect(try await waitUntil { plugin.transfers.first?.status == .completed && !banners.requests.isEmpty })
        #expect(FileManager.default.fileExists(atPath: received.appendingPathComponent("a.txt").path))
    }

    /// Cancelled, or the phone unpaired, after the download and before the
    /// file is in its place.
    @Test(arguments: [true, false])
    func aFileStoppedWhileItIsSavedLeavesNothing(byUnpairing: Bool) async throws {
        let root = try folder(), received = try receivedFolder(in: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let plugin = makePlugin(), packet = packet("a.txt")
        plugin.announced(packet, deviceId: "phone", deviceName: "Pixel")
        let row = try #require(plugin.transfers.first)
        try receive(packet, with: plugin, in: root)
        // Still in the same turn of the main thread: the save can't have been reported.
        if byUnpairing { plugin.forget(deviceId: "phone") } else { plugin.cancelTransfer(id: row.id) }
        try await Task.sleep(for: .milliseconds(700))
        #expect(plugin.transfers.map(\.status) == (byUnpairing ? [] : [.cancelled]))
        #expect(banners.requests.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: received.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["Received"])
    }

    @Test func aBatchWhoseNextFileNeverComesIsClosed() async throws {
        let root = try folder()
        _ = try receivedFolder(in: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let plugin = makePlugin(batchIdleLimit: .milliseconds(400)), first = packet("a.txt", files: 3)
        plugin.announced(first, deviceId: "phone", deviceName: "Pixel")
        // One on its way keeps it open, however long it takes.
        try await Task.sleep(for: .milliseconds(600))
        #expect(plugin.incomingBatches["phone"] != nil)
        try receive(first, with: plugin, in: root)
        #expect(try await waitUntil { plugin.incomingBatches["phone"] == nil })
        #expect(try await waitUntil { banners.requests.last?.content.categoryIdentifier == SharePlugin.receivedCategory })
    }
}
