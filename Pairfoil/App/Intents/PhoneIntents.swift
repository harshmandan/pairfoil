//
//  PhoneIntents.swift
//  Pairfoil
//
//  The Shortcuts actions. They run inside Pairfoil, which holds the phone's
//  connection, and none brings Pairfoil forward (openAppWhenRun stays at its
//  default, false): a shortcut run from a hotkey shouldn't pull a window
//  over what the user is doing.
//

import AppIntents
import AppKit
import Foundation
import UniformTypeIdentifiers

// MARK: - Ring

struct RingPhoneIntent: AppIntent {
    static var title: LocalizedStringResource { "Ring Phone" }
    static var description: IntentDescription {
        IntentDescription("Rings your phone at full volume, even when it's on silent, so you can find it.")
    }

    @Parameter(title: "Phone") var phone: PhoneEntity?

    static var parameterSummary: some ParameterSummary { Summary("Ring \(\.$phone)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let device = try await PhoneDevices.connected(phone)
        try PhoneIntentError.check(PairfoilService.shared.ringPhone(device.id))
        return .result(dialog: "Ringing \(device.name).")
    }
}

// MARK: - Battery

/// The battery as a value later actions can use: "If Level is below 20…".
struct PhoneBatteryStatus: TransientAppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Phone Battery" }

    @Property(title: "Level") var level: Int
    @Property(title: "Charging") var isCharging: Bool
    @Property(title: "Phone") var phoneName: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: isCharging ? "\(level)%, charging" : "\(level)%")
    }

    init() {}

    init(level: Int, isCharging: Bool, phoneName: String) {
        self.level = level
        self.isCharging = isCharging
        self.phoneName = phoneName
    }
}

struct GetPhoneBatteryIntent: AppIntent {
    static var title: LocalizedStringResource { "Get Phone Battery" }
    static var description: IntentDescription {
        IntentDescription("Gives your phone's battery level, from 0 to 100, and whether it's charging.")
    }

    @Parameter(title: "Phone") var phone: PhoneEntity?

    static var parameterSummary: some ParameterSummary { Summary("Get the battery of \(\.$phone)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<PhoneBatteryStatus> & ProvidesDialog {
        let device = try await PhoneDevices.connected(phone)
        let service = PairfoilService.shared
        // The phone reports its battery a moment after connecting.
        var battery = service.phoneBattery(device.id)
        for _ in 0..<12 where battery == nil {
            try? await Task.sleep(for: .milliseconds(250))
            battery = service.phoneBattery(device.id)
        }
        guard let battery else { throw PhoneIntentError.noBattery(device.name) }
        let status = PhoneBatteryStatus(level: battery.currentCharge, isCharging: battery.isCharging, phoneName: device.name)
        let dialog: IntentDialog = battery.isCharging
            ? "\(device.name) is at \(battery.currentCharge)% and charging."
            : "\(device.name) is at \(battery.currentCharge)%."
        return .result(value: status, dialog: dialog)
    }
}

// MARK: - Media

nonisolated enum PhoneMediaAction: String, AppEnum {
    case playPause = "PlayPause"
    case play = "Play"
    case pause = "Pause"
    case next = "Next"
    case previous = "Previous"

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Media Action" }
    static var caseDisplayRepresentations: [PhoneMediaAction: DisplayRepresentation] {
        [
            .playPause: "Play/Pause",
            .play: "Play",
            .pause: "Pause",
            .next: "Next Track",
            .previous: "Previous Track",
        ]
    }
}

struct ControlPhoneMediaIntent: AppIntent {
    static var title: LocalizedStringResource { "Control Phone Media" }
    static var description: IntentDescription {
        IntentDescription("Plays, pauses or skips what's playing on your phone.")
    }

    @Parameter(title: "Action", default: .playPause) var action: PhoneMediaAction
    @Parameter(title: "Phone") var phone: PhoneEntity?

    static var parameterSummary: some ParameterSummary { Summary("\(\.$action) on \(\.$phone)") }

    init() {}

    init(action: PhoneMediaAction) {
        self.action = action
    }

    @MainActor func perform() async throws -> some IntentResult {
        let device = try await PhoneDevices.connected(phone)
        let service = PairfoilService.shared
        // Players are reported just after connecting.
        for _ in 0..<8 where !service.hasPhoneMediaPlayer(device.id) {
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard service.hasPhoneMediaPlayer(device.id) else { throw PhoneIntentError.nothingPlaying(device.name) }
        service.mediaAction(action.rawValue, deviceId: device.id)
        return .result()
    }
}

// MARK: - Sharing

struct SendTextToPhoneIntent: AppIntent {
    static var title: LocalizedStringResource { "Send Text or Link to Phone" }
    static var description: IntentDescription {
        IntentDescription("Sends text to your phone. A web link on its own opens in the phone's browser; other text is offered to copy.")
    }

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true)) var text: String
    @Parameter(title: "Phone") var phone: PhoneEntity?

    static var parameterSummary: some ParameterSummary { Summary("Send \(\.$text) to \(\.$phone)") }

    @MainActor func perform() async throws -> some IntentResult {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PhoneIntentError.emptyText }
        let device = try await PhoneDevices.connected(phone)
        try PhoneIntentError.check(PairfoilService.shared.share(text: text, to: device.id))
        return .result()
    }
}

struct SendClipboardToPhoneIntent: AppIntent {
    static var title: LocalizedStringResource { "Send Clipboard to Phone" }
    static var description: IntentDescription {
        IntentDescription("Puts the text on this Mac's clipboard on your phone's clipboard, even with clipboard sync off.")
    }

    @Parameter(title: "Phone") var phone: PhoneEntity?

    static var parameterSummary: some ParameterSummary { Summary("Send the clipboard to \(\.$phone)") }

    @MainActor func perform() async throws -> some IntentResult {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            throw PhoneIntentError.clipboardEmpty
        }
        let device = try await PhoneDevices.connected(phone)
        try PhoneIntentError.check(PairfoilService.shared.sendClipboard(to: device.id))
        return .result()
    }
}

struct SendFileToPhoneIntent: AppIntent {
    static var title: LocalizedStringResource { "Send File to Phone" }
    static var description: IntentDescription {
        IntentDescription("Sends files to your phone's Downloads folder.")
    }

    @Parameter(title: "Files", supportedContentTypes: [.item]) var files: [IntentFile]
    @Parameter(title: "Phone") var phone: PhoneEntity?

    static var parameterSummary: some ParameterSummary { Summary("Send \(\.$files) to \(\.$phone)") }

    @MainActor func perform() async throws -> some IntentResult {
        guard !files.isEmpty else { throw PhoneIntentError.noFiles }
        let device = try await PhoneDevices.connected(phone)
        let folder = StagedFiles.shortcutSends.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            let urls = try Self.stage(files, in: folder)
            try PhoneIntentError.check(PairfoilService.shared.sendFiles(urls, to: device.id))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        // Pairfoil can run for weeks, so not only at launch.
        DispatchQueue.global(qos: .utility).async { StagedFiles.removeOld(in: StagedFiles.shortcutSends) }
        return .result()
    }

    /// Copies each file somewhere it outlives the shortcut. Sending reads
    /// the files after this returns, and Shortcuts may delete what it
    /// handed over (or hand over only data) as soon as the action ends.
    @MainActor private static func stage(_ files: [IntentFile], in folder: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try files.enumerated().map { index, file in
            let name = file.filename.isEmpty ? "File \(index + 1)" : file.filename
            // Two files can share a name; each gets its own folder.
            let target = folder.appendingPathComponent("\(index)", isDirectory: true).appendingPathComponent(name)
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let source = file.fileURL {
                    let scoped = source.startAccessingSecurityScopedResource()
                    defer { if scoped { source.stopAccessingSecurityScopedResource() } }
                    try FileManager.default.copyItem(at: source, to: target)
                } else {
                    try file.data.write(to: target)
                }
            } catch {
                throw PhoneIntentError.fileUnreadable(name)
            }
            return target
        }
    }
}

// MARK: - SMS

struct SendSMSIntent: AppIntent {
    static var title: LocalizedStringResource { "Send SMS from Phone" }
    static var description: IntentDescription {
        IntentDescription("Sends a text message from your phone's number.")
    }

    @Parameter(title: "Phone Number") var number: String
    @Parameter(title: "Message", inputOptions: String.IntentInputOptions(multiline: true)) var message: String
    @Parameter(title: "SIM", description: "Which SIM to send from, as Pairfoil numbers them (1 or 2). Leave empty for the phone's default.",
               inclusiveRange: (1, 4)) var sim: Int?
    @Parameter(title: "Phone") var phone: PhoneEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Text \(\.$message) to \(\.$number) from \(\.$phone)") {
            \.$sim
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        // The number and text are checked before waiting on the phone, so a
        // typo fails at once; the SIM only once the phone has listed them.
        _ = try SMSIntentValidation.validate(number: number, message: message, simNumber: nil, sims: [])
        let device = try await PhoneDevices.connected(phone)
        let service = PairfoilService.shared
        guard service.canSendSMS(device.id) else { throw PhoneIntentError.smsUnsupported(device.name) }
        // The phone lists its SIMs a moment after connecting.
        for _ in 0..<8 where sim != nil && service.phoneSIMs(device.id).isEmpty {
            try? await Task.sleep(for: .milliseconds(250))
        }
        let sms = try SMSIntentValidation.validate(
            number: number, message: message, simNumber: sim, sims: service.phoneSIMs(device.id))
        try PhoneIntentError.check(service.sendSMS(sms.text, to: [sms.address], threadId: nil, subId: sms.subId,
                                                   attachments: [], from: device.id))
        return .result(dialog: "Sent from \(device.name).")
    }
}

// MARK: - Phone drive

struct OpenPhoneDriveIntent: AppIntent {
    static var title: LocalizedStringResource { "Open Phone Drive" }
    static var description: IntentDescription {
        IntentDescription("Opens your phone's storage in Finder. The phone drive must be on in Pairfoil Settings › Files.")
    }

    @Parameter(title: "Phone") var phone: PhoneEntity?

    static var parameterSummary: some ParameterSummary { Summary("Open the drive of \(\.$phone)") }

    @MainActor func perform() async throws -> some IntentResult {
        let device = try PhoneDevices.resolve(phone)
        let service = PairfoilService.shared
        // Off is the user's choice; this never turns it on for them.
        let state = service.phoneDriveState(device.id)
        guard state != .turnedOff, state != .phoneFilesOff, state != .hiddenFromFinder else { throw PhoneIntentError.driveOff }
        _ = try await PhoneDevices.connected(phone)
        // Mounting takes a moment after the phone connects.
        for _ in 0..<20 where service.phoneDriveState(device.id) != .mounted {
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard service.phoneDriveState(device.id) == .mounted else { throw PhoneIntentError.driveNotReady(device.name) }
        service.showPhoneDrive(device.id)
        return .result()
    }
}
