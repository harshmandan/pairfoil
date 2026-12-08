//
//  DoNotDisturbPlugin.swift
//  Pairfoil
//
//  The phone's Do Not Disturb: shown on this Mac, switched from here, and
//  optionally switched on while a macOS Focus is on.
//
//  UNMERGED PROTOCOL. This follows two proposals that were still open when
//  it was written (December 2026):
//    - kdeconnect-android!786
//      https://invent.kde.org/network/kdeconnect-android/-/merge_requests/786
//    - kdeconnect-kde!1062 (plugins/dnd, its README is the spec)
//      https://invent.kde.org/network/kdeconnect-kde/-/merge_requests/1062
//  Packet types, field names and behaviour may still change in review.
//  Check this file against the merged versions before relying on it, and
//  until then expect stock KDE Connect for Android to send nothing here:
//  the plugin then stays silent and the UI shows no Do Not Disturb at all.
//
//  The protocol, as proposed:
//    phone → desktop  kdeconnect.dnd          { enabled, filter, canControl }
//        sent on connect, on every change, and when the phone's "access to
//        Do Not Disturb" permission is granted or taken away.
//    desktop → phone  kdeconnect.dnd.request  { enabled?, mode?, icon?, request? }
//        `enabled` turns DND on (Priority only) or restores what was on
//        before; `request: true` asks for a kdeconnect.dnd reply. `mode` and
//        `icon` name an Android 15 mode of KDE Connect's own; Pairfoil
//        doesn't use them yet.
//  The desktop only mirrors and switches the phone's state; it never
//  reports its own. That's KDE's side of the MR too.
//

import Combine
import Foundation

/// The phone's Do Not Disturb, as its last kdeconnect.dnd packet said.
nonisolated struct PhoneDoNotDisturb: Equatable, Sendable {
    /// Android's interruption filter, by the names the MR sends.
    enum Filter: String, Sendable {
        case all, priority, alarms, none, unknown
    }

    var isEnabled: Bool
    var filter: Filter
    /// Whether the phone takes "turn on/off" requests. False until the user
    /// gives KDE Connect access to Do Not Disturb in Android's settings.
    var canControl: Bool

    /// Reads a kdeconnect.dnd packet, with KDE's defaults for missing
    /// fields: off, "unknown", no control. Nil for any other type.
    init?(packet: NetworkPacket) {
        guard packet.type == PacketType.dnd else { return nil }
        isEnabled = packet.bool(for: "enabled")
        filter = packet.string(for: "filter").flatMap(Filter.init(rawValue:)) ?? .unknown
        canControl = packet.bool(for: "canControl")
    }

    init(isEnabled: Bool, filter: Filter = .priority, canControl: Bool = true) {
        self.isEnabled = isEnabled
        self.filter = filter
        self.canControl = canControl
    }

    /// What the phone lets through, in words, for help tags.
    var filterDescription: String {
        switch filter {
        case .all: String(localized: "Everything")
        case .priority: String(localized: "Priority only")
        case .alarms: String(localized: "Alarms only")
        case .none: String(localized: "Nothing")
        case .unknown: String(localized: "Unknown")
        }
    }
}

/// The packets this Mac sends, built in one place so tests can read them.
nonisolated enum DoNotDisturbRequest {
    /// Turns the phone's Do Not Disturb on or off.
    static func setEnabled(_ enabled: Bool) -> NetworkPacket {
        NetworkPacket(type: PacketType.dndRequest, body: ["enabled": enabled])
    }

    /// Asks the phone to say where its Do Not Disturb stands.
    static func state() -> NetworkPacket {
        NetworkPacket(type: PacketType.dndRequest, body: ["request": true])
    }
}

// MARK: - Focus

/// Turning the phone's Do Not Disturb on while a macOS Focus is on, and off
/// again after.
///
/// macOS tells an app about Focus only through its Focus filter: the system
/// runs PairfoilFocusFilter when a Focus that has it starts, and again with
/// its defaults when the Focus ends. Reading the Focus otherwise needs an
/// entitlement Pairfoil can't have. So syncing is opt-in per Focus: the user
/// adds Pairfoil's filter to a Focus and turns on its "Turn On Phone's Do
/// Not Disturb". That switch is off by default, and off is what the system
/// sends when the Focus ends, which is how the end is told from the start.
///
/// The other way, the phone's Do Not Disturb turning a Focus on, isn't
/// possible: macOS has no API for an app to turn on a Focus.
nonisolated enum DoNotDisturbFocusSync {
    /// Set while a Focus asking for the phone's Do Not Disturb is on.
    static let focusKey = "pairfoil_focus_wants_phone_dnd"
    /// The devices whose Do Not Disturb this Mac turned on for a Focus, kept
    /// across launches so a Focus that ends after a restart still turns it off.
    static let ownedKey = "pairfoil_phone_dnd_owned_by_focus"

    static func focusWantsDoNotDisturb(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: focusKey)
    }

    static func setFocusWantsDoNotDisturb(_ wants: Bool, in defaults: UserDefaults = .standard) {
        if wants { defaults.set(true, forKey: focusKey) } else { defaults.removeObject(forKey: focusKey) }
    }

    /// How far this Mac's own "on" for a device has got.
    enum Claim: String, Codable, Sendable {
        /// Asked for, and the phone hasn't said it's on yet. Reports of "off"
        /// that were already on their way are ignored meanwhile.
        case requested
        /// The phone said it's on.
        case confirmed
    }

    enum Decision: Equatable, Sendable {
        case nothing
        /// Ask the phone to turn it on, and claim it.
        case turnOn
        /// Ask the phone to turn it off, and let the claim go.
        case turnOff
        /// Let the claim go without asking anything: it's already off.
        case release
    }

    /// What to do for one device, given what the Focus wants, what the
    /// phone last said and whether this Mac turned its Do Not Disturb on.
    ///
    /// The rules, in order:
    /// - Nothing before the phone has reported, or while it can't be
    ///   controlled: a request would be ignored.
    /// - Focus on: turn it on, unless it already is. A Do Not Disturb the
    ///   user turned on themselves isn't claimed, so the Focus ending leaves
    ///   it alone. (The Android MR also tries to keep it, but checking here
    ///   doesn't depend on that.)
    /// - Focus on and the user turned it off on the phone: respect that,
    ///   let the claim go, and don't turn it back on.
    /// - Focus off: turn off only what this Mac turned on.
    static func decide(focusWantsOn: Bool, phone: PhoneDoNotDisturb?, claim: Claim?) -> Decision {
        guard let phone else { return .nothing }
        if focusWantsOn {
            switch claim {
            case nil:
                return phone.isEnabled || !phone.canControl ? .nothing : .turnOn
            case .requested:
                return .nothing
            case .confirmed:
                return phone.isEnabled ? .nothing : .release
            }
        }
        switch claim {
        case nil:
            return .nothing
        case .requested:
            // The phone may be turning it on right now, with an older "off"
            // report still on its way: turn it off regardless.
            return phone.canControl ? .turnOff : .release
        case .confirmed:
            return phone.isEnabled && phone.canControl ? .turnOff : .release
        }
    }

    /// The claim after the phone reports `phone`: a requested claim is
    /// confirmed once the phone says it's on.
    static func claim(_ claim: Claim?, after phone: PhoneDoNotDisturb) -> Claim? {
        claim == .requested && phone.isEnabled ? .confirmed : claim
    }
}

// MARK: - Plugin

/// KDE Connect's proposed dnd plugin, desktop side. See the top of the file.
final class DoNotDisturbPlugin: ObservableObject, PairfoilPlugin {
    let supportedPacketTypes = [PacketType.dnd]

    /// What each device last said, by device ID. Absent until a phone with
    /// the plugin reports, which a phone without it never does.
    @Published private(set) var states: [String: PhoneDoNotDisturb] = [:]

    /// Each device's connection, to tell a stale disconnect from a live one.
    private var connections: [String: DeviceConnection] = [:]
    /// How a packet reaches each connected device. A closure rather than the
    /// connection itself so tests can stand in for the phone.
    private var senders: [String: (NetworkPacket) -> Void] = [:]
    private let defaults: UserDefaults
    /// This Mac's Focus claims, by device ID; see DoNotDisturbFocusSync.
    private var claims: [String: DoNotDisturbFocusSync.Claim] {
        didSet { defaults.set(try? JSONEncoder().encode(claims), forKey: DoNotDisturbFocusSync.ownedKey) }
    }

    /// Tests pass their own defaults.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        claims = defaults.data(forKey: DoNotDisturbFocusSync.ownedKey)
            .flatMap { try? JSONDecoder().decode([String: DoNotDisturbFocusSync.Claim].self, from: $0) } ?? [:]
    }

    func onConnected(connection: DeviceConnection) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId else { return }
        connections[deviceId] = connection
        attach(deviceId: deviceId) { [weak connection] in connection?.send(packet: $0) }
    }

    /// Starts talking to a device. The phone reports on connect anyway;
    /// asking too covers a plugin started later by its switch, as KDE's
    /// connected() does.
    func attach(deviceId: String, send: @escaping (NetworkPacket) -> Void) {
        senders[deviceId] = send
        send(DoNotDisturbRequest.state())
    }

    /// The phone keeps its state across a new connection; only move to it.
    func onConnectionReplaced(old: DeviceConnection, new: DeviceConnection) {
        guard let deviceId = new.peerDeviceInfo?.deviceId else { return }
        connections[deviceId] = new
        senders[deviceId] = { [weak new] in new?.send(packet: $0) }
    }

    func onDisconnected(connection: DeviceConnection) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId, connections[deviceId] === connection else { return }
        connections[deviceId] = nil
        detach(deviceId: deviceId)
    }

    /// The device went away. Its claim stays: if the Focus ends meanwhile,
    /// Do Not Disturb is turned off once the phone is back and reports.
    func detach(deviceId: String) {
        senders[deviceId] = nil
        if states[deviceId] != nil { states[deviceId] = nil }
    }

    func forget(deviceId: String) {
        connections[deviceId] = nil
        senders[deviceId] = nil
        if states[deviceId] != nil { states[deviceId] = nil }
        if claims[deviceId] != nil { claims[deviceId] = nil }
    }

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId,
              let state = PhoneDoNotDisturb(packet: packet) else { return }
        receive(state, from: deviceId)
    }

    /// Takes in what the phone reported, then follows the Focus.
    func receive(_ state: PhoneDoNotDisturb, from deviceId: String) {
        if states[deviceId] != state { states[deviceId] = state }
        let claim = DoNotDisturbFocusSync.claim(claims[deviceId], after: state)
        if claims[deviceId] != claim { claims[deviceId] = claim }
        followFocus(deviceId: deviceId)
    }

    /// Switched from this Mac by hand: the user's choice, so any Focus claim
    /// goes and the Focus ending won't undo it.
    func setEnabled(_ enabled: Bool, deviceId: String) {
        guard let send = senders[deviceId] else { return }
        if claims[deviceId] != nil { claims[deviceId] = nil }
        send(DoNotDisturbRequest.setEnabled(enabled))
        PairfoilLog("[DoNotDisturb] Asked the phone to turn Do Not Disturb \(enabled ? "on" : "off")")
    }

    /// A Focus started or ended: applies it to every connected phone. One
    /// that isn't connected catches up when it next reports.
    func focusChanged() {
        for deviceId in senders.keys { followFocus(deviceId: deviceId) }
    }

    /// Whether this Mac turned the device's Do Not Disturb on for a Focus.
    func isClaimedByFocus(_ deviceId: String) -> Bool { claims[deviceId] != nil }

    private func followFocus(deviceId: String) {
        let decision = DoNotDisturbFocusSync.decide(
            focusWantsOn: DoNotDisturbFocusSync.focusWantsDoNotDisturb(in: defaults),
            phone: states[deviceId], claim: claims[deviceId])
        switch decision {
        case .nothing:
            return
        case .release:
            claims[deviceId] = nil
        case .turnOn, .turnOff:
            guard let send = senders[deviceId] else { return }
            let on = decision == .turnOn
            claims[deviceId] = on ? .requested : nil
            send(DoNotDisturbRequest.setEnabled(on))
            PairfoilLog("[DoNotDisturb] Focus \(on ? "started" : "ended"): asked the phone to turn Do Not Disturb \(on ? "on" : "off")")
        }
    }
}
