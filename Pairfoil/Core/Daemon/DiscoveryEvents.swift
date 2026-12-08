//
//  DiscoveryEvents.swift
//  Pairfoil
//
//  What discovery heard and which connections failed, recently, for the
//  "Can't find your phone?" panel. The log has the same facts, but a user
//  can't be asked to read Console.
//

import Foundation

nonisolated struct DiscoveryEvent: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// A device announced itself over UDP (its identity packet).
        case identity(deviceId: String, name: String)
        /// The system's Bonjour browse found a KDE Connect service.
        case bonjour(deviceId: String)
        /// Dialling a device got no KDE Connect handshake back.
        case dialFailed(deviceId: String?)
    }

    let id = UUID()
    let kind: Kind
    let host: String
    let date: Date

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.kind == rhs.kind && lhs.host == rhs.host && lhs.date == rhs.date
    }
}

/// The last few events, newest first. Phones announce often, so a repeat
/// from the same address replaces its earlier entry rather than filling
/// the list with one phone.
@MainActor
final class DiscoveryEvents {
    static let shared = DiscoveryEvents()
    static let limit = 40

    private(set) var events: [DiscoveryEvent] = []

    func record(_ kind: DiscoveryEvent.Kind, host: String, at date: Date = .now) {
        events.removeAll { $0.kind == kind && $0.host == host }
        events.insert(DiscoveryEvent(kind: kind, host: host, date: date), at: 0)
        if events.count > Self.limit { events.removeLast(events.count - Self.limit) }
    }
}
