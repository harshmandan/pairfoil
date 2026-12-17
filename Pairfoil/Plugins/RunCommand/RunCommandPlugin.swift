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

    @Published private(set) var commandLogs: [String: [String]] = [:]

    // A command's output and exit arrive on Foundation's own threads, so the
    // running processes are kept under a lock.
    nonisolated private let lock = NSLock()
    nonisolated(unsafe) private var activeProcesses: [UInt32: Process] = [:]
    private var executionCounter: UInt32 = 0

    /// Each phone's own commands, its Shortcuts choice and its built-ins, as
    /// KDE keeps a command list per device. Named after the device, so
    /// unpairing removes them with its other defaults
    /// (PairfoilService.removeStoredDefaults).
    nonisolated static func commandsKey(for deviceId: String) -> String { "pairfoil_remote_commands_\(deviceId)" }
    /// Commands › "Show my Shortcuts on the phone". Off by default: a shortcut
    /// can do anything, so exposing them is the user's choice, phone by phone.
    nonisolated static func shortcutsKey(for deviceId: String) -> String { "pairfoil_share_shortcuts_\(deviceId)" }
    nonisolated static let shortcutPrefix = "shortcut:"

    /// The Mac's Shortcuts, as commands, read while any phone shares them.
    private var shortcutCommands: [RemoteCommand] = []
    /// Each phone's commands as read from the defaults. Not published:
    /// it's filled as views read it; edits announce themselves.
    private var commandCache: [String: [RemoteCommand]] = [:]
    /// The IDs each connected phone was last sent, to send again only when
    /// a plugin switch changes what it can run.
    private var lastSent: [String: [String]] = [:]
    private let defaults: UserDefaults
    private let trustStore: TrustStore
    private let builtIns: BuiltInActions

    /// Tests pass their own `defaults` so they never touch the saved
    /// commands, their own `trustStore` for the device's plugin switches,
    /// their own `keepAwake` so they never hold the Mac awake, and their own
    /// `controls` so they never lock, sleep or change the Mac.
    init(defaults: UserDefaults = .standard, trustStore: TrustStore = .shared, keepAwake: KeepAwake = .shared,
         controls: any MacControls = SystemMacControls()) {
        self.defaults = defaults
        self.trustStore = trustStore
        self.builtIns = BuiltInActions(keepAwake: keepAwake, controls: controls)
    }

    // MARK: - A phone's list

    /// The user's own commands for a phone. A phone paired after per-phone
    /// lists has none until some are added.
    func commands(for deviceId: String) -> [RemoteCommand] {
        if let cached = commandCache[deviceId] { return cached }
        let loaded = defaults.data(forKey: Self.commandsKey(for: deviceId))
            .flatMap { try? JSONDecoder().decode([RemoteCommand].self, from: $0) } ?? []
        commandCache[deviceId] = loaded
        return loaded
    }

    /// Which of Pairfoil's own commands the phone is offered.
    func builtInSettings(for deviceId: String) -> BuiltInCommandSettings {
        BuiltInCommandSettings(defaults: defaults, deviceId: deviceId)
    }

    func sharesShortcuts(_ deviceId: String) -> Bool {
        defaults.bool(forKey: Self.shortcutsKey(for: deviceId))
    }

    func setSharesShortcuts(_ shares: Bool, deviceId: String) {
        objectWillChange.send()
        defaults.set(shares, forKey: Self.shortcutsKey(for: deviceId))
        refreshShortcuts()
        sendConfig(toDevice: deviceId)
    }

    /// Whether a built-in can run for a phone: turned on in its list, and
    /// the plugin that does the same thing is on for it. Lock Mac follows
    /// Lock This Mac, the sound ones Volume on This Mac, Play/pause Media on
    /// This Mac, so one switch decides what the phone may do.
    func isAvailable(_ command: BuiltInCommand, for deviceId: String) -> Bool {
        builtInSettings(for: deviceId).isEnabled(command) && isPluginOn(command.requiredPlugin, for: deviceId)
    }

    func isPluginOn(_ plugin: PluginID?, for deviceId: String) -> Bool {
        guard let plugin else { return true }
        return trustStore.pairedDevice(for: deviceId)?.isPluginEnabled(plugin) ?? plugin.info.isEnabledByDefault
    }

    /// Everything the phone's list offers: its own commands, the Mac's
    /// Shortcuts if it may run them, and Pairfoil's own that it can run. A
    /// saved command with a built-in's prefix is left out, so its key can't
    /// be taken.
    func phoneCommands(for deviceId: String) -> [RemoteCommand] {
        commands(for: deviceId).filter { !BuiltInCommand.isReserved($0.id) }
            + (sharesShortcuts(deviceId) ? shortcutCommands : [])
            + BuiltInCommand.allCases.filter { isAvailable($0, for: deviceId) }.map(\.command)
    }

    /// Turns one of Pairfoil's own commands on or off for a phone, and
    /// sends it the new list so it shows at once.
    func setBuiltIn(_ command: BuiltInCommand, enabled: Bool, deviceId: String) {
        objectWillChange.send()
        builtInSettings(for: deviceId).setEnabled(enabled, for: command)
        sendConfig(toDevice: deviceId)
    }

    /// Sends a phone its list again, as after a plugin switch that changes
    /// which built-ins it can run.
    func sendConfig(toDevice deviceId: String) {
        for connection in PairfoilService.shared.pluginConnections(for: .runcommand)
        where connection.peerDeviceInfo?.deviceId == deviceId {
            sendConfig(to: connection)
        }
    }

    /// Sends each connected phone its list again if it changed, as when
    /// Lock This Mac or Volume on This Mac was switched for it.
    func resendChangedLists() {
        for connection in PairfoilService.shared.pluginConnections(for: .runcommand) {
            guard let deviceId = connection.peerDeviceInfo?.deviceId,
                  lastSent[deviceId] != phoneCommands(for: deviceId).map(\.id) else { continue }
            sendConfig(to: connection)
        }
    }

    func onConnected(connection: DeviceConnection) {
        sendConfig(to: connection)
        // Listing Shortcuts runs a tool; a connection swapped after wake, or
        // a second phone, within minutes reuses the last list.
        if Date.now.timeIntervalSince(shortcutsListedAt) > Self.shortcutsFresh { refreshShortcuts() }
    }
    private var shortcutsListedAt = Date.distantPast
    private static let shortcutsFresh: TimeInterval = 300

    /// The phone's list is kept with its other defaults, which unpairing
    /// removes; only the copy read into memory is left here.
    func forget(deviceId: String) {
        commandCache[deviceId] = nil
        lastSent[deviceId] = nil
    }

    // MARK: - Shortcuts

    /// Reads the Mac's Shortcuts, if any paired phone may run them, and
    /// sends the updated list to every connected phone.
    func refreshShortcuts() {
        shortcutsListedAt = .now
        let enabled = trustStore.pairedDevices.keys.contains(where: sharesShortcuts)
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
            startCommand(key: key, deviceId: connection.peerDeviceInfo?.deviceId ?? "", connection: connection)
        } else if packet.bool(for: "stop") {
            stopAllProcesses()
        }
    }

    // MARK: - Command Management

    func addCommand(_ command: RemoteCommand, deviceId: String, connection: DeviceConnection? = nil) {
        edit(deviceId: deviceId, connection: connection) { $0.append(command); return true }
    }

    func removeCommand(id: String, deviceId: String, connection: DeviceConnection? = nil) {
        edit(deviceId: deviceId, connection: connection) { $0.removeAll(where: { $0.id == id }); return true }
    }

    func updateCommand(_ command: RemoteCommand, deviceId: String, connection: DeviceConnection? = nil) {
        edit(deviceId: deviceId, connection: connection) { commands in
            guard let index = commands.firstIndex(where: { $0.id == command.id }) else { return false }
            commands[index] = command
            return true
        }
    }

    /// Saves the phone's list if `change` returns true, then sends it to `connection`.
    private func edit(deviceId: String, connection: DeviceConnection?, _ change: (inout [RemoteCommand]) -> Bool) {
        var edited = commands(for: deviceId)
        if change(&edited) {
            objectWillChange.send()
            commandCache[deviceId] = edited
            if let data = try? JSONEncoder().encode(edited) {
                defaults.set(data, forKey: Self.commandsKey(for: deviceId))
            }
        }
        if let connection {
            sendConfig(to: connection)
        }
    }

    func sendConfig(to connection: DeviceConnection) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId else { return }
        var commandMap: [String: [String: String]] = [:]
        let listed = phoneCommands(for: deviceId)
        lastSent[deviceId] = listed.map(\.id)
        for cmd in listed {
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

    func startCommand(key: String, deviceId: String, connection: DeviceConnection?) {
        if let builtIn = BuiltInCommand(rawValue: key) {
            run(builtIn, deviceId: deviceId, deviceName: connection?.peerDeviceInfo?.deviceName ?? "Phone",
                send: connection.map { connection in { connection.send(packet: $0) } })
            return
        }
        guard !BuiltInCommand.isReserved(key),
              let command = phoneCommands(for: deviceId).first(where: { $0.id == key }) else {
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
    func run(_ builtIn: BuiltInCommand, deviceId: String, deviceName: String, send: ((NetworkPacket) -> Void)?) {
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
        guard builtInSettings(for: deviceId).isEnabled(builtIn) else {
            finish(.failure(String(localized: "“\(builtIn.name)” is turned off in Pairfoil’s settings")))
            return
        }
        if let plugin = builtIn.requiredPlugin, !isPluginOn(plugin, for: deviceId) {
            finish(.failure(String(localized: "“\(builtIn.name)” needs \(String(localized: plugin.info.name)), which is turned off for this phone in Pairfoil’s settings")))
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
