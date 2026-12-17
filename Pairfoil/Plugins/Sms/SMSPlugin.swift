//
//  SMSPlugin.swift
//  Pairfoil
//
//  Plugin for viewing and replying to SMS conversations from macOS.
//

import AppKit
import Foundation
import Combine

final class SMSPlugin: ObservableObject, PairfoilPlugin {

    let supportedPacketTypes = [PacketType.smsMessages, PacketType.smsAttachmentFile]

    /// By device, then thread: thread IDs are only unique on one phone, and
    /// with two phones a reply must reach the right one.
    @Published private(set) var conversations: [String: [Int64: SMSConversation]] = [:] {
        didSet { revision &+= 1 }
    }
    /// Changes whenever conversations do, so a reader can skip re-sorting
    /// when nothing changed.
    private(set) var revision = 0

    /// Which texts were read on this Mac. The phone can't be told.
    let readState: SMSReadStateStore

    /// Holds one folder of fetched attachments per device.
    nonisolated let attachmentsRoot: URL
    private let trustStore: TrustStore
    /// RCS chats rebuilt from the phone's notifications, for devices that
    /// have them turned on.
    let rcsChats: RCSChatStore

    /// Tests pass their own `readState`, `attachmentsRoot`, `trustStore`
    /// and `rcsChats` so they never touch the real ones.
    init(readState: SMSReadStateStore = .shared, attachmentsRoot: URL = DeviceStorage.standard.attachmentsRoot,
         trustStore: TrustStore = .shared,
         rcsChats: RCSChatStore = RCSChatStore(root: DeviceStorage.standard.rcsChatsRoot, defaults: .standard)) {
        self.readState = readState
        self.attachmentsRoot = attachmentsRoot
        self.trustStore = trustStore
        self.rcsChats = rcsChats
        // Readers rebuild the threads when the revision changes.
        rcsChats.onChange = { [weak self] _ in
            self?.objectWillChange.send()
            self?.revision &+= 1
        }
    }

    // MARK: - RCS chats

    /// The device's threads as Messages shows them: the SMS store's, with
    /// its RCS chats added (see RCSThreads).
    func displayedConversations(for deviceId: String, contacts: ContactBook) -> [Int64: SMSConversation] {
        RCSThreads.merging(rcsChats.chats(for: deviceId), into: conversations[deviceId] ?? [:], contacts: contacts)
    }

    /// A notification from Google Messages or Samsung Messages arrived or
    /// changed. Kept only from paired devices with the setting on.
    func handleMessagingNotification(_ notification: PhoneNotification) {
        guard trustStore.isTrusted(deviceId: notification.deviceId),
              rcsChats.isEnabled(notification.deviceId),
              let update = RCSNotifications.chatUpdate(from: notification) else { return }
        rcsChats.apply(update, deviceId: notification.deviceId)
    }

    func messagingNotificationRemoved(id: String, deviceId: String) {
        rcsChats.notificationRemoved(id, deviceId: deviceId)
    }

    /// Marks every message loaded in a thread read on this Mac, so it stays
    /// read across reconnects and restarts. Texts that arrive later are
    /// unread again.
    func markThreadRead(threadId: Int64, deviceId: String) {
        guard let messages = conversations[deviceId]?[threadId]?.messages,
              readState.markRead(deviceId: deviceId, threadId: threadId, messages: messages) else { return }
        // Readers recount when the revision changes.
        objectWillChange.send()
        revision &+= 1
    }

    /// Forgets a device that's been unpaired: its conversations, what was
    /// read, attachments waiting to open, and the attachments fetched from it.
    func forget(deviceId: String) {
        // Messages parsed but not merged yet. parseQueue never waits on the
        // main thread, so waiting on it here can't deadlock.
        Self.parseQueue.sync { pending[deviceId] = nil }
        if conversations[deviceId] != nil { conversations[deviceId] = nil }
        attachmentsToOpen[deviceId] = nil
        threadsRequested[deviceId] = nil
        retriedFailures[deviceId] = nil
        readState.removeDevice(deviceId)
        rcsChats.forget(deviceId: deviceId)
        try? FileManager.default.removeItem(at: attachmentDirectory(for: deviceId))
    }

    /// Asks on every connect: the phone sends new messages as they arrive
    /// only once it has been asked for messages since it connected, and the
    /// answer fills the unread counts. A swapped connection keeps the phone's
    /// side as it was, so that needs nothing (see onConnectionReplaced).
    /// This is the one automatic ask for every conversation: the Messages
    /// page no longer asks each time it's shown. On Android the answer is a
    /// packet per thread, so a phone with thousands of threads streams for
    /// minutes; asking again on every visit sent all of it again.
    func onConnected(connection: DeviceConnection) {
        if let deviceId = connection.peerDeviceInfo?.deviceId {
            noteConnected(deviceId: deviceId)
            rcsChats.preload(deviceId)
        }
        requestAllConversations(connection: connection)
    }

    /// Threads whose newest messages were asked for since the phone last
    /// connected, by device.
    private var threadsRequested: [String: Set<Int64>] = [:]

    /// A new connection: threads are asked for again when next opened, for
    /// anything the phone held while it was away.
    func noteConnected(deviceId: String) {
        threadsRequested[deviceId] = nil
    }

    /// Whether opening a thread should ask the phone for its newest messages:
    /// the first time per connection only. After that the phone sends new
    /// texts by itself, so asking again on every visit to the thread only
    /// re-sent the same 50 messages.
    func shouldRequestNewest(threadId: Int64, deviceId: String) -> Bool {
        threadsRequested[deviceId, default: []].insert(threadId).inserted
    }

    /// A thread was opened: fetch its newest messages if this connection
    /// hasn't yet.
    func openThread(threadId: Int64, connection: DeviceConnection) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId,
              shouldRequestNewest(threadId: threadId, deviceId: deviceId) else { return }
        requestConversation(threadId: threadId, connection: connection)
    }

    /// Its state belongs to the device, not the connection, and is kept.
    func onConnectionReplaced(old: DeviceConnection, new: DeviceConnection) {}

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        if packet.type == PacketType.smsMessages, let deviceId = connection.peerDeviceInfo?.deviceId {
            handleBatchMessages(packet: packet, deviceId: deviceId)
        }
    }

    /// Where a device's attachments are kept once fetched, so each is
    /// fetched once. A folder per device, so unpairing one deletes exactly
    /// its attachments: the phone names them by an identifier of its own,
    /// which says nothing about which phone sent them.
    nonisolated func attachmentDirectory(for deviceId: String) -> URL {
        attachmentsRoot.appendingPathComponent(DeviceStorage.folderName(for: deviceId), isDirectory: true)
    }

    /// The file for an attachment; `uniqueIdentifier` comes from the phone, so
    /// it's only ever used sanitised.
    nonisolated static func attachmentURL(for uniqueIdentifier: String, in directory: URL) -> URL {
        directory.appendingPathComponent(SafeFilename.sanitize(uniqueIdentifier, fallback: "attachment"))
    }

    /// Before attachments were kept per device they all sat in the root,
    /// where unpairing one phone couldn't tell its files from another's.
    /// They are only a cache (fetched again when opened), so they go.
    nonisolated static func removeUnsortedAttachments(in attachmentsRoot: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: attachmentsRoot, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for item in items where (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
            try? FileManager.default.removeItem(at: item)
        }
    }

    /// Attachments clicked before they'd arrived, opened when they do, by device.
    private var attachmentsToOpen: [String: Set<String>] = [:]

    func handlePayload(connection: DeviceConnection, packet: NetworkPacket, fileURL payloadURL: URL) {
        guard packet.type == PacketType.smsAttachmentFile, let deviceId = connection.peerDeviceInfo?.deviceId,
              let identifier = packet.string(for: "filename"), !identifier.isEmpty else { return }
        // The phone names the attachment only by its identifier, not its
        // conversation, so every conversation of this phone is searched.
        let fileURL: URL
        do {
            fileURL = try Self.storeAttachment(payloadURL, as: identifier, in: attachmentDirectory(for: deviceId),
                                               from: connection.peerDeviceInfo?.deviceName ?? "Device")
        } catch {
            // Not the error itself, which names the file.
            let error = error as NSError
            PairfoilLog("[SMSPlugin] Failed to save an attachment: \(error.domain) \(error.code)")
            return
        }
        let threads = conversations[deviceId] ?? [:]
        let attached = Self.attaching(fileURL, to: identifier, in: threads)
        // Only when a message changed: every write redraws the threads.
        if attached != threads { conversations[deviceId] = attached }
        if attachmentsToOpen[deviceId]?.remove(identifier) != nil { NSWorkspace.shared.open(fileURL) }
    }

    /// Moves a fetched attachment into place, marked as downloaded so
    /// Gatekeeper checks it before it's opened, as with shared files.
    nonisolated static func storeAttachment(_ payloadURL: URL, as identifier: String, in directory: URL,
                                            from deviceName: String) throws -> URL {
        let fileURL = attachmentURL(for: identifier, in: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: fileURL)
        try FileManager.default.moveItem(at: payloadURL, to: fileURL)
        Quarantine.mark(fileURL, from: deviceName)
        return fileURL
    }

    /// Points every attachment with this identifier, in any conversation,
    /// at the fetched file.
    nonisolated static func attaching(_ fileURL: URL, to identifier: String,
                          in threads: [Int64: SMSConversation]) -> [Int64: SMSConversation] {
        var threads = threads
        for (threadId, var conversation) in threads {
            var changed = false
            for m in conversation.messages.indices {
                for a in conversation.messages[m].attachments.indices
                where conversation.messages[m].attachments[a].uniqueIdentifier == identifier {
                    conversation.messages[m].attachments[a].localURL = fileURL
                    changed = true
                }
            }
            if changed { threads[threadId] = conversation }
        }
        return threads
    }

    /// Opens an attachment, fetching it from the phone first if needed.
    func openAttachment(_ attachment: SMSAttachment, deviceId: String, connection: DeviceConnection?) {
        let fileURL = Self.attachmentURL(for: attachment.uniqueIdentifier, in: attachmentDirectory(for: deviceId))
        if FileManager.default.fileExists(atPath: fileURL.path) {
            NSWorkspace.shared.open(fileURL)
        } else if let connection, attachment.partId >= 0 {
            // A negative part is one sent from here, which the phone can't
            // be asked for until it reports the message itself.
            attachmentsToOpen[deviceId, default: []].insert(attachment.uniqueIdentifier)
            requestAttachment(partId: attachment.partId, uniqueIdentifier: attachment.uniqueIdentifier, connection: connection)
        }
    }

    // MARK: - Actions

    func requestAllConversations(connection: DeviceConnection) {
        let packet = NetworkPacket(type: PacketType.smsRequestConversations)
        connection.send(packet: packet)
        PairfoilLog("[SMSPlugin] Requested all SMS conversations")
    }

    /// Asks for a thread's messages. A negative `rangeStartTimestamp` means
    /// the newest ones; otherwise the phone returns messages older than it
    /// (milliseconds since 1970). 0 asked for messages from before 1970, which
    /// is why only each thread's latest message ever showed.
    func requestConversation(threadId: Int64, rangeStartTimestamp: Int64 = -1, numberToRequest: Int = 50, connection: DeviceConnection) {
        let packet = NetworkPacket(
            type: PacketType.smsRequestConversation,
            body: [
                "threadID": threadId,
                "rangeStartTimestamp": rangeStartTimestamp,
                "numberToRequest": numberToRequest
            ]
        )
        connection.send(packet: packet)
        PairfoilLog("[SMSPlugin] Requested conversation \(threadId)")
    }

    /// The page before the oldest message loaded, growing like desktop KDE
    /// Connect's: as many as are already loaded, at least 50.
    func requestEarlierMessages(threadId: Int64, connection: DeviceConnection) {
        let deviceId = connection.peerDeviceInfo?.deviceId ?? ""
        let loaded = conversations[deviceId]?[threadId]?.messages ?? []
        guard let page = Self.earlierPage(before: loaded) else {
            requestConversation(threadId: threadId, connection: connection)
            return
        }
        requestConversation(threadId: threadId, rangeStartTimestamp: page.start, numberToRequest: page.count, connection: connection)
    }

    /// The page before the oldest loaded message: starting there, as many as
    /// are loaded, at least 50. Nil when nothing is loaded yet.
    nonisolated static func earlierPage(before loaded: [SMSMessage]) -> (start: Int64, count: Int)? {
        guard let oldest = loaded.map(\.date).min() else { return nil }
        return (Int64(oldest.timeIntervalSince1970 * 1000), max(50, loaded.count))
    }

    func requestAttachment(partId: Int64, uniqueIdentifier: String, connection: DeviceConnection) {
        let packet = NetworkPacket(
            type: PacketType.smsRequestAttachment,
            body: [
                "part_id": partId,
                "unique_identifier": uniqueIdentifier
            ]
        )
        connection.send(packet: packet)
    }

    /// Sends from SIM `subId` when given, else the one the conversation uses.
    /// With `attachments`, or more than one address, the phone sends an MMS.
    /// `replacing` names a failed text this sends again: it leaves the thread
    /// as the new copy goes in, so the conversation shows one attempt.
    func sendSMS(text: String, to addresses: [String], threadId: Int64? = nil, subId: Int64? = nil,
                 attachments: [OutgoingAttachment] = [], replacing failedId: String? = nil,
                 connection: DeviceConnection) {
        guard !text.isEmpty || !attachments.isEmpty, !addresses.isEmpty else { return }

        // Reply from the SIM the conversation uses, as desktop KDE Connect
        // does. Without it the phone sends from its default SMS SIM, and a
        // dual-SIM phone set to "Ask every time" has none, so nothing is sent.
        // Only a SIM the phone reports now counts, and only when it has more
        // than one: old messages can name a SIM that has since been replaced,
        // and the phone silently drops a message for a SIM it doesn't have.
        let activeSIMs = connection.peerDeviceInfo
            .flatMap { PairfoilService.shared.connectivityReportPlugin.subscriptions[$0.deviceId] }
            .map { Set($0.keys) } ?? []
        let deviceId = connection.peerDeviceInfo?.deviceId ?? ""
        let conversationSubId = threadId.flatMap { conversations[deviceId]?[$0]?.messages.last(where: { $0.subId != nil })?.subId }
        let chosenSubId = (subId ?? conversationSubId).flatMap { activeSIMs.count > 1 && activeSIMs.contains($0) ? $0 : nil }
        let packet = NetworkPacket(type: PacketType.smsRequest,
                                   body: MMSAttachments.requestBody(text: text, addresses: addresses, subId: chosenSubId,
                                                                    attachments: attachments))
        connection.send(packet: packet)
        PairfoilLog("[SMSPlugin] Dispatched SMS to \(addresses.count) recipient(s) with \(attachments.count) attachment(s),"
            + " SIM \(chosenSubId.map(String.init) ?? "default")"
            + " (asked for \((subId ?? conversationSubId).map(String.init) ?? "none"), phone has \(activeSIMs.sorted()))")

        // Optimistically add to local messages
        if let targetThreadId = threadId {
            var optimisticMessage = SMSMessage.sending(text, to: addresses, threadId: targetThreadId,
                                                       subId: subId ?? conversationSubId, attachments: attachments)
            if !attachments.isEmpty, let assignedId = optimisticMessage.assignedId {
                optimisticMessage.attachments = keepSent(attachments, as: optimisticMessage.attachments, deviceId: deviceId)
                rememberFiles(attachments, for: assignedId)
            }
            if var conv = conversations[deviceId]?[targetThreadId] {
                if let failedId {
                    // The phone still holds the failed copy and reports it on
                    // every resync; remembered so it doesn't come back.
                    if let key = conv.messages.first(where: { $0.id == failedId })?.phoneKey {
                        retriedFailures[deviceId, default: []].insert(key)
                    }
                    conv.messages = Self.retrying(failedId, with: optimisticMessage, in: conv.messages)
                } else {
                    conv.messages.append(optimisticMessage)
                }
                conversations[deviceId, default: [:]][targetThreadId] = conv
            }
        }
    }

    /// Sends a text that didn't go out again: the same words and files, to
    /// everyone in its conversation, from the SIM it was meant to go from.
    func retry(messageId: String, threadId: Int64, connection: DeviceConnection) {
        let deviceId = connection.peerDeviceInfo?.deviceId ?? ""
        guard let thread = conversations[deviceId]?[threadId],
              let failed = thread.messages.first(where: { $0.id == messageId }),
              canRetry(failed) else { return }
        // The conversation's addresses rather than the message's: in a group
        // the retry goes to everyone, as the reply it was.
        let addresses = thread.addresses.isEmpty ? failed.addresses : thread.addresses
        let files = failed.assignedId.flatMap { sentFiles[$0] } ?? []
        sendSMS(text: failed.body, to: addresses, threadId: threadId, subId: failed.subId,
                attachments: failed.attachments.isEmpty ? [] : files, replacing: failed.id, connection: connection)
    }

    /// Failed texts sent again, by device. The phone keeps the failed copy,
    /// so without this every resync would bring it back beside the retry.
    /// For the session only: after a restart a failed copy shows again.
    private var retriedFailures: [String: Set<SMSMessage.PhoneKey>] = [:]

    /// The files of recent MMS sent from here, by the sent copy's assigned
    /// ID, which the phone's copy keeps: the phone hands back only previews,
    /// so a failed MMS can be sent again only from these.
    private var sentFiles: [String: [OutgoingAttachment]] = [:]
    private var sentFilesOrder: [String] = []
    /// Up to 1 MB each, so only the latest few are kept.
    private static let sentFilesKept = 20

    private func rememberFiles(_ attachments: [OutgoingAttachment], for assignedId: String) {
        sentFiles[assignedId] = attachments
        sentFilesOrder.append(assignedId)
        while sentFilesOrder.count > Self.sentFilesKept { sentFiles[sentFilesOrder.removeFirst()] = nil }
    }

    /// Writes what was sent where fetched attachments are kept, so the copy
    /// shown while sending opens like any other attachment.
    private func keepSent(_ attachments: [OutgoingAttachment], as shown: [SMSAttachment],
                          deviceId: String) -> [SMSAttachment] {
        let directory = attachmentDirectory(for: deviceId)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return zip(attachments, shown).map { file, attachment in
            var attachment = attachment
            let url = Self.attachmentURL(for: attachment.uniqueIdentifier, in: directory)
            if (try? file.data.write(to: url, options: .atomic)) != nil { attachment.localURL = url }
            return attachment
        }
    }

    /// Whether a failed text can be sent again from here: one with files
    /// only while their originals are still held.
    func canRetry(_ message: SMSMessage) -> Bool {
        Self.canRetry(message, hasFiles: message.assignedId.map { sentFiles[$0] != nil } ?? false)
    }

    /// A failed text can be sent again when there's something to send: its
    /// words, or its files when `hasFiles`.
    nonisolated static func canRetry(_ message: SMSMessage, hasFiles: Bool = false) -> Bool {
        message.isFailed && (message.attachments.isEmpty ? !message.body.isEmpty : hasFiles)
    }

    /// The thread after a retry: the failed copy gone and the new attempt at
    /// the end, where a text just sent belongs.
    nonisolated static func retrying(_ failedId: String, with sending: SMSMessage,
                                     in messages: [SMSMessage]) -> [SMSMessage] {
        messages.filter { $0.id != failedId } + [sending]
    }

    /// What the phone reported, less the failed copies that were sent again.
    nonisolated static func droppingRetried(_ messages: [SMSMessage],
                                            retried: Set<SMSMessage.PhoneKey>) -> [SMSMessage] {
        guard !retried.isEmpty else { return messages }
        return messages.filter { message in message.phoneKey.map { !retried.contains($0) } ?? true }
    }

    // MARK: - Internal Message Parsing

    /// Parsing, and checking the disk for fetched attachments, happens here
    /// rather than on the main thread, where packets are delivered.
    nonisolated private static let parseQueue = DispatchQueue(label: "com.harshmandan.pairfoil.sms-parse", qos: .utility)

    /// Internal so tests can feed messages without a connection.
    func handleBatchMessages(packet: NetworkPacket, deviceId: String) {
        // Safe to hand to parseQueue: plain JSON values from this packet
        // alone, not touched here again (why NetworkPacket is Sendable too).
        nonisolated(unsafe) let rawMessages = packet.objectArray(for: "messages")
        guard !rawMessages.isEmpty else { return }
        let directory = attachmentDirectory(for: deviceId)
        Self.parseQueue.async { self.merge(Self.parse(rawMessages, attachmentsIn: directory), deviceId: deviceId) }
    }

    nonisolated private static func parse(_ rawMessages: [[String: Any]], attachmentsIn directory: URL) -> [SMSMessage] {
        var parsedMessages: [SMSMessage] = []
        for raw in rawMessages {
            if var msg = SMSMessage.from(dictionary: raw) {
                for index in msg.attachments.indices {
                    let url = Self.attachmentURL(for: msg.attachments[index].uniqueIdentifier, in: directory)
                    if FileManager.default.fileExists(atPath: url.path) { msg.attachments[index].localURL = url }
                }
                parsedMessages.append(msg)
            }
        }
        return parsedMessages
    }

    /// Messages parsed but not yet merged, by device. nonisolated(unsafe) is
    /// safe for both because they are used on parseQueue only.
    nonisolated(unsafe) private var pending: [String: [SMSMessage]] = [:]
    nonisolated(unsafe) private var isFlushScheduled = false
    /// How long parsed messages wait for more before they're merged. A phone
    /// sends each conversation in its own packet when asked for them all,
    /// about 80-100 ms apart, so without this a sync re-sorted and redrew the
    /// whole list per packet. 300 ms gathers several and is too short to see
    /// on a new text.
    nonisolated private static let batchWindow: TimeInterval = 0.3

    /// Called on parseQueue: holds messages briefly so a burst merges once.
    nonisolated private func merge(_ parsedMessages: [SMSMessage], deviceId: String) {
        guard !parsedMessages.isEmpty else { return }
        pending[deviceId, default: []] += parsedMessages
        guard !isFlushScheduled else { return }
        isFlushScheduled = true
        Self.parseQueue.asyncAfter(deadline: .now() + Self.batchWindow) { [weak self] in
            guard let self else { return }
            let batch = self.pending
            self.pending = [:]
            self.isFlushScheduled = false
            for (deviceId, messages) in batch { self.publish(messages, deviceId: deviceId) }
        }
    }

    nonisolated private func publish(_ parsedMessages: [SMSMessage], deviceId: String) {
        let byThread = Dictionary(grouping: parsedMessages, by: \.threadId)
        DispatchQueue.main.async {
            // A batch parsed before the device was unpaired can land after
            // it was forgotten; it mustn't bring its texts back.
            guard self.trustStore.isTrusted(deviceId: deviceId) else { return }
            let threads = self.conversations[deviceId] ?? [:]
            var byThread = byThread
            if let retried = self.retriedFailures[deviceId] {
                byThread = byThread.mapValues { Self.droppingRetried($0, retried: retried) }.filter { !$0.value.isEmpty }
            }
            let merged = Self.merging(byThread, into: threads)
            // A resync mostly re-sends what's already here. Publishing that
            // anyway bumped the revision, so every thread was re-sorted and
            // redrawn for nothing.
            guard merged != threads else { return }
            self.conversations[deviceId] = merged
            // Google Messages notifies texts as it does RCS; once the text
            // is in the SMS store, the chat's copy of it goes.
            self.rcsChats.dropSMSCopies(deviceId: deviceId, threads: merged.values,
                                        contacts: PairfoilService.shared.contactsPlugin.books[deviceId] ?? ContactBook())
            PairfoilLog("[SMSPlugin] Processed \(parsedMessages.count) messages across \(merged.count) threads")
        }
    }

    /// Each thread merged once per batch. A thread is written only when its
    /// messages or addresses changed, so a resync that brings nothing new
    /// returns threads equal to the ones given.
    nonisolated static func merging(_ byThread: [Int64: [SMSMessage]],
                                    into threads: [Int64: SMSConversation]) -> [Int64: SMSConversation] {
        var threads = threads
        for (threadId, incoming) in byThread {
            let existing = threads[threadId]
            var conversation = existing ?? SMSConversation(threadId: threadId, addresses: incoming[0].addresses)
            if conversation.addresses.isEmpty, let addresses = incoming.first(where: { !$0.addresses.isEmpty })?.addresses {
                conversation.addresses = addresses
            }
            conversation.messages = merging(incoming, into: conversation.messages)
            if conversation != existing { threads[threadId] = conversation }
        }
        return threads
    }

    /// Adds messages the phone reported, or replaces the copies already there.
    /// Messages are matched by the phone's own ID, so two real texts with the
    /// same words a second apart both stay. One Pairfoil added while sending
    /// is replaced when the phone reports it.
    ///
    /// The batch is merged oldest first. Messages are found by key
    /// through an index built once, and the thread is sorted once at the end,
    /// so a large page costs about as much as its length, not its square.
    nonisolated static func merging(_ incoming: [SMSMessage], into messages: [SMSMessage]) -> [SMSMessage] {
        var messages = messages
        /// The phone's copy in place of the one held, keeping the held one's
        /// ID so its row isn't rebuilt. Left alone when nothing changed.
        func replace(at index: Int, with message: SMSMessage) {
            var message = message
            message.assignedId = messages[index].assignedId
            if messages[index] != message { messages[index] = message }
        }
        var indexByKey: [SMSMessage.PhoneKey: Int] = [:]
        for (index, message) in messages.enumerated() {
            if let key = message.phoneKey { indexByKey[key] = index }
        }
        for message in incoming {
            if let key = message.phoneKey {
                if let index = indexByKey[key] {
                    replace(at: index, with: message)
                } else if message.isOutgoing, !message.isDraft, let index = messages.firstIndex(where: {
                    $0.phoneId == nil && $0.isOutgoing && $0.body == message.body
                        && abs($0.date.timeIntervalSince(message.date)) < 120
                }) {
                    // The copy added while sending, now reported by the phone,
                    // possibly as failed. A draft with the same words isn't it.
                    replace(at: index, with: message)
                    indexByKey[key] = index
                } else {
                    indexByKey[key] = messages.count
                    messages.append(message)
                }
            } else {
                // A phone that doesn't send IDs: same words, same kind, within 2 s.
                let isCopy = messages.contains {
                    $0.body == message.body && $0.type == message.type && abs($0.date.timeIntervalSince(message.date)) < 2
                }
                if !isCopy { messages.append(message) }
            }
        }
        // Only when out of order: sorting could swap two messages with the
        // same date, which would read as a change and republish.
        if zip(messages, messages.dropFirst()).contains(where: { $0.date > $1.date }) {
            messages.sort { $0.date < $1.date }
        }
        return messages
    }
}
