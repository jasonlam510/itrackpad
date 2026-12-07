// Copyright (c) 2026 iTrackpad contributors. MIT License.

import AppKit
import Foundation
import Observation
import os
import iTrackpadProtocol

/// Live connection lifecycle state of **iTrackpad Desktop**'s BLE L2CAP central.
public enum ConnectionState: Sendable, Equatable, Hashable {
    case disconnected
    case scanning
    case connecting(UUID)
    case connected(UUID)

    /// Identifier of the actively connected **Paired iPhone**, or `nil`.
    public var connectedDeviceID: UUID? {
        if case .connected(let id) = self {
            return id
        }
        return nil
    }

    /// Identifier of the device currently establishing a BLE / L2CAP session, or `nil`.
    public var connectingDeviceID: UUID? {
        if case .connecting(let id) = self {
            return id
        }
        return nil
    }

    /// Whether an encrypted L2CAP channel is currently open.
    public var isConnected: Bool {
        connectedDeviceID != nil
    }
}

/// Tuning parameters for nearby discovery pruning, heartbeats, and telemetry windows.
public struct BluetoothCoordinatorConfiguration: Sendable, Equatable {
    public var nearbyAdvertisementTimeout: TimeInterval
    public var maintenanceInterval: TimeInterval
    public var heartbeatInterval: TimeInterval
    public var maxMissedHeartbeats: Int
    public var rxRateWindow: TimeInterval
    public var observeSystemWakeNotifications: Bool

    /// Creates a coordinator configuration with production defaults.
    public init(
        nearbyAdvertisementTimeout: TimeInterval = 10.0,
        maintenanceInterval: TimeInterval = 1.0,
        heartbeatInterval: TimeInterval = 3.0,
        maxMissedHeartbeats: Int = 3,
        rxRateWindow: TimeInterval = 1.0,
        observeSystemWakeNotifications: Bool = true
    ) {
        self.nearbyAdvertisementTimeout = nearbyAdvertisementTimeout
        self.maintenanceInterval = maintenanceInterval
        self.heartbeatInterval = heartbeatInterval
        self.maxMissedHeartbeats = max(1, maxMissedHeartbeats)
        self.rxRateWindow = max(0.1, rxRateWindow)
        self.observeSystemWakeNotifications = observeSystemWakeNotifications
    }
}

private struct HotPathAttempt: Sendable, Equatable {
    var deviceID: UUID
    var attemptID: UInt64
}

private struct EarlyBuffer: Sendable {
    var attempt: HotPathAttempt
    var chunks: [Data] = []
    var totalBytes = 0
}

private struct HotPathState: Sendable {
    var activeAttempt: HotPathAttempt?
    var connectingAttempt: HotPathAttempt?
    var earlyBuffer: EarlyBuffer?
    var decoder = ProtocolStreamDecoder()
    var onTouchFrame: (@Sendable (TouchFrame) -> Void)?
    var rxFrameCountInWindow = 0
    var rxWindowStart: Date?
    var latestRxHz = 0
}

private struct DecodedBatch: Sendable {
    var touchFrames: [TouchFrame] = []
    var touchFrameHandler: (@Sendable (TouchFrame) -> Void)?
    var controlMessages: [ProtocolMessage] = []
    var diagnosticEvents: [ProtocolStreamEvent] = []
    var updatedRxHz: Int?
}

private struct WakeObserverBox: @unchecked Sendable {
    var center: NotificationCenter?
    var token: NSObjectProtocol?
}

/// Coordinates BLE discovery, native encrypted L2CAP pairing, multi-Mac handoff, and bidirectional protocol I/O.
@MainActor
@Observable
public final class BluetoothConnectionCoordinator {
    /// Current BLE / L2CAP connection state.
    public private(set) var connectionState: ConnectionState = .disconnected

    /// Current Bluetooth adapter authorization and power state.
    public private(set) var bluetoothState: BluetoothAuthorizationState

    /// Trusted **Paired iPhones** shown in `My Devices`.
    public private(set) var pairedDevices: [PairedDevice]

    /// Unpaired nearby iPhones advertising **iTrackpad**, excluding already-paired devices.
    public private(set) var nearbyDevices: [DiscoveredDevice] = []

    /// Observed incoming **Touch Frame** rate in Hz over the configured rate window.
    public private(set) var rxHz: Int = 0

    /// Most recent heartbeat round-trip latency in milliseconds, if measured.
    public private(set) var lastRTTMilliseconds: Double?

    /// Most recent handshake metadata received from the connected **iTrackpad**.
    public private(set) var lastHandshake: Handshake?

    /// Whether explicit `disconnect()` has suppressed launch/wake auto-reconnect for multi-Mac handoff.
    public private(set) var isAutoReconnectSuppressed: Bool = false

    /// Whether active discovery scanning should stay enabled even while connected (e.g. Paired Devices pane visible).
    public private(set) var isDiscoveryScanningEnabled: Bool = false

    /// Whether the underlying BLE transport is currently scanning for peripherals.
    public private(set) var isScanningActive: Bool = false

    /// Active **Device Preferences** synced to the connected **Paired iPhone**.
    public private(set) var devicePreferences: DevicePreferences

    /// Most recent transport or link-timeout error description, if any.
    public private(set) var lastErrorMessage: String?

    /// Backing store for **Paired iPhones**.
    @ObservationIgnored public let pairedDeviceStore: PairedDeviceStore

    /// Convenience lookup for the currently connected **Paired iPhone**.
    public var connectedDevice: PairedDevice? {
        connectionState.connectedDeviceID.flatMap { pairedDeviceStore.device(id: $0) }
    }

    /// Identifier of the last-connected **Paired iPhone**.
    public var lastConnectedDeviceID: UUID? {
        pairedDeviceStore.lastConnectedDeviceID
    }

    /// Low-latency **Touch Frame** callback invoked directly on the transport I/O thread without MainActor hops.
    @ObservationIgnored
    public nonisolated var onTouchFrame: (@Sendable (TouchFrame) -> Void)? {
        get { hotPathLock.withLock { $0.onTouchFrame } }
        set { hotPathLock.withLock { $0.onTouchFrame = newValue } }
    }

    /// Invoked on `@MainActor` when a `.handshake` message arrives from **iTrackpad**.
    @ObservationIgnored public var onHandshake: (@MainActor (UUID, Handshake) -> Void)?

    /// Invoked on `@MainActor` when **iTrackpad** requests an orientation flip.
    @ObservationIgnored public var onOrientationFlip: (@MainActor (UUID, LandscapeOrientation) -> Void)?

    /// Invoked on `@MainActor` whenever ``connectionState`` changes.
    @ObservationIgnored public var onConnectionStateChange: (@MainActor (ConnectionState) -> Void)?

    /// Invoked on `@MainActor` whenever ``bluetoothState`` changes.
    @ObservationIgnored public var onBluetoothStateChange: (@MainActor (BluetoothAuthorizationState) -> Void)?

    /// Invoked on `@MainActor` when stream recovery/diagnostic events occur (malformed/discarded frames).
    @ObservationIgnored public var onStreamEvent: (@MainActor (ProtocolStreamEvent) -> Void)?

    @ObservationIgnored nonisolated private let transport: any BLETransportProtocol
    @ObservationIgnored nonisolated private let configuration: BluetoothCoordinatorConfiguration
    @ObservationIgnored nonisolated private let now: @Sendable () -> Date
    @ObservationIgnored nonisolated private let wakeNotificationCenter: NotificationCenter
    @ObservationIgnored nonisolated private let scheduleMainActor: @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void

    @ObservationIgnored nonisolated private let hotPathLock = OSAllocatedUnfairLock<HotPathState>(
        initialState: HotPathState()
    )
    @ObservationIgnored nonisolated private let maintenanceTaskLock = OSAllocatedUnfairLock<Task<Void, Never>?>(
        initialState: nil
    )
    @ObservationIgnored nonisolated private let wakeObserverLock = OSAllocatedUnfairLock<WakeObserverBox>(
        initialState: WakeObserverBox()
    )

    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var isTransportScanning = false
    @ObservationIgnored private var userInitiatedConnectID: UUID?
    @ObservationIgnored private var pendingTransportConnectID: UUID?
    @ObservationIgnored private var nextAttemptID: UInt64 = 0
    @ObservationIgnored private var currentAttemptID: UInt64?
    @ObservationIgnored private var knownNames: [UUID: String] = [:]

    @ObservationIgnored private var connectedAt: Date?
    @ObservationIgnored private var lastPingSentAt: Date?
    @ObservationIgnored private var nextPingToken: UInt32 = 0
    @ObservationIgnored private var pendingPings: [UInt32: Date] = [:]
    @ObservationIgnored private var missedHeartbeatCount = 0

    /// Creates a coordinator with the live `CoreBluetoothTransport` and shared `PairedDeviceStore` by default.
    public convenience init(
        transport: any BLETransportProtocol = CoreBluetoothTransport(),
        pairedDeviceStore: PairedDeviceStore = PairedDeviceStore(),
        initialPreferences: DevicePreferences = DevicePreferences(),
        configuration: BluetoothCoordinatorConfiguration = BluetoothCoordinatorConfiguration(),
        onTouchFrame: (@Sendable (TouchFrame) -> Void)? = nil
    ) {
        self.init(
            transport: transport,
            pairedDeviceStore: pairedDeviceStore,
            initialPreferences: initialPreferences,
            configuration: configuration,
            onTouchFrame: onTouchFrame,
            now: { Date() },
            wakeNotificationCenter: NSWorkspace.shared.notificationCenter,
            scheduleMainActor: { work in
                Task { @MainActor in
                    work()
                }
            }
        )
    }

    internal init(
        transport: any BLETransportProtocol,
        pairedDeviceStore: PairedDeviceStore,
        initialPreferences: DevicePreferences = DevicePreferences(),
        configuration: BluetoothCoordinatorConfiguration = BluetoothCoordinatorConfiguration(),
        onTouchFrame: (@Sendable (TouchFrame) -> Void)? = nil,
        now: @escaping @Sendable () -> Date,
        wakeNotificationCenter: NotificationCenter,
        scheduleMainActor: @escaping @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void
    ) {
        self.transport = transport
        self.pairedDeviceStore = pairedDeviceStore
        self.devicePreferences = initialPreferences
        self.configuration = configuration
        self.now = now
        self.wakeNotificationCenter = wakeNotificationCenter
        self.scheduleMainActor = scheduleMainActor
        self.bluetoothState = transport.bluetoothState
        self.pairedDevices = pairedDeviceStore.pairedDevices

        for device in pairedDeviceStore.pairedDevices {
            self.knownNames[device.id] = device.name
        }

        hotPathLock.withLock { $0.onTouchFrame = onTouchFrame }

        transport.setEventHandler { [weak self] event in
            self?.handleTransportEvent(event)
        }
        transport.setL2CAPDataHandler { [weak self] deviceID, attemptID, chunk in
            self?.handleL2CAPData(deviceID: deviceID, attemptID: attemptID, data: chunk)
        }
    }

    deinit {
        transport.setEventHandler(nil)
        transport.setL2CAPDataHandler(nil)
        cancelMaintenanceTask()
        removeWakeObserver()
    }

    // MARK: - Lifecycle & Connection Control

    /// Starts scanning, wake observation, periodic maintenance, and auto-reconnection to the last **Paired iPhone**.
    public func start() {
        isStarted = true
        installWakeObserverIfNeeded()
        startMaintenanceTaskIfNeeded()

        bluetoothState = transport.bluetoothState

        if bluetoothState == .authorized {
            if connectionState == .disconnected {
                setConnectionState(.scanning)
            }
            syncTransportScanning()
            attemptAutoReconnectIfEligible()
        } else {
            setConnectionState(.disconnected)
            if bluetoothState == .notDetermined && !isTransportScanning {
                // Trigger lazy CBCentralManager creation so macOS prompts Bluetooth authorization.
                isTransportScanning = true
                transport.startScanning()
            } else {
                syncTransportScanning()
            }
        }
    }

    /// Stops scanning, cancels active connections, and tears down background maintenance.
    public func stop() {
        isStarted = false
        cancelMaintenanceTask()
        removeWakeObserver()
        userInitiatedConnectID = nil
        currentAttemptID = nil

        let targetID = connectionState.connectedDeviceID
            ?? connectionState.connectingDeviceID
            ?? pendingTransportConnectID
        pendingTransportConnectID = nil

        if let targetID {
            resetHotPathState()
            transport.disconnect(from: targetID)
        } else {
            resetHotPathState()
        }

        resetHeartbeatTracking()
        rxHz = 0
        nearbyDevices.removeAll()
        setConnectionState(.disconnected)
        syncTransportScanning()
    }

    /// Controls whether BLE discovery scanning remains active while an L2CAP session is connected.
    ///
    /// Scanning stays active automatically whenever Bluetooth is authorized and no **Paired iPhone** is connected.
    /// While connected, scanning is paused unless `enabled` is `true` (for example, while the Paired Devices pane is visible).
    public func setDiscoveryScanningEnabled(_ enabled: Bool) {
        guard isDiscoveryScanningEnabled != enabled else { return }
        isDiscoveryScanningEnabled = enabled
        syncTransportScanning()
    }

    /// Connects to a nearby iPhone (triggering native encrypted BLE pairing) or a **Paired iPhone**.
    public func connect(id: UUID) {
        isAutoReconnectSuppressed = false
        lastErrorMessage = nil
        userInitiatedConnectID = id

        if connectionState == .connected(id) || connectionState == .connecting(id) {
            return
        }

        currentAttemptID = nil
        if let existingID = connectionState.connectedDeviceID ?? connectionState.connectingDeviceID,
           existingID != id
        {
            if pendingTransportConnectID == existingID {
                pendingTransportConnectID = nil
            }
            resetHotPathState()
            resetHeartbeatTracking()
            rxHz = 0
            transport.disconnect(from: existingID)
        } else if let pendingID = pendingTransportConnectID, pendingID != id {
            pendingTransportConnectID = nil
            transport.disconnect(from: pendingID)
        }

        let attemptID = allocateAttemptID()
        currentAttemptID = attemptID
        beginConnectingHotPath(deviceID: id, attemptID: attemptID)
        pendingTransportConnectID = id
        setConnectionState(.connecting(id))
        transport.connect(to: id, attemptID: attemptID)
    }

    /// Explicitly disconnects for multi-Mac handoff and suppresses auto-reconnect until ``connect(id:)`` or relaunch.
    public func disconnect() {
        isAutoReconnectSuppressed = true
        userInitiatedConnectID = nil
        currentAttemptID = nil

        let targetID = connectionState.connectedDeviceID
            ?? connectionState.connectingDeviceID
            ?? pendingTransportConnectID
        pendingTransportConnectID = nil

        if let targetID {
            resetHotPathState()
            transport.disconnect(from: targetID)
        } else {
            resetHotPathState()
        }

        resetHeartbeatTracking()
        rxHz = 0

        if isStarted && bluetoothState == .authorized {
            setConnectionState(.scanning)
        } else {
            setConnectionState(.disconnected)
        }
    }

    /// Disconnects if needed and removes `id` from **PairedDeviceStore** (`Forget This Device`).
    public func forgetDevice(id: UUID) {
        let wasActiveInState = (connectionState == .connected(id) || connectionState == .connecting(id))
        let hadPendingConnect = (pendingTransportConnectID == id)

        if wasActiveInState || hadPendingConnect {
            currentAttemptID = nil
            if hadPendingConnect {
                pendingTransportConnectID = nil
            }
            if userInitiatedConnectID == id {
                userInitiatedConnectID = nil
            }
            resetHotPathState()
            resetHeartbeatTracking()
            rxHz = 0
            transport.disconnect(from: id)
            if wasActiveInState {
                setConnectionState((isStarted && bluetoothState == .authorized) ? .scanning : .disconnected)
            }
        }

        pairedDeviceStore.forget(id: id)
        pairedDevices = pairedDeviceStore.pairedDevices
    }

    /// Handles macOS system wake by refreshing scanning when needed and auto-reconnecting only if not explicitly disconnected.
    public func handleSystemWake() {
        guard isStarted, bluetoothState == .authorized else {
            return
        }
        if connectionState == .disconnected {
            setConnectionState(.scanning)
        }
        syncTransportScanning(forceRestart: true)
        attemptAutoReconnectIfEligible()
    }

    // MARK: - Outbound Protocol Commands

    /// Stores updated **Device Preferences** and immediately pushes them when connected.
    public func updateDevicePreferences(_ preferences: DevicePreferences) {
        devicePreferences = preferences
        guard let connectedID = connectionState.connectedDeviceID else {
            return
        }
        pairedDeviceStore.updateOrientation(preferences.orientation, for: connectedID)
        pairedDevices = pairedDeviceStore.pairedDevices
        _ = sendMessage(.devicePreferences(preferences), to: connectedID)
    }

    /// Sets the landscape orientation for `deviceID`, persisting it and pushing **Device Preferences** if connected.
    public func setOrientation(_ orientation: LandscapeOrientation, for deviceID: UUID) {
        pairedDeviceStore.updateOrientation(orientation, for: deviceID)
        pairedDevices = pairedDeviceStore.pairedDevices

        guard connectionState.connectedDeviceID == deviceID else {
            return
        }
        if devicePreferences.orientation != orientation {
            devicePreferences.orientation = orientation
        }
        _ = sendMessage(.devicePreferences(devicePreferences), to: deviceID)
    }

    /// Toggles between 90° and 270° landscape orientation for `deviceID`.
    public func flipOrientation(for deviceID: UUID) {
        let current = pairedDeviceStore.device(id: deviceID)?.orientation
            ?? (connectionState.connectedDeviceID == deviceID ? devicePreferences.orientation : .landscape270)
        setOrientation(current.toggled, for: deviceID)
    }

    /// Sends a Taptic haptic pulse directly over the active L2CAP stream from any execution context.
    @discardableResult
    public nonisolated func sendHapticPulse(_ pulse: HapticPulse) -> Bool {
        let deviceID = hotPathLock.withLock { $0.activeAttempt?.deviceID }
        guard let deviceID,
              let encoded = try? ProtocolCodec.encode(.hapticPulse(pulse))
        else {
            return false
        }
        return transport.send(encoded, to: deviceID)
    }

    /// Sends a heartbeat `.ping` frame on the active connection and returns its token, or `nil` if disconnected.
    @discardableResult
    public func sendPing() -> UInt32? {
        guard let connectedID = connectionState.connectedDeviceID else {
            return nil
        }
        nextPingToken &+= 1
        if nextPingToken == 0 {
            nextPingToken = 1
        }
        let token = nextPingToken
        let sentAt = now()
        guard sendMessage(.ping(token), to: connectedID) else {
            return nil
        }
        pendingPings[token] = sentAt
        lastPingSentAt = sentAt
        return token
    }

    /// Runs stale nearby pruning, `rxHz` refresh/decay, and heartbeat liveness checks.
    internal func performMaintenanceTick() {
        let currentNow = now()

        nearbyDevices.removeAll {
            currentNow.timeIntervalSince($0.lastSeenAt) > configuration.nearbyAdvertisementTimeout
        }

        if let refreshedHz = refreshRxHzWindow(at: currentNow), refreshedHz != rxHz {
            rxHz = refreshedHz
        }

        guard let connectedID = connectionState.connectedDeviceID else {
            return
        }

        let referenceTime = lastPingSentAt ?? connectedAt ?? currentNow
        guard currentNow.timeIntervalSince(referenceTime) >= configuration.heartbeatInterval else {
            return
        }

        if !pendingPings.isEmpty {
            missedHeartbeatCount += 1
            if missedHeartbeatCount >= configuration.maxMissedHeartbeats {
                lastErrorMessage = "Connection timed out after \(missedHeartbeatCount) missed heartbeats"
                currentAttemptID = nil
                if pendingTransportConnectID == connectedID {
                    pendingTransportConnectID = nil
                }
                resetHotPathState()
                resetHeartbeatTracking()
                rxHz = 0
                transport.disconnect(from: connectedID)
                setConnectionState((isStarted && bluetoothState == .authorized) ? .scanning : .disconnected)
                return
            }
        }

        _ = sendPing()
    }

    // MARK: - Transport Event Handling

    private nonisolated func handleTransportEvent(_ event: BLETransportEvent) {
        scheduleMainActor { [weak self] in
            self?.processTransportEventOnMainActor(event)
        }
    }

    private func processTransportEventOnMainActor(_ event: BLETransportEvent) {
        switch event {
        case .bluetoothStateChanged(let newState):
            handleBluetoothStateChanged(newState)

        case .discovered(let id, let name, let rssi):
            handleDiscovered(id: id, name: name, rssi: rssi)

        case .didConnect(let id, let attemptID, let name):
            guard currentAttemptID == attemptID else { return }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                knownNames[id] = trimmed
            }

        case .didFailToConnect(let id, let attemptID, let errorDescription):
            handleConnectionFailure(id: id, attemptID: attemptID, errorDescription: errorDescription)

        case .didOpenL2CAPChannel(let id, let attemptID, let name, _):
            handleDidOpenL2CAPChannel(id: id, attemptID: attemptID, name: name)

        case .didFailToOpenL2CAPChannel(let id, let attemptID, let errorDescription):
            handleConnectionFailure(id: id, attemptID: attemptID, errorDescription: errorDescription)

        case .didDisconnect(let id, let attemptID, let errorDescription):
            handleDidDisconnect(id: id, attemptID: attemptID, errorDescription: errorDescription)
        }
    }

    private func handleBluetoothStateChanged(_ newState: BluetoothAuthorizationState) {
        let didChange = bluetoothState != newState
        bluetoothState = newState
        if didChange {
            onBluetoothStateChange?(newState)
        }

        if newState == .authorized {
            if isStarted {
                if connectionState == .disconnected {
                    setConnectionState(.scanning)
                }
                syncTransportScanning()
                attemptAutoReconnectIfEligible()
            }
        } else {
            let activeOrPendingID = connectionState.connectedDeviceID
                ?? connectionState.connectingDeviceID
                ?? pendingTransportConnectID
            pendingTransportConnectID = nil
            userInitiatedConnectID = nil
            currentAttemptID = nil
            resetHotPathState()
            resetHeartbeatTracking()
            rxHz = 0
            nearbyDevices.removeAll()
            setConnectionState(.disconnected)
            syncTransportScanning()
            if let activeOrPendingID {
                transport.disconnect(from: activeOrPendingID)
            }
        }
    }

    private func handleDiscovered(id: UUID, name: String, rssi: Int) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmed.isEmpty ? (knownNames[id] ?? "iPhone") : trimmed
        knownNames[id] = displayName

        if pairedDeviceStore.isPaired(id) {
            nearbyDevices.removeAll { $0.id == id }
            if id == pairedDeviceStore.lastConnectedDeviceID {
                attemptAutoReconnectIfEligible()
            }
            return
        }

        // Ignore late in-flight advertisements arriving after discovery scanning paused.
        guard isScanningActive else {
            return
        }

        // Strict security policy: unpaired devices stay in Nearby Devices and never auto-connect.
        let timestamp = now()
        if let index = nearbyDevices.firstIndex(where: { $0.id == id }) {
            nearbyDevices[index].name = displayName
            nearbyDevices[index].rssi = rssi
            nearbyDevices[index].lastSeenAt = timestamp
        } else {
            nearbyDevices.append(
                DiscoveredDevice(id: id, name: displayName, rssi: rssi, lastSeenAt: timestamp)
            )
        }
        sortNearbyDevices()
    }

    private func handleDidOpenL2CAPChannel(id: UUID, attemptID: UInt64, name: String) {
        let matchesCurrentAttempt = (currentAttemptID == attemptID) && (connectionState == .connecting(id))
        let isAuthorized = matchesCurrentAttempt && (
            userInitiatedConnectID == id
                || (!isAutoReconnectSuppressed && pairedDeviceStore.isPaired(id))
        )

        guard isAuthorized else {
            if connectionState != .connecting(id) && connectionState != .connected(id) {
                let targetAttempt = HotPathAttempt(deviceID: id, attemptID: attemptID)
                hotPathLock.withLock { state in
                    if state.earlyBuffer?.attempt == targetAttempt {
                        state.earlyBuffer = nil
                    }
                    if state.connectingAttempt == targetAttempt {
                        state.connectingAttempt = nil
                    }
                }
                if pendingTransportConnectID == id {
                    pendingTransportConnectID = nil
                }
                transport.disconnect(from: id)
            }
            return
        }

        if pendingTransportConnectID == id {
            pendingTransportConnectID = nil
        }
        userInitiatedConnectID = nil
        lastErrorMessage = nil

        let existing = pairedDeviceStore.device(id: id)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmed.isEmpty ? (knownNames[id] ?? existing?.name ?? "iPhone") : trimmed
        knownNames[id] = displayName

        let orientation = existing?.orientation ?? devicePreferences.orientation
        let connectTime = now()

        pairedDeviceStore.addOrUpdatePaired(
            PairedDevice(
                id: id,
                name: displayName,
                lastConnectedAt: connectTime,
                orientation: orientation
            )
        )
        pairedDeviceStore.markConnected(id, at: connectTime)
        pairedDevices = pairedDeviceStore.pairedDevices
        nearbyDevices.removeAll { $0.id == id }

        if devicePreferences.orientation != orientation {
            devicePreferences.orientation = orientation
        }

        resetHeartbeatTracking()
        connectedAt = connectTime
        rxHz = 0

        setConnectionState(.connected(id))
        _ = sendMessage(.devicePreferences(devicePreferences), to: id)

        let targetAttempt = HotPathAttempt(deviceID: id, attemptID: attemptID)
        let flushTimestamp = now()
        let rateWindow = configuration.rxRateWindow
        var allEarlyControlMessages: [ProtocolMessage] = []
        var allEarlyDiagnostics: [ProtocolStreamEvent] = []
        var latestEarlyRxHz: Int?

        // Drain buffered early chunks before enabling direct hot-path delivery so TouchFrames never reorder.
        while true {
            let passResult = hotPathLock.withLock { state -> (completedFlush: Bool, batch: DecodedBatch) in
                guard state.connectingAttempt == targetAttempt else {
                    return (true, DecodedBatch())
                }
                var batch = DecodedBatch(touchFrameHandler: state.onTouchFrame)
                if let buffered = state.earlyBuffer, buffered.attempt == targetAttempt, !buffered.chunks.isEmpty {
                    state.earlyBuffer = nil
                    for chunk in buffered.chunks {
                        Self.decodeChunkLocked(
                            state: &state,
                            data: chunk,
                            timestamp: flushTimestamp,
                            rateWindow: rateWindow,
                            into: &batch
                        )
                    }
                    return (false, batch)
                } else {
                    state.earlyBuffer = nil
                    state.connectingAttempt = nil
                    state.activeAttempt = targetAttempt
                    return (true, batch)
                }
            }

            let passBatch = passResult.batch
            if let handler = passBatch.touchFrameHandler {
                for frame in passBatch.touchFrames {
                    handler(frame)
                }
            }
            allEarlyControlMessages.append(contentsOf: passBatch.controlMessages)
            allEarlyDiagnostics.append(contentsOf: passBatch.diagnosticEvents)
            if let hz = passBatch.updatedRxHz {
                latestEarlyRxHz = hz
            }

            if passResult.completedFlush {
                break
            }
        }

        if !allEarlyControlMessages.isEmpty
            || !allEarlyDiagnostics.isEmpty
            || latestEarlyRxHz != nil
        {
            applyDecodedMainActorUpdates(
                deviceID: id,
                attemptID: attemptID,
                controlMessages: allEarlyControlMessages,
                diagnosticEvents: allEarlyDiagnostics,
                updatedRxHz: latestEarlyRxHz,
                receivedAt: flushTimestamp
            )
        }
    }

    private func handleConnectionFailure(id: UUID, attemptID: UInt64, errorDescription: String?) {
        guard currentAttemptID == attemptID,
              connectionState == .connecting(id) || connectionState == .connected(id)
        else {
            return
        }
        currentAttemptID = nil
        lastErrorMessage = errorDescription
        if pendingTransportConnectID == id {
            pendingTransportConnectID = nil
        }
        if userInitiatedConnectID == id {
            userInitiatedConnectID = nil
        }

        resetHotPathState()
        resetHeartbeatTracking()
        rxHz = 0
        setConnectionState((isStarted && bluetoothState == .authorized) ? .scanning : .disconnected)
    }

    private func handleDidDisconnect(id: UUID, attemptID: UInt64, errorDescription: String?) {
        guard currentAttemptID == attemptID,
              connectionState == .connected(id) || connectionState == .connecting(id)
        else {
            return
        }
        currentAttemptID = nil
        if let errorDescription {
            lastErrorMessage = errorDescription
        }
        if pendingTransportConnectID == id {
            pendingTransportConnectID = nil
        }
        if userInitiatedConnectID == id {
            userInitiatedConnectID = nil
        }

        resetHotPathState()
        resetHeartbeatTracking()
        rxHz = 0
        setConnectionState((isStarted && bluetoothState == .authorized) ? .scanning : .disconnected)
    }

    // MARK: - Low-Latency L2CAP Decoding

    private nonisolated func handleL2CAPData(deviceID: UUID, attemptID: UInt64, data: Data) {
        let timestamp = now()
        let rateWindow = configuration.rxRateWindow
        let incomingAttempt = HotPathAttempt(deviceID: deviceID, attemptID: attemptID)

        let batch = hotPathLock.withLock { state -> DecodedBatch? in
            if state.activeAttempt == incomingAttempt {
                var result = DecodedBatch(touchFrameHandler: state.onTouchFrame)
                Self.decodeChunkLocked(
                    state: &state,
                    data: data,
                    timestamp: timestamp,
                    rateWindow: rateWindow,
                    into: &result
                )
                let hasPayload = !result.touchFrames.isEmpty
                    || !result.controlMessages.isEmpty
                    || !result.diagnosticEvents.isEmpty
                    || result.updatedRxHz != nil
                return hasPayload ? result : nil
            }

            if state.activeAttempt == nil, state.connectingAttempt == incomingAttempt, !data.isEmpty {
                var buffer = state.earlyBuffer?.attempt == incomingAttempt
                    ? state.earlyBuffer!
                    : EarlyBuffer(attempt: incomingAttempt)
                if buffer.totalBytes + data.count <= ProtocolConstants.defaultMaxBufferSize {
                    buffer.chunks.append(data)
                    buffer.totalBytes += data.count
                } else {
                    let remainingCapacity = ProtocolConstants.defaultMaxBufferSize - buffer.totalBytes
                    if remainingCapacity > 0 {
                        buffer.chunks.append(data.prefix(remainingCapacity))
                        buffer.totalBytes += remainingCapacity
                    }
                }
                state.earlyBuffer = buffer
            }
            return nil
        }

        guard let batch else { return }

        if let handler = batch.touchFrameHandler {
            for frame in batch.touchFrames {
                handler(frame)
            }
        }

        if !batch.controlMessages.isEmpty || !batch.diagnosticEvents.isEmpty || batch.updatedRxHz != nil {
            scheduleMainActor { [weak self] in
                self?.applyDecodedMainActorUpdates(
                    deviceID: deviceID,
                    attemptID: attemptID,
                    controlMessages: batch.controlMessages,
                    diagnosticEvents: batch.diagnosticEvents,
                    updatedRxHz: batch.updatedRxHz,
                    receivedAt: timestamp
                )
            }
        }
    }

    private nonisolated static func decodeChunkLocked(
        state: inout HotPathState,
        data: Data,
        timestamp: Date,
        rateWindow: TimeInterval,
        into batch: inout DecodedBatch
    ) {
        let events = state.decoder.appendCapturingEvents(data)
        guard !events.isEmpty else {
            return
        }

        var touchCount = 0
        for event in events {
            switch event {
            case .message(let message):
                if case .touchFrame(let frame) = message {
                    batch.touchFrames.append(frame)
                    touchCount += 1
                } else {
                    batch.controlMessages.append(message)
                }
            case .skippedUnknownMessageType,
                 .discardedBytes,
                 .invalidFrameLength,
                 .malformedPayload,
                 .bufferOverflow:
                batch.diagnosticEvents.append(event)
            }
        }

        if touchCount > 0 {
            if let windowStart = state.rxWindowStart {
                state.rxFrameCountInWindow += touchCount
                let elapsed = timestamp.timeIntervalSince(windowStart)
                if elapsed >= rateWindow, elapsed > 0 {
                    let computedHz = Int((Double(state.rxFrameCountInWindow) / elapsed).rounded())
                    state.rxFrameCountInWindow = 0
                    state.rxWindowStart = timestamp
                    if state.latestRxHz != computedHz {
                        state.latestRxHz = computedHz
                        batch.updatedRxHz = computedHz
                    }
                }
            } else {
                state.rxWindowStart = timestamp
                state.rxFrameCountInWindow = touchCount
            }
        }
    }

    private func applyDecodedMainActorUpdates(
        deviceID: UUID,
        attemptID: UInt64,
        controlMessages: [ProtocolMessage],
        diagnosticEvents: [ProtocolStreamEvent],
        updatedRxHz: Int?,
        receivedAt: Date
    ) {
        guard connectionState == .connected(deviceID), currentAttemptID == attemptID else {
            return
        }

        if let updatedRxHz, rxHz != updatedRxHz {
            rxHz = updatedRxHz
        }

        for event in diagnosticEvents {
            onStreamEvent?(event)
        }

        for message in controlMessages {
            switch message {
            case .handshake(let handshake):
                lastHandshake = handshake
                onHandshake?(deviceID, handshake)

            case .orientationFlipRequest(let orientation):
                pairedDeviceStore.updateOrientation(orientation, for: deviceID)
                pairedDevices = pairedDeviceStore.pairedDevices
                if devicePreferences.orientation != orientation {
                    devicePreferences.orientation = orientation
                }
                onOrientationFlip?(deviceID, orientation)

            case .pong(let token):
                if let sentAt = pendingPings[token] {
                    lastRTTMilliseconds = max(0.0, receivedAt.timeIntervalSince(sentAt) * 1000.0)
                }
                pendingPings.removeAll()
                missedHeartbeatCount = 0

            case .ping(let token):
                _ = sendMessage(.pong(token), to: deviceID)

            case .touchFrame, .devicePreferences, .hapticPulse:
                break
            }
        }
    }

    // MARK: - Helpers

    private func attemptAutoReconnectIfEligible() {
        guard isStarted,
              bluetoothState == .authorized,
              !isAutoReconnectSuppressed,
              connectionState == .disconnected || connectionState == .scanning,
              let targetID = pairedDeviceStore.lastConnectedDeviceID,
              pairedDeviceStore.isPaired(targetID)
        else {
            return
        }

        let attemptID = allocateAttemptID()
        currentAttemptID = attemptID
        beginConnectingHotPath(deviceID: targetID, attemptID: attemptID)
        pendingTransportConnectID = targetID
        setConnectionState(.connecting(targetID))
        transport.connect(to: targetID, attemptID: attemptID)
    }

    private func allocateAttemptID() -> UInt64 {
        nextAttemptID &+= 1
        if nextAttemptID == 0 {
            nextAttemptID = 1
        }
        return nextAttemptID
    }

    private func sendMessage(_ message: ProtocolMessage, to deviceID: UUID) -> Bool {
        guard let encoded = try? ProtocolCodec.encode(message) else {
            return false
        }
        return transport.send(encoded, to: deviceID)
    }

    private func setConnectionState(_ newState: ConnectionState) {
        guard connectionState != newState else { return }
        connectionState = newState
        syncTransportScanning()
        onConnectionStateChange?(newState)
    }

    private func syncTransportScanning(forceRestart: Bool = false) {
        let shouldScan = isStarted
            && bluetoothState == .authorized
            && (!connectionState.isConnected || isDiscoveryScanningEnabled)

        if shouldScan {
            if !isTransportScanning || forceRestart {
                isTransportScanning = true
                transport.startScanning()
            }
            if !isScanningActive {
                isScanningActive = true
            }
        } else {
            if isTransportScanning {
                isTransportScanning = false
                transport.stopScanning()
            }
            if isScanningActive {
                isScanningActive = false
            }
            if !nearbyDevices.isEmpty {
                nearbyDevices.removeAll()
            }
        }
    }

    private func sortNearbyDevices() {
        nearbyDevices.sort { lhs, rhs in
            if lhs.rssi != rhs.rssi {
                return lhs.rssi > rhs.rssi
            }
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private nonisolated func refreshRxHzWindow(at timestamp: Date) -> Int? {
        let rateWindow = configuration.rxRateWindow
        return hotPathLock.withLock { state in
            guard state.activeAttempt != nil else {
                if state.latestRxHz != 0 {
                    state.latestRxHz = 0
                    return 0
                }
                return nil
            }
            guard let windowStart = state.rxWindowStart else {
                return nil
            }
            let elapsed = timestamp.timeIntervalSince(windowStart)
            guard elapsed >= rateWindow, elapsed > 0 else {
                return nil
            }
            let count = state.rxFrameCountInWindow
            let computedHz = count == 0 ? 0 : Int((Double(count) / elapsed).rounded())
            state.rxFrameCountInWindow = 0
            state.rxWindowStart = count == 0 ? nil : timestamp
            if state.latestRxHz != computedHz {
                state.latestRxHz = computedHz
                return computedHz
            }
            return nil
        }
    }

    private nonisolated func beginConnectingHotPath(deviceID: UUID, attemptID: UInt64) {
        let target = HotPathAttempt(deviceID: deviceID, attemptID: attemptID)
        hotPathLock.withLock { state in
            state.activeAttempt = nil
            state.connectingAttempt = target
            state.earlyBuffer = nil
            state.decoder.reset(keepingCapacity: true)
            state.rxFrameCountInWindow = 0
            state.rxWindowStart = nil
            state.latestRxHz = 0
        }
    }

    private nonisolated func resetHotPathState() {
        hotPathLock.withLock { state in
            state.activeAttempt = nil
            state.connectingAttempt = nil
            state.earlyBuffer = nil
            state.decoder.reset(keepingCapacity: true)
            state.rxFrameCountInWindow = 0
            state.rxWindowStart = nil
            state.latestRxHz = 0
        }
    }

    private func resetHeartbeatTracking() {
        connectedAt = nil
        lastPingSentAt = nil
        pendingPings.removeAll()
        missedHeartbeatCount = 0
        lastRTTMilliseconds = nil
        lastHandshake = nil
    }

    private func startMaintenanceTaskIfNeeded() {
        cancelMaintenanceTask()
        guard configuration.maintenanceInterval > 0 else {
            return
        }
        let interval = Duration.seconds(configuration.maintenanceInterval)
        let task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    break
                }
                guard !Task.isCancelled, let self else {
                    break
                }
                self.performMaintenanceTick()
            }
        }
        maintenanceTaskLock.withLock { $0 = task }
    }

    private nonisolated func cancelMaintenanceTask() {
        let task = maintenanceTaskLock.withLock { current -> Task<Void, Never>? in
            let existing = current
            current = nil
            return existing
        }
        task?.cancel()
    }

    private func installWakeObserverIfNeeded() {
        guard configuration.observeSystemWakeNotifications else {
            return
        }
        let alreadyInstalled = wakeObserverLock.withLock { $0.token != nil }
        guard !alreadyInstalled else {
            return
        }

        let token = wakeNotificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.scheduleMainActor { [weak self] in
                self?.handleSystemWake()
            }
        }
        let newBox = WakeObserverBox(center: wakeNotificationCenter, token: token)
        wakeObserverLock.withLock { box in
            box = newBox
        }
    }

    private nonisolated func removeWakeObserver() {
        let box = wakeObserverLock.withLock { state -> WakeObserverBox in
            let existing = state
            state.token = nil
            state.center = nil
            return existing
        }
        if let token = box.token {
            box.center?.removeObserver(token)
        }
    }
}
