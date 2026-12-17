//
//  RCSChatTests.swift
//  PairfoilTests
//
//  RCS chats rebuilt from Google Messages and Samsung Messages
//  notifications: which notifications count, how a chat is keyed and its
//  senders read, what's new in an update, how texts the SMS store already
//  has are left out, where a chat goes among the threads, how a reply is
//  sent, and what's kept on disk.
//

import Foundation
import Testing
@testable import Pairfoil

private let google = "com.google.android.apps.messaging"
private let samsung = "com.samsung.android.messaging"
private let start = Date(timeIntervalSince1970: 1_800_000_000)

/// A notification as KDE Connect sends one, through the real parser.
private func notification(package: String = google, tag: Int = 1, title: String, text: String = "",
                          groupName: String? = nil, conversation: [(String, String)] = [],
                          replyId: String? = "reply-1", date: Date = start, deviceId: String = "phone") -> PhoneNotification {
    let id = "0|\(package)|\(tag)|null|10123"
    var body: [String: Any] = ["id": id, "appName": "Messages", "title": title, "text": text,
                               "time": String(Int64(date.timeIntervalSince1970 * 1000))]
    if let groupName { body["groupName"] = groupName }
    if let replyId { body["requestReplyId"] = replyId }
    if !conversation.isEmpty { body["conversation"] = conversation.map { ["sender": $0.0, "content": $0.1] } }
    return NotificationPlugin.notification(from: NetworkPacket(type: PacketType.notification, body: body),
                                           id: id, deviceId: deviceId, image: nil)
}

private func update(_ notification: PhoneNotification) throws -> RCSChatUpdate {
    try #require(RCSNotifications.chatUpdate(from: notification))
}

struct RCSClassificationTests {
    @Test func takesChatNotificationsFromRCSAppsOnly() throws {
        #expect(RCSNotifications.chatUpdate(from: notification(title: "Alex", conversation: [("Alex", "Hi")])) != nil)
        #expect(RCSNotifications.chatUpdate(from: notification(package: samsung, title: "Alex", text: "Hi")) != nil)
        // Apps that can't carry RCS, and other apps altogether.
        #expect(RCSNotifications.chatUpdate(from: notification(package: "com.textra", title: "Alex", text: "Hi")) == nil)
        #expect(RCSNotifications.chatUpdate(from: notification(package: "com.whatsapp", title: "Alex", text: "Hi")) == nil)
    }

    @Test func skipsNoticesThatArentMessages() {
        // "Message not sent": no list of messages and no reply box.
        #expect(RCSNotifications.chatUpdate(from: notification(title: "Message not sent", text: "Tap to retry",
                                                               replyId: nil)) == nil)
        // Android 15's hidden content.
        #expect(RCSNotifications.chatUpdate(from: notification(title: "Alex",
                                                               text: "Sensitive notification content hidden")) == nil)
        #expect(RCSNotifications.chatUpdate(from: notification(title: "  ", text: "Hi")) == nil)
    }

    @Test func keysAPersonsChatByTheTitleThePhoneSent() throws {
        // The first line is the owner's own reply, which Pairfoil's list
        // shows as the title; the chat still belongs to Alex.
        let item = notification(title: "Alex Rivera", conversation: [("Unknown sender", "On my way"), ("Alex Rivera", "Great")])
        let chat = try update(item)
        #expect(chat.title == "Alex Rivera")
        #expect(!chat.isGroup)
        #expect(chat.key == RCSNotifications.key(package: google, isGroup: false, title: "alex rivera"))
        #expect(chat.lines.map(\.sender) == ["Unknown sender", "Alex Rivera"])
    }

    @Test func keysAGroupByItsNameWithoutTheUnreadCount() throws {
        let first = try update(notification(title: "Climbing", groupName: "Climbing",
                                            conversation: [("Sam", "Saturday?"), ("Jo", "In")]))
        let later = try update(notification(title: "Climbing (3)", groupName: "Climbing (3)",
                                             conversation: [("Sam", "Saturday?")]))
        #expect(first.isGroup)
        #expect(first.key == later.key)
        #expect(later.title == "Climbing")
        #expect(first.lines == [RCSLine(sender: "Sam", content: "Saturday?"), RCSLine(sender: "Jo", content: "In")])
        #expect(RCSNotifications.cleanTitle("(2)") == "(2)")
    }

    @Test func readsTheSenderOutOfAFlattenedGroupText() throws {
        let chat = try update(notification(title: "Climbing", text: "Jo: see you at 9: sharp", groupName: "Climbing"))
        #expect(chat.lines == [RCSLine(sender: "Jo", content: "see you at 9: sharp")])
        // A person's text is never split, colon or not.
        let person = try update(notification(title: "Alex", text: "Note: bring cash"))
        #expect(person.lines == [RCSLine(sender: "Alex", content: "Note: bring cash")])
        // Something that isn't a short name before the colon stays whole.
        #expect(RCSNotifications.splitSender("no colon here") == nil)
        #expect(RCSNotifications.splitSender(String(repeating: "x", count: 50) + ": hi") == nil)
    }
}

struct RCSChatUpdateTests {
    @Test func addsOnlyWhatsNewAndIgnoresAResend() throws {
        let one = try update(notification(title: "Alex", conversation: [("Alex", "Hi")]))
        var chat = RCSNotifications.applying(one, to: nil)
        #expect(chat.messages.map(\.body) == ["Hi"])

        let two = try update(notification(title: "Alex", conversation: [("Alex", "Hi"), ("Alex", "You there?")],
                                          date: start.addingTimeInterval(30)))
        chat = RCSNotifications.applying(two, to: chat)
        #expect(chat.messages.map(\.body) == ["Hi", "You there?"])
        #expect(chat.messages.allSatisfy { !$0.isOutgoing && !$0.read && $0.sender == "Alex" })

        // The phone resends what it shows on reconnect.
        #expect(RCSNotifications.applying(two, to: chat) == chat)
        // An older line dropped from the front: only the new one is added.
        let three = try update(notification(title: "Alex", conversation: [("Alex", "You there?"), ("Alex", "Call me")],
                                            date: start.addingTimeInterval(60)))
        chat = RCSNotifications.applying(three, to: chat)
        #expect(chat.messages.map(\.body) == ["Hi", "You there?", "Call me"])
        #expect(zip(chat.messages, chat.messages.dropFirst()).allSatisfy { $0.date < $1.date })
    }

    @Test func readsTheOwnersLinesAsSentAndSkipsTheEchoOfAReplyFromHere() throws {
        let first = try update(notification(title: "Alex", conversation: [("Alex", "Lunch?")]))
        var chat = RCSNotifications.applying(first, to: nil)
        chat = RCSNotifications.sending("Sure", in: chat, date: start.addingTimeInterval(5))
        // The phone adds the reply to the notification, under the owner.
        let echoed = try update(notification(title: "Alex", conversation: [("Alex", "Lunch?"), ("Unknown sender", "Sure")],
                                             date: start.addingTimeInterval(6)))
        chat = RCSNotifications.applying(echoed, to: chat)
        #expect(chat.messages.map(\.body) == ["Lunch?", "Sure"])
        #expect(chat.messages.last?.isOutgoing == true)

        // A line in a person's chat from someone else is the owner's,
        // whatever the phone calls them.
        let fromPhone = try update(notification(title: "Alex", conversation: [("Unknown sender", "Sure"), ("Ich", "12:30?")],
                                                date: start.addingTimeInterval(20)))
        chat = RCSNotifications.applying(fromPhone, to: chat)
        #expect(chat.messages.last?.body == "12:30?")
        #expect(chat.messages.last?.isOutgoing == true)
    }

    @Test func someoneKnownSayingTheSameWordsIsHeard() throws {
        // In a person's chat the sender is enough.
        var chat = RCSNotifications.applying(try update(notification(title: "Alex", conversation: [("Alex", "Lunch?")])), to: nil)
        chat = RCSNotifications.sending("ok", in: chat, date: start.addingTimeInterval(5))
        chat = RCSNotifications.applying(try update(notification(title: "Alex", conversation: [("Alex", "Lunch?"), ("Alex", "ok")],
                                                                 date: start.addingTimeInterval(9))), to: chat)
        #expect(chat.messages.map(\.body) == ["Lunch?", "ok", "ok"])
        #expect(chat.messages.map(\.isOutgoing) == [false, true, false])

        // In a group, someone who has written before.
        func group(_ lines: [(String, String)], at offset: TimeInterval) throws -> RCSChatUpdate {
            try update(notification(title: "Climbing", groupName: "Climbing", conversation: lines,
                                    date: start.addingTimeInterval(offset)))
        }
        var climbing = RCSNotifications.applying(try group([("Jo", "Saturday?")], at: 0), to: nil)
        climbing = RCSNotifications.sending("ok", in: climbing, date: start.addingTimeInterval(5))
        climbing = RCSNotifications.applying(try group([("Jo", "Saturday?"), ("Jo", "ok")], at: 9), to: climbing)
        #expect(climbing.messages.map(\.isOutgoing) == [false, true, false])
        // Someone new, where the phone names its owner in a way known here.
        climbing = RCSNotifications.applying(try group([("Jo", "ok"), ("Sam", "ok"), ("You", "ok")], at: 12), to: climbing)
        #expect(climbing.messages.map(\.sender) == ["Jo", nil, "Jo", "Sam"])
        // In another language the owner's echo, under a name never seen, is still an echo.
        var german = RCSNotifications.applying(try group([("Jo", "Samstag?")], at: 0), to: nil)
        german = RCSNotifications.sending("ok", in: german, date: start.addingTimeInterval(5))
        german = RCSNotifications.applying(try group([("Jo", "Samstag?"), ("Unbekannt", "ok")], at: 6), to: german)
        #expect(german.messages.count == 2)
    }

    @Test func keepsGroupSenders() throws {
        let group = try update(notification(title: "Climbing", groupName: "Climbing",
                                            conversation: [("Sam", "Saturday?"), ("You", "Yes"), ("Jo", "In")]))
        let chat = RCSNotifications.applying(group, to: nil)
        #expect(chat.messages.map(\.sender) == ["Sam", nil, "Jo"])
        #expect(chat.messages.map(\.isOutgoing) == [false, true, false])
    }

    @Test func keepsAtMostFiveHundredMessages() throws {
        var chat = RCSChat(key: "k", title: "Alex", isGroup: false)
        for index in 0..<RCSNotifications.messagesPerChat + 10 {
            chat = RCSNotifications.applying(RCSChatUpdate(key: "k", title: "Alex", isGroup: false,
                                                           lines: [RCSLine(sender: "Alex", content: "m\(index)")],
                                                           notificationId: "n", date: start.addingTimeInterval(Double(index)),
                                                           replyId: nil), to: chat)
        }
        #expect(chat.messages.count == RCSNotifications.messagesPerChat)
        #expect(chat.messages.first?.body == "m10")
    }
}

@MainActor
struct RCSThreadsTests {
    private func sms(_ body: String, _ address: String, thread: Int64, at offset: TimeInterval, outgoing: Bool = false,
                     id: Int64 = 1) -> SMSMessage {
        var message = SMSMessage(body: body, addresses: [address], date: start.addingTimeInterval(offset),
                                 type: outgoing ? 2 : 1, threadId: thread, read: true)
        message.phoneId = id
        return message
    }

    private var contacts: ContactBook {
        var book = ContactBook()
        book.set(Contact(name: "Alex Rivera", numbers: ["+1 555 234 5678"], photo: nil), for: "c1")
        return book
    }

    private func chat(_ title: String, group: Bool = false, _ lines: [(String, String)], at offset: TimeInterval = 0) -> RCSChat {
        RCSNotifications.applying(RCSChatUpdate(
            key: RCSNotifications.key(package: google, isGroup: group, title: title.lowercased()), title: title,
            isGroup: group, lines: lines.map { RCSLine(sender: $0.0, content: $0.1) }, notificationId: "n-\(title)",
            date: start.addingTimeInterval(offset), replyId: "r"), to: nil)
    }

    @Test func leavesOutTextsTheSMSStoreHas() {
        let thread = SMSConversation(threadId: 10, addresses: ["+15552345678"], messages: [
            sms("Old", "+15552345678", thread: 10, at: -3600, id: 1),
            sms("See you at 5", "+15552345678", thread: 10, at: 3, id: 2),
        ])
        // Google Messages notified the SMS like any chat message.
        let merged = RCSThreads.merging([chat("Alex Rivera", [("Alex Rivera", "See you at 5")])],
                                        into: [10: thread], contacts: contacts)
        #expect(merged == [10: thread])

        // The same words long after aren't the same message.
        let later = RCSThreads.merging([chat("Alex Rivera", [("Alex Rivera", "See you at 5")], at: 600)],
                                       into: [10: thread], contacts: contacts)
        #expect(later[10]?.messages.filter(\.isRCS).count == 1)
    }

    @Test func tellsWhoATextCouldBeFrom() {
        func couldBe(_ address: String, _ name: String) -> Bool {
            RCSThreads.couldBe(address, named: name, contacts: contacts)
        }
        #expect(couldBe("+15552345678", "Alex Rivera"))
        #expect(couldBe("+15552345678", "alex"))
        #expect(!couldBe("+15552345678", "Alex Smith"))
        #expect(!couldBe("+15552345678", "Mom"))
        #expect(couldBe("+15559999999", "Mom"))
        #expect(!couldBe("+15559999999", "+1 555 888 8888"))
    }

    @Test func putsAPersonsChatInTheirSMSThread() throws {
        let thread = SMSConversation(threadId: 10, addresses: ["+15552345678"], messages: [
            sms("Earlier text", "+15552345678", thread: 10, at: -60),
        ])
        let merged = RCSThreads.merging([chat("Alex Rivera", [("Alex Rivera", "RCS hello")])],
                                        into: [10: thread], contacts: contacts)
        let alex = try #require(merged[10])
        #expect(merged.count == 1)
        #expect(alex.messages.map(\.body) == ["Earlier text", "RCS hello"])
        #expect(alex.messages.last?.isRCS == true)
        #expect(alex.rcsChatKey != nil)
        #expect(!alex.isRCSOnly)
        #expect(alex.showsRCS)
        // Unread on this Mac until read.
        #expect(alex.unreadCount(readUpTo: nil) == 1)
    }

    @Test func givesAChatWithNoSMSThreadAThreadOfItsOwn() throws {
        let merged = RCSThreads.merging([chat("Jordan", [("Jordan", "Hey")])], into: [:], contacts: contacts)
        let thread = try #require(merged.values.first)
        #expect(thread.threadId < 0 && thread.threadId != Int64.min)
        #expect(thread.threadId == RCSThreads.threadId(for: RCSNotifications.key(package: google, isGroup: false, title: "jordan")))
        #expect(thread.isRCSOnly)
        #expect(thread.title == "Jordan")
        #expect(!thread.isGroup)
    }

    @Test func showsAGroupWithItsSendersNames() throws {
        let group = chat("Climbing", group: true, [("Sam", "Saturday?"), ("Sam", "9am"), ("Jo", "In")])
        let thread = try #require(RCSThreads.merging([group], into: [:], contacts: contacts).values.first)
        #expect(thread.isGroup)
        #expect(thread.title == "Climbing")
        #expect(thread.addresses == ["Sam", "Jo"])
        let messages = thread.messages
        #expect(thread.showsSender(of: messages[0], after: nil))
        #expect(!thread.showsSender(of: messages[1], after: messages[0]))
        #expect(thread.showsSender(of: messages[2], after: messages[1]))
        #expect(messages[2].sender == "Jo")

        // A group MMS with the same words at the same time was a text.
        let mms = SMSConversation(threadId: 30, addresses: ["+15550000001", "+15550000002"], messages: [
            sms("In", "+15550000002", thread: 30, at: 1),
        ])
        let deduped = RCSThreads.merging([group], into: [30: mms], contacts: contacts)
        let rcs = try #require(deduped.values.first { $0.isRCSOnly })
        #expect(rcs.messages.map(\.body) == ["Saturday?", "9am"])
    }

    @Test func repliesThroughAnActiveNotificationAndNeverFallsBackToSMS() throws {
        let rcsOnly = try #require(RCSThreads.merging([chat("Jordan", [("Jordan", "Hey")])], into: [:],
                                                      contacts: contacts).values.first)
        let active = notification(title: "Jordan", conversation: [("Jordan", "Hey")], replyId: "live")
        #expect(RCSThreads.replyMode(for: rcsOnly, notifications: [active]) == .notification(active))
        // Without one, or one with no reply box, it can't be answered here.
        #expect(RCSThreads.replyMode(for: rcsOnly, notifications: []) == .unavailable(smsPossible: false))
        let noReply = notification(title: "Jordan", conversation: [("Jordan", "Hey")], replyId: nil)
        #expect(RCSThreads.replyMode(for: rcsOnly, notifications: [noReply]) == .unavailable(smsPossible: false))
        // Choosing SMS can't apply where there's no SMS thread.
        #expect(RCSThreads.replyMode(for: rcsOnly, notifications: [], choseSMS: true) == .unavailable(smsPossible: false))
        // Another chat's notification doesn't count.
        let other = notification(title: "Sam", conversation: [("Sam", "Yo")], replyId: "other")
        #expect(RCSThreads.replyMode(for: rcsOnly, notifications: [other]) == .unavailable(smsPossible: false))

        // A person's SMS thread with the chat in it.
        let thread = SMSConversation(threadId: 10, addresses: ["+15552345678"], messages: [
            sms("Earlier text", "+15552345678", thread: 10, at: -60),
        ])
        var mixed = try #require(RCSThreads.merging([chat("Alex Rivera", [("Alex Rivera", "RCS hello")])],
                                                    into: [10: thread], contacts: contacts)[10])
        #expect(RCSThreads.replyMode(for: mixed, notifications: []) == .unavailable(smsPossible: true))
        #expect(RCSThreads.replyMode(for: mixed, notifications: [], choseSMS: true) == .sms)
        // When the latest message there is a text again, replies are texts.
        mixed.messages.append(sms("Back to SMS", "+15552345678", thread: 10, at: 60, id: 9))
        #expect(RCSThreads.replyMode(for: mixed, notifications: []) == .sms)
        #expect(RCSThreads.replyMode(for: thread, notifications: [active]) == .sms)
    }
}

@MainActor
struct RCSChatStoreTests {
    private func makeStore() throws -> (RCSChatStore, URL, UserDefaults, String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilRCS-\(UUID().uuidString)")
        let suite = "PairfoilTests.RCS.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (RCSChatStore(root: root, defaults: defaults), root, defaults, suite)
    }

    private func line(_ text: String, chat: String = "Alex", notificationId: String = "n1",
                      at offset: TimeInterval = 0) -> RCSChatUpdate {
        RCSChatUpdate(key: "\(google)|person|\(chat.lowercased())", title: chat, isGroup: false,
                      lines: [RCSLine(sender: chat, content: text)], notificationId: notificationId,
                      date: start.addingTimeInterval(offset), replyId: "r")
    }

    /// Waits for the device's file to be read, which happens off the main thread.
    private func settle() async {
        RCSChatStore.waitForDisk()
        // Frees the main thread for the read's hand-back.
        try? await Task.sleep(for: .milliseconds(100))
    }

    @Test func keepsNothingWhileOffAndErasesWhenTurnedOff() async throws {
        let (store, root, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        #expect(!store.apply(line("Hi"), deviceId: "phone"))
        #expect(store.chats(for: "phone").isEmpty)

        store.setEnabled(true, deviceId: "phone")
        _ = store.chats(for: "phone")
        await settle()
        #expect(store.apply(line("Hi"), deviceId: "phone"))
        RCSChatStore.waitForDisk()
        let file = try #require(store.file(for: "phone"))
        #expect(FileManager.default.fileExists(atPath: file.path))
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        #expect(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

        store.setEnabled(false, deviceId: "phone")
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(store.chats(for: "phone").isEmpty)
        #expect(defaults.object(forKey: RCSChatStore.enabledKey("phone")) == nil)
    }

    @Test func readsTheSavedChatsBackAndBuildsOnThem() async throws {
        let (store, root, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        store.setEnabled(true, deviceId: "phone")
        store.preload("phone")
        await settle()
        store.apply(line("Hi"), deviceId: "phone")
        RCSChatStore.waitForDisk()

        // A new launch: an update arriving before the file is read waits for it.
        let reopened = RCSChatStore(root: root, defaults: defaults)
        reopened.apply(RCSChatUpdate(key: line("Hi").key, title: "Alex", isGroup: false,
                                     lines: [RCSLine(sender: "Alex", content: "Hi"), RCSLine(sender: "Alex", content: "Again")],
                                     notificationId: "n1", date: start.addingTimeInterval(10), replyId: "r"),
                       deviceId: "phone")
        await settle()
        #expect(reopened.chats(for: "phone").first?.messages.map(\.body) == ["Hi", "Again"])
    }

    @Test func marksAChatReadWhenThePhoneTakesItsNotificationDown() async throws {
        let (store, root, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        store.setEnabled(true, deviceId: "phone")
        store.preload("phone")
        await settle()
        store.apply(line("Hi", notificationId: "n1"), deviceId: "phone")
        store.apply(line("Yo", chat: "Sam", notificationId: "n2"), deviceId: "phone")
        store.notificationRemoved("n1", deviceId: "phone")
        let chats = store.chats(for: "phone")
        #expect(chats.first { $0.title == "Alex" }?.messages.allSatisfy(\.read) == true)
        #expect(chats.first { $0.title == "Sam" }?.messages.allSatisfy(\.read) == false)
        store.markRead(line("Yo", chat: "Sam").key, deviceId: "phone")
        #expect(store.chats(for: "phone").allSatisfy { $0.messages.allSatisfy(\.read) })
    }

    @Test func keepsAtMostTwoHundredChatsAndForgetsADevice() async throws {
        let (store, root, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        for device in ["phone", "other"] {
            store.setEnabled(true, deviceId: device)
            store.preload(device)
        }
        await settle()
        for index in 0...RCSChatStore.chatsPerDevice {
            store.apply(line("Hi", chat: "Person \(index)", at: Double(index)), deviceId: "phone")
        }
        store.apply(line("Hi"), deviceId: "other")
        let kept = store.chats(for: "phone")
        #expect(kept.count == RCSChatStore.chatsPerDevice)
        #expect(!kept.contains { $0.title == "Person 0" })

        RCSChatStore.waitForDisk()
        let file = try #require(store.file(for: "phone"))
        store.forget(deviceId: "phone")
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(store.chat(line("Hi", chat: "Person 5").key, deviceId: "phone") == nil)
        #expect(store.chats(for: "other").count == 1)
    }

    @Test func dropsCopiesOnceTheTextReachesTheSMSStore() async throws {
        let (store, root, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        store.setEnabled(true, deviceId: "phone")
        store.preload("phone")
        await settle()
        store.apply(RCSChatUpdate(key: line("x").key, title: "Alex", isGroup: false,
                                  lines: [RCSLine(sender: "Alex", content: "A text"), RCSLine(sender: "Alex", content: "An RCS")],
                                  notificationId: "n1", date: start, replyId: "r"), deviceId: "phone")
        var text = SMSMessage(body: "A text", addresses: ["+15552345678"], date: start.addingTimeInterval(2),
                              type: 1, threadId: 10, read: false)
        text.phoneId = 4
        store.dropSMSCopies(deviceId: "phone", threads: [SMSConversation(threadId: 10, addresses: ["+15552345678"],
                                                                         messages: [text])],
                            contacts: ContactBook(), now: start.addingTimeInterval(5))
        #expect(store.chats(for: "phone").first?.messages.map(\.body) == ["An RCS"])
    }

    @Test func aTextFromSomeoneElseLeavesTheChatAlone() async throws {
        let (store, root, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        store.setEnabled(true, deviceId: "phone")
        store.preload("phone")
        await settle()
        store.apply(line("ok"), deviceId: "phone")
        let contacts = ContactBook(["a": Contact(name: "Alex", numbers: ["+15550000001"], photo: nil),
                                    "m": Contact(name: "Mom", numbers: ["+15550000002"], photo: nil)])
        func thread(_ id: Int64, _ address: String) -> SMSConversation {
            var text = SMSMessage(body: "ok", addresses: [address], date: start.addingTimeInterval(2),
                                  type: 1, threadId: id, read: false)
            text.phoneId = id
            return SMSConversation(threadId: id, addresses: [address], messages: [text])
        }
        let now = start.addingTimeInterval(5)
        // With and without an SMS thread of Alex's to tell it by.
        store.dropSMSCopies(deviceId: "phone", threads: [thread(2, "+15550000002")], contacts: contacts, now: now)
        #expect(store.chats(for: "phone").first?.messages.count == 1)
        store.dropSMSCopies(deviceId: "phone", threads: [thread(2, "+15550000002"),
                                                         SMSConversation(threadId: 1, addresses: ["+15550000001"])],
                            contacts: contacts, now: now)
        #expect(store.chats(for: "phone").first?.messages.count == 1)
        // Alex's own does go.
        store.dropSMSCopies(deviceId: "phone", threads: [thread(1, "+15550000001")], contacts: contacts, now: now)
        #expect(store.chats(for: "phone").first?.messages.isEmpty == true)
    }

    @Test func theSameWordsAfterTheNotificationWentAreANewMessage() async throws {
        let (store, root, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        store.setEnabled(true, deviceId: "phone")
        store.preload("phone")
        await settle()
        func count() -> Int? { store.chats(for: "phone").first?.messages.count }
        store.apply(line("ok"), deviceId: "phone", now: start)
        // Resent on reconnecting, or updated with nothing new.
        store.apply(line("ok"), deviceId: "phone", now: start.addingTimeInterval(60))
        store.apply(line("ok", at: 70), deviceId: "phone", now: start.addingTimeInterval(70))
        #expect(count() == 1)

        store.notificationRemoved("n1", deviceId: "phone", now: start.addingTimeInterval(80))
        // Taken down and put straight back up by the app.
        store.apply(line("ok", at: 80), deviceId: "phone", now: start.addingTimeInterval(80.5))
        #expect(count() == 1)

        store.notificationRemoved("n1", deviceId: "phone", now: start.addingTimeInterval(90))
        store.apply(line("ok", at: 100), deviceId: "phone", now: start.addingTimeInterval(100))
        #expect(count() == 2)
        #expect(store.chats(for: "phone").first?.messages.map(\.read) == [true, false])
        // And that one resent is still one message.
        store.apply(line("ok", at: 100), deviceId: "phone", now: start.addingTimeInterval(200))
        #expect(count() == 2)
    }

    @Test func readsChatsSavedBeforeTheRemovalTimeWasKept() throws {
        let saved = #"{"key":"k","title":"Alex","isGroup":false,"messages":[],"lastLines":[],"notificationId":"n1"}"#
        let chat = try JSONDecoder().decode(RCSChat.self, from: Data(saved.utf8))
        #expect(chat.removedAt == nil)
    }
}

@MainActor
struct SMSPluginRCSTests {
    @Test func takesMessagingNotificationsOnlyFromTrustedDevicesWithTheSettingOn() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilRCS-\(UUID().uuidString)")
        let suite = "PairfoilTests.RCSPlugin.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let trust = TrustStore(defaults: defaults)
        trust.add(device: PairedDevice(deviceId: "phone", deviceName: "Pixel", deviceType: .phone, certificateFingerprint: "AA"))
        let plugin = SMSPlugin(readState: SMSReadStateStore(defaults: defaults), attachmentsRoot: root, trustStore: trust,
                               rcsChats: RCSChatStore(root: root, defaults: defaults))
        let item = notification(title: "Jordan", conversation: [("Jordan", "Hey")])

        plugin.handleMessagingNotification(item)
        #expect(plugin.displayedConversations(for: "phone", contacts: ContactBook()).isEmpty)

        plugin.rcsChats.setEnabled(true, deviceId: "phone")
        plugin.rcsChats.preload("phone")
        RCSChatStore.waitForDisk()
        try? await Task.sleep(for: .milliseconds(100))
        let revision = plugin.revision
        plugin.handleMessagingNotification(item)
        #expect(plugin.revision != revision)
        let threads = plugin.displayedConversations(for: "phone", contacts: ContactBook())
        #expect(threads.values.first?.title == "Jordan")

        // From a device that isn't paired: nothing.
        plugin.rcsChats.setEnabled(true, deviceId: "stranger")
        plugin.handleMessagingNotification(notification(title: "Jordan", conversation: [("Jordan", "Hey")],
                                                        deviceId: "stranger"))
        #expect(plugin.rcsChats.chats(for: "stranger").isEmpty)

        plugin.forget(deviceId: "phone")
        RCSChatStore.waitForDisk()
        #expect(plugin.rcsChats.chats(for: "phone").isEmpty)
    }
}
