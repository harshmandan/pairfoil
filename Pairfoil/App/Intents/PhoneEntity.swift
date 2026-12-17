//
//  PhoneEntity.swift
//  Pairfoil
//
//  A paired device, as Shortcuts lists it in an action's Phone field.
//

import AppIntents
import Foundation

nonisolated struct PhoneEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Phone" }
    static var defaultQuery: PhoneQuery { PhoneQuery() }

    /// The KDE Connect device ID: it survives renames, so a shortcut keeps
    /// pointing at the same phone.
    let id: String
    let name: String
    let isConnected: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: isConnected ? "Connected" : "Not connected",
            image: .init(systemName: "iphone.gen3"))
    }

    init(_ candidate: PhoneChoice.Candidate) {
        id = candidate.id
        name = candidate.name
        isConnected = candidate.isConnected
    }
}

nonisolated struct PhoneQuery: EntityQuery {
    init() {}

    @MainActor func entities(for identifiers: [String]) async throws -> [PhoneEntity] {
        let candidates = PhoneDevices.candidates()
        return identifiers.compactMap { id in candidates.first { $0.id == id }.map(PhoneEntity.init) }
    }

    @MainActor func suggestedEntities() async throws -> [PhoneEntity] {
        PhoneDevices.candidates()
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map(PhoneEntity.init)
    }

    /// Fills the Phone field when an action is added, so a one-phone user
    /// never has to pick.
    @MainActor func defaultResult() async -> PhoneEntity? {
        PhoneChoice.defaultDevice(among: PhoneDevices.candidates(), preferred: PhoneDevices.preferredId)
            .map(PhoneEntity.init)
    }
}

/// The live side of choosing a device: what the service knows now.
enum PhoneDevices {
    static func candidates() -> [PhoneChoice.Candidate] {
        PairfoilService.shared.intentDevices().map {
            PhoneChoice.Candidate(id: $0.id, name: $0.name, isConnected: $0.isConnected, lastSeen: $0.lastSeen)
        }
    }

    /// The device the main window and menu bar act on.
    static var preferredId: String? { PairfoilAppModel.shared.primaryDevice?.id }

    static func resolve(_ entity: PhoneEntity?) throws(PhoneIntentError) -> PhoneChoice.Candidate {
        try PhoneChoice.resolve(requested: entity?.id, among: candidates(), preferred: preferredId)
    }

    /// The device, once it's connected. Waits a few seconds first: the
    /// shortcut may have just launched Pairfoil or woken the Mac.
    static func connected(_ entity: PhoneEntity?) async throws -> PhoneChoice.Candidate {
        let device = try resolve(entity)
        guard await PairfoilService.shared.waitUntilConnected(device.id) else {
            throw PhoneIntentError.notConnected(device.name)
        }
        return device
    }
}
