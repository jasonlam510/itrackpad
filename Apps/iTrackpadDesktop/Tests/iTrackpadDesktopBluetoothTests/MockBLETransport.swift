// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import os
import iTrackpadProtocol
@testable import iTrackpadDesktopBluetooth

final class ManualClock: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Date>

    init(initialDate: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.lock = OSAllocatedUnfairLock(initialState: initialDate)
    }

    func now() -> Date {
        lock.withLock { $0 }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { $0 = $0.addingTimeInterval(seconds) }
    }

    func set(_ date: Date) {
        lock.withLock { $0 = date }
    }
}

final class MockBLETransport: BLETransportProtocol, @unchecked Sendable {
    private struct State: Sendable {
        var bluetoothState: BluetoothAuthorizationState
        var eventHandler: (@Sendable (BLETransportEvent) -> Void)?
        var dataHandler: (@Sendable (UUID, UInt64, Data) -> Void)?
        var startScanningCount = 0
        var stopScanningCount = 0
        var connectAttempts: [(id: UUID, attemptID: UInt64)] = []
        var disconnectCalls: [UUID] = []
        var sentPayloads: [(deviceID: UUID, data: Data)] = []
        var sendShouldSucceed = true
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(initialBluetoothState: BluetoothAuthorizationState = .authorized) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(bluetoothState: initialBluetoothState)
        )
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

    var connectCalls: [UUID] {
        lock.withLock { $0.connectAttempts.map(\.id) }
    }

    var connectAttempts: [(id: UUID, attemptID: UInt64)] {
        lock.withLock { $0.connectAttempts }
    }

    func lastAttemptID(for id: UUID) -> UInt64 {
        lock.withLock { $0.connectAttempts.last(where: { $0.id == id })?.attemptID ?? 0 }
    }

    var disconnectCalls: [UUID] {
        lock.withLock { $0.disconnectCalls }
    }

    var sentPayloads: [(deviceID: UUID, data: Data)] {
        lock.withLock { $0.sentPayloads }
    }

    func decodedSentMessages() throws -> [(deviceID: UUID, message: ProtocolMessage)] {
        let payloads = sentPayloads
        return try payloads.map { entry in
            (entry.deviceID, try ProtocolCodec.decodeFrame(entry.data))
        }
    }

    func clearSentPayloads() {
        lock.withLock { $0.sentPayloads.removeAll() }
    }

    func setSendShouldSucceed(_ shouldSucceed: Bool) {
        lock.withLock { $0.sendShouldSucceed = shouldSucceed }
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

    func disconnect(from id: UUID) {
        lock.withLock { $0.disconnectCalls.append(id) }
    }

    @discardableResult
    func send(_ data: Data, to id: UUID) -> Bool {
        lock.withLock { state in
            guard state.sendShouldSucceed else { return false }
            state.sentPayloads.append((deviceID: id, data: data))
            return true
        }
    }

    func simulateBluetoothStateChange(_ newState: BluetoothAuthorizationState) {
        let handler = lock.withLock { state -> (@Sendable (BLETransportEvent) -> Void)? in
            state.bluetoothState = newState
            return state.eventHandler
        }
        handler?(.bluetoothStateChanged(newState))
    }

    func simulateEvent(_ event: BLETransportEvent) {
        let handler = lock.withLock { $0.eventHandler }
        handler?(event)
    }

    func simulateDiscovery(id: UUID, name: String, rssi: Int = -55) {
        simulateEvent(.discovered(id: id, name: name, rssi: rssi))
    }

    func simulateDidConnect(id: UUID, name: String, attemptID: UInt64? = nil) {
        let resolvedAttemptID = attemptID ?? lastAttemptID(for: id)
        simulateEvent(.didConnect(id: id, attemptID: resolvedAttemptID, name: name))
    }

    func simulateDidFailToConnect(id: UUID, errorDescription: String?, attemptID: UInt64? = nil) {
        let resolvedAttemptID = attemptID ?? lastAttemptID(for: id)
        simulateEvent(.didFailToConnect(id: id, attemptID: resolvedAttemptID, errorDescription: errorDescription))
    }

    func simulateDidFailToOpenL2CAPChannel(id: UUID, errorDescription: String?, attemptID: UInt64? = nil) {
        let resolvedAttemptID = attemptID ?? lastAttemptID(for: id)
        simulateEvent(.didFailToOpenL2CAPChannel(id: id, attemptID: resolvedAttemptID, errorDescription: errorDescription))
    }

    func simulateDidDisconnect(id: UUID, errorDescription: String?, attemptID: UInt64? = nil) {
        let resolvedAttemptID = attemptID ?? lastAttemptID(for: id)
        simulateEvent(.didDisconnect(id: id, attemptID: resolvedAttemptID, errorDescription: errorDescription))
    }

    func simulateConnectSuccess(id: UUID, name: String, psm: UInt16 = 192, attemptID: UInt64? = nil) {
        let resolvedAttemptID = attemptID ?? lastAttemptID(for: id)
        simulateEvent(.didConnect(id: id, attemptID: resolvedAttemptID, name: name))
        simulateEvent(.didOpenL2CAPChannel(id: id, attemptID: resolvedAttemptID, name: name, psm: psm))
    }

    func simulateIncomingData(_ data: Data, from id: UUID, attemptID: UInt64? = nil) {
        let resolvedAttemptID = attemptID ?? lastAttemptID(for: id)
        let handler = lock.withLock { $0.dataHandler }
        handler?(id, resolvedAttemptID, data)
    }

    func simulateIncomingMessage(_ message: ProtocolMessage, from id: UUID, attemptID: UInt64? = nil) throws {
        let frame = try ProtocolCodec.encode(message)
        simulateIncomingData(frame, from: id, attemptID: attemptID)
    }
}
