//
//  KeepAwake.swift
//  Pairfoil
//
//  Keeps the Mac from sleeping when it's idle, asked from the phone's Run
//  Command list. Done in-app with a power assertion, as `caffeinate` does,
//  not by running a command: a shell command would end, and with it the
//  assertion, as soon as it returned.
//
//  The assertion stays until the user turns it off, from the phone or the
//  menu bar, not when the phone disconnects: a phone leaving Wi-Fi or
//  sleeping is no sign that the long download or render the Mac was kept
//  awake for is done. It ends with Pairfoil, which macOS enforces anyway by
//  dropping a process's assertions when it exits.
//

import AppKit
import IOKit.pwr_mgt
import Observation

/// Taking and dropping power assertions, replaceable so tests don't hold
/// the real Mac awake.
@MainActor
protocol PowerAssertions {
    /// The assertion's ID, or nil if macOS refused it.
    func preventIdleSleep(reason: String) -> IOPMAssertionID?
    func release(_ id: IOPMAssertionID)
}

struct SystemPowerAssertions: PowerAssertions {
    func preventIdleSleep(reason: String) -> IOPMAssertionID? {
        var id = IOPMAssertionID(0)
        // Idle system sleep only: the display may still sleep, and the lid
        // or the Apple menu still put the Mac to sleep, as with caffeinate -i.
        let result = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 reason as CFString, &id)
        return result == kIOReturnSuccess ? id : nil
    }

    func release(_ id: IOPMAssertionID) {
        IOPMAssertionRelease(id)
    }
}

@Observable
final class KeepAwake {
    static let shared = KeepAwake()

    /// Held while the Mac is kept awake.
    private(set) var assertion: IOPMAssertionID?
    /// The phone that asked, for the menu bar and the log.
    private(set) var requestedBy: String?

    var isOn: Bool { assertion != nil }

    @ObservationIgnored private let power: any PowerAssertions
    @ObservationIgnored private var quitObserver: NSObjectProtocol?

    init(power: any PowerAssertions = SystemPowerAssertions()) {
        self.power = power
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            // Delivered on the main queue, as asked above.
            MainActor.assumeIsolated { self?.turnOff() }
        }
    }

    /// Keeps the Mac awake. True when it is, including when it already was.
    @discardableResult
    func turnOn(requestedBy name: String) -> Bool {
        requestedBy = name
        guard assertion == nil else { return true }
        guard let id = power.preventIdleSleep(reason: "Kept awake from \(name) with Pairfoil") else {
            PairfoilLog("[KeepAwake] macOS refused to keep this Mac awake")
            requestedBy = nil
            return false
        }
        assertion = id
        PairfoilLog("[KeepAwake] \(name) is keeping this Mac awake")
        return true
    }

    func turnOff() {
        guard let id = assertion else { return }
        power.release(id)
        assertion = nil
        requestedBy = nil
        PairfoilLog("[KeepAwake] This Mac may sleep again")
    }
}

/// Entries Pairfoil adds to the phone's Run Command list and runs itself.
/// Their IDs start with a prefix no other command can have: the user's own
/// commands get UUIDs, shortcuts get "shortcut:", and a saved command that
/// somehow carries the prefix is left out, so a key never means two things.
enum BuiltInCommand: String, CaseIterable {
    case keepAwake = "pairfoil:keep-awake"
    case allowSleep = "pairfoil:allow-sleep"

    nonisolated static let prefix = "pairfoil:"

    nonisolated static func isReserved(_ id: String) -> Bool { id.hasPrefix(prefix) }

    var name: String {
        switch self {
        case .keepAwake: String(localized: "Keep Mac awake")
        case .allowSleep: String(localized: "Let Mac sleep")
        }
    }

    /// The phone shows this under the name, where a shell command would be.
    var summary: String {
        switch self {
        case .keepAwake: String(localized: "Built into Pairfoil: stops the Mac sleeping when idle")
        case .allowSleep: String(localized: "Built into Pairfoil: lets the Mac sleep again")
        }
    }

    var command: RemoteCommand { RemoteCommand(id: rawValue, name: name, command: summary) }
}
