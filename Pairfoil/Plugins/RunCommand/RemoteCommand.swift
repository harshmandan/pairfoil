//
//  RemoteCommand.swift
//  Pairfoil
//
//  Data model representing a user-defined shell command executable from the phone.
//

import Foundation

struct RemoteCommand: Identifiable, Codable, Equatable, Sendable {
    var id = UUID().uuidString
    var name: String
    var command: String

    static let defaultCommands: [RemoteCommand] = [
        RemoteCommand(
            id: "cmd_say_hello",
            name: "Say Hello",
            command: "osascript -e 'display notification \"Hello from Pairfoil!\" with title \"Pairfoil\"'"
        ),
        RemoteCommand(
            id: "cmd_sleep_display",
            name: "Sleep Display",
            command: "pmset displaysleepnow"
        ),
        RemoteCommand(
            id: "cmd_mute_audio",
            name: "Toggle Mute",
            command: "osascript -e 'set volume output muted (not (output muted of (get volume settings)))'"
        )
    ]
}
