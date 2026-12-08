//
//  SettingsViewModel.swift
//  Pairfoil
//
//  Native macOS SwiftUI @Observable view model for app settings and preferences.
//

import SwiftUI
import Combine
import Observation
import ServiceManagement

@Observable
@MainActor
final class SettingsViewModel {
    static let shared = SettingsViewModel()

    var deviceName: String = DeviceIdentity.current?.deviceName ?? ""
    var deviceId: String = DeviceIdentity.current?.deviceId ?? ""
    var certificateFingerprint: String = DeviceIdentity.current?.certificateFingerprint ?? ""
    var pairedDevices: [PairedDevice] = []
    var launchAtLogin: LaunchAtLoginState = .off
    var tailscaleStatus: TailscaleStatus = .notInstalled
    var isTailscaleDiscoveryEnabled: Bool = TailscaleDiscovery.isEnabled {
        didSet {
            guard !isMockMode, oldValue != isTailscaleDiscoveryEnabled else { return }
            UserDefaults.standard.set(isTailscaleDiscoveryEnabled, forKey: TailscaleDiscovery.enabledKey)
            PairfoilService.shared.refreshTailscale()
        }
    }
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    /// How a paired device is doing right now, by ID, when the app knows;
    /// nil for one that isn't around.
    @ObservationIgnored var liveStatus: (String) -> [DeviceStatusItem]? = { _ in nil }
    /// The TLS version of a device's current connection, by ID; nil when
    /// it isn't connected.
    @ObservationIgnored var liveTLSVersion: (String) -> String? = { _ in nil }
    /// Where the paired devices are read from; tests give their own.
    @ObservationIgnored private var trustStore = TrustStore.shared

    private var isMockMode: Bool = false

    init(isMock: Bool = false) {
        self.isMockMode = isMock
        if !isMock {
            refresh()
            follow(TrustStore.shared)
            liveStatus = { id in PairfoilAppModel.shared.pairedDevices.first { $0.id == id }?.statusItems }
            liveTLSVersion = { id in PairfoilService.shared.connectedDevices[id]?.tlsVersion }
            PairfoilService.shared.$tailscaleStatus
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.tailscaleStatus = $0 }
                .store(in: &cancellables)
        }
    }

    func refresh() {
        guard !isMockMode else { return }
        self.deviceName = DeviceIdentity.current?.deviceName ?? ""
        self.deviceId = DeviceIdentity.current?.deviceId ?? ""
        self.certificateFingerprint = DeviceIdentity.current?.certificateFingerprint ?? ""
        reloadPairedDevices()
        reloadSavedAddresses()
        self.checkLaunchAtLoginStatus()
    }

    /// The name as the phone will show it: KDE Connect drops these
    /// characters and keeps 32, so the Mac keeps what the phone would.
    /// Nil when nothing is left.
    nonisolated static func cleanedDeviceName(_ name: String) -> String? {
        let cleaned = DeviceInfo.cleanName(name).trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Saves and advertises a new name for this Mac, cleaned as the phone
    /// would clean it. Returns the name in use afterwards: the old one when
    /// nothing was left of the new.
    @discardableResult
    func saveDeviceName(_ newName: String) -> String {
        guard let cleaned = Self.cleanedDeviceName(newName), cleaned != deviceName else { return deviceName }
        self.deviceName = cleaned
        guard !isMockMode else { return cleaned }
        UserDefaults.standard.set(cleaned, forKey: DeviceIdentity.deviceNameKey)
        // Without an identity nothing is running to advertise the new name.
        guard let identity = DeviceIdentity.current else { return cleaned }
        identity.deviceName = cleaned
        PairfoilService.shared.refreshAdvertisement()
        return cleaned
    }

    func unpair(deviceId: String) {
        PairfoilService.shared.unpair(deviceId: deviceId)
        reloadPairedDevices()
    }

    func binding(_ setting: WritableKeyPath<PairedDevice, Bool>, for device: PairedDevice) -> Binding<Bool> {
        Binding(
            get: { device[keyPath: setting] },
            set: { value in
                guard !self.isMockMode else { return }
                self.trustStore.updateSetting(deviceId: device.deviceId, setting, to: value)
                // At once, so the switch moves with the click; the store's
                // own announcement comes a turn later.
                self.reloadPairedDevices()
            }
        )
    }

    /// The device's status line, as the sidebar and menu bar show it.
    func statusItems(for device: PairedDevice) -> [DeviceStatusItem] {
        liveStatus(device.deviceId) ?? DeviceStatusItem.away(lastSeen: device.lastSeenDate)
    }

    /// "TLS 1.2" while the device is connected. Read when the status line
    /// is, which redraws as the device connects and leaves; the version is
    /// settled before a connection counts as connected.
    func tlsVersion(for device: PairedDevice) -> String? {
        liveTLSVersion(device.deviceId)
    }

    /// Why a setting for all phones does nothing now: the plugin it belongs
    /// to is off for every paired phone. Nil while any phone has it on, or
    /// none is paired (the setting is ready for the first one).
    func offEverywhereReason(_ plugin: PluginID) -> String? {
        guard !pairedDevices.isEmpty, !pairedDevices.contains(where: { $0.isPluginEnabled(plugin) }) else { return nil }
        let name = String(localized: plugin.info.name)
        return pairedDevices.count == 1
            ? String(localized: "\(name) is off for \(pairedDevices[0].deviceName) in Settings › Devices.")
            : String(localized: "\(name) is off for all your phones in Settings › Devices.")
    }

    /// Addresses saved with Connect by Address (Settings › Network).
    var savedAddresses: [String] = []

    func reloadSavedAddresses() {
        guard !isMockMode else { return }
        savedAddresses = UDPDiscoveryService.savedAddresses(in: .standard)
    }

    /// Saves and reaches `address`, as Connect by Address does.
    func addSavedAddress(_ address: String) async -> Bool {
        guard !isMockMode else {
            savedAddresses.append(address)
            return true
        }
        let added = await PairfoilService.shared.addManualPeer(address: address)
        reloadSavedAddresses()
        return added
    }

    func removeSavedAddress(_ address: String) {
        guard !isMockMode else {
            savedAddresses.removeAll { $0 == address }
            return
        }
        PairfoilService.shared.removeManualPeer(address: address)
        reloadSavedAddresses()
    }

    /// Port the TCP listener actually bound, which peers dial back on.
    var listeningPort: Int { DeviceIdentity.current?.advertisedTCPPort ?? 0 }

    /// Keeps the list in step with the trust store. It was read only when
    /// Settings opened, so a phone paired, or unpaired from the phone, while
    /// Settings was open didn't appear or go, and its switches wrote to a
    /// pairing that was gone.
    func follow(_ store: TrustStore) {
        trustStore = store
        reloadPairedDevices()
        // The store announces on the main thread once a change has landed.
        store.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reloadPairedDevices() }
            .store(in: &cancellables)
    }

    private func reloadPairedDevices() {
        self.pairedDevices = trustStore.pairedDevices.values
            .sorted { $0.deviceName.localizedStandardCompare($1.deviceName) == .orderedAscending }
    }

    /// Reads the real status again. Called when Settings opens and whenever
    /// Pairfoil becomes active, since the switch in System Settings › General
    /// › Login Items changes it without telling us.
    func checkLaunchAtLoginStatus() {
        guard !isMockMode else { return }
        launchAtLogin = LaunchAtLoginState(SMAppService.mainApp.status)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard !isMockMode else { return }
        if enabled, launchAtLogin == .needsApproval {
            // Registering again can't turn it back on: only the user can, in
            // System Settings.
            openLoginItemsSettings()
            return
        }
        let service = SMAppService.mainApp
        do {
            if enabled, service.status != .enabled {
                try service.register()
            } else if !enabled, service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
        } catch {
            PairfoilLog("[SettingsViewModel] Failed to toggle launch at login: \(error)")
        }
        checkLaunchAtLoginStatus()
        // register() can succeed and still leave the item waiting, when the
        // user turned Pairfoil off in Login Items; send them where they can
        // turn it on.
        if enabled, launchAtLogin == .needsApproval {
            openLoginItemsSettings()
        }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    // MARK: - Mocks for Previews

    #if DEBUG
    static func mock() -> SettingsViewModel {
        let vm = SettingsViewModel(isMock: true)
        vm.deviceName = "MacBook Air"
        vm.deviceId = "b0ffaae46842413d997e1da63fcd6f93"
        vm.certificateFingerprint = "7F:1E:AA:32:89:01:BC:DE:45:67:89:01:23:45:67:89:AB:CD:EF:01:23:45:67:89:01:23:45:67:89:AB:CD:EF"
        vm.pairedDevices = [
            PairedDevice(
                deviceId: "mock_phone",
                deviceName: "Pixel 9 Pro",
                deviceType: .phone,
                certificateFingerprint: "94:0A:06:43:72:98:77:70:3B:FC:E5:EC:B4:27:96:C9:F7:C3:6B:1C:50:E5:22:AB:88:00:B3:28:81:F6:D8:76",
                pairedDate: Date().addingTimeInterval(-86400 * 5)
            )
        ]
        vm.launchAtLogin = .on
        vm.savedAddresses = ["192.168.1.42", "100.88.17.53"]
        vm.tailscaleStatus = .running(selfIP: "100.101.42.7", phones: [
            TailscalePeer(name: "Pixel 9 Pro", ip: "100.88.17.53")
        ])
        return vm
    }
    #endif
}

/// What the Open at Login switch shows, from SMAppService's status.
nonisolated enum LaunchAtLoginState: Equatable {
    case on
    case off
    /// Registered, but turned off in System Settings › General › Login Items.
    /// Only the user can turn it back on there.
    case needsApproval

    init(_ status: SMAppService.Status) {
        switch status {
        case .enabled: self = .on
        case .requiresApproval: self = .needsApproval
        // .notFound: the system has no record of the app, as for a copy run
        // from a build folder. Off is the truth for the switch.
        case .notRegistered, .notFound: self = .off
        @unknown default: self = .off
        }
    }

    var isOn: Bool { self == .on }
}
