//
//  CommandsPane.swift
//  Pairfoil
//
//  Shell commands one phone may run on this Mac, and which of Pairfoil's
//  own built-in commands it is offered. Each phone has its own list, as in
//  KDE Connect.
//

import SwiftUI

struct CommandsPane: View {
    let device: DeviceViewModel
    @State private var editing: RemoteCommand?
    @State private var commandToDelete: RemoteCommand?
    /// Followed for the phone's Shortcuts choice and built-ins, which it
    /// announces as they change.
    @ObservedObject private var plugin = PairfoilService.shared.runCommandPlugin

    private var shareShortcuts: Binding<Bool> {
        Binding(get: { plugin.sharesShortcuts(device.id) },
                set: { plugin.setSharesShortcuts($0, deviceId: device.id) })
    }

    var body: some View {
        GlassPage {
            GlassSection("On this Mac", footer: "Only \(device.name) can run these, from Run Command in KDE Connect; each phone has its own list. They run as your user account, so only add ones you trust.") {
                if device.commands.isEmpty {
                    EmptyStateRow("No commands yet.", systemImage: "terminal")
                } else {
                    ForEach(Array(device.commands.enumerated()), id: \.element.id) { index, command in
                        if index > 0 { Divider().padding(.leading, 16) }
                        row(for: command)
                            .glassRow()
                    }
                }
            }

            GlassSection("Shortcuts") {
                Toggle(isOn: shareShortcuts) {
                    // Fills the row, so the switch sits at its trailing edge.
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Show my Shortcuts on the phone")
                        Text("Lists every shortcut from the Shortcuts app in Run Command, so \(device.name) can run them on this Mac.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .glassRow()
            }

            GlassSection("Built-in commands", footer: "Pairfoil runs these itself. Turn off the ones you don't need to keep \(device.name)'s list short. Locking, sound and media also need their switch on for \(device.name) in Settings › Devices.") {
                ForEach(Array(BuiltInCommand.allCases.enumerated()), id: \.element) { index, command in
                    if index > 0 { Divider().padding(.leading, 16) }
                    builtInRow(for: command)
                        .glassRow()
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Command…", systemImage: "plus") {
                    editing = RemoteCommand(name: "", command: "")
                }
                .help("Add a command \(device.name) can run on this Mac")
            }
        }
        .sheet(item: $editing) { command in
            CommandEditor(command: command) { device.saveCommand($0) }
        }
        .confirmationDialog(
            "Delete “\(commandToDelete?.name ?? "")”?",
            isPresented: Binding(get: { commandToDelete != nil }, set: { if !$0 { commandToDelete = nil } }),
            presenting: commandToDelete
        ) { command in
            Button("Delete", role: .destructive) { device.deleteCommand(id: command.id) }
        }
    }

    private func builtInRow(for command: BuiltInCommand) -> some View {
        // Off with its plugin: the switch can't turn on what the plugin forbids.
        let blockedBy = command.requiredPlugin.flatMap { device.isPluginEnabled($0) ? nil : $0 }
        return Toggle(isOn: Binding(
            get: { blockedBy == nil && plugin.builtInSettings(for: device.id).isEnabled(command) },
            set: { on in
                plugin.setBuiltIn(command, enabled: on, deviceId: device.id)
                // Asked now, while the user is here, rather than later when
                // the phone runs it and nobody may be at the Mac to answer.
                if on, command == .darkMode { Task { _ = await SystemMacControls.appearanceScript(toggle: false) } }
            }
        )) {
            // Fills the row, so the switch sits at its trailing edge.
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: command.name)
                if let blockedBy {
                    Text("Needs \(Text(blockedBy.info.name)), which is off for \(device.name).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let note = command.settingsNote {
                    Text(verbatim: note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .disabled(blockedBy != nil)
    }

    private func row(for command: RemoteCommand) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(command.name)
                Text(command.command)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button("Run") { device.executeCommand(id: command.id) }
                .glassButton()
                // Every row has one; the name says which runs.
                .accessibilityLabel("Run \(command.name)")
            Menu {
                Button("Edit…") { editing = command }
                Button("Delete…", role: .destructive) { commandToDelete = command }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.borderless)
            .fixedSize()
            .accessibilityLabel("More for \(command.name)")
        }
        .contextMenu {
            Button("Run") { device.executeCommand(id: command.id) }
            Button("Edit…") { editing = command }
            Divider()
            Button("Delete…", role: .destructive) { commandToDelete = command }
        }
    }
}

private struct CommandEditor: View {
    @State var command: RemoteCommand
    let onSave: (RemoteCommand) -> Void
    @Environment(\.dismiss) private var dismiss

    private var isNew: Bool { command.name.isEmpty && command.command.isEmpty }
    private var canSave: Bool {
        !command.name.isBlank
            && !command.command.isBlank
    }

    init(command: RemoteCommand, onSave: @escaping (RemoteCommand) -> Void) {
        _command = State(initialValue: command)
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                TextField("Name", text: $command.name, prompt: Text("Sleep Display"))
                TextField("Command", text: $command.command, prompt: Text(verbatim: "pmset displaysleepnow"), axis: .vertical)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(3...8)
            }
            .formStyle(.grouped)

            HStack {
                Text("Runs with /bin/sh")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(command)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 480)
        .navigationTitle(isNew ? "New Command" : "Edit Command")
    }
}

#if DEBUG
#Preview {
    CommandsPane(device: .mockConnectedPhone())
        .frame(width: 760, height: 480)
}
#endif
