// Copyright (c) 2026 iTrackpad contributors. MIT License.

import AppKit
import Foundation
import Observation
import os
import iTrackpadDesktopBluetooth
import iTrackpadDesktopGestures
import iTrackpadProtocol

private struct TerminationObserverBox: @unchecked Sendable {
    var center: NotificationCenter?
    var token: NSObjectProtocol?
}

/// Root `@Observable` coordinator tying permissions, Bluetooth pairing, gesture pipeline, settings, and popover UI together.
@MainActor
@Observable
public final class DesktopAppController {
    /// Live macOS Accessibility and Bluetooth permission monitor.
    public let permissionsMonitor: SystemPermissionsMonitor

    /// Persistent store of trusted **Paired iPhones**.
    public let pairedDeviceStore: PairedDeviceStore

    /// BLE L2CAP central managing discovery, pairing, connection state, and **Device Preferences** sync.
    public let bluetoothCoordinator: BluetoothConnectionCoordinator

    /// Persistent `UserDefaults` store owning all **Trackpad Settings**.
    public let settingsStore: TrackpadSettingsStore

    /// Off-MainActor runtime pipeline running ``GestureEngine`` and macOS HID synthesis.
    public let runtimePipeline: TrackpadRuntimePipeline

    /// Login Item controller backing `Launch at Login` in **About**.
    public let launchAtLogin: LaunchAtLoginController

    /// GitHub Releases update checker backing Auto-Update in **About**.
    public let updateManager: UpdateManager

    /// Sidebar navigation selection and permission-gate scoping model.
    public let navigationModel: PopoverNavigationModel

    /// Whether ``start()`` has been called and not yet stopped.
    public private(set) var isStarted: Bool = false

    /// Whether the menu bar popover is currently visible.
    public private(set) var isPopoverOpen: Bool = false

    /// Whether `bluetoothCoordinator.start()` has been invoked.
    public private(set) var isBluetoothStarted: Bool = false

    /// Mirror of `runtimePipeline.isRunning` for SwiftUI observation.
    public private(set) var isPipelineRunning: Bool = false

    /// Whether a **Paired iPhone** currently holds an open encrypted L2CAP session.
    public var isConnected: Bool {
        bluetoothCoordinator.connectionState.isConnected
    }

    @ObservationIgnored private let popoverPollInterval: Duration
    @ObservationIgnored private let closedPollInterval: Duration?
    @ObservationIgnored private let checkForUpdatesOnStart: Bool
    @ObservationIgnored private let observeAppTermination: Bool
    @ObservationIgnored private let quitHandler: @MainActor () -> Void

    @ObservationIgnored nonisolated private let updateTaskLock = OSAllocatedUnfairLock<Task<Void, Never>?>(
        initialState: nil
    )
    @ObservationIgnored nonisolated private let terminationObserverLock = OSAllocatedUnfairLock<TerminationObserverBox>(
        initialState: TerminationObserverBox()
    )

    /// Creates a root application controller with injectable subsystems for deterministic testing.
    public init(
        permissionsMonitor: SystemPermissionsMonitor,
        bluetoothCoordinator: BluetoothConnectionCoordinator,
        settingsStore: TrackpadSettingsStore,
        synthesizer: any ActionSynthesizing = MacOSEventSynthesizer(),
        launchAtLogin: LaunchAtLoginController = LaunchAtLoginController(),
        updateManager: UpdateManager = UpdateManager(),
        navigationModel: PopoverNavigationModel? = nil,
        popoverPollInterval: Duration = .seconds(1),
        closedPollInterval: Duration? = nil,
        checkForUpdatesOnStart: Bool = true,
        observeAppTermination: Bool = false,
        quitHandler: @escaping @MainActor () -> Void = {
            NSApplication.shared.terminate(nil)
        }
    ) {
        self.permissionsMonitor = permissionsMonitor
        self.pairedDeviceStore = bluetoothCoordinator.pairedDeviceStore
        self.bluetoothCoordinator = bluetoothCoordinator
        self.settingsStore = settingsStore
        self.runtimePipeline = TrackpadRuntimePipeline(
            coordinator: bluetoothCoordinator,
            settingsStore: settingsStore,
            synthesizer: synthesizer
        )
        self.launchAtLogin = launchAtLogin
        self.updateManager = updateManager
        self.navigationModel = navigationModel ?? PopoverNavigationModel(
            permissionsStatus: permissionsMonitor.status,
            pairedDevices: bluetoothCoordinator.pairedDevices
        )
        self.popoverPollInterval = popoverPollInterval
        self.closedPollInterval = closedPollInterval
        self.checkForUpdatesOnStart = checkForUpdatesOnStart
        self.observeAppTermination = observeAppTermination
        self.quitHandler = quitHandler

        // Install hooks BEFORE runtimePipeline.start() captures and chains existing closures.
        permissionsMonitor.onStatusChange = { [weak self] _ in
            self?.syncRuntimeWithPermissions()
        }
        bluetoothCoordinator.onBluetoothStateChange = { [weak self] newState in
            self?.permissionsMonitor.updateBluetoothState(newState)
        }
        bluetoothCoordinator.onConnectionStateChange = { [weak self] newState in
            guard let self, newState.isConnected else { return }
            self.syncDevicePreferences()
        }
        bluetoothCoordinator.onOrientationFlip = { [weak self] _, orientation in
            self?.syncDevicePreferences(orientationOverride: orientation)
        }
        settingsStore.onSettingsChanged = { [weak self] _ in
            self?.syncDevicePreferences()
        }
        self.navigationModel.onSelectionChange = { [weak self] _ in
            self?.syncDiscoveryScanning()
        }

        syncDevicePreferences()
        syncDiscoveryScanning()
    }

    /// Creates a production controller wired to live macOS CoreBluetooth, Accessibility, HID synthesis, and UserDefaults.
    public convenience init(
        userDefaults: UserDefaults = .standard,
        popoverPollInterval: Duration = .seconds(1),
        closedPollInterval: Duration? = .seconds(5),
        checkForUpdatesOnStart: Bool = true,
        observeAppTermination: Bool = true
    ) {
        let permissionsMonitor = SystemPermissionsMonitor()
        let pairedDeviceStore = PairedDeviceStore(userDefaults: userDefaults)
        let settingsStore = TrackpadSettingsStore(userDefaults: userDefaults)
        let bluetoothCoordinator = BluetoothConnectionCoordinator(
            transport: CoreBluetoothTransport(),
            pairedDeviceStore: pairedDeviceStore,
            initialPreferences: settingsStore.devicePreferences()
        )
        let launchAtLogin = LaunchAtLoginController()
        let updateManager = UpdateManager(userDefaults: userDefaults)

        self.init(
            permissionsMonitor: permissionsMonitor,
            bluetoothCoordinator: bluetoothCoordinator,
            settingsStore: settingsStore,
            synthesizer: MacOSEventSynthesizer(),
            launchAtLogin: launchAtLogin,
            updateManager: updateManager,
            navigationModel: nil,
            popoverPollInterval: popoverPollInterval,
            closedPollInterval: closedPollInterval,
            checkForUpdatesOnStart: checkForUpdatesOnStart,
            observeAppTermination: observeAppTermination
        )
    }

    deinit {
        cancelUpdateTask()
        removeTerminationObserver()
    }

    // MARK: - App & Popover Lifecycle

    /// Starts permission evaluation, runtime activation (when ready), background polling, and optional auto-update check.
    public func start() {
        guard !isStarted else { return }
        isStarted = true

        installTerminationObserverIfNeeded()
        _ = permissionsMonitor.refresh()
        launchAtLogin.refresh()
        syncRuntimeWithPermissions()
        navigationModel.applyDefaultSelection(
            permissionsStatus: permissionsMonitor.status,
            pairedDevices: bluetoothCoordinator.pairedDevices
        )
        syncPermissionPolling()
        syncDiscoveryScanning()

        if checkForUpdatesOnStart && updateManager.automaticallyChecksForUpdates {
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.updateManager.checkForUpdatesIfAutomatic()
            }
            replaceUpdateTask(task)
        }
    }

    /// Tears down runtime pipeline, Bluetooth transport, polling timers, and background update tasks.
    public func stop() {
        cancelUpdateTask()
        removeTerminationObserver()

        isStarted = false
        isPopoverOpen = false
        permissionsMonitor.stopPolling()
        syncDiscoveryScanning()

        if runtimePipeline.isRunning {
            runtimePipeline.stop()
        }
        isPipelineRunning = false

        if isBluetoothStarted {
            bluetoothCoordinator.stop()
            isBluetoothStarted = false
        }
    }

    /// Refreshes permissions/login state, applies default section routing, speeds up permission polling, and syncs discovery scanning.
    public func handlePopoverOpened() {
        isPopoverOpen = true
        _ = permissionsMonitor.refresh()
        launchAtLogin.refresh()
        syncRuntimeWithPermissions()
        navigationModel.applyDefaultSelection(
            permissionsStatus: permissionsMonitor.status,
            pairedDevices: bluetoothCoordinator.pairedDevices
        )
        syncPermissionPolling()
        syncDiscoveryScanning()
    }

    /// Slows or stops permission polling and pauses idle discovery scanning when the menu bar popover closes.
    public func handlePopoverClosed() {
        isPopoverOpen = false
        syncPermissionPolling()
        syncDiscoveryScanning()
    }

    /// Switches the active sidebar section in the menu bar popover and updates BLE discovery scanning.
    public func selectSection(_ section: SidebarSection) {
        navigationModel.selectedSection = section
        syncDiscoveryScanning()
    }

    /// Synchronizes Bluetooth scanning and ``TrackpadRuntimePipeline`` state against current macOS permissions.
    public func syncRuntimeWithPermissions() {
        guard isStarted else { return }

        if permissionsMonitor.status.allReady {
            if !isBluetoothStarted {
                isBluetoothStarted = true
                bluetoothCoordinator.start()
            }
            if !runtimePipeline.isRunning {
                runtimePipeline.start()
                isPipelineRunning = true
            }
            syncDevicePreferences()
        } else {
            if runtimePipeline.isRunning {
                runtimePipeline.stop()
            }
            isPipelineRunning = false
        }
    }

    /// Projects active **Trackpad Settings** and **Paired iPhone** orientation into **Device Preferences** on L2CAP.
    public func syncDevicePreferences(orientationOverride: LandscapeOrientation? = nil) {
        let orientation = orientationOverride
            ?? bluetoothCoordinator.connectedDevice?.orientation
            ?? bluetoothCoordinator.devicePreferences.orientation
        let idleDimSeconds = bluetoothCoordinator.devicePreferences.idleDimSeconds
        let desired = settingsStore.devicePreferences(
            orientation: orientation,
            idleDimSeconds: idleDimSeconds
        )
        if bluetoothCoordinator.devicePreferences != desired {
            bluetoothCoordinator.updateDevicePreferences(desired)
        }
    }

    // MARK: - User Actions

    /// Prompts macOS Accessibility permission and refreshes runtime readiness.
    @discardableResult
    public func requestAccessibilityPermission() -> Bool {
        let granted = permissionsMonitor.requestAccessibilityPrompt()
        syncRuntimeWithPermissions()
        return granted
    }

    /// Opens System Settings directly to Privacy & Security -> Accessibility.
    @discardableResult
    public func openAccessibilitySettings() -> Bool {
        permissionsMonitor.openAccessibilitySettings()
    }

    /// Instantiates CoreBluetooth central transport if needed so macOS prompts Bluetooth authorization, then refreshes status.
    public func requestBluetoothAccess() {
        if !isBluetoothStarted {
            isBluetoothStarted = true
            bluetoothCoordinator.start()
        }
        _ = permissionsMonitor.refresh()
        syncRuntimeWithPermissions()
    }

    /// Opens System Settings directly to Privacy & Security -> Bluetooth.
    @discardableResult
    public func openBluetoothSettings() -> Bool {
        permissionsMonitor.openBluetoothSettings()
    }

    /// Connects to a nearby iPhone or trusted **Paired iPhone**.
    public func connect(deviceID: UUID) {
        bluetoothCoordinator.connect(id: deviceID)
    }

    /// Explicitly disconnects for clean multi-Mac handoff.
    public func disconnect() {
        bluetoothCoordinator.disconnect()
    }

    /// Toggles 90° / 270° landscape orientation for `deviceID` and pushes **Device Preferences** if connected.
    public func flipOrientation(for deviceID: UUID) {
        bluetoothCoordinator.flipOrientation(for: deviceID)
    }

    /// Disconnects if needed and removes `id` from **PairedDeviceStore**.
    public func forgetDevice(id: UUID) {
        bluetoothCoordinator.forgetDevice(id: id)
    }

    /// Cleanly shuts down active sessions and terminates **iTrackpad Desktop**.
    public func quit() {
        stop()
        quitHandler()
    }

    // MARK: - Private Helpers

    private func syncDiscoveryScanning() {
        let shouldEnableDiscovery = isStarted
            && isPopoverOpen
            && navigationModel.selectedSection == .pairedDevices
        bluetoothCoordinator.setDiscoveryScanningEnabled(shouldEnableDiscovery)
    }

    private func syncPermissionPolling() {
        guard isStarted else {
            permissionsMonitor.stopPolling()
            return
        }
        if isPopoverOpen {
            permissionsMonitor.startPolling(interval: popoverPollInterval)
        } else if let closedPollInterval {
            permissionsMonitor.startPolling(interval: closedPollInterval)
        } else {
            permissionsMonitor.stopPolling()
        }
    }

    private func replaceUpdateTask(_ newTask: Task<Void, Never>) {
        let previous = updateTaskLock.withLock { current -> Task<Void, Never>? in
            let existing = current
            current = newTask
            return existing
        }
        previous?.cancel()
    }

    private nonisolated func cancelUpdateTask() {
        let existing = updateTaskLock.withLock { current -> Task<Void, Never>? in
            let task = current
            current = nil
            return task
        }
        existing?.cancel()
    }

    private func installTerminationObserverIfNeeded() {
        guard observeAppTermination else { return }
        let alreadyInstalled = terminationObserverLock.withLock { $0.token != nil }
        guard !alreadyInstalled else { return }

        let center = NotificationCenter.default
        let token = center.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stop()
            }
        }
        let box = TerminationObserverBox(center: center, token: token)
        terminationObserverLock.withLock { $0 = box }
    }

    private nonisolated func removeTerminationObserver() {
        let existing = terminationObserverLock.withLock { box -> TerminationObserverBox in
            let copy = box
            box.token = nil
            box.center = nil
            return copy
        }
        if let token = existing.token {
            existing.center?.removeObserver(token)
        }
    }
}
