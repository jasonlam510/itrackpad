// Copyright (c) 2026 iTrackpad contributors. MIT License.

import CoreBluetooth
import Foundation
import os
import iTrackpadProtocol

/// Lifecycle and discovery events emitted by a ``BLETransportProtocol`` implementation.
public enum BLETransportEvent: Sendable, Equatable {
    case bluetoothStateChanged(BluetoothAuthorizationState)
    case discovered(id: UUID, name: String, rssi: Int)
    case didConnect(id: UUID, attemptID: UInt64, name: String)
    case didFailToConnect(id: UUID, attemptID: UInt64, errorDescription: String?)
    case didOpenL2CAPChannel(id: UUID, attemptID: UInt64, name: String, psm: UInt16)
    case didFailToOpenL2CAPChannel(id: UUID, attemptID: UInt64, errorDescription: String?)
    case didDisconnect(id: UUID, attemptID: UInt64, errorDescription: String?)
}

/// Mockable BLE central + L2CAP stream transport contract consumed by ``BluetoothConnectionCoordinator``.
public protocol BLETransportProtocol: AnyObject, Sendable {
    var bluetoothState: BluetoothAuthorizationState { get }

    func setEventHandler(_ handler: (@Sendable (BLETransportEvent) -> Void)?)
    func setL2CAPDataHandler(_ handler: (@Sendable (UUID, UInt64, Data) -> Void)?)

    func startScanning()
    func stopScanning()
    func connect(to id: UUID, attemptID: UInt64)
    func disconnect(from id: UUID)

    @discardableResult
    func send(_ data: Data, to id: UUID) -> Bool
}

/// Pure, deterministic state machine governing `CBCentralManager` radio transitions and connection attempt IDs.
internal struct CentralTransportStateMachine: Sendable {
    enum ConnectionPhase: Sendable, Equatable {
        case connecting
        case discoveringServices
        case discoveringCharacteristics
        case readingPSM
        case openingL2CAP
        case streaming
    }

    struct PendingConnectRequest: Sendable, Equatable {
        var id: UUID
        var attemptID: UInt64
    }

    struct ActiveConnection: Sendable, Equatable {
        var id: UUID
        var attemptID: UInt64
        var phase: ConnectionPhase

        var asPendingRequest: PendingConnectRequest {
            PendingConnectRequest(id: id, attemptID: attemptID)
        }
    }

    struct DisconnectResolution: Sendable, Equatable {
        var attemptID: UInt64
        var nextPendingConnect: PendingConnectRequest?
    }

    enum ConnectRequestDecision: Sendable, Equatable {
        case initiateNow
        case deferred
        case failImmediately(String)
    }

    enum CentralStateTransitionAction: Sendable, Equatable {
        case poweredOn(shouldScan: Bool, pendingConnect: PendingConnectRequest?)
        case transientUnknown
        case resetting(disconnectedActive: PendingConnectRequest?)
        case terminalUnavailable(disconnectedActive: PendingConnectRequest?)
    }

    var wantsScan = false
    var pendingConnect: PendingConnectRequest?
    var activeConnection: ActiveConnection?
    var cancellingAttemptIDsByDevice: [UUID: [UInt64]] = [:]

    func hasPendingCancellation(for id: UUID) -> Bool {
        !(cancellingAttemptIDsByDevice[id]?.isEmpty ?? true)
    }

    mutating func requestConnect(
        id: UUID,
        attemptID: UInt64,
        centralState: CBManagerState
    ) -> ConnectRequestDecision {
        switch centralState {
        case .poweredOn:
            if hasPendingCancellation(for: id) {
                pendingConnect = PendingConnectRequest(id: id, attemptID: attemptID)
                return .deferred
            }
            return .initiateNow
        case .unknown, .resetting:
            pendingConnect = PendingConnectRequest(id: id, attemptID: attemptID)
            return .deferred
        case .poweredOff, .unauthorized, .unsupported:
            pendingConnect = nil
            return .failImmediately("Bluetooth is not powered on")
        @unknown default:
            pendingConnect = nil
            return .failImmediately("Bluetooth is not available")
        }
    }

    mutating func handleStateUpdate(centralState: CBManagerState) -> CentralStateTransitionAction {
        switch centralState {
        case .poweredOn:
            let dispatchablePending = pendingConnect.flatMap { pending in
                hasPendingCancellation(for: pending.id) ? nil : pending
            }
            return .poweredOn(shouldScan: wantsScan, pendingConnect: dispatchablePending)
        case .unknown:
            return .transientUnknown
        case .resetting:
            cancellingAttemptIDsByDevice.removeAll()
            let previousActive = activeConnection?.asPendingRequest
            activeConnection = nil
            return .resetting(disconnectedActive: previousActive)
        case .poweredOff, .unauthorized, .unsupported:
            pendingConnect = nil
            cancellingAttemptIDsByDevice.removeAll()
            let previousActive = activeConnection?.asPendingRequest
            activeConnection = nil
            return .terminalUnavailable(disconnectedActive: previousActive)
        @unknown default:
            pendingConnect = nil
            cancellingAttemptIDsByDevice.removeAll()
            let previousActive = activeConnection?.asPendingRequest
            activeConnection = nil
            return .terminalUnavailable(disconnectedActive: previousActive)
        }
    }

    mutating func beginAttempt(
        id: UUID,
        attemptID: UInt64,
        replacedExpectsDisconnect: Bool = true
    ) -> PendingConnectRequest? {
        pendingConnect = nil
        var replaced: PendingConnectRequest?
        if let existing = activeConnection, existing.id != id {
            if replacedExpectsDisconnect {
                cancellingAttemptIDsByDevice[existing.id, default: []].append(existing.attemptID)
            }
            replaced = existing.asPendingRequest
        }
        activeConnection = ActiveConnection(id: id, attemptID: attemptID, phase: .connecting)
        return replaced
    }

    mutating func deferUntilDiscovered(id: UUID, attemptID: UInt64) {
        pendingConnect = PendingConnectRequest(id: id, attemptID: attemptID)
    }

    mutating func recordCancel(
        for id: UUID,
        expectsDisconnectCallback: Bool = true
    ) -> PendingConnectRequest? {
        if pendingConnect?.id == id {
            pendingConnect = nil
        }
        guard let active = activeConnection, active.id == id else {
            return nil
        }
        activeConnection = nil
        if expectsDisconnectCallback {
            cancellingAttemptIDsByDevice[id, default: []].append(active.attemptID)
        }
        return active.asPendingRequest
    }

    mutating func resolveDidConnect(for id: UUID) -> UInt64? {
        guard var active = activeConnection,
              active.id == id,
              active.phase == .connecting,
              !hasPendingCancellation(for: id)
        else {
            return nil
        }
        active.phase = .discoveringServices
        activeConnection = active
        return active.attemptID
    }

    mutating func advancePhase(
        for id: UUID,
        from expectedPhase: ConnectionPhase,
        to nextPhase: ConnectionPhase
    ) -> Bool {
        guard var active = activeConnection,
              active.id == id,
              active.phase == expectedPhase
        else {
            return false
        }
        active.phase = nextPhase
        activeConnection = active
        return true
    }

    mutating func resolveDidOpenL2CAP(for id: UUID) -> UInt64? {
        guard var active = activeConnection,
              active.id == id,
              active.phase == .openingL2CAP
        else {
            return nil
        }
        active.phase = .streaming
        activeConnection = active
        return active.attemptID
    }

    mutating func resolveFailToOpenL2CAP(
        for id: UUID,
        expectedPhase: ConnectionPhase,
        expectsDisconnectCallback: Bool = true
    ) -> UInt64? {
        guard let active = activeConnection,
              active.id == id,
              active.phase == expectedPhase
        else {
            return nil
        }
        activeConnection = nil
        if expectsDisconnectCallback {
            cancellingAttemptIDsByDevice[id, default: []].append(active.attemptID)
        }
        return active.attemptID
    }

    mutating func resolveDidFailToConnect(for id: UUID) -> DisconnectResolution? {
        if let cancelledAttemptID = popPendingCancellation(for: id) {
            return DisconnectResolution(
                attemptID: cancelledAttemptID,
                nextPendingConnect: dequeueDispatchablePendingConnect(for: id)
            )
        }
        guard let active = activeConnection,
              active.id == id,
              active.phase == .connecting
        else {
            return nil
        }
        activeConnection = nil
        return DisconnectResolution(
            attemptID: active.attemptID,
            nextPendingConnect: dequeueDispatchablePendingConnect(for: id)
        )
    }

    mutating func resolveDidDisconnect(for id: UUID) -> DisconnectResolution? {
        if let cancelledAttemptID = popPendingCancellation(for: id) {
            return DisconnectResolution(
                attemptID: cancelledAttemptID,
                nextPendingConnect: dequeueDispatchablePendingConnect(for: id)
            )
        }
        guard let active = activeConnection, active.id == id else {
            return nil
        }
        activeConnection = nil
        return DisconnectResolution(
            attemptID: active.attemptID,
            nextPendingConnect: dequeueDispatchablePendingConnect(for: id)
        )
    }

    private mutating func popPendingCancellation(for id: UUID) -> UInt64? {
        guard var cancelled = cancellingAttemptIDsByDevice[id], !cancelled.isEmpty else {
            return nil
        }
        let oldest = cancelled.removeFirst()
        if cancelled.isEmpty {
            cancellingAttemptIDsByDevice.removeValue(forKey: id)
        } else {
            cancellingAttemptIDsByDevice[id] = cancelled
        }
        return oldest
    }

    private mutating func dequeueDispatchablePendingConnect(for id: UUID) -> PendingConnectRequest? {
        guard activeConnection == nil,
              !hasPendingCancellation(for: id),
              let pending = pendingConnect,
              pending.id == id
        else {
            return nil
        }
        pendingConnect = nil
        return pending
    }
}

private struct RunLoopSignal: @unchecked Sendable {
    let runLoop: CFRunLoop
    let source: CFRunLoopSource

    func wake() {
        CFRunLoopSourceSignal(source)
        CFRunLoopWakeUp(runLoop)
    }
}

/// Dedicated-thread `CFRunLoop` session driving a single `CBL2CAPChannel` input/output stream pair.
private final class L2CAPStreamSession: NSObject, StreamDelegate, @unchecked Sendable {
    private struct State: Sendable {
        var signal: RunLoopSignal?
        var pendingWrites = Data()
        var pendingWriteOffset = 0
        var isClosed = false
        var didNotifyClose = false
    }

    private static let maxOutgoingBufferBytes = 65_536
    private static let readBufferCapacity = 4096
    private static let writeChunkCapacity = 4096

    let deviceID: UUID
    let attemptID: UInt64
    private let channel: CBL2CAPChannel
    private let inputStream: InputStream
    private let outputStream: OutputStream
    private let onData: @Sendable (UUID, UInt64, Data) -> Void
    private let onClosed: @Sendable (UUID, UInt64, String?) -> Void

    private let stateLock = OSAllocatedUnfairLock<State>(initialState: State())
    private var readBuffer = [UInt8](repeating: 0, count: L2CAPStreamSession.readBufferCapacity)
    private var streamThread: Thread?
    private var activeRunLoop: CFRunLoop?
    private var wakeSource: CFRunLoopSource?

    init(
        deviceID: UUID,
        attemptID: UInt64,
        channel: CBL2CAPChannel,
        onData: @escaping @Sendable (UUID, UInt64, Data) -> Void,
        onClosed: @escaping @Sendable (UUID, UInt64, String?) -> Void
    ) {
        self.deviceID = deviceID
        self.attemptID = attemptID
        self.channel = channel
        self.inputStream = channel.inputStream
        self.outputStream = channel.outputStream
        self.onData = onData
        self.onClosed = onClosed
        super.init()
    }

    func start() {
        let shouldStart = stateLock.withLock { !$0.isClosed }
        guard shouldStart else { return }

        let thread = Thread { [weak self] in
            self?.runStreamLoop()
        }
        thread.name = "com.itrackpad.desktop.l2cap.\(deviceID.uuidString)"
        thread.qualityOfService = .userInteractive
        streamThread = thread
        thread.start()
    }

    @discardableResult
    func enqueueWrite(_ data: Data) -> Bool {
        guard !data.isEmpty else { return true }

        enum EnqueueResult: Sendable {
            case rejected
            case queued(RunLoopSignal?)
        }

        let result = stateLock.withLock { state -> EnqueueResult in
            guard !state.isClosed else { return .rejected }
            let unreadCount = state.pendingWrites.count - state.pendingWriteOffset
            guard unreadCount + data.count <= Self.maxOutgoingBufferBytes else {
                return .rejected
            }
            state.pendingWrites.append(data)
            return .queued(state.signal)
        }

        switch result {
        case .rejected:
            return false
        case .queued(let signal):
            signal?.wake()
            return true
        }
    }

    func close() {
        let signal = stateLock.withLock { state -> RunLoopSignal? in
            state.isClosed = true
            state.didNotifyClose = true
            return state.signal
        }
        signal?.wake()
    }

    private func runStreamLoop() {
        guard let cfRunLoop = CFRunLoopGetCurrent() else {
            teardownOnThread(errorDescription: "Failed to acquire L2CAP thread CFRunLoop")
            return
        }
        let runLoop = RunLoop.current

        var context = CFRunLoopSourceContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil,
            equal: nil,
            hash: nil,
            schedule: nil,
            cancel: nil,
            perform: { info in
                guard let info else { return }
                let session = Unmanaged<L2CAPStreamSession>.fromOpaque(info).takeUnretainedValue()
                session.handleWakeSignal()
            }
        )

        guard let source = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context) else {
            teardownOnThread(errorDescription: "Failed to allocate L2CAP stream wake source")
            return
        }

        activeRunLoop = cfRunLoop
        wakeSource = source
        CFRunLoopAddSource(cfRunLoop, source, .commonModes)

        inputStream.delegate = self
        outputStream.delegate = self
        inputStream.schedule(in: runLoop, forMode: .common)
        outputStream.schedule(in: runLoop, forMode: .common)
        inputStream.open()
        outputStream.open()

        let runLoopSignal = RunLoopSignal(runLoop: cfRunLoop, source: source)
        let alreadyClosed = stateLock.withLock { state -> Bool in
            if state.isClosed {
                return true
            }
            state.signal = runLoopSignal
            return false
        }

        if alreadyClosed {
            teardownOnThread(errorDescription: nil)
            return
        }

        drainPendingWrites()
        CFRunLoopRun()

        // Ensure streams and source are torn down even if CFRunLoopRun exits externally.
        teardownOnThread(errorDescription: nil)
    }

    private func handleWakeSignal() {
        let isClosed = stateLock.withLock { $0.isClosed }
        if isClosed {
            teardownOnThread(errorDescription: nil)
        } else {
            drainPendingWrites()
        }
    }

    private func drainPendingWrites() {
        while outputStream.hasSpaceAvailable {
            let chunk: [UInt8]? = stateLock.withLock { state in
                guard !state.isClosed else { return nil }
                if state.pendingWriteOffset > 0 && state.pendingWriteOffset >= state.pendingWrites.count {
                    state.pendingWrites.removeAll(keepingCapacity: true)
                    state.pendingWriteOffset = 0
                    return nil
                }
                if state.pendingWriteOffset >= Self.writeChunkCapacity {
                    state.pendingWrites.removeFirst(state.pendingWriteOffset)
                    state.pendingWriteOffset = 0
                }
                let remaining = state.pendingWrites.count - state.pendingWriteOffset
                guard remaining > 0 else { return nil }
                let count = min(remaining, Self.writeChunkCapacity)
                let start = state.pendingWrites.startIndex + state.pendingWriteOffset
                return Array(state.pendingWrites[start..<(start + count)])
            }

            guard let chunk, !chunk.isEmpty else {
                return
            }

            let written = chunk.withUnsafeBytes { rawBuffer -> Int in
                guard let baseAddress = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return outputStream.write(baseAddress, maxLength: chunk.count)
            }

            if written > 0 {
                stateLock.withLock { state in
                    state.pendingWriteOffset += written
                    if state.pendingWriteOffset >= state.pendingWrites.count {
                        state.pendingWrites.removeAll(keepingCapacity: true)
                        state.pendingWriteOffset = 0
                    }
                }
                if written < chunk.count {
                    return
                }
            } else if written == 0 {
                return
            } else {
                let message = outputStream.streamError?.localizedDescription ?? "L2CAP output stream write failed"
                teardownOnThread(errorDescription: message)
                return
            }
        }
    }

    private func teardownOnThread(errorDescription: String?) {
        let shouldNotify = stateLock.withLock { state -> Bool in
            state.isClosed = true
            state.signal = nil
            state.pendingWrites.removeAll(keepingCapacity: false)
            state.pendingWriteOffset = 0
            if state.didNotifyClose {
                return false
            }
            state.didNotifyClose = true
            return true
        }

        let runLoop = RunLoop.current
        inputStream.delegate = nil
        outputStream.delegate = nil
        inputStream.close()
        outputStream.close()
        inputStream.remove(from: runLoop, forMode: .common)
        outputStream.remove(from: runLoop, forMode: .common)

        if let cfRunLoop = activeRunLoop, let source = wakeSource {
            CFRunLoopRemoveSource(cfRunLoop, source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            CFRunLoopStop(cfRunLoop)
        }
        activeRunLoop = nil
        wakeSource = nil
        _ = channel

        if shouldNotify {
            onClosed(deviceID, attemptID, errorDescription)
        }
    }

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        switch eventCode {
        case .openCompleted:
            if aStream === outputStream {
                drainPendingWrites()
            }
        case .hasBytesAvailable:
            guard aStream === inputStream else { return }
            guard stateLock.withLock({ !$0.isClosed }) else { return }
            let bytesRead = inputStream.read(&readBuffer, maxLength: readBuffer.count)
            if bytesRead > 0 {
                guard stateLock.withLock({ !$0.isClosed }) else { return }
                onData(deviceID, attemptID, Data(readBuffer[0..<bytesRead]))
            } else if bytesRead < 0 {
                let message = inputStream.streamError?.localizedDescription ?? "L2CAP input stream read failed"
                teardownOnThread(errorDescription: message)
            }
        case .hasSpaceAvailable:
            if aStream === outputStream {
                drainPendingWrites()
            }
        case .endEncountered:
            teardownOnThread(errorDescription: nil)
        case .errorOccurred:
            let message = aStream.streamError?.localizedDescription ?? "L2CAP stream error"
            teardownOnThread(errorDescription: message)
        default:
            break
        }
    }
}

/// Live `CoreBluetooth` central + `CBL2CAPChannel` adapter implementing ``BLETransportProtocol``.
public final class CoreBluetoothTransport: NSObject, BLETransportProtocol, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    /// Custom 128-bit GATT service UUID advertised by **iTrackpad**.
    public static var serviceUUID: CBUUID {
        CBUUID(string: ProtocolConstants.serviceUUIDString)
    }

    /// Read-only GATT characteristic UUID publishing the encrypted L2CAP PSM (`UInt16` LE).
    public static var psmCharacteristicUUID: CBUUID {
        CBUUID(string: ProtocolConstants.psmCharacteristicUUIDString)
    }

    private struct SharedState: Sendable {
        var bluetoothState: BluetoothAuthorizationState
        var eventHandler: (@Sendable (BLETransportEvent) -> Void)?
        var dataHandler: (@Sendable (UUID, UInt64, Data) -> Void)?
        var activeSession: L2CAPStreamSession?
    }

    private let centralQueue = DispatchQueue(
        label: "com.itrackpad.desktop.bluetooth.central",
        qos: .userInteractive
    )
    private let sharedLock: OSAllocatedUnfairLock<SharedState>

    // Accessed exclusively on `centralQueue`.
    private var centralManager: CBCentralManager?
    private var stateMachine = CentralTransportStateMachine()
    private var activePeripheral: CBPeripheral?
    private var peripheralsByID: [UUID: CBPeripheral] = [:]
    private var advertisedNamesByID: [UUID: String] = [:]
    private var streamDisconnectErrorsByID: [UUID: String] = [:]

    /// Initializes the live `CoreBluetooth` transport lazily deferring `CBCentralManager` instantiation until use.
    public override init() {
        let initialAuth = SystemPermissionsMonitor.currentSystemBluetoothAuthorization()
        self.sharedLock = OSAllocatedUnfairLock(
            initialState: SharedState(bluetoothState: initialAuth)
        )
        super.init()
    }

    deinit {
        let session = sharedLock.withLock { state -> L2CAPStreamSession? in
            let existing = state.activeSession
            state.activeSession = nil
            state.eventHandler = nil
            state.dataHandler = nil
            return existing
        }
        session?.close()
    }

    /// Latest known Bluetooth authorization and radio power state.
    public var bluetoothState: BluetoothAuthorizationState {
        sharedLock.withLock { $0.bluetoothState }
    }

    /// Registers the callback invoked for discovery, connection, L2CAP open, and disconnect events.
    public func setEventHandler(_ handler: (@Sendable (BLETransportEvent) -> Void)?) {
        sharedLock.withLock { $0.eventHandler = handler }
    }

    /// Registers the low-latency callback invoked directly on the L2CAP stream thread when bytes arrive.
    public func setL2CAPDataHandler(_ handler: (@Sendable (UUID, UInt64, Data) -> Void)?) {
        sharedLock.withLock { $0.dataHandler = handler }
    }

    /// Starts scanning for **iTrackpad** peripherals advertising ``serviceUUID``.
    public func startScanning() {
        centralQueue.async { [weak self] in
            guard let self else { return }
            self.stateMachine.wantsScan = true
            let central = self.ensureCentralManager()
            if central.state == .poweredOn {
                central.scanForPeripherals(
                    withServices: [Self.serviceUUID],
                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
                )
            }
        }
    }

    /// Stops scanning for nearby peripherals.
    public func stopScanning() {
        centralQueue.async { [weak self] in
            guard let self else { return }
            self.stateMachine.wantsScan = false
            self.centralManager?.stopScan()
        }
    }

    /// Initiates a BLE connection and GATT PSM -> encrypted `CBL2CAPChannel` open for `id`.
    public func connect(to id: UUID, attemptID: UInt64) {
        centralQueue.async { [weak self] in
            guard let self else { return }
            self.streamDisconnectErrorsByID.removeValue(forKey: id)
            let central = self.ensureCentralManager()
            switch self.stateMachine.requestConnect(id: id, attemptID: attemptID, centralState: central.state) {
            case .initiateNow:
                self.initiateConnection(to: id, attemptID: attemptID, using: central)
            case .deferred:
                break
            case .failImmediately(let message):
                self.emitEvent(.didFailToConnect(id: id, attemptID: attemptID, errorDescription: message))
            }
        }
    }

    /// Closes any active L2CAP stream and cancels the BLE connection to `id`.
    public func disconnect(from id: UUID) {
        let sessionToClose = sharedLock.withLock { state -> L2CAPStreamSession? in
            guard state.activeSession?.deviceID == id else { return nil }
            let existing = state.activeSession
            state.activeSession = nil
            return existing
        }
        sessionToClose?.close()

        centralQueue.async { [weak self] in
            guard let self else { return }
            let peripheral = (self.activePeripheral?.identifier == id ? self.activePeripheral : self.peripheralsByID[id])
            let expectsDisconnect = (peripheral != nil && peripheral?.state != .disconnected)
            _ = self.stateMachine.recordCancel(for: id, expectsDisconnectCallback: expectsDisconnect)
            if self.activePeripheral?.identifier == id {
                self.activePeripheral = nil
            }
            if let peripheral, expectsDisconnect {
                self.centralManager?.cancelPeripheralConnection(peripheral)
            }
        }
    }

    /// Enqueues `data` for non-blocking transmission over the open L2CAP channel to `id`.
    @discardableResult
    public func send(_ data: Data, to id: UUID) -> Bool {
        let session = sharedLock.withLock { state -> L2CAPStreamSession? in
            guard let active = state.activeSession, active.deviceID == id else { return nil }
            return active
        }
        return session?.enqueueWrite(data) ?? false
    }

    // MARK: - Central Queue Helpers

    private func ensureCentralManager() -> CBCentralManager {
        if let centralManager {
            return centralManager
        }
        let manager = CBCentralManager(
            delegate: self,
            queue: centralQueue,
            options: [CBCentralManagerOptionShowPowerAlertKey: false]
        )
        centralManager = manager
        return manager
    }

    private func initiateConnection(to id: UUID, attemptID: UInt64, using central: CBCentralManager) {
        if let current = activePeripheral, current.identifier != id {
            closeActiveSession(for: current.identifier)
            let expectsDisconnect = current.state != .disconnected
            _ = stateMachine.recordCancel(for: current.identifier, expectsDisconnectCallback: expectsDisconnect)
            if expectsDisconnect {
                central.cancelPeripheralConnection(current)
            }
            activePeripheral = nil
        }

        let targetPeripheral: CBPeripheral?
        if let cached = peripheralsByID[id] {
            targetPeripheral = cached
        } else if let retrieved = central.retrievePeripherals(withIdentifiers: [id]).first {
            peripheralsByID[id] = retrieved
            targetPeripheral = retrieved
        } else {
            targetPeripheral = nil
        }

        guard let peripheral = targetPeripheral else {
            stateMachine.deferUntilDiscovered(id: id, attemptID: attemptID)
            if stateMachine.wantsScan {
                central.scanForPeripherals(
                    withServices: [Self.serviceUUID],
                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
                )
            }
            return
        }

        _ = stateMachine.beginAttempt(id: id, attemptID: attemptID, replacedExpectsDisconnect: false)
        activePeripheral = peripheral
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
    }

    private func closeActiveSession(for id: UUID) {
        let session = sharedLock.withLock { state -> L2CAPStreamSession? in
            guard state.activeSession?.deviceID == id else { return nil }
            let existing = state.activeSession
            state.activeSession = nil
            return existing
        }
        session?.close()
    }

    private func closeAllActiveSessions() {
        let lingering = sharedLock.withLock { state -> L2CAPStreamSession? in
            let existing = state.activeSession
            state.activeSession = nil
            return existing
        }
        lingering?.close()
    }

    private func emitEvent(_ event: BLETransportEvent) {
        let handler = sharedLock.withLock { $0.eventHandler }
        handler?(event)
    }

    private func resolvedName(for peripheral: CBPeripheral, advertisementData: [String: Any]? = nil) -> String {
        if let peripheralName = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines),
           !peripheralName.isEmpty
        {
            advertisedNamesByID[peripheral.identifier] = peripheralName
            return peripheralName
        }
        if let localName = (advertisementData?[CBAdvertisementDataLocalNameKey] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !localName.isEmpty
        {
            advertisedNamesByID[peripheral.identifier] = localName
            return localName
        }
        if let cachedName = advertisedNamesByID[peripheral.identifier], !cachedName.isEmpty {
            return cachedName
        }
        return "iPhone"
    }

    private func failL2CAPOpen(
        for peripheral: CBPeripheral,
        expectedPhase: CentralTransportStateMachine.ConnectionPhase,
        errorDescription: String
    ) {
        let id = peripheral.identifier
        let expectsDisconnect = peripheral.state != .disconnected
        guard let attemptID = stateMachine.resolveFailToOpenL2CAP(
            for: id,
            expectedPhase: expectedPhase,
            expectsDisconnectCallback: expectsDisconnect
        ) else {
            return
        }
        closeActiveSession(for: id)
        if activePeripheral?.identifier == id {
            activePeripheral = nil
        }
        if expectsDisconnect {
            centralManager?.cancelPeripheralConnection(peripheral)
        }
        emitEvent(.didFailToOpenL2CAPChannel(id: id, attemptID: attemptID, errorDescription: errorDescription))
    }

    // MARK: - CBCentralManagerDelegate

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let mappedState = BluetoothAuthorizationState.from(
            centralState: central.state,
            authorization: CBCentralManager.authorization
        )
        sharedLock.withLock { $0.bluetoothState = mappedState }
        emitEvent(.bluetoothStateChanged(mappedState))

        switch stateMachine.handleStateUpdate(centralState: central.state) {
        case .poweredOn(let shouldScan, let pendingConnect):
            if shouldScan {
                central.scanForPeripherals(
                    withServices: [Self.serviceUUID],
                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
                )
            }
            if let pendingConnect {
                initiateConnection(to: pendingConnect.id, attemptID: pendingConnect.attemptID, using: central)
            }

        case .transientUnknown:
            break

        case .resetting(let disconnectedActive):
            peripheralsByID.removeAll()
            activePeripheral = nil
            closeAllActiveSessions()
            if let disconnectedActive {
                streamDisconnectErrorsByID.removeValue(forKey: disconnectedActive.id)
                emitEvent(
                    .didDisconnect(
                        id: disconnectedActive.id,
                        attemptID: disconnectedActive.attemptID,
                        errorDescription: "Bluetooth is resetting"
                    )
                )
            }

        case .terminalUnavailable(let disconnectedActive):
            activePeripheral = nil
            closeAllActiveSessions()
            if let disconnectedActive {
                streamDisconnectErrorsByID.removeValue(forKey: disconnectedActive.id)
                emitEvent(
                    .didDisconnect(
                        id: disconnectedActive.id,
                        attemptID: disconnectedActive.attemptID,
                        errorDescription: nil
                    )
                )
            }
        }
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let id = peripheral.identifier
        peripheralsByID[id] = peripheral
        let name = resolvedName(for: peripheral, advertisementData: advertisementData)
        emitEvent(.discovered(id: id, name: name, rssi: RSSI.intValue))

        if let pending = stateMachine.pendingConnect,
           pending.id == id,
           !stateMachine.hasPendingCancellation(for: id),
           central.state == .poweredOn
        {
            initiateConnection(to: pending.id, attemptID: pending.attemptID, using: central)
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let id = peripheral.identifier
        guard let attemptID = stateMachine.resolveDidConnect(for: id) else {
            if stateMachine.activeConnection?.id != id && !stateMachine.hasPendingCancellation(for: id) {
                central.cancelPeripheralConnection(peripheral)
            }
            return
        }
        let name = resolvedName(for: peripheral)
        activePeripheral = peripheral
        peripheral.delegate = self
        emitEvent(.didConnect(id: id, attemptID: attemptID, name: name))
        peripheral.discoverServices([Self.serviceUUID])
    }

    public func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: (any Error)?
    ) {
        let id = peripheral.identifier
        guard let resolution = stateMachine.resolveDidFailToConnect(for: id) else {
            return
        }
        if stateMachine.activeConnection?.id != id, activePeripheral?.identifier == id {
            activePeripheral = nil
        }
        emitEvent(
            .didFailToConnect(
                id: id,
                attemptID: resolution.attemptID,
                errorDescription: error?.localizedDescription
            )
        )
        if let next = resolution.nextPendingConnect, central.state == .poweredOn {
            initiateConnection(to: next.id, attemptID: next.attemptID, using: central)
        }
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: (any Error)?
    ) {
        let id = peripheral.identifier
        let streamError = streamDisconnectErrorsByID.removeValue(forKey: id)
        guard let resolution = stateMachine.resolveDidDisconnect(for: id) else {
            return
        }
        if stateMachine.activeConnection?.id != id {
            closeActiveSession(for: id)
            if activePeripheral?.identifier == id {
                activePeripheral = nil
            }
        }
        emitEvent(
            .didDisconnect(
                id: id,
                attemptID: resolution.attemptID,
                errorDescription: error?.localizedDescription ?? streamError
            )
        )
        if let next = resolution.nextPendingConnect, central.state == .poweredOn {
            initiateConnection(to: next.id, attemptID: next.attemptID, using: central)
        }
    }

    // MARK: - CBPeripheralDelegate

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        let id = peripheral.identifier
        guard stateMachine.activeConnection?.id == id,
              stateMachine.activeConnection?.phase == .discoveringServices
        else {
            return
        }
        if let error {
            failL2CAPOpen(for: peripheral, expectedPhase: .discoveringServices, errorDescription: error.localizedDescription)
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            failL2CAPOpen(for: peripheral, expectedPhase: .discoveringServices, errorDescription: "Missing iTrackpad GATT service")
            return
        }
        guard stateMachine.advancePhase(for: id, from: .discoveringServices, to: .discoveringCharacteristics) else {
            return
        }
        peripheral.discoverCharacteristics([Self.psmCharacteristicUUID], for: service)
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: (any Error)?
    ) {
        let id = peripheral.identifier
        guard stateMachine.activeConnection?.id == id,
              stateMachine.activeConnection?.phase == .discoveringCharacteristics
        else {
            return
        }
        if let error {
            failL2CAPOpen(for: peripheral, expectedPhase: .discoveringCharacteristics, errorDescription: error.localizedDescription)
            return
        }
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == Self.psmCharacteristicUUID }) else {
            failL2CAPOpen(for: peripheral, expectedPhase: .discoveringCharacteristics, errorDescription: "Missing L2CAP PSM characteristic")
            return
        }
        guard stateMachine.advancePhase(for: id, from: .discoveringCharacteristics, to: .readingPSM) else {
            return
        }
        peripheral.readValue(for: characteristic)
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: (any Error)?
    ) {
        let id = peripheral.identifier
        guard stateMachine.activeConnection?.id == id,
              stateMachine.activeConnection?.phase == .readingPSM
        else {
            return
        }
        guard characteristic.uuid == Self.psmCharacteristicUUID else { return }
        if let error {
            failL2CAPOpen(for: peripheral, expectedPhase: .readingPSM, errorDescription: error.localizedDescription)
            return
        }
        guard let data = characteristic.value, data.count >= 2 else {
            failL2CAPOpen(for: peripheral, expectedPhase: .readingPSM, errorDescription: "Invalid L2CAP PSM characteristic value")
            return
        }
        let base = data.startIndex
        let rawPSM = UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
        guard rawPSM > 0 else {
            failL2CAPOpen(for: peripheral, expectedPhase: .readingPSM, errorDescription: "L2CAP PSM value is zero")
            return
        }
        guard stateMachine.advancePhase(for: id, from: .readingPSM, to: .openingL2CAP) else {
            return
        }
        peripheral.openL2CAPChannel(CBL2CAPPSM(rawPSM))
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didOpen channel: CBL2CAPChannel?,
        error: (any Error)?
    ) {
        let id = peripheral.identifier
        if let error {
            failL2CAPOpen(for: peripheral, expectedPhase: .openingL2CAP, errorDescription: error.localizedDescription)
            return
        }
        guard let channel else {
            failL2CAPOpen(for: peripheral, expectedPhase: .openingL2CAP, errorDescription: "CoreBluetooth returned nil CBL2CAPChannel")
            return
        }

        guard let attemptID = stateMachine.resolveDidOpenL2CAP(for: id) else {
            channel.inputStream.close()
            channel.outputStream.close()
            if stateMachine.activeConnection?.id != id && !stateMachine.hasPendingCancellation(for: id) {
                centralManager?.cancelPeripheralConnection(peripheral)
            }
            return
        }
        let name = resolvedName(for: peripheral)

        let session = L2CAPStreamSession(
            deviceID: id,
            attemptID: attemptID,
            channel: channel,
            onData: { [weak self] sourceID, sourceAttemptID, chunk in
                let handler = self?.sharedLock.withLock { state -> (@Sendable (UUID, UInt64, Data) -> Void)? in
                    guard let active = state.activeSession,
                          active.deviceID == sourceID,
                          active.attemptID == sourceAttemptID
                    else {
                        return nil
                    }
                    return state.dataHandler
                }
                handler?(sourceID, sourceAttemptID, chunk)
            },
            onClosed: { [weak self] closedID, closedAttemptID, errorDescription in
                self?.handleStreamClosed(
                    deviceID: closedID,
                    attemptID: closedAttemptID,
                    errorDescription: errorDescription
                )
            }
        )

        let previousSession = sharedLock.withLock { state -> L2CAPStreamSession? in
            let previous = state.activeSession
            state.activeSession = session
            return previous
        }
        previousSession?.close()

        emitEvent(.didOpenL2CAPChannel(id: id, attemptID: attemptID, name: name, psm: channel.psm))
        session.start()
    }

    private func handleStreamClosed(deviceID: UUID, attemptID: UInt64, errorDescription: String?) {
        let clearedSession = sharedLock.withLock { state -> Bool in
            guard let active = state.activeSession,
                  active.deviceID == deviceID,
                  active.attemptID == attemptID
            else { return false }
            state.activeSession = nil
            return true
        }
        guard clearedSession else { return }

        centralQueue.async { [weak self] in
            guard let self else { return }
            guard let active = self.stateMachine.activeConnection,
                  active.id == deviceID,
                  active.attemptID == attemptID,
                  active.phase == .streaming
            else {
                return
            }
            if let errorDescription {
                self.streamDisconnectErrorsByID[deviceID] = errorDescription
            }
            if let peripheral = self.activePeripheral ?? self.peripheralsByID[deviceID],
               peripheral.identifier == deviceID
            {
                self.centralManager?.cancelPeripheralConnection(peripheral)
            } else {
                self.streamDisconnectErrorsByID.removeValue(forKey: deviceID)
                if let resolution = self.stateMachine.resolveDidDisconnect(for: deviceID) {
                    self.emitEvent(
                        .didDisconnect(
                            id: deviceID,
                            attemptID: resolution.attemptID,
                            errorDescription: errorDescription
                        )
                    )
                    if let next = resolution.nextPendingConnect,
                       let central = self.centralManager,
                       central.state == .poweredOn
                    {
                        self.initiateConnection(to: next.id, attemptID: next.attemptID, using: central)
                    }
                }
            }
        }
    }
}
