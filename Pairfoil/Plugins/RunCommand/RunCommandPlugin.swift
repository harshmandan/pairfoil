//
//  RunCommandPlugin.swift
//  Pairfoil
//
//  Plugin allowing remote execution of predefined shell commands on macOS.
//

import Foundation
import Combine

final class RunCommandPlugin: ObservableObject, PairfoilPlugin {

    let supportedPacketTypes = [PacketType.runcommandRequest]

    @Published private(set) var commands: [RemoteCommand] = []
    @Published private(set) var commandLogs: [String: [String]] = [:]

    // A command's output and exit arrive on Foundation's own threads, so the
    // running processes are kept under a lock.
    nonisolated private let lock = NSLock()
    nonisolated(unsafe) private var activeProcesses: [UInt32: Process] = [:]
    private var executionCounter: UInt32 = 0
    private let userDefaultsKey = "pairfoil_remote_commands"

    /// Commands › "Show my Shortcuts on the phone". Off by default: a shortcut
    /// can do anything, so exposing them is the user's choice.
    static let shortcutsKey = "pairfoil_share_shortcuts"
    nonisolated static let shortcutPrefix = "shortcut:"
    /// The user's Shortcuts, as commands, when sharing them is on.
    private var shortcutCommands: [RemoteCommand] = []
    private let defaults: UserDefaults
    private let builtIns: BuiltInActions
    /// Commands › "Built-in commands": which of Pairfoil's own the phone sees.
    var builtInSettings: BuiltInCommandSettings { BuiltInCommandSettings(defaults: defaults) }

    /// Tests pass their own `defaults` so they never touch the saved
    /// commands, their own `keepAwake` so they never hold the Mac awake, and
    /// their own `controls` so they never lock, sleep or change the Mac.
    init(defaults: UserDefaults = .standard, keepAwake: KeepAwake = .shared,
         controls: any MacControls = SystemMacControls()) {
        self.defaults = defaults
        self.builtIns = BuiltInActions(keepAwake: keepAwake, controls: controls)
        loadCommands()
    }

    /// Everything the phone's list offers: the user's commands, their
    /// Shortcuts if shared, and Pairfoil's own that are turned on. A saved
    /// command with a built-in's prefix is left out, so its key can't be taken.
    var phoneCommands: [RemoteCommand] {
        commands.filter { !BuiltInCommand.isReserved($0.id) } + shortcutCommands + builtInSettings.enabled.map(\.command)
    }

    /// Turns one of Pairfoil's own commands on or off for the phone, and
    /// sends every connected phone the new list so it shows at once.
    func setBuiltIn(_ command: BuiltInCommand, enabled: Bool) {
        builtInSettings.setEnabled(enabled, for: command)
        for connection in PairfoilService.shared.pluginConnections(for: .runcommand) { sendConfig(to: connection) }
    }

    func onConnected(connection: DeviceConnection) {
        sendConfig(to: connection)
        refreshShortcuts()
    }

    // MARK: - Shortcuts

    /// Reads the user's Shortcuts and sends the updated list to every
    /// connected phone. Also called when the setting changes.
    func refreshShortcuts() {
        let enabled = defaults.bool(forKey: Self.shortcutsKey)
        // Listing them runs the shortcuts tool, which can take a while.
        DispatchQueue.global(qos: .utility).async {
            let names = enabled ? Self.shortcutNames() : []
            let commands = names.map {
                RemoteCommand(id: Self.shortcutPrefix + $0, name: $0, command: "Shortcut: \($0)")
            }
            DispatchQueue.main.async {
                guard commands != self.shortcutCommands else { return }
                self.shortcutCommands = commands
                PairfoilLog("[RunCommandPlugin] Sharing \(commands.count) Shortcut(s)")
                for connection in PairfoilService.shared.pluginConnections(for: .runcommand) { self.sendConfig(to: connection) }
            }
        }
    }

    nonisolated private static func shortcutNames() -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["list"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        if packet.bool(for: "requestCommandList") {
            sendConfig(to: connection)
            return
        }

        if let key = packet.string(for: "key") {
            startCommand(key: key, connection: connection)
        } else if packet.bool(for: "stop") {
            stopAllProcesses()
        }
    }

    // MARK: - Command Management

    func addCommand(_ command: RemoteCommand, connection: DeviceConnection? = nil) {
        edit(connection: connection) { $0.append(command); return true }
    }

    func removeCommand(id: String, connection: DeviceConnection? = nil) {
        edit(connection: connection) { $0.removeAll(where: { $0.id == id }); return true }
    }

    func updateCommand(_ command: RemoteCommand, connection: DeviceConnection? = nil) {
        edit(connection: connection) { commands in
            guard let index = commands.firstIndex(where: { $0.id == command.id }) else { return false }
            commands[index] = command
            return true
        }
    }

    /// Saves the list if `change` returns true, then sends it to `connection`.
    private func edit(connection: DeviceConnection?, _ change: (inout [RemoteCommand]) -> Bool) {
        var edited = commands
        if change(&edited) {
            commands = edited
            saveCommands()
        }
        if let connection {
            sendConfig(to: connection)
        }
    }

    private func loadCommands() {
        if let data = defaults.data(forKey: userDefaultsKey),
           let loaded = try? JSONDecoder().decode([RemoteCommand].self, from: data) {
            self.commands = loaded
        } else {
            self.commands = RemoteCommand.defaultCommands
            saveCommands()
        }
    }

    private func saveCommands() {
        if let data = try? JSONEncoder().encode(commands) {
            defaults.set(data, forKey: userDefaultsKey)
        }
    }

    func sendConfig(to connection: DeviceConnection) {
        var commandMap: [String: [String: String]] = [:]
        for cmd in phoneCommands {
            commandMap[cmd.id] = [
                "name": cmd.name,
                "command": cmd.command
            ]
        }

        let jsonString: String
        if let data = try? JSONSerialization.data(withJSONObject: commandMap, options: []),
           let str = String(data: data, encoding: .utf8) {
            jsonString = str
        } else {
            jsonString = "{}"
        }

        let packet = NetworkPacket(
            type: PacketType.runcommand,
            body: [
                "commandList": jsonString,
                // The phone's Add Command button sends {"setup": true},
                // which Pairfoil doesn't handle; commands are added on the Mac.
                "canAddCommand": false
            ]
        )
        connection.send(packet: packet)
        PairfoilLog("[RunCommandPlugin] Sent commandList (\(commandMap.count) commands) to \(connection.peerDeviceInfo?.deviceName ?? "device")")
    }

    // MARK: - Process Execution

    func startCommand(key: String, connection: DeviceConnection?) {
        if let builtIn = BuiltInCommand(rawValue: key) {
            run(builtIn, deviceName: connection?.peerDeviceInfo?.deviceName ?? "Phone",
                send: connection.map { connection in { connection.send(packet: $0) } })
            return
        }
        guard !BuiltInCommand.isReserved(key),
              let command = phoneCommands.first(where: { $0.id == key }) else {
            PairfoilLog("[RunCommandPlugin] Unknown command key: \(key)")
            return
        }

        executionCounter += 1
        let currentId = executionCounter

        PairfoilLog("[RunCommandPlugin] Starting command [\(currentId)]: \(command.name) ('\(command.command)')")

        if let conn = connection {
            let startPacket = NetworkPacket(
                type: PacketType.runcommandOutput,
                body: [
                    "commandStarted": true,
                    "command": command.command,
                    "id": Int(currentId)
                ]
            )
            conn.send(packet: startPacket)
        }

        appendLog(commandId: command.id, line: "▶ Running: \(command.command)")

        let process = Self.process(for: command)
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        lock.withLock {
            self.activeProcesses[currentId] = process
        }

        stdoutPipe.fileHandleForReading.readabilityHandler = forwardOutput(of: command, id: currentId, isError: false, to: connection)
        stderrPipe.fileHandleForReading.readabilityHandler = forwardOutput(of: command, id: currentId, isError: true, to: connection)

        process.terminationHandler = { [weak self, weak connection] proc in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            self?.finished(command, id: currentId, exitCode: proc.terminationStatus, connection: connection)
        }

        do {
            try process.run()
        } catch {
            PairfoilLog("[RunCommandPlugin] Failed to run process: \(error)")
            finished(command, id: currentId, exitCode: -1, connection: connection)
        }
    }

    /// Runs one of Pairfoil's own commands in the app, telling the phone as
    /// a shell command would: started, what happened, finished. Each one
    /// replies, so the phone always gets an answer, even for one turned off
    /// after the phone got its list. `send` is the phone's connection;
    /// tests pass their own.
    func run(_ builtIn: BuiltInCommand, deviceName: String, send: ((NetworkPacket) -> Void)?) {
        executionCounter += 1
        let id = executionCounter
        send?(NetworkPacket(type: PacketType.runcommandOutput, body: [
            "commandStarted": true, "command": builtIn.summary, "id": Int(id),
        ]))
        let finish = { [weak self] (reply: BuiltInReply) in
            let lines = reply.errors + reply.output
            PairfoilLog("[RunCommandPlugin] Built-in [\(id)] \(builtIn.rawValue): \(lines.joined(separator: "; "))")
            for line in reply.errors { self?.appendLog(commandId: builtIn.rawValue, line: "stderr: \(line)") }
            for line in reply.output { self?.appendLog(commandId: builtIn.rawValue, line: line) }
            guard let send else { return }
            let succeeded = reply.errors.isEmpty
            send(NetworkPacket(type: PacketType.runcommandOutput, body: [
                "commandOutput": true, "stdout": reply.output, "stderr": reply.errors, "id": Int(id),
            ]))
            send(NetworkPacket(type: PacketType.runcommandOutput, body: [
                "commandFinished": true, "success": succeeded, "exitCode": succeeded ? 0 : 1, "id": Int(id),
            ]))
        }
        guard builtInSettings.isEnabled(builtIn) else {
            finish(.failure(String(localized: "“\(builtIn.name)” is turned off in Pairfoil’s settings")))
            return
        }
        builtIns.perform(builtIn, deviceName: deviceName, done: finish)
    }

    /// A shortcut runs by name, never through the shell: its name is text.
    nonisolated private static func process(for command: RemoteCommand) -> Process {
        let process = Process()
        if command.id.hasPrefix(shortcutPrefix) {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["run", String(command.id.dropFirst(shortcutPrefix.count))]
        } else {
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command.command]
        }
        return process
    }

    /// Passes a command's output, as it comes, to the log and the phone.
    nonisolated private func forwardOutput(of command: RemoteCommand, id: UInt32, isError: Bool,
                                           to connection: DeviceConnection?) -> @Sendable (FileHandle) -> Void {
        { [weak self, weak connection] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            let lines = text.components(separatedBy: .newlines).filter { !$0.isEmpty }
            guard !lines.isEmpty else { return }
            DispatchQueue.main.async {
                for line in lines {
                    self?.appendLog(commandId: command.id, line: isError ? "stderr: \(line)" : line)
                }
            }
            connection?.send(packet: NetworkPacket(type: PacketType.runcommandOutput, body: [
                "commandOutput": true,
                "stdout": isError ? [] : lines,
                "stderr": isError ? lines : [],
                "id": Int(id),
            ]))
        }
    }

    /// A command ended, ran or not: logged, and told to the phone.
    nonisolated private func finished(_ command: RemoteCommand, id: UInt32, exitCode: Int32, connection: DeviceConnection?) {
        lock.withLock { _ = activeProcesses.removeValue(forKey: id) }
        DispatchQueue.main.async {
            self.appendLog(commandId: command.id, line: "■ Finished with exit code \(exitCode)")
        }
        connection?.send(packet: NetworkPacket(type: PacketType.runcommandOutput, body: [
            "commandFinished": true,
            "success": exitCode == 0,
            "exitCode": Int(exitCode),
            "id": Int(id),
        ]))
        PairfoilLog("[RunCommandPlugin] Command [\(id)] finished with exit code \(exitCode)")
    }

    func stopAllProcesses() {
        lock.withLock {
            for (_, proc) in self.activeProcesses {
                proc.terminate()
            }
            self.activeProcesses.removeAll()
        }
    }

    private func appendLog(commandId: String, line: String) {
        var existing = commandLogs[commandId] ?? []
        existing.append(line)
        if existing.count > 100 {
            existing.removeFirst(existing.count - 100)
        }
        commandLogs[commandId] = existing
    }
}
