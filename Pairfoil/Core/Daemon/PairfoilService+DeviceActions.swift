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
    func sendSMS(_ text: String, to addresses: [String], threadId: Int64?, subId: Int64?, from deviceId: String)
    func refreshMessages(on deviceId: String)
    func openThread(_ threadId: Int64, on deviceId: String)
    func openAttachment(_ attachment: SMSAttachment, on deviceId: String)
    func loadEarlierMessages(_ threadId: Int64, on deviceId: String)
    func markThreadRead(_ threadId: Int64, on deviceId: String)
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
}

extension PairfoilService: DeviceActions {
    /// To this device only, and even with clipboard sync off: it was asked
    /// for. Broadcasting reached every phone but this one when its sync was off.
    /// Not with the Clipboard plugin off: that turns sending off entirely.
    func sendClipboard(to deviceId: String) {
        guard let text = NSPasteboard.general.string(forType: .string),
              let conn = connection(for: deviceId, plugin: .clipboard) else { return }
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
        runCommandPlugin.startCommand(key: commandId, connection: connection(for: deviceId, plugin: .runcommand))
    }

    func saveCommand(_ command: RemoteCommand, on deviceId: String) {
        if runCommandPlugin.commands.contains(where: { $0.id == command.id }) {
            runCommandPlugin.updateCommand(command, connection: connection(for: deviceId, plugin: .runcommand))
        } else {
            runCommandPlugin.addCommand(command, connection: connection(for: deviceId, plugin: .runcommand))
        }
    }

    func deleteCommand(_ commandId: String, on deviceId: String) {
        runCommandPlugin.removeCommand(id: commandId, connection: connection(for: deviceId, plugin: .runcommand))
    }

    func sendSMS(_ text: String, to addresses: [String], threadId: Int64?, subId: Int64?, from deviceId: String) {
        guard let conn = connection(for: deviceId, plugin: .sms) else { return }
        smsPlugin.sendSMS(text: text, to: addresses, threadId: threadId, subId: subId, connection: conn)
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
}
