//
//  PairfoilService+Pairing.swift
//  Pairfoil
//
//  Pairing and unpairing, and the notifications that go with them.
//

import Foundation
import UserNotifications

extension PairfoilService {
    // MARK: - Pairing & User Actions
    func requestPair(with deviceInfo: DeviceInfo) {
        if let conn = connectedDevices[deviceInfo.deviceId], !conn.isDisconnected {
            conn.requestPairing()
        } else if let endpoint = discoveredDeviceEndpoints[deviceInfo.deviceId] {
            dial(deviceInfo.deviceId, host: endpoint.host, port: endpoint.port, requestPairing: true)
        }
    }

    /// Accepts the pending request only if it is still the one the user saw.
    /// `incomingPairRequest` is a single slot that any peer can overwrite, so
    /// the caller passes the device ID and certificate fingerprint it showed;
    /// if another request has taken the slot since, nothing is accepted.
    func acceptIncomingPairRequest(deviceId: String, fingerprint: String?) {
        guard let pairReq = incomingPairRequest else { return }
        guard pairReq.info.deviceId == deviceId,
              SocketTLS.fingerprintsMatch(pairReq.connection.peerCertificateFingerprint, fingerprint) else {
            PairfoilLog("[PairfoilService] Not accepting: the pending pairing request changed after it was shown")
            return
        }
        // Between two connections: the request moves to the next one, or ends
        // in a few seconds. Until then it stays up to be accepted.
        guard !pairReq.connection.isDisconnected || pairReq.connection.hasHandedOverPairing else {
            PairfoilLog("[PairfoilService] Not accepting yet: the device is reconnecting")
            return
        }
        dismissPairingRequestNotification(deviceId: pairReq.info.deviceId)
        pairReq.connection.acceptPairing()
        incomingPairRequest = nil
    }

    func rejectIncomingPairRequest() {
        guard let pairReq = incomingPairRequest else { return }
        dismissPairingRequestNotification(deviceId: pairReq.info.deviceId)
        pairReq.connection.rejectPairing()
        incomingPairRequest = nil
    }

    /// What's stored for the device is forgotten when the trust store
    /// announces the removal (forgetDevice), as for every other way a
    /// pairing ends.
    func unpair(deviceId: String) {
        dismissPairingRequestNotification(deviceId: deviceId)
        connectionLock.withLock {
            activeConnections[deviceId] = nil
            heldPairings[deviceId] = nil
        }
        if let conn = connectedDevices[deviceId] {
            conn.unpair()
            deactivatePlugins(for: conn)
            connectedDevices.removeValue(forKey: deviceId)
        }
        trustStore.remove(deviceId: deviceId, reason: "unpaired on this Mac")
    }

    func sendPing(to deviceId: String) {
        if let conn = connectedDevices[deviceId] {
            pingPlugin.sendPing(to: conn)
        }
    }


    // MARK: - Notifications
    func showPairingRequestNotification(info: DeviceInfo, connection: DeviceConnection) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Pairing Request")
        content.subtitle = info.deviceName
        // The same code KDE Connect shows on the phone. Comparing the two is
        // what tells the user nobody is in between.
        if let key = connection.verificationKey {
            content.body = String(localized: "Verification key: \(key)\nCheck that \(info.deviceName) shows the same key.")
        } else {
            content.body = String(localized: "\(info.deviceName) wants to pair with this Mac.")
        }
        content.sound = .default
        content.categoryIdentifier = "PAIRFOIL_PAIR_REQUEST_CATEGORY"
        content.userInfo = [
            "deviceId": info.deviceId,
            "fingerprint": connection.peerCertificateFingerprint ?? ""
        ]

        let request = UNNotificationRequest(
            identifier: "kde_pair_\(info.deviceId)",
            content: content,
            trigger: nil
        )

        // @Sendable: UserNotifications calls this on its own queue, not the main actor.

        UNUserNotificationCenter.current().add(request) { @Sendable error in
            if let error = error {
                PairfoilLog("[PairfoilService] Failed to post pairing notification: \(error)")
            }
        }
    }

    /// A paired device came back with a different certificate. That is what
    /// an impostor looks like, and also a reinstall of KDE Connect, so it's
    /// said once per launch with what to do in the second case.
    func warnCertificateMismatch(_ info: DeviceInfo) {
        guard warnedMismatches.insert(info.deviceId).inserted else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "\(info.deviceName) Wasn't Connected")
        content.body = String(localized: "It identified itself with a different key than when it was paired. If you reinstalled KDE Connect on it, unpair it in Pairfoil and pair again.")
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "kde_mismatch_\(info.deviceId)", content: content, trigger: nil))
    }

    func dismissPairingRequestNotification(deviceId: String) {
        let id = "kde_pair_\(deviceId)"
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
    }
}
