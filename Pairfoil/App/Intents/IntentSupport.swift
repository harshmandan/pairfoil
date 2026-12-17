//
//  IntentSupport.swift
//  Pairfoil
//
//  The decisions behind the Shortcuts actions, kept apart from AppIntents so
//  tests can run them without a phone or the Shortcuts runtime.
//

import AppIntents
import Foundation

/// Why an action couldn't run, in words Shortcuts shows the user.
nonisolated enum PhoneIntentError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case noPairedPhone
    case phoneNotPaired
    case notConnected(String)
    case noBattery(String)
    case smsUnsupported(String)
    case invalidNumber
    case emptyMessage
    case noSuchSIM(Int, available: Int)
    case nothingPlaying(String)
    case driveOff
    case driveNotReady(String)
    case clipboardEmpty
    case emptyText
    case noFiles
    case fileUnreadable(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noPairedPhone:
            "No phone is paired with Pairfoil yet. Pair one in Pairfoil first."
        case .phoneNotPaired:
            "That phone is no longer paired with Pairfoil."
        case .notConnected(let name):
            "\(name) isn't connected. Open KDE Connect on it and check it's on the same network as this Mac."
        case .noBattery(let name):
            "\(name) hasn't reported its battery. Check that the Battery plugin is on in KDE Connect."
        case .smsUnsupported(let name):
            "\(name) can't send texts from this Mac. Turn on the SMS plugin in KDE Connect and allow its SMS permission."
        case .invalidNumber:
            "Enter a phone number with at least 3 digits."
        case .emptyMessage:
            "The message is empty."
        case .noSuchSIM(let sim, let available):
            "The phone has no SIM \(sim); it reports \(available)."
        case .nothingPlaying(let name):
            "No media app on \(name) is playing or paused."
        case .driveOff:
            "The phone drive is off. Turn on Show phones in Finder in Pairfoil Settings › Files, and Phone Files for the phone in Settings › Devices."
        case .driveNotReady(let name):
            "\(name)'s drive isn't mounted yet."
        case .clipboardEmpty:
            "The clipboard has no text to send."
        case .emptyText:
            "There's no text to send."
        case .noFiles:
            "No files were given to send."
        case .fileUnreadable(let name):
            "Couldn't read “\(name)”."
        }
    }
}

/// Which paired device an action acts on when the shortcut doesn't say.
nonisolated enum PhoneChoice {
    struct Candidate: Equatable, Sendable {
        let id: String
        let name: String
        let isConnected: Bool
        let lastSeen: Date?
    }

    /// The device the user most likely means: the connected one the window
    /// points at, else any connected one, else the one seen most recently.
    /// With one phone, as most people have, it's always that one.
    static func defaultDevice(among candidates: [Candidate], preferred: String?) -> Candidate? {
        let connected = candidates.filter(\.isConnected)
        if let preferred, let match = connected.first(where: { $0.id == preferred }) { return match }
        // Name order keeps the pick stable between runs when two are connected.
        if let first = connected.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }).first {
            return first
        }
        return candidates.max { lhs, rhs in
            switch (lhs.lastSeen, rhs.lastSeen) {
            case let (l?, r?): l < r
            case (nil, _?): true
            case (_?, nil): false
            case (nil, nil): lhs.name.localizedStandardCompare(rhs.name) == .orderedDescending
            }
        }
    }

    /// The device a shortcut named, or the default when it named none. A
    /// named device that's gone (unpaired since) is an error, never quietly
    /// another phone: a text must not go out from the wrong one.
    static func resolve(requested: String?, among candidates: [Candidate], preferred: String?) throws(PhoneIntentError) -> Candidate {
        if let requested {
            guard let match = candidates.first(where: { $0.id == requested }) else { throw .phoneNotPaired }
            return match
        }
        guard let fallback = defaultDevice(among: candidates, preferred: preferred) else { throw .noPairedPhone }
        return fallback
    }
}

/// Checks an SMS before it's handed to the phone, which drops a bad one
/// without telling anyone.
nonisolated enum SMSIntentValidation {
    struct Message: Equatable {
        let address: String
        let text: String
        /// Android's subscription id, nil to let the phone pick.
        let subId: Int64?
    }

    /// `simNumber` is 1-based as Pairfoil numbers SIMs. A phone that hasn't
    /// sent its connectivity report yet lists no SIMs; SIM 1 is still fine
    /// then, as that's what it would use anyway.
    static func validate(number: String, message: String, simNumber: Int?, sims: [PhoneSIM]) throws(PhoneIntentError) -> Message {
        guard let address = normalizedNumber(number) else { throw .invalidNumber }
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw .emptyMessage }
        var subId: Int64?
        if let simNumber {
            if let sim = sims.first(where: { $0.number == simNumber }) {
                subId = sim.id
            } else if !(sims.isEmpty && simNumber == 1) {
                throw .noSuchSIM(simNumber, available: sims.count)
            }
        }
        return Message(address: address, text: message, subId: subId)
    }

    /// Digits with an optional leading +, formatting dropped. Short codes
    /// (3 digits and up) are allowed; letters are not, so a contact's name
    /// typed in the number field is caught here.
    static func normalizedNumber(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        for (index, character) in trimmed.enumerated() {
            if character.isASCII, character.isNumber {
                result.append(character)
            } else if character == "+", index == 0 {
                result.append(character)
            } else if " -().\u{00A0}".contains(character) {
                continue
            } else {
                return nil
            }
        }
        let digits = result.filter(\.isNumber).count
        return (3...20).contains(digits) ? result : nil
    }
}

nonisolated enum SharedText {
    /// A web link on its own opens in the phone's browser; anything else
    /// arrives as text the phone copies. KDE Connect sends the two as
    /// different packets for the same reason.
    static func link(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host(), !host.isEmpty else { return nil }
        return url
    }
}
