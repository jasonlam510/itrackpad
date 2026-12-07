// Copyright (c) 2026 iTrackpad contributors. MIT License.

import AppKit
import Foundation
import os
import Testing
import iTrackpadDesktopBluetooth
import iTrackpadDesktopGestures
import iTrackpadProtocol
@testable import iTrackpadDesktopUI

private final class MockUIBLETransport: BLETransportProtocol, @unchecked Sendable {
    private struct State: Sendable {
        var bluetoothState: BluetoothAuthorizationState
        var eventHandler: (@Sendable (BLETransportEvent) -> Void)?
        var dataHandler: (@Sendable (UUID, UInt64, Data) -> Void)?
        var startScanningCount = 0
        var stopScanningCount = 0
        var connectAttempts: [(id: UUID, attemptID: UInt64)] = []
        var sentPayloads: [(deviceID: UUID, data: Data)] = []
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(initialBluetoothState: BluetoothAuthorizationState = .authorized) {
        self.lock = OSAllocatedUnfairLock(initialState: State(bluetoothState: initialBluetoothState))
    }

    var bluetoothState: BluetoothAuthorizationState {
        lock.withLock { $0.bluetoothState }
    }

    var startScanningCount: Int {
        lock.withLock { $0.startScanningCount }
    }

    var stopScanningCount: Int {
        lock.withLock { $0.stopScanningCount }
    }

    func setEventHandler(_ handler: (@Sendable (BLETransportEvent) -> Void)?) {
        lock.withLock { $0.eventHandler = handler }
    }

    func setL2CAPDataHandler(_ handler: (@Sendable (UUID, UInt64, Data) -> Void)?) {
        lock.withLock { $0.dataHandler = handler }
    }

    func startScanning() {
        lock.withLock { $0.startScanningCount += 1 }
    }

    func stopScanning() {
        lock.withLock { $0.stopScanningCount += 1 }
    }

    func connect(to id: UUID, attemptID: UInt64) {
        lock.withLock { $0.connectAttempts.append((id: id, attemptID: attemptID)) }
    }

    func disconnect(from id: UUID) {}

    @discardableResult
    func send(_ data: Data, to id: UUID) -> Bool {
        lock.withLock { state in
            state.sentPayloads.append((deviceID: id, data: data))
            return true
        }
    }

    func lastAttemptID(for id: UUID) -> UInt64 {
        lock.withLock { $0.connectAttempts.last(where: { $0.id == id })?.attemptID ?? 0 }
    }

    func simulateBluetoothStateChange(_ newState: BluetoothAuthorizationState) {
        let handler = lock.withLock { state -> (@Sendable (BLETransportEvent) -> Void)? in
            state.bluetoothState = newState
            return state.eventHandler
        }
        handler?(.bluetoothStateChanged(newState))
    }

    func simulateConnectSuccess(id: UUID, name: String) {
        let attemptID = lastAttemptID(for: id)
        let handler = lock.withLock { $0.eventHandler }
        handler?(.didConnect(id: id, attemptID: attemptID, name: name))
        handler?(.didOpenL2CAPChannel(id: id, attemptID: attemptID, name: name, psm: 192))
    }

    func simulateDidDisconnect(id: UUID, errorDescription: String? = nil) {
        let attemptID = lastAttemptID(for: id)
        let handler = lock.withLock { $0.eventHandler }
        handler?(.didDisconnect(id: id, attemptID: attemptID, errorDescription: errorDescription))
    }

    func simulateIncomingMessage(_ message: ProtocolMessage, from id: UUID) throws {
        let attemptID = lastAttemptID(for: id)
        let encoded = try ProtocolCodec.encode(message)
        let handler = lock.withLock { $0.dataHandler }
        handler?(id, attemptID, encoded)
    }

    func decodedSentMessages() throws -> [(deviceID: UUID, message: ProtocolMessage)] {
        let payloads = lock.withLock { $0.sentPayloads }
        return try payloads.map { ($0.deviceID, try ProtocolCodec.decodeFrame($0.data)) }
    }

    func clearSentPayloads() {
        lock.withLock { $0.sentPayloads.removeAll() }
    }
}

private final class MockUIActionSynthesizer: ActionSynthesizing, @unchecked Sendable {
    private struct State: Sendable {
        var actions: [SynthesizedAction] = []
        var resetCount = 0
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    var actions: [SynthesizedAction] {
        lock.withLock { $0.actions }
    }

    var resetCount: Int {
        lock.withLock { $0.resetCount }
    }

    func perform(_ action: SynthesizedAction) {
        lock.withLock { $0.actions.append(action) }
    }

    func reset() {
        lock.withLock { $0.resetCount += 1 }
    }

    func clearActions() {
        lock.withLock { $0.actions.removeAll() }
    }
}

private struct MockNoOpLaunchService: LaunchAtLoginService {
    var status: LaunchAtLoginStatus { .notRegistered }
    func register() throws {}
    func unregister() throws {}
}

private struct MockNoOpReleaseFetcher: ReleaseVersionFetcher {
    func fetchLatestRelease() async throws -> ReleaseInfo {
        ReleaseInfo(tagName: "v1.0.0", releaseURL: UpdateManager.defaultReleasesPageURL)
    }
}

@Suite("DesktopAppController")
@MainActor
struct DesktopAppControllerTests {
    private struct Harness {
        let defaults: UserDefaults
        let suiteName: String
        let axGranted: OSAllocatedUnfairLock<Bool>
        let btAuth: OSAllocatedUnfairLock<BluetoothAuthorizationState>
        let permissionsMonitor: SystemPermissionsMonitor
        let transport: MockUIBLETransport
        let pairedStore: PairedDeviceStore
        let coordinator: BluetoothConnectionCoordinator
        let settingsStore: TrackpadSettingsStore
        let synthesizer: MockUIActionSynthesizer
        let controller: DesktopAppController

        @MainActor
        func cleanup() {
            controller.stop()
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    private func makeHarness(
        initialAXGranted: Bool,
        initialBTState: BluetoothAuthorizationState,
        seededDevices: [PairedDevice] = []
    ) -> Harness {
        let suiteName = "com.itrackpad.desktop.tests.controller.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defaults.set(true, forKey: TrackpadSettingsStore.defaultDidSeedFromSystemKey)
        if let encodedSettings = try? JSONEncoder().encode(TrackpadSettings()) {
            defaults.set(encodedSettings, forKey: TrackpadSettingsStore.defaultSettingsKey)
        }

        let axLock = OSAllocatedUnfairLock(initialState: initialAXGranted)
        let btLock = OSAllocatedUnfairLock(initialState: initialBTState)
        let permissionsMonitor = SystemPermissionsMonitor(
            defaultPollInterval: .milliseconds(20),
            checkAccessibility: { axLock.withLock { $0 } },
            requestAccessibility: { axLock.withLock { $0 } },
            checkBluetoothAuthorization: { btLock.withLock { $0 } },
            openURL: { _ in true }
        )

        let pairedStore = PairedDeviceStore(userDefaults: defaults)
        for device in seededDevices {
            pairedStore.addOrUpdatePaired(device)
        }
        let transport = MockUIBLETransport(initialBluetoothState: initialBTState)
        let coordinator = BluetoothConnectionCoordinator(
            transport: transport,
            pairedDeviceStore: pairedStore
        )
        let settingsStore = TrackpadSettingsStore(userDefaults: defaults)
        let synthesizer = MockUIActionSynthesizer()
        let launchAtLogin = LaunchAtLoginController(service: MockNoOpLaunchService(), openLoginItemsHandler: {})
        let updateManager = UpdateManager(
            currentVersion: "1.0.0",
            userDefaults: defaults,
            fetcher: MockNoOpReleaseFetcher()
        )

        let controller = DesktopAppController(
            permissionsMonitor: permissionsMonitor,
            bluetoothCoordinator: coordinator,
            settingsStore: settingsStore,
            synthesizer: synthesizer,
            launchAtLogin: launchAtLogin,
            updateManager: updateManager,
            popoverPollInterval: .milliseconds(20),
            closedPollInterval: nil,
            checkForUpdatesOnStart: false,
            observeAppTermination: false,
            quitHandler: {}
        )

        return Harness(
            defaults: defaults,
            suiteName: suiteName,
            axGranted: axLock,
            btAuth: btLock,
            permissionsMonitor: permissionsMonitor,
            transport: transport,
            pairedStore: pairedStore,
            coordinator: coordinator,
            settingsStore: settingsStore,
            synthesizer: synthesizer,
            controller: controller
        )
    }

    private func touchFrame(sequence: UInt16, timestamp: UInt64, touches: [TouchSample]) -> TouchFrame {
        TouchFrame(sequence: sequence, timestampMicroseconds: timestamp, flags: [.landscape], touches: touches)
    }

    private func sample(id: UInt8, phase: TouchPhase, xMM: Double, yMM: Double) -> TouchSample {
        TouchSample(
            id: id,
            phase: phase,
            x: TouchSample.quantizeUnit(xMM / 142.0),
            y: TouchSample.quantizeUnit(yMM / 66.0)
        )
    }

    @Test("Granting permissions starts Bluetooth and TrackpadRuntimePipeline; revoking Accessibility stops pipeline cleanly")
    func permissionsLifecycleControlsBluetoothAndPipeline() async throws {
        let phone = PairedDevice(id: UUID(), name: "Jason's iPhone")
        let harness = makeHarness(
            initialAXGranted: false,
            initialBTState: .authorized,
            seededDevices: [phone]
        )
        defer { harness.cleanup() }

        harness.controller.start()
        #expect(harness.controller.isStarted == true)
        #expect(harness.controller.isBluetoothStarted == false)
        #expect(harness.controller.isPipelineRunning == false)
        #expect(harness.controller.navigationModel.selectedSection == .pairedDevices)

        // Grant Accessibility and verify automatic startup.
        harness.axGranted.withLock { $0 = true }
        #expect(harness.controller.requestAccessibilityPermission() == true)
        #expect(harness.controller.isBluetoothStarted == true)
        #expect(harness.controller.isPipelineRunning == true)
        #expect(harness.transport.startScanningCount == 1)

        // Connect phone and confirm TouchFrames flow through GestureEngine -> synthesizer.
        harness.controller.connect(deviceID: phone.id)
        harness.transport.simulateConnectSuccess(id: phone.id, name: phone.name)
        try await Task.sleep(for: .milliseconds(30))
        #expect(harness.controller.isConnected == true)

        try harness.transport.simulateIncomingMessage(
            .touchFrame(touchFrame(sequence: 1, timestamp: 1_000, touches: [
                sample(id: 1, phase: .began, xMM: 50, yMM: 30),
            ])),
            from: phone.id
        )
        try harness.transport.simulateIncomingMessage(
            .touchFrame(touchFrame(sequence: 2, timestamp: 35_000, touches: [
                sample(id: 1, phase: .ended, xMM: 50, yMM: 30),
            ])),
            from: phone.id
        )
        #expect(harness.synthesizer.actions.contains(.leftClick(clickCount: 1)))

        // Revoke Accessibility -> pipeline stops immediately and rejects subsequent TouchFrames.
        harness.synthesizer.clearActions()
        let resetCountBeforeRevoke = harness.synthesizer.resetCount
        harness.axGranted.withLock { $0 = false }
        _ = harness.permissionsMonitor.refresh()

        #expect(harness.controller.isPipelineRunning == false)
        #expect(harness.controller.runtimePipeline.isRunning == false)
        #expect(harness.synthesizer.resetCount > resetCountBeforeRevoke)

        try harness.transport.simulateIncomingMessage(
            .touchFrame(touchFrame(sequence: 3, timestamp: 100_000, touches: [
                sample(id: 2, phase: .began, xMM: 60, yMM: 30),
            ])),
            from: phone.id
        )
        try harness.transport.simulateIncomingMessage(
            .touchFrame(touchFrame(sequence: 4, timestamp: 130_000, touches: [
                sample(id: 2, phase: .ended, xMM: 60, yMM: 30),
            ])),
            from: phone.id
        )
        #expect(harness.synthesizer.actions.isEmpty)

        // Bluetooth radio poweredOff also reports through PermissionsMonitor.
        harness.axGranted.withLock { $0 = true }
        _ = harness.permissionsMonitor.refresh()
        #expect(harness.controller.isPipelineRunning == true)

        harness.transport.simulateBluetoothStateChange(.poweredOff)
        try await Task.sleep(for: .milliseconds(30))
        #expect(harness.permissionsMonitor.status.bluetoothState == .poweredOff)
        #expect(harness.controller.isPipelineRunning == false)
    }

    @Test("Settings changes and bidirectional orientation flips sync DevicePreferences over L2CAP")
    func settingsAndOrientationSyncOverL2CAP() async throws {
        let phone = PairedDevice(id: UUID(), name: "Test iPhone", orientation: .landscape270)
        let harness = makeHarness(
            initialAXGranted: true,
            initialBTState: .authorized,
            seededDevices: [phone]
        )
        defer { harness.cleanup() }

        harness.controller.start()
        harness.controller.connect(deviceID: phone.id)
        harness.transport.simulateConnectSuccess(id: phone.id, name: phone.name)
        try await Task.sleep(for: .milliseconds(30))

        harness.transport.clearSentPayloads()
        harness.settingsStore.update {
            $0.hapticFeedbackEnabled = false
            $0.clickStrength = .firm
        }

        var sent = try harness.transport.decodedSentMessages()
        #expect(sent.contains {
            $0.deviceID == phone.id
                && $0.message == .devicePreferences(
                    DevicePreferences(
                        hapticEnabled: false,
                        clickStrength: .firm,
                        orientation: .landscape270,
                        idleDimSeconds: ProtocolConstants.defaultIdleDimSeconds
                    )
                )
        })

        // Simulate orientation flip request originating from iPhone.
        harness.transport.clearSentPayloads()
        try harness.transport.simulateIncomingMessage(
            .orientationFlipRequest(.landscape90),
            from: phone.id
        )
        try await Task.sleep(for: .milliseconds(30))

        #expect(harness.pairedStore.device(id: phone.id)?.orientation == .landscape90)
        #expect(harness.coordinator.devicePreferences.orientation == .landscape90)

        // Flip back from Mac UI action.
        harness.controller.flipOrientation(for: phone.id)
        sent = try harness.transport.decodedSentMessages()
        #expect(harness.pairedStore.device(id: phone.id)?.orientation == .landscape270)
        #expect(sent.contains {
            $0.deviceID == phone.id
                && $0.message == .devicePreferences(
                    DevicePreferences(
                        hapticEnabled: false,
                        clickStrength: .firm,
                        orientation: .landscape270,
                        idleDimSeconds: ProtocolConstants.defaultIdleDimSeconds
                    )
                )
        })
    }

    @Test("Popover open/close manages permission polling and default navigation section")
    func popoverOpenAndClosePollingAndNavigation() {
        let phone = PairedDevice(id: UUID(), name: "Jason's iPhone")
        let harness = makeHarness(
            initialAXGranted: true,
            initialBTState: .authorized,
            seededDevices: [phone]
        )
        defer { harness.cleanup() }

        harness.controller.start()
        #expect(harness.permissionsMonitor.isPolling == false)
        #expect(harness.controller.navigationModel.selectedSection == .configuration)

        harness.controller.handlePopoverOpened()
        #expect(harness.controller.isPopoverOpen == true)
        #expect(harness.permissionsMonitor.isPolling == true)
        #expect(harness.controller.navigationModel.selectedSection == .configuration)

        harness.controller.handlePopoverClosed()
        #expect(harness.controller.isPopoverOpen == false)
        #expect(harness.permissionsMonitor.isPolling == false)
    }

    @Test("Popover visibility and sidebar section control BLE discovery scanning only while connected")
    func popoverAndSidebarSectionControlDiscoveryScanningWhenConnected() async throws {
        let phone = PairedDevice(id: UUID(), name: "Jason's iPhone")
        let harness = makeHarness(
            initialAXGranted: true,
            initialBTState: .authorized,
            seededDevices: [phone]
        )
        defer { harness.cleanup() }

        harness.controller.start()
        #expect(harness.coordinator.isScanningActive == true)
        #expect(harness.transport.startScanningCount == 1)
        #expect(harness.transport.stopScanningCount == 0)

        // While disconnected, popover and sidebar changes must keep scanning continuously active
        harness.controller.handlePopoverOpened()
        #expect(harness.controller.navigationModel.selectedSection == .configuration)
        harness.controller.selectSection(.pairedDevices)
        harness.controller.selectSection(.about)
        harness.controller.handlePopoverClosed()
        #expect(harness.coordinator.isScanningActive == true)
        #expect(harness.transport.startScanningCount == 1)
        #expect(harness.transport.stopScanningCount == 0)

        // Connect while popover is closed -> scanning pauses automatically
        harness.controller.connect(deviceID: phone.id)
        harness.transport.simulateConnectSuccess(id: phone.id, name: phone.name)
        for _ in 0..<50 {
            if harness.controller.isConnected { break }
            await Task.yield()
        }
        #expect(harness.controller.isConnected == true)
        #expect(harness.coordinator.isDiscoveryScanningEnabled == false)
        #expect(harness.coordinator.isScanningActive == false)
        #expect(harness.transport.startScanningCount == 1)
        #expect(harness.transport.stopScanningCount == 1)

        // Opening popover defaults to Configuration (paired & ready) -> scanning stays paused
        harness.controller.handlePopoverOpened()
        #expect(harness.controller.navigationModel.selectedSection == .configuration)
        #expect(harness.coordinator.isDiscoveryScanningEnabled == false)
        #expect(harness.coordinator.isScanningActive == false)
        #expect(harness.transport.startScanningCount == 1)
        #expect(harness.transport.stopScanningCount == 1)

        // Switching to Paired Devices resumes discovery scanning while connected
        harness.controller.selectSection(.pairedDevices)
        #expect(harness.coordinator.isDiscoveryScanningEnabled == true)
        #expect(harness.coordinator.isScanningActive == true)
        #expect(harness.transport.startScanningCount == 2)
        #expect(harness.transport.stopScanningCount == 1)

        // Switching to About pauses scanning again
        harness.controller.selectSection(.about)
        #expect(harness.coordinator.isDiscoveryScanningEnabled == false)
        #expect(harness.coordinator.isScanningActive == false)
        #expect(harness.transport.startScanningCount == 2)
        #expect(harness.transport.stopScanningCount == 2)

        // Direct navigationModel mutation also updates scanning reactively so UI/tests never drift
        harness.controller.navigationModel.selectedSection = .pairedDevices
        #expect(harness.coordinator.isDiscoveryScanningEnabled == true)
        #expect(harness.coordinator.isScanningActive == true)
        #expect(harness.transport.startScanningCount == 3)
        #expect(harness.transport.stopScanningCount == 2)

        // Closing popover while on Paired Devices pauses scanning
        harness.controller.handlePopoverClosed()
        #expect(harness.coordinator.isDiscoveryScanningEnabled == false)
        #expect(harness.coordinator.isScanningActive == false)
        #expect(harness.transport.startScanningCount == 3)
        #expect(harness.transport.stopScanningCount == 3)

        // Reopening popover resets to Configuration without briefly starting a scan
        harness.controller.handlePopoverOpened()
        #expect(harness.controller.navigationModel.selectedSection == .configuration)
        #expect(harness.coordinator.isDiscoveryScanningEnabled == false)
        #expect(harness.coordinator.isScanningActive == false)
        #expect(harness.transport.startScanningCount == 3)
        #expect(harness.transport.stopScanningCount == 3)
        harness.controller.handlePopoverClosed()

        // Unexpected disconnect while popover is closed immediately resumes scanning
        harness.transport.simulateDidDisconnect(id: phone.id, errorDescription: "Link lost")
        for _ in 0..<50 {
            if !harness.controller.isConnected { break }
            await Task.yield()
        }
        #expect(harness.controller.isConnected == false)
        #expect(harness.coordinator.isScanningActive == true)
        #expect(harness.transport.startScanningCount == 4)
        #expect(harness.transport.stopScanningCount == 3)

        // Stopping controller clears discovery scanning flag and stops transport scan
        harness.controller.handlePopoverOpened()
        harness.controller.selectSection(.pairedDevices)
        #expect(harness.coordinator.isDiscoveryScanningEnabled == true)
        harness.controller.stop()
        #expect(harness.coordinator.isDiscoveryScanningEnabled == false)
        #expect(harness.coordinator.isScanningActive == false)
        #expect(harness.transport.stopScanningCount == 4)
    }

    @Test("QRCodeGenerator produces an image for valid URLs and nil for empty strings")
    func qrCodeGeneration() {
        let image = QRCodeGenerator.makeImage(for: UpdateManager.defaultReleasesPageURL.absoluteString)
        #expect(image != nil)
        #expect((image?.size.width ?? 0) > 0)
        #expect((image?.size.height ?? 0) > 0)
        #expect(QRCodeGenerator.makeImage(for: "") == nil)
    }
}
