//
//  PairfoilService+DeviceActions.swift
//  Pairfoil
//
//  What a device's screens ask the service to do, by device ID.
//

import AppKit
import Foundation

/// The actions a `DeviceViewModel` passes on. PairfoilService carries them out
/// for real devices; previews and demo data have none, so their buttons do
/// nothing.
///
/// The ones that send something return why it wasn't sent, for the caller to
/// show (RefusalNotice), or nil when it went out.
protocol DeviceActions: AnyObject {
    func sendPing(to deviceId: String)
    @discardableResult func sendClipboard(to deviceId: String) -> ShareRefusal?
    func copyReceivedClipboard(_ text: String)
    func cancelTransfer(_ transferId: UUID)
    @discardableResult func sendFiles(_ urls: [URL], to deviceId: String) -> ShareRefusal?
    @discardableResult func ringPhone(_ deviceId: String) -> ShareRefusal?
    /// Keys for the phone's KDE Connect keyboard.
    func typeOnPhone(_ keys: [RemoteKey], deviceId: String)
    /// This Mac's clipboard, typed on the phone as text.
    func pasteOnPhone(_ deviceId: String)
    /// A move, click or scroll for the phone's pointer.
    func sendPointer(_ command: PointerCommand, deviceId: String)
    func pair(with deviceId: String)
    func unpair(deviceId: String)
    func executeCommand(_ commandId: String, on deviceId: String)
    func saveCommand(_ command: RemoteCommand, on deviceId: String)
    func deleteCommand(_ commandId: String, on deviceId: String)
    @discardableResult
    func sendSMS(_ text: String, to addresses: [String], threadId: Int64?, subId: Int64?,
                 attachments: [OutgoingAttachment], from deviceId: String) -> ShareRefusal?
    func retrySMS(_ messageId: String, threadId: Int64, on deviceId: String)
    func canRetrySMS(_ message: SMSMessage, on deviceId: String) -> Bool
    func refreshMessages(on deviceId: String)
    func openThread(_ threadId: Int64, on deviceId: String)
    func openAttachment(_ attachment: SMSAttachment, on deviceId: String)
    func loadEarlierMessages(_ threadId: Int64, on deviceId: String)
    func markThreadRead(_ threadId: Int64, on deviceId: String)
    /// Marks an RCS chat rebuilt from notifications read on this Mac.
    func markRCSChatRead(_ chatKey: String, on deviceId: String)
    /// Replies in an RCS chat through its notification on the phone, and
    /// shows the reply in the chat. False when it couldn't be sent.
    func replyInRCSChat(_ text: String, chatKey: String, through notification: PhoneNotification) -> Bool
    func setPhoneVolume(_ volume: Int, deviceId: String)
    func mediaAction(_ action: String, deviceId: String)
    func setMediaLoopStatus(_ status: String, deviceId: String)
    func setMediaShuffle(_ on: Bool, deviceId: String)
    func seekMedia(toMilliseconds position: Int, deviceId: String)
    func chooseMediaPlayer(_ player: String?, on deviceId: String)
    func reply(to notification: PhoneNotification, text: String)
    func dismiss(_ notification: PhoneNotification)
    func perform(_ action: String, on notification: PhoneNotification)
    /// Banners and sounds for the notification's app, from its phone, on this Mac.
    func muteApp(of notification: PhoneNotification)
    func unmuteApp(of notification: PhoneNotification)
    /// A word filter for the device's notifications on this Mac.
    func addNotificationFilter(_ rule: NotificationFilterRule, deviceId: String)
    /// Asks the phone to turn its Do Not Disturb on or off.
    func setPhoneDoNotDisturb(_ enabled: Bool, deviceId: String)
}

/// Nothing, for the stand-ins previews and tests use; PairfoilService does
/// these for real.
extension DeviceActions {
    func markRCSChatRead(_ chatKey: String, on deviceId: String) {}
    func replyInRCSChat(_ text: String, chatKey: String, through notification: PhoneNotification) -> Bool { false }
    func addNotificationFilter(_ rule: NotificationFilterRule, deviceId: String) {}
    func setPhoneDoNotDisturb(_ enabled: Bool, deviceId: String) {}
}

extension PairfoilService {
    /// The device's connection for one of these actions, or why it can't be
    /// done. Only a verified connection will do: DeviceConnection sends
    /// nothing over another, and says so only in the log.
    private func connection(for plugin: PluginID, on deviceId: String) -> Result<DeviceConnection, ShareRefusal> {
        let connection = isVerifiedConnection(deviceId) ? connectedDevices[deviceId] : nil
        let name = connection?.peerDeviceInfo?.deviceName ?? trustStore.pairedDevice(for: deviceId)?.deviceName
        if let refusal = ShareRefusal.reason(plugin: plugin, deviceName: name, isConnected: connection != nil,
                                             isOn: isPluginEnabled(plugin, for: deviceId)) {
            PairfoilLog("[PairfoilService] Not sent: \(refusal)")
            return .failure(refusal)
        }
        guard let connection else { return .failure(.noDevice) }
        return .success(connection)
    }

    /// As below, for an action that needs some text.
    private func send(with plugin: PluginID, to deviceId: String, text: String?,
                      _ action: (String, DeviceConnection) -> Void) -> ShareRefusal? {
        guard let text, !text.isEmpty else { return .noText }
        return send(with: plugin, to: deviceId) { action(text, $0) }
    }

    /// Does an action over the device's connection, or returns why not.
    private func send(with plugin: PluginID, to deviceId: String, _ action: (DeviceConnection) -> Void) -> ShareRefusal? {
        switch connection(for: plugin, on: deviceId) {
        case .success(let connection):
            action(connection)
            return nil
        case .failure(let refusal):
            return refusal
        }
    }
}

extension ShareRefusal {
    /// Why a plugin's action can't reach a device, or nil when it can. No
    /// name means the device isn't known at all.
    static func reason(plugin: PluginID, deviceName: String?, isConnected: Bool, isOn: Bool) -> ShareRefusal? {
        let target = deviceName.map { Target(name: $0, isConnected: isConnected, isShareOn: isOn) }
        // Share has its own words, the ones the Share menu uses.
        if case .shareOff(let name) = reason(for: target), plugin != .share {
            return .pluginOff(plugin: String(localized: plugin.info.name), name: name)
        }
        return reason(for: target)
    }
}

extension PairfoilService: DeviceActions {
    /// To this device only, and even with clipboard sync off: it was asked
    /// for. Broadcasting reached every phone but this one when its sync was off.
    /// Not with the Clipboard plugin off: that turns sending off entirely.
    @discardableResult
    func sendClipboard(to deviceId: String) -> ShareRefusal? {
        send(with: .clipboard, to: deviceId, text: NSPasteboard.general.string(forType: .string)) { text, connection in
            clipboardPlugin.send(text, to: connection)
        }
    }

    @discardableResult
    func ringPhone(_ deviceId: String) -> ShareRefusal? {
        send(with: .findmyphone, to: deviceId) { findMyPhonePlugin.ring(deviceId: deviceId, connection: $0) }
    }

    @discardableResult
    func sendFiles(_ urls: [URL], to deviceId: String) -> ShareRefusal? {
        send(with: .share, to: deviceId) { sharePlugin.sendFiles(urls, to: $0) }
    }

    @discardableResult
    func sendText(_ text: String, to deviceId: String) -> ShareRefusal? {
        send(with: .share, to: deviceId, text: text) { sharePlugin.sendText($0, to: $1) }
    }

    @discardableResult
    func sendURL(_ url: URL, to deviceId: String) -> ShareRefusal? {
        send(with: .share, to: deviceId) { sharePlugin.sendURL(url, to: $0) }
    }

    /// Text as a person shares it: a web link on its own opens in the
    /// phone's browser, anything else arrives as text to copy.
    @discardableResult
    func share(text: String, to deviceId: String) -> ShareRefusal? {
        if let url = SharedText.link(in: text) { return sendURL(url, to: deviceId) }
        return sendText(text, to: deviceId)
    }

    func typeOnPhone(_ keys: [RemoteKey], deviceId: String) {
        guard let conn = connection(for: deviceId, plugin: .remotekeyboard) else { return }
        remoteKeyboardPlugin.send(keys, to: deviceId, over: conn)
    }

    func sendPointer(_ command: PointerCommand, deviceId: String) {
        guard let conn = connection(for: deviceId, plugin: .remotecontrol) else { return }
        remoteControlPlugin.send(command, over: conn)
    }

    /// Text only: the phone's keyboard can't take files or pictures.
    func pasteOnPhone(_ deviceId: String) {
        guard let text = NSPasteboard.general.string(forType: .string), let key = RemoteKey.text(text) else { return }
        typeOnPhone([key], deviceId: deviceId)
    }

    func copyReceivedClipboard(_ text: String) {
        clipboardPlugin.copyReceived(text)
    }

    func cancelTransfer(_ transferId: UUID) {
        sharePlugin.cancelTransfer(id: transferId)
    }

    func pair(with deviceId: String) {
        if let info = connection(for: deviceId)?.peerDeviceInfo
            ?? discoveredDevices.first(where: { $0.deviceId == deviceId }) {
            requestPair(with: info)
        }
    }

    func executeCommand(_ commandId: String, on deviceId: String) {
        runCommandPlugin.startCommand(key: commandId, deviceId: deviceId, connection: connection(for: deviceId, plugin: .runcommand))
    }

    func saveCommand(_ command: RemoteCommand, on deviceId: String) {
        let connection = connection(for: deviceId, plugin: .runcommand)
        if runCommandPlugin.commands(for: deviceId).contains(where: { $0.id == command.id }) {
            runCommandPlugin.updateCommand(command, deviceId: deviceId, connection: connection)
        } else {
            runCommandPlugin.addCommand(command, deviceId: deviceId, connection: connection)
        }
    }

    func deleteCommand(_ commandId: String, on deviceId: String) {
        runCommandPlugin.removeCommand(id: commandId, deviceId: deviceId, connection: connection(for: deviceId, plugin: .runcommand))
    }

    @discardableResult
    func sendSMS(_ text: String, to addresses: [String], threadId: Int64?, subId: Int64?,
                 attachments: [OutgoingAttachment], from deviceId: String) -> ShareRefusal? {
        guard !text.isEmpty || !attachments.isEmpty else { return .noText }
        return send(with: .sms, to: deviceId) {
            smsPlugin.sendSMS(text: text, to: addresses, threadId: threadId, subId: subId, attachments: attachments,
                              connection: $0)
        }
    }

    func retrySMS(_ messageId: String, threadId: Int64, on deviceId: String) {
        guard let conn = connection(for: deviceId, plugin: .sms) else { return }
        smsPlugin.retry(messageId: messageId, threadId: threadId, connection: conn)
    }

    func canRetrySMS(_ message: SMSMessage, on deviceId: String) -> Bool {
        smsPlugin.canRetry(message)
    }

    func refreshMessages(on deviceId: String) {
        guard let conn = connection(for: deviceId, plugin: .sms) else { return }
        smsPlugin.requestAllConversations(connection: conn)
    }

    func openThread(_ threadId: Int64, on deviceId: String) {
        guard let conn = connection(for: deviceId, plugin: .sms) else { return }
        smsPlugin.openThread(threadId: threadId, connection: conn)
    }

    func openAttachment(_ attachment: SMSAttachment, on deviceId: String) {
        smsPlugin.openAttachment(attachment, deviceId: deviceId, connection: connection(for: deviceId, plugin: .sms))
    }

    func loadEarlierMessages(_ threadId: Int64, on deviceId: String) {
        guard let conn = connection(for: deviceId, plugin: .sms) else { return }
        smsPlugin.requestEarlierMessages(threadId: threadId, connection: conn)
    }

    func markThreadRead(_ threadId: Int64, on deviceId: String) {
        smsPlugin.markThreadRead(threadId: threadId, deviceId: deviceId)
    }

    func markRCSChatRead(_ chatKey: String, on deviceId: String) {
        smsPlugin.rcsChats.markRead(chatKey, deviceId: deviceId)
    }

    /// Only through the notification's own reply: that's what the app
    /// sends as RCS. With the phone gone or the notification taken down,
    /// nothing is sent, and certainly not an SMS in its place.
    func replyInRCSChat(_ text: String, chatKey: String, through notification: PhoneNotification) -> Bool {
        guard connection(for: notification.deviceId, plugin: .notifications) != nil,
              notificationPlugin.notifications[notification.deviceId]?.contains(where: {
                  $0.id == notification.id && $0.replyId == notification.replyId
              }) == true else { return false }
        notificationPlugin.reply(to: notification, text: text)
        smsPlugin.rcsChats.noteSent(text, chatKey: chatKey, deviceId: notification.deviceId)
        return true
    }

    func chooseMediaPlayer(_ player: String?, on deviceId: String) {
        guard let conn = connection(for: deviceId, plugin: .mprisremote) else { return }
        mediaControlPlugin.choosePlayer(player, connection: conn)
    }

    func reply(to notification: PhoneNotification, text: String) {
        notificationPlugin.reply(to: notification, text: text)
    }

    func dismiss(_ notification: PhoneNotification) {
        notificationPlugin.dismiss(notification)
    }

    func perform(_ action: String, on notification: PhoneNotification) {
        notificationPlugin.perform(action, on: notification)
    }

    func muteApp(of notification: PhoneNotification) {
        notificationPlugin.muteApp(of: notification)
    }

    func unmuteApp(of notification: PhoneNotification) {
        notificationPlugin.unmuteApp(of: notification)
    }

    func addNotificationFilter(_ rule: NotificationFilterRule, deviceId: String) {
        notificationPlugin.addFilter(rule, deviceId: deviceId)
    }

    func setPhoneDoNotDisturb(_ enabled: Bool, deviceId: String) {
        guard isPluginEnabled(.dnd, for: deviceId) else { return }
        doNotDisturbPlugin.setEnabled(enabled, deviceId: deviceId)
    }
}

// MARK: - For Shortcuts

/// What App Intents ask of the service. Intents run in this process, so they
/// reach the live connections directly; these keep them off plugin internals.
extension PairfoilService {
    /// Every paired device, connected or not: a shortcut made while the phone
    /// was away should still be able to name it.
    func intentDevices() -> [PhoneChoice.Candidate] {
        trustStore.pairedDevices.values.map { paired in
            let conn = connectedDevices[paired.deviceId]
            return PhoneChoice.Candidate(
                id: paired.deviceId,
                name: conn?.peerDeviceInfo?.deviceName ?? paired.deviceName,
                isConnected: isVerifiedConnection(paired.deviceId),
                lastSeen: paired.lastSeenDate)
        }
    }

    /// Connected and its certificate checked, as the window counts it.
    func isVerifiedConnection(_ deviceId: String) -> Bool {
        guard let conn = connectedDevices[deviceId] else { return false }
        return !conn.isDisconnected && conn.pairState == .paired
    }

    /// A shortcut can start Pairfoil, and the phone needs a moment to connect
    /// after that (or after the Mac wakes), so an action waits briefly
    /// instead of failing at once.
    func waitUntilConnected(_ deviceId: String, timeout: Duration = .seconds(6)) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !isVerifiedConnection(deviceId) {
            guard clock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return true
    }

    func phoneBattery(_ deviceId: String) -> DeviceBatteryInfo? {
        batteryPlugin.deviceBatteries[deviceId]
    }

    /// The phone's SIMs, numbered as the Messages screen numbers them.
    func phoneSIMs(_ deviceId: String) -> [PhoneSIM] {
        (connectivityReportPlugin.subscriptions[deviceId] ?? [:])
            .sorted { $0.key < $1.key }
            .enumerated()
            .map { PhoneSIM(id: $1.key, number: $0 + 1, networkType: $1.value.shortLabel) }
    }

    /// Whether the phone said it takes SMS send requests. KDE Connect lists
    /// it only while its SMS plugin is on. A phone that lists nothing at all
    /// is given the benefit of the doubt.
    func canSendSMS(_ deviceId: String) -> Bool {
        guard let capabilities = connectedDevices[deviceId]?.peerDeviceInfo?.incomingCapabilities else { return false }
        return capabilities.isEmpty || capabilities.contains(PacketType.smsRequest)
    }

    /// Media keys only reach a player the phone reported; without one the
    /// request would be dropped without a word.
    func hasPhoneMediaPlayer(_ deviceId: String) -> Bool {
        !(mediaControlPlugin.media[deviceId]?.players ?? []).isEmpty
    }

    func phoneDriveState(_ deviceId: String) -> PhoneFilesController.DriveState {
        PhoneFilesController.shared.driveState(for: deviceId)
    }

    func showPhoneDrive(_ deviceId: String) {
        PhoneFilesController.shared.showInFinder(deviceId)
    }
}
