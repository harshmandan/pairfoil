//
//  PairfoilService+PluginSwitches.swift
//  Pairfoil
//
//  Per-device plugin switches: which plugin objects run for a connection,
//  starting and stopping them when the user switches one, and the gates on
//  packets in and out. KDE Connect's Device::reloadPlugins and
//  Device::isPluginEnabled (core/device.cpp).
//

import Combine
import Foundation

extension PairfoilService {
    /// Which catalog entries each plugin object serves. One object can serve
    /// two entries: FindMyPhonePlugin rings the phone (KDE's findmyphone) and
    /// rings this Mac (KDE's findthisdevice), which KDE ships as two plugins.
    var pluginRegistry: [(id: PluginID, plugin: PairfoilPlugin)] {
        [
            (.ping, pingPlugin),
            (.battery, batteryPlugin),
            (.clipboard, clipboardPlugin),
            (.notifications, notificationPlugin),
            (.dnd, doNotDisturbPlugin),
            (.connectivityReport, connectivityReportPlugin),
            (.telephony, telephonyPlugin),
            (.sms, smsPlugin),
            (.contacts, contactsPlugin),
            (.share, sharePlugin),
            (.sftp, sftpPlugin),
            (.mprisremote, mediaControlPlugin),
            (.mpriscontrol, macMediaPlugin),
            (.systemvolume, macVolumePlugin),
            (.findmyphone, findMyPhonePlugin),
            (.findthisdevice, findMyPhonePlugin),
            (.remotekeyboard, remoteKeyboardPlugin),
            (.remotecontrol, remoteControlPlugin),
            (.mousepad, mousepadPlugin),
            (.presenter, presenterPlugin),
            (.runcommand, runCommandPlugin),
            (.lockdevice, lockDevicePlugin),
        ]
    }

    /// Whether a plugin is on for a device. Anything not paired gets the
    /// defaults; it runs no plugins anyway.
    nonisolated func isPluginEnabled(_ id: PluginID, for deviceId: String) -> Bool {
        trustStore.pairedDevice(for: deviceId)?.isPluginEnabled(id) ?? id.info.isEnabledByDefault
    }

    /// Whether a plugin object runs for a device: when any entry it serves
    /// is on. An object missing from the registry always runs, so a plugin
    /// added without an entry keeps working (a test catches the omission).
    func runsPlugin(_ plugin: PairfoilPlugin, for deviceId: String) -> Bool {
        let ids = pluginRegistry.filter { $0.plugin === plugin }.map(\.id)
        return ids.isEmpty || ids.contains { isPluginEnabled($0, for: deviceId) }
    }

    /// The plugin objects that should be running for a device.
    func plugins(runningFor deviceId: String) -> [PairfoilPlugin] {
        plugins.filter { runsPlugin($0, for: deviceId) }
    }

    // MARK: - Gates

    /// The plugins a packet from the device goes to. None when the plugins
    /// that receive its type are turned off: KDE's dispatcher has no plugin
    /// loaded for the type then and discards the packet, payload unread.
    func handlers(for type: String, from deviceId: String?) -> [PairfoilPlugin] {
        let device = deviceId.flatMap { trustStore.pairedDevice(for: $0) }
        guard PluginCatalog.accepts(incoming: type, from: device) else {
            PairfoilLog("[PairfoilService] Dropping \(type) from \(device?.deviceName ?? "device"): its plugin is turned off")
            return []
        }
        return plugins.filter { $0.supportedPacketTypes.contains(type) }
    }

    /// Whether a packet may go to the device a connection reaches. Safe from
    /// any thread. The single place every send should pass is
    /// DeviceConnection.send, which belongs to the LAN backend; until it
    /// asks this, the daemon applies it on its own send paths (the device
    /// actions, `connection(for:plugin:)`, `pluginConnections(for:)`), and
    /// a plugin that is off isn't started, so it has no connection to use.
    nonisolated func allowsSending(_ packet: NetworkPacket, over connection: DeviceConnection) -> Bool {
        let device = connection.peerDeviceInfo.flatMap { trustStore.pairedDevice(for: $0.deviceId) }
        return PluginCatalog.allowsSending(packet.type, to: device)
    }

    /// The answer DeviceConnection.send needs, shaped as a delegate call so
    /// the LAN backend can ask it once DeviceConnectionDelegate gains it.
    nonisolated func deviceConnection(_ connection: DeviceConnection, shouldSend packet: NetworkPacket) -> Bool {
        allowsSending(packet, over: connection)
    }

    /// The device's connection for a plugin's use, or nil when the device
    /// isn't connected or the plugin is off for it.
    nonisolated func connection(for deviceId: String, plugin: PluginID) -> DeviceConnection? {
        guard isPluginEnabled(plugin, for: deviceId) else { return nil }
        return connection(for: deviceId)
    }

    /// The running connections whose device has the plugin on, for a plugin
    /// that sends to every device at once.
    func pluginConnections(for plugin: PluginID) -> [DeviceConnection] {
        pluginConnections.filter { connection in
            connection.peerDeviceInfo.map { isPluginEnabled(plugin, for: $0.deviceId) } ?? false
        }
    }

    // MARK: - Starting and stopping

    /// Starts and stops plugin objects on every running connection to match
    /// the switches. KDE's reloadPlugins does the same when a plugin is
    /// switched: no reconnect and no new identity, so the phone keeps the
    /// capabilities it was given until it next connects.
    func reloadPlugins() {
        for connection in pluginConnections {
            reconcilePlugins(for: connection)
        }
        // Built-in commands follow the plugin that does the same thing.
        runCommandPlugin.resendChangedLists()
    }

    /// Brings one running connection's plugins in line with its device's
    /// switches: a plugin switched off is told the device left, one
    /// switched on is told it arrived, the others are left alone.
    func reconcilePlugins(for connection: DeviceConnection) {
        let key = ObjectIdentifier(connection)
        guard activatedConnections.contains(key), let id = connection.peerDeviceInfo?.deviceId else { return }
        let loaded = loadedPlugins[key] ?? []
        let wanted = Set(plugins(runningFor: id).map(ObjectIdentifier.init))
        guard loaded != wanted else { return }
        loadedPlugins[key] = wanted
        for plugin in plugins where loaded.contains(ObjectIdentifier(plugin)) && !wanted.contains(ObjectIdentifier(plugin)) {
            plugin.onDisconnected(connection: connection)
        }
        for plugin in plugins where wanted.contains(ObjectIdentifier(plugin)) && !loaded.contains(ObjectIdentifier(plugin)) {
            plugin.onConnected(connection: connection)
        }
    }

    /// Reloads plugins after a switch changes. The store announces on the
    /// main thread once the change has landed. The extra turn lets plugins
    /// that follow the store themselves (NotificationPlugin takes its banners
    /// down when its switch goes off) act while they still have the device,
    /// before they're stopped for it.
    func observePluginSwitches() {
        pluginSwitchObserver = trustStore.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.reloadPlugins() }
            }
    }
}
