//
//  AddPhoneFlow.swift
//  Pairfoil
//
//  Which step of Add Phone to show. The step follows the devices, not the
//  buttons: a phone that pairs from its own request, or from the menu bar,
//  moves the sheet on just as one paired from the sheet does.
//

import Foundation

nonisolated enum AddPhoneStep: Equatable, Sendable {
    /// Install KDE Connect on the phone.
    case getApp
    /// Pick a nearby phone and pair.
    case choosePhone
    /// Compare the key and wait for the phone to accept.
    case confirm(deviceId: String)
    /// The phone is paired.
    case done(deviceId: String)
}

nonisolated struct AddPhoneFlow: Equatable, Sendable {
    /// Past the first step: the person clicked Continue, or a phone was
    /// already nearby, so KDE Connect is on it.
    var hasContinued: Bool
    /// The phones paired when the sheet opened; one paired since is the
    /// one this sheet added.
    let pairedBefore: Set<String>
    /// The phone last asked to pair, to say so if it didn't answer.
    var lastChosen: String?

    init(pairedIds: some Sequence<String>, nearbyCount: Int) {
        pairedBefore = Set(pairedIds)
        hasContinued = nearbyCount > 0
    }

    /// The step for the devices as they are now. `awaitingIds` are nearby
    /// phones waiting to accept this Mac's request; `pairedIds` every
    /// paired phone.
    func step(awaitingIds: [String], pairedIds: [String]) -> AddPhoneStep {
        let added = pairedIds.filter { !pairedBefore.contains($0) }
        if let first = added.first {
            return .done(deviceId: lastChosen.flatMap { added.contains($0) ? $0 : nil } ?? first)
        }
        if let first = awaitingIds.first {
            return .confirm(deviceId: lastChosen.flatMap { awaitingIds.contains($0) ? $0 : nil } ?? first)
        }
        return hasContinued ? .choosePhone : .getApp
    }

    /// The phone that was asked and stopped waiting without pairing, back
    /// on the list: it timed out or was declined.
    func unansweredPhone(at step: AddPhoneStep) -> String? {
        step == .choosePhone ? lastChosen : nil
    }

    /// Remembers the phone being waited for.
    mutating func entered(_ step: AddPhoneStep) {
        if case .confirm(let id) = step { lastChosen = id }
    }
}
