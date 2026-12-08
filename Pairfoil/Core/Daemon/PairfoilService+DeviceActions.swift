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
protocol DeviceActions: AnyObject {
    func sendPing(to deviceId: String)
    func sendClipboard(to deviceId: String)
    func copyReceivedClipboard(_ text: String)
    func cancelTransfer(_ transferId: UUID)
    func sendFiles(_ urls: [URL], to deviceId: String)
    func ringPhone(_ deviceId: String)
    func pair(with deviceId: String)
    func unpair(deviceId: String)
    func executeCommand(_ commandId: String, on deviceId: String)
    func saveCommand(_ command: RemoteCommand, on deviceId: String)
    func deleteCommand(_ commandId: String, on deviceId: String)
    func sendSMS(_ text: String, to addresses: [String], threadId: Int64?, subId: Int64?,
                 attachments: [OutgoingAttachment], from deviceId: String)
    func retrySMS(_ messageId: String, threadId: Int64, on deviceId: String)
    func canRetrySMS(_ message: SMSMessage, on deviceId: String) -> Bool
    func refreshMessages(on deviceId: String)
    func openThread(_ threadId: Int64, on deviceId: String)
    func openAttachment(_ attachment: SMSAttachment, on deviceId: String)
    func loadEarlierMessages(_ threadId: Int64, on deviceId: String)
    func markThreadRead(_ threadId: Int64, on deviceId: String)
    func setPhoneVolume(_ volume: Int, deviceId: String)
    func mediaAction(_ action: String, deviceId: String)
    func chooseMediaPlayer(_ player: String?, on deviceId: String)
    func reply(to notification: PhoneNotification, text: String)
    func dismiss(_ notification: PhoneNotification)
    func perform(_ action: String, on notification: PhoneNotification)
}

extension PairfoilService: DeviceActions {
    /// To this device only, and even with clipboard sync off: it was asked
    /// for. Broadcasting reached every phone but this one when its sync was off.
    func sendClipboard(to deviceId: String) {
        guard let text = NSPasteboard.general.string(forType: .string),
              let conn = connection(for: deviceId) else { return }
        clipboardPlugin.send(text, to: conn)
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
        runCommandPlugin.startCommand(key: commandId, connection: connection(for: deviceId))
    }

    func saveCommand(_ command: RemoteCommand, on deviceId: String) {
        if runCommandPlugin.commands.contains(where: { $0.id == command.id }) {
            runCommandPlugin.updateCommand(command, connection: connection(for: deviceId))
        } else {
            runCommandPlugin.addCommand(command, connection: connection(for: deviceId))
        }
    }

    func deleteCommand(_ commandId: String, on deviceId: String) {
        runCommandPlugin.removeCommand(id: commandId, connection: connection(for: deviceId))
    }

    func sendSMS(_ text: String, to addresses: [String], threadId: Int64?, subId: Int64?,
                 attachments: [OutgoingAttachment], from deviceId: String) {
        guard let conn = connection(for: deviceId) else { return }
        smsPlugin.sendSMS(text: text, to: addresses, threadId: threadId, subId: subId, attachments: attachments,
                          connection: conn)
    }

    func retrySMS(_ messageId: String, threadId: Int64, on deviceId: String) {
        guard let conn = connection(for: deviceId) else { return }
        smsPlugin.retry(messageId: messageId, threadId: threadId, connection: conn)
    }

    func canRetrySMS(_ message: SMSMessage, on deviceId: String) -> Bool {
        smsPlugin.canRetry(message)
    }

    func refreshMessages(on deviceId: String) {
        guard let conn = connection(for: deviceId) else { return }
        smsPlugin.requestAllConversations(connection: conn)
    }

    func openThread(_ threadId: Int64, on deviceId: String) {
        guard let conn = connection(for: deviceId) else { return }
        smsPlugin.openThread(threadId: threadId, connection: conn)
    }

    func openAttachment(_ attachment: SMSAttachment, on deviceId: String) {
        smsPlugin.openAttachment(attachment, deviceId: deviceId, connection: connection(for: deviceId))
    }

    func loadEarlierMessages(_ threadId: Int64, on deviceId: String) {
        guard let conn = connection(for: deviceId) else { return }
        smsPlugin.requestEarlierMessages(threadId: threadId, connection: conn)
    }

    func markThreadRead(_ threadId: Int64, on deviceId: String) {
        smsPlugin.markThreadRead(threadId: threadId, deviceId: deviceId)
    }

    func chooseMediaPlayer(_ player: String?, on deviceId: String) {
        guard let conn = connection(for: deviceId) else { return }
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
}
