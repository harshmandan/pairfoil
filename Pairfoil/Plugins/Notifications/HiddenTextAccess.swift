//
//  HiddenTextAccess.swift
//  Pairfoil
//
//  Android 15 and later hide the text of notifications they think are
//  sensitive (sign-in codes, mostly) from apps like KDE Connect. The person
//  can let one app read them, but only over adb. This runs that, on the
//  phone they connected, after they said yes in HiddenTextWindow.
//
//  The commands are the ones KDE documents:
//  https://userbase.kde.org/KDEConnect (Sensitive Notification Content).
//
//  Android 17 also keeps texts with a code from apps that read texts, for
//  three hours, so they're missing from Messages too. That has a setting of
//  its own, changed along with the first:
//  https://developer.android.com/about/versions/17/behavior-changes-17
//

import Foundation

nonisolated enum HiddenTextError: LocalizedError, Equatable {
    case kdeConnectMissing
    /// Some makers don't let adb change this until a developer option is on.
    case blockedByPhone
    /// Android before 15 has no such setting.
    case notSupported
    /// The command ran, but the phone still says otherwise.
    case notKept
    case timedOut
    case disconnected
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .kdeConnectMissing: String(localized: "KDE Connect isn't installed on this phone.")
        case .blockedByPhone: String(localized: "The phone didn't allow the change. In Developer options, turn on “Disable permission monitoring”, restart the phone, then try again.")
        case .notSupported: String(localized: "This phone doesn't have this setting. Android added it in version 15.")
        case .notKept: String(localized: "The phone didn't keep the change. Its maker may not allow it.")
        case .timedOut: String(localized: "The phone didn't answer in time. Check the cable, then try again.")
        case .disconnected: String(localized: "The phone was disconnected. Connect it, then try again.")
        case .failed(let detail): detail
        }
    }

    /// What adb or the phone printed, as something to act on.
    static func reading(_ output: String) -> HiddenTextError {
        if output.contains("MANAGE_APP_OPS_MODES") { return .blockedByPhone }
        if output.contains("Unknown operation") { return .notSupported }
        if output.contains("No UID for") || output.contains("Unknown package") || output.contains("No package") {
            return .kdeConnectMissing
        }
        if ADBTransport.meansNotConnected(output) { return .disconnected }
        let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(detail.isEmpty ? String(localized: "adb stopped without saying why.") : detail)
    }
}

nonisolated struct HiddenTextAccess: Sendable {
    /// A phone adb can see, over USB or wireless debugging.
    struct Phone: Identifiable, Hashable, Sendable {
        enum State: Sendable {
            case ready
            /// Its "Allow USB debugging?" hasn't been answered.
            case needsApproval
            /// Listed, but it doesn't answer.
            case offline
        }

        let serial: String
        let name: String
        var state = State.ready
        var id: String { serial }
    }

    static let package = "org.kde.kdeconnect_tp"
    static let notifications = "RECEIVE_SENSITIVE_NOTIFICATIONS"
    /// Texts with a code. Android before 17 doesn't know it, nor hides them.
    static let texts = "READ_OTP_SMS"

    static func checkCommand(_ operation: String) -> String {
        "cmd appops get --user 0 \(package) \(operation)"
    }
    static let stopCommand = "am force-stop \(package)"
    /// A stopped app stays stopped until it's opened, so without this the
    /// phone would stay disconnected. The activity is looked up: its name
    /// has changed between KDE Connect versions.
    static let openCommand = "am start -n \"$(cmd package resolve-activity --brief -a android.intent.action.MAIN"
        + " -c android.intent.category.LAUNCHER \(package) | tail -n 1)\""

    /// `default` puts Android's own choice back, rather than a refusal.
    static func setCommand(_ operation: String, allowed: Bool) -> String {
        "cmd appops set --user 0 \(package) \(operation) \(allowed ? "allow" : "default")"
    }

    var runner: any ADBCommandRunning = ADBProcessRunner()
    var timeout: Duration = .seconds(20)

    func phones() async throws -> [Phone] {
        let output = try await run(["devices", "-l"])
        guard output.status == 0 else { throw HiddenTextError.reading(Self.text(of: output)) }
        return Self.parsePhones(String(decoding: output.stdout, as: UTF8.self))
    }

    /// Whether KDE Connect may read everything Android hides on this phone:
    /// sensitive notifications and, where they're hidden, texts with a code.
    func isAllowed(on serial: String) async throws -> Bool {
        guard try await isAllowed(Self.notifications, on: serial) else { return false }
        return try await textsAreAllowed(on: serial) ?? true
    }

    /// Nil when the phone has no such setting.
    private func textsAreAllowed(on serial: String) async throws -> Bool? {
        do {
            return try await isAllowed(Self.texts, on: serial)
        } catch HiddenTextError.notSupported {
            return nil
        }
    }

    private func isAllowed(_ operation: String, on serial: String) async throws -> Bool {
        let output = try await run(["-s", serial, "shell", Self.checkCommand(operation)])
        let text = Self.text(of: output)
        if text.contains("\(operation): allow") { return true }
        // The phone's shell can report an error and still exit with 0.
        guard output.status == 0, !text.contains("Error:"), !text.contains("Exception") else {
            throw HiddenTextError.reading(text)
        }
        return false
    }

    /// Changes it, checks that the phone kept it, and restarts KDE Connect,
    /// which only learns of it when it starts.
    func setAllowed(_ allowed: Bool, on serial: String) async throws {
        try await set(Self.notifications, allowed: allowed, on: serial)
        if try await textsAreAllowed(on: serial) != nil {
            try await set(Self.texts, allowed: allowed, on: serial)
        }
        for command in [Self.stopCommand, Self.openCommand] {
            let output = try await run(["-s", serial, "shell", command])
            guard output.status == 0 else { throw HiddenTextError.reading(Self.text(of: output)) }
        }
    }

    private func set(_ operation: String, allowed: Bool, on serial: String) async throws {
        let output = try await run(["-s", serial, "shell", Self.setCommand(operation, allowed: allowed)])
        let text = Self.text(of: output)
        guard output.status == 0, !text.contains("Error:"), !text.contains("Exception") else {
            throw HiddenTextError.reading(text)
        }
        guard try await isAllowed(operation, on: serial) == allowed else { throw HiddenTextError.notKept }
    }

    /// Whether the phone on adb is the paired one: the only one paired, or
    /// one of the same name. adb and KDE Connect share no ID.
    static func isSamePhone(_ phone: Phone, as deviceName: String, pairedCount: Int) -> Bool {
        if pairedCount == 1 { return true }
        let a = phone.name.lowercased(), b = deviceName.lowercased()
        return a == b || (min(a.count, b.count) > 3 && (a.hasPrefix(b + " ") || b.hasPrefix(a + " ")))
    }

    // MARK: - Reading adb

    /// Lines of `adb devices -l`: "SERIAL  device usb:1-1 product:x model:Pixel_9 …".
    static func parsePhones(_ output: String) -> [Phone] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count >= 2 else { return nil }
            let state: Phone.State
            switch fields[1] {
            case "device": state = .ready
            case "unauthorized", "authorizing": state = .needsApproval
            case "offline", "connecting": state = .offline
            default: return nil
            }
            let model = fields.first { $0.hasPrefix("model:") }?.dropFirst("model:".count)
            return Phone(serial: fields[0],
                         name: model.map { $0.replacingOccurrences(of: "_", with: " ") } ?? String(localized: "your phone"),
                         state: state)
        }
    }

    private static func text(of output: ADBOutput) -> String {
        String(decoding: output.stdout, as: UTF8.self) + output.stderr
    }

    /// Runs adb, stopping it when the phone doesn't answer: a command waits
    /// for good on a cable that was pulled at the wrong moment.
    private func run(_ arguments: [String]) async throws -> ADBOutput {
        let limit = TimeLimit()
        let timeout = timeout
        defer { limit.cancel() }
        let output = try await runner.run(arguments, stdin: nil, stdout: nil) { stop in
            limit.start(timeout, stop: stop)
        }
        if limit.hasPassed { throw HiddenTextError.timedOut }
        return output
    }

    /// @unchecked: every access is under the lock.
    private final class TimeLimit: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<Void, Never>?
        private var passed = false

        var hasPassed: Bool { lock.withLock { passed } }

        func start(_ timeout: Duration, stop: @escaping @Sendable () -> Void) {
            let task = Task.detached { [self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                lock.withLock { passed = true }
                stop()
            }
            lock.withLock { self.task = task }
        }

        func cancel() { lock.withLock { task }?.cancel() }
    }
}
