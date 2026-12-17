//
//  TelephonyPlugin.swift
//  Pairfoil
//

import AppKit
import UserNotifications

/// Incoming call and messaging events from the phone.
///
/// The peer sends `kdeconnect.telephony` with `event` set to `ringing`,
/// `missedCall`, `talking` or `sms`, plus `phoneNumber`, and `contactName` and
/// a JPEG `phoneThumbnail` when the phone knows the caller. `isCancel` marks a
/// previously announced event as no longer relevant.
final class TelephonyPlugin: PairfoilPlugin {
    static let callCategory = "PAIRFOIL_CALL_CATEGORY"
    static let muteAction = "PAIRFOIL_MUTE_RINGER_ACTION"
    /// Set in a text's banner, so clicking it opens the conversation.
    nonisolated static let smsMarker = "isTelephonySMS"

    let supportedPacketTypes = [PacketType.telephony]

    private let pauser: CallMediaPauser
    private let card: any CallCardShowing
    private let ringer: CallRinger
    private let removeBanners: ([String]) -> Void
    private let isPaused: () -> Bool

    /// Tests pass their own pauser, card, ringer, banner remover and pause. The
    /// defaults are resolved in the body because default arguments are
    /// evaluated outside the main actor, where the shared instances live.
    /// Posts a banner; tests pass their own, so a test run shows none.
    private let postBanner: (UNNotificationRequest) -> Void

    init(pauser: CallMediaPauser? = nil, card: (any CallCardShowing)? = nil, ringer: CallRinger? = nil,
         removeBanners: (([String]) -> Void)? = nil, postBanner: ((UNNotificationRequest) -> Void)? = nil,
         isPaused: (() -> Bool)? = nil) {
        self.isPaused = isPaused ?? { PauseState.isPaused() }
        self.postBanner = postBanner ?? { request in
            // @Sendable: UserNotifications calls this on its own queue, not the main actor.
            UNUserNotificationCenter.current().add(request) { @Sendable error in
                if let error {
                    PairfoilLog("[TelephonyPlugin] Failed to post notification: \(error)")
                }
            }
        }
        self.pauser = pauser ?? .shared
        self.card = card ?? CallCard.shared
        self.ringer = ringer ?? .shared
        self.removeBanners = removeBanners ?? {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: $0)
        }
    }

    /// The phone dropped (Wi-Fi lost, out of range, KDE Connect killed). It
    /// can't tell us the call ended, and won't repeat it when it comes back,
    /// so a drop counts as the end of any call: otherwise the card stays on
    /// "ringing", media stays paused, and the next call never pauses it.
    func onDisconnected(connection: DeviceConnection) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId else { return }
        endCalls(on: deviceId)
    }

    /// The same phone reconnected (it rejoined Wi-Fi). It keeps its call
    /// state across that, so the call goes on; the default would treat the
    /// old connection closing as a drop and end it.
    func onConnectionReplaced(old: DeviceConnection, new: DeviceConnection) {}

    /// The device was unpaired mid-call: its card closes and paused media
    /// resumes, as when the call ends.
    func forget(deviceId: String) {
        endCalls(on: deviceId)
    }

    /// Everything a cancelled call does: close the card, let paused media
    /// resume, and take down the ringing and in-call banners.
    func endCalls(on deviceId: String) {
        removeBanners(Self.callBannerIdentifiers(deviceId: deviceId))
        ringer.stop(deviceId: deviceId)
        pauser.callEnded(deviceId)
        card.ended(deviceId: deviceId)
    }

    /// The banners a call posts, one per event, so a later packet for the
    /// same event replaces or retracts it.
    static func bannerIdentifier(deviceId: String, event: String) -> String {
        "pairfoil-telephony-\(deviceId)-\(event)"
    }

    static func callBannerIdentifiers(deviceId: String) -> [String] {
        ["ringing", "talking"].map { bannerIdentifier(deviceId: deviceId, event: $0) }
    }

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId else { return }
        handle(packet, deviceId: deviceId, deviceName: connection.peerDeviceInfo?.deviceName)
    }

    /// A telephony event from a phone. Separate so tests can send events
    /// without a connection.
    func handle(_ packet: NetworkPacket, deviceId: String, deviceName: String?) {
        let event = packet.string(for: "event") ?? ""
        let identifier = Self.bannerIdentifier(deviceId: deviceId, event: event)
        let isCall = event == "ringing" || event == "talking"
        PairfoilLog("[TelephonyPlugin] \(event)\(packet.bool(for: "isCancel") ? " cancelled" : "") from \(deviceName ?? deviceId)")

        // A cancel retracts what was posted for this event; for a call, it ended.
        if packet.bool(for: "isCancel") {
            removeBanners([identifier])
            if isCall {
                ringer.stop(deviceId: deviceId)
                pauser.callEnded(deviceId)
                card.ended(deviceId: deviceId)
            }
            return
        }
        // Answered or missed: the phone has stopped ringing, so this Mac
        // stops too, paused or not.
        if event == "talking" || event == "missedCall" {
            ringer.stop(deviceId: deviceId)
        }
        // Paused from the menu bar: nothing on this Mac rings, pops up or
        // stops the music. The phone still rings, and texts still reach
        // the Messages list through their own plugin.
        if isPaused() { return }
        if isCall {
            pauser.callStarted(deviceId, answered: event == "talking")
        }
        if event == "ringing" {
            ringer.start(deviceId: deviceId)
        }

        // The phone's own contact name wins; otherwise Pairfoil's copy of the
        // contacts; otherwise the number.
        let reported = packet.string(for: "contactName")
        let number = packet.string(for: "phoneNumber").flatMap { $0.isEmpty ? nil : $0 }
            ?? reported.flatMap { Self.isNumberText($0) ? $0 : nil }
        let contact = number.flatMap { PairfoilService.shared.contactsPlugin.contact(for: $0, on: deviceId) }
        let name = Self.contactName(reported: reported, number: number) ?? contact?.name
        let who = name ?? number ?? Self.unknownCaller
        let photo = packet.string(for: "phoneThumbnail").flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            ?? contact?.photo

        // Calls go to the floating card instead of a banner; a missed call
        // closes it and is posted as usual.
        if CallCard.isEnabled, event == "ringing" || event == "talking" || event == "missedCall" {
            let caller = CallCard.Caller(
                name: who, isContact: name != nil, number: name != nil ? number : nil,
                photo: photo,
                deviceName: deviceName ?? String(localized: "your phone")
            )
            switch event {
            case "ringing": card.ringing(deviceId: deviceId, caller: caller)
            case "talking": card.talking(deviceId: deviceId, caller: caller)
            default: card.missed(deviceId: deviceId)
            }
            if event != "missedCall" { return }
        }

        guard let content = Self.banner(for: event, who: who, number: name != nil ? number : nil, deviceId: deviceId,
                                        messageBody: packet.string(for: "messageBody")) else {
            PairfoilLog("[TelephonyPlugin] Ignoring unknown telephony event '\(event)'")
            return
        }
        // The ringtone is already playing; the banner's sound would only
        // play over it.
        if event == "ringing", ringer.isRinging {
            content.sound = nil
        }
        if let photo, let attachment = Self.attachment(photo) {
            content.attachments = [attachment]
        }

        postBanner(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    /// Who a call or text is from when the phone gives neither a name nor
    /// a number.
    static var unknownCaller: String { String(localized: "Unknown number") }

    /// The phone's contact name, unless it's really a number. KDE Connect on
    /// Android puts the number in `contactName` when it may not read the
    /// phone's contacts; shown as a name, it would hide the name from
    /// Pairfoil's own copy of the contacts and be labelled as a contact.
    static func contactName(reported: String?, number: String?) -> String? {
        guard let name = reported?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        if isNumberText(name) { return nil }
        if let number, ContactBook.isSameNumber(name, number) { return nil }
        return name
    }

    /// Digits and phone punctuation only, in any script's digits: what a
    /// number looks like however the phone formatted it ("+1 (555) 010-9999").
    static func isNumberText(_ text: String) -> Bool {
        text.contains(where: \.isNumber) && !text.contains(where: \.isLetter)
    }

    /// The banner for a call event, or nil for an event Pairfoil doesn't show.
    /// `number` is shown under a contact's name, so it's nil when `who` is
    /// already the number.
    static func banner(for event: String, who: String, number: String?, deviceId: String,
                       messageBody: String?) -> UNMutableNotificationContent? {
        let content = UNMutableNotificationContent()
        switch event {
        case "ringing":
            content.title = who
            content.subtitle = String(localized: "Incoming call")
            if let number { content.body = number }
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            content.categoryIdentifier = Self.callCategory
            content.userInfo = ["deviceId": deviceId]
        case "missedCall":
            content.title = who
            content.subtitle = String(localized: "Missed call")
            if let number { content.body = number }
            content.sound = .default
            // Every banner names its phone, so unpairing it can take them down.
            content.userInfo = ["deviceId": deviceId]
        case "talking":
            content.title = who
            content.subtitle = String(localized: "Call in progress")
            content.userInfo = ["deviceId": deviceId]
        case "sms":
            content.title = String(localized: "Message from \(who)")
            content.body = messageBody ?? ""
            content.userInfo = [
                "deviceId": deviceId,
                "phoneNumber": number ?? (who == unknownCaller ? "" : who),
                "contactName": number == nil ? "" : who,
                "text": messageBody ?? "",
                smsMarker: true
            ]
        default:
            return nil
        }
        return content
    }

    /// Asks the phone to silence its ringer, from the incoming-call notification.
    static func muteRinger(deviceId: String) {
        // Silencing the phone silences this Mac too, connected or not.
        CallRinger.shared.stop(deviceId: deviceId)
        guard let connection = PairfoilService.shared.connection(for: deviceId, plugin: .telephony) else { return }
        connection.send(packet: NetworkPacket(type: PacketType.telephonyRequestMute))
        PairfoilLog("[TelephonyPlugin] Asked the phone to mute its ringer")
    }

    /// The caller's photo as a notification attachment. The notification
    /// center moves the file into its own store.
    private static func attachment(_ photo: Data) -> UNNotificationAttachment? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pairfoil-caller-\(UUID().uuidString).jpg")
        guard (try? photo.write(to: url)) != nil else { return nil }
        guard let attachment = try? UNNotificationAttachment(identifier: "photo", url: url, options: nil) else {
            // Not taken: nothing else would remove the caller's photo.
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return attachment
    }
}
