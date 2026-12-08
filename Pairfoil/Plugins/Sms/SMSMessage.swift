//
//  SMSMessage.swift
//  Pairfoil
//
//  Data model for KDE Connect SMS messages and attachments.
//

import Foundation

nonisolated struct SMSAttachment: Identifiable, Sendable, Equatable {
    var id: String { "\(partId)_\(uniqueIdentifier)" }
    let partId: Int64
    let mimeType: String
    var encodedThumbnail: String? = nil
    let uniqueIdentifier: String
    var localURL: URL?
}

nonisolated struct SMSMessage: Identifiable, Sendable, Equatable {
    /// Names a row for as long as it's shown. Derived from what the phone
    /// sends, so the same text re-sent on every resync, thread open and
    /// "Load Earlier" keeps its row: a fresh ID each time rebuilt the open
    /// conversation, lost text selection and made the scroll jump.
    var id: String {
        if let assignedId { return assignedId }
        if let phoneId { return "\(threadId):\(phoneId):\(milliseconds)" }
        // A phone that sends no `_id`: what the merge already treats as the
        // same message. A hash is fine here; the ID only lives in memory.
        return "\(threadId):\(milliseconds):\(type):\(body.hashValue)"
    }
    let body: String
    let addresses: [String]
    let date: Date
    /// Android's message box; see `isOutgoing`.
    let type: Int
    let threadId: Int64
    let read: Bool
    /// The SIM it went through (`sub_id`), when the phone knows.
    var subId: Int64? = nil
    var attachments: [SMSAttachment] = []
    /// The phone's own ID for it (`_id`); nil for one Pairfoil added while
    /// sending, before the phone reported it. SMS and MMS number theirs
    /// separately, so it's paired with the date to name one message.
    var phoneId: Int64? = nil
    /// An ID that isn't derived: for a message Pairfoil added while sending,
    /// and then for the phone's copy that replaces it, so its row stays put.
    var assignedId: String? = nil
    /// Rebuilt from an RCS chat's notification rather than read from the
    /// phone's SMS store (see RCSChat).
    var isRCS = false

    /// What names this message on the phone, as KDE Connect desktop keys it.
    struct PhoneKey: Hashable, Sendable {
        let id: Int64
        let milliseconds: Int64
    }
    var phoneKey: PhoneKey? { phoneId.map { PhoneKey(id: $0, milliseconds: Int64(date.timeIntervalSince1970 * 1000)) } }

    /// When it was sent or received, in the phone's milliseconds since 1970.
    /// Rounded: the date is read back from those milliseconds and may land
    /// a hair below them.
    var milliseconds: Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    /// Android's message box: 1 inbox, 2 sent, 3 draft, 4 outbox, 5 failed,
    /// 6 queued. Everything but the inbox was written on the phone, drafts
    /// included: a draft was never received, so it's never unread and isn't
    /// drawn as if someone else wrote it.
    var isOutgoing: Bool {
        [2, 3, 4, 5, 6].contains(type)
    }

    /// The phone couldn't send it. Shown as such rather than as sent.
    var isFailed: Bool { type == 5 }

    /// Written on the phone and never sent.
    var isDraft: Bool { type == 3 }

    /// Who sent an incoming message. The phone lists the sender first;
    /// outgoing messages list only recipients.
    var sender: String? {
        isOutgoing ? nil : addresses.first
    }

    /// The copy shown while a text is sent, before the phone reports its own.
    /// Its own ID: the phone hasn't numbered it, and the same words twice
    /// are two messages. Pictures show by a preview made here, as the phone's
    /// own copies carry one; a negative part says the phone can't be asked
    /// for the file yet.
    nonisolated static func sending(_ text: String, to addresses: [String], threadId: Int64, subId: Int64? = nil,
                                    attachments: [OutgoingAttachment] = [], date: Date = .now) -> SMSMessage {
        let shown = attachments.map { file in
            SMSAttachment(partId: -1, mimeType: file.mimeType,
                          encodedThumbnail: file.isImage ? MMSAttachments.thumbnail(of: file.data)?.base64EncodedString() : nil,
                          uniqueIdentifier: "local-\(file.id.uuidString)-\(file.fileName)")
        }
        return SMSMessage(body: text, addresses: addresses, date: date, type: 2, threadId: threadId, read: true,
                          subId: subId, attachments: shown, assignedId: "local-\(UUID().uuidString)")
    }

    nonisolated static func from(dictionary dict: [String: Any]) -> SMSMessage? {
        let body = (dict["body"] as? String) ?? ""
        let type = integer(dict["type"]).map(Int.init) ?? 1
        let threadId = integer(dict["thread_id"]) ?? 0

        let readVal: Bool
        if let b = dict["read"] as? Bool {
            readVal = b
        } else if let i = dict["read"] as? Int {
            readVal = (i != 0)
        } else {
            readVal = true
        }

        // Phones that can't tell report 0, which isn't a real SIM.
        let subId = integer(dict["sub_id"])

        let dateMs = integer(dict["date"]) ?? 0
        let date = dateMs > 0 ? Date(timeIntervalSince1970: Double(dateMs) / 1000.0) : Date()

        var addressList: [String] = []
        if let addrArray = dict["addresses"] as? [[String: Any]] {
            for item in addrArray {
                if let addr = item["address"] as? String {
                    addressList.append(addr)
                }
            }
        }

        var parsedAttachments: [SMSAttachment] = []
        if let rawAttachments = dict["attachments"] as? [[String: Any]] {
            for att in rawAttachments {
                let partId = integer(att["part_id"]) ?? 0
                let mimeType = (att["mime_type"] as? String) ?? "application/octet-stream"
                let thumbnail = att["encoded_thumbnail"] as? String
                let uniqueId = (att["unique_identifier"] as? String) ?? UUID().uuidString
                parsedAttachments.append(SMSAttachment(
                    partId: partId,
                    mimeType: mimeType,
                    encodedThumbnail: thumbnail,
                    uniqueIdentifier: uniqueId
                ))
            }
        }

        var message = SMSMessage(
            body: body,
            addresses: addressList,
            date: date,
            type: type,
            threadId: threadId,
            read: readVal,
            subId: subId.flatMap { $0 > 0 ? $0 : nil },
            attachments: parsedAttachments
        )
        message.phoneId = integer(dict["_id"])
        return message
    }

    /// A number from the phone's JSON, which may arrive as Int, Int64,
    /// NSNumber or a string.
    nonisolated private static func integer(_ value: Any?) -> Int64? {
        switch value {
        case let int as Int: Int64(int)
        case let int64 as Int64: int64
        case let number as NSNumber: number.int64Value
        case let string as String: Int64(string.trimmingCharacters(in: .whitespaces))
        default: nil
        }
    }
}
