//
//  HiddenTextFixer.swift
//  Pairfoil
//
//  Where the person is in letting KDE Connect read hidden notifications:
//  what's missing, found out by looking, never by asking them.
//  HiddenTextWindow draws it. Nothing on the phone changes until
//  `change(to:)`.
//

import Observation
import SwiftUI

@MainActor @Observable
final class HiddenTextFixer {
    typealias Phone = HiddenTextAccess.Phone

    enum Stage: Equatable {
        case checking
        case needsADB
        case needsPhone
        /// Plugged in, but USB debugging is off, so adb can't see it.
        case needsDebugging(name: String)
        /// Its "Allow USB debugging?" hasn't been answered.
        case needsApproval(Phone)
        /// Debugging is on, but adb gets no answer.
        case needsReconnect(name: String)
        /// Ready to change; `isAllowed` is how the phone is set now.
        case ready(Phone, isAllowed: Bool)
        case working(Phone)
        case done(Phone, isAllowed: Bool)
        case failed(Phone?, String)

        /// The step it's at, of `HiddenTextWindow`'s five.
        var step: Int {
            switch self {
            case .checking, .needsADB: 0
            case .needsPhone, .failed(nil, _): 1
            case .needsDebugging: 2
            case .needsApproval, .needsReconnect: 3
            case .ready, .working, .failed: 4
            case .done: 5
            }
        }
    }

    private(set) var stage: Stage
    /// Phones to choose from, when more than one is connected.
    private(set) var phones: [Phone] = []
    @ObservationIgnored private let access: HiddenTextAccess
    @ObservationIgnored private let isADBInstalled: () -> Bool
    @ObservationIgnored private let pluggedIn: @Sendable () -> AndroidUSB.Phone?
    /// Told how a phone is set, whenever that's learned.
    @ObservationIgnored private let learned: (Phone, Bool) -> Void
    /// Held at one stage, for previews and captures.
    @ObservationIgnored private let isFixed: Bool
    @ObservationIgnored private var chosenSerial: String?
    /// adb takes a moment to list a phone after debugging is turned on.
    @ObservationIgnored private var looksWithoutAnswer = 0

    init(access: HiddenTextAccess = HiddenTextAccess(),
         isADBInstalled: @escaping () -> Bool = { ADBTransport.executable != nil },
         pluggedIn: @escaping @Sendable () -> AndroidUSB.Phone? = { AndroidUSB.connectedPhone() },
         learned: @escaping (Phone, Bool) -> Void = { _, _ in }) {
        self.access = access
        self.isADBInstalled = isADBInstalled
        self.pluggedIn = pluggedIn
        self.learned = learned
        stage = .checking
        isFixed = false
    }

    init(showing stage: Stage) {
        access = HiddenTextAccess()
        isADBInstalled = { true }
        pluggedIn = { nil }
        learned = { _, _ in }
        self.stage = stage
        isFixed = true
    }

    /// Looks again and again until the window closes, so each step ticks
    /// itself off.
    func watch() async {
        guard !isFixed else { return }
        while !Task.isCancelled {
            await look()
            try? await Task.sleep(for: .seconds(1.5))
        }
    }

    /// One look. Leaves a change that's running, or its result, alone.
    func look() async {
        guard isLooking else { return }
        guard isADBInstalled() else { return set(.needsADB) }
        do {
            let found = try await access.phones()
            guard isLooking else { return }
            if phones != found { phones = found }
            guard let phone = Self.pick(from: found, chosen: chosenSerial) else { return await lookAtUSB() }
            switch phone.state {
            case .needsApproval: return set(.needsApproval(phone))
            case .offline: return noAnswer(from: phone.name)
            case .ready: looksWithoutAnswer = 0
            }
            // Asked once per phone, not at every look.
            if case .ready(phone, _) = stage { return }
            let isAllowed = try await access.isAllowed(on: phone.serial)
            guard isLooking else { return }
            learned(phone, isAllowed)
            set(.ready(phone, isAllowed: isAllowed))
        } catch HiddenTextError.disconnected {
            // Pulled between the two commands; the next look finds it gone.
        } catch {
            guard isLooking, !Task.isCancelled else { return }
            set(.failed(Self.pick(from: phones, chosen: chosenSerial), error.localizedDescription))
        }
    }

    /// adb lists nothing: not plugged in, or plugged in with debugging off?
    private func lookAtUSB() async {
        let pluggedIn = pluggedIn
        let phone = await Task.detached { pluggedIn() }.value
        guard isLooking else { return }
        guard let phone else {
            looksWithoutAnswer = 0
            return set(.needsPhone)
        }
        if phone.hasDebugging { noAnswer(from: phone.name) } else { set(.needsDebugging(name: phone.name)) }
    }

    private func noAnswer(from name: String) {
        looksWithoutAnswer += 1
        if looksWithoutAnswer > 2 { set(.needsReconnect(name: name)) }
    }

    func choose(_ serial: String) {
        guard serial != chosenSerial, isLooking else { return }
        chosenSerial = serial
        stage = .checking
        Task { await look() }
    }

    func change(to allowed: Bool) async {
        guard case .ready(let phone, _) = stage else { return }
        stage = .working(phone)
        do {
            try await access.setAllowed(allowed, on: phone.serial)
            learned(phone, allowed)
            stage = .done(phone, isAllowed: allowed)
        } catch {
            stage = .failed(phone, error.localizedDescription)
        }
    }

    func tryAgain() {
        stage = .checking
        Task { await look() }
    }

    /// The chosen phone while it's there, else one that's ready, else one
    /// that's nearly so.
    static func pick(from phones: [Phone], chosen: String?) -> Phone? {
        phones.first { $0.serial == chosen } ?? phones.first { $0.state == .ready }
            ?? phones.first { $0.state == .needsApproval } ?? phones.first
    }

    private var isLooking: Bool {
        switch stage {
        case .working, .done, .failed: false
        default: true
        }
    }

    private func set(_ new: Stage) {
        if stage != new { stage = new }
    }
}
