// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import os
import Testing
import iTrackpadDesktopBluetooth
import iTrackpadProtocol
@testable import iTrackpadDesktopGestures

private final class MockGestureBLETransport: BLETransportProtocol, @unchecked Sendable {
    private struct State: Sendable {
        var bluetoothState: BluetoothAuthorizationState = .authorized
        var eventHandler: (@Sendable (BLETransportEvent) -> Void)?
        var dataHandler: (@Sendable (UUID, UInt64, Data) -> Void)?
        var connectAttempts: [(id: UUID, attemptID: UInt64)] = []
        var sentPayloads: [(deviceID: UUID, data: Data)] = []
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    var bluetoothState: BluetoothAuthorizationState {
        lock.withLock { $0.bluetoothState }
    }

    func setEventHandler(_ handler: (@Sendable (BLETransportEvent) -> Void)?) {
        lock.withLock { $0.eventHandler = handler }
    }

    func setL2CAPDataHandler(_ handler: (@Sendable (UUID, UInt64, Data) -> Void)?) {
        lock.withLock { $0.dataHandler = handler }
    }

    func startScanning() {}
    func stopScanning() {}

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

    func simulateConnectSuccess(id: UUID, name: String) {
        let attemptID = lastAttemptID(for: id)
        let handler = lock.withLock { $0.eventHandler }
        handler?(.didConnect(id: id, attemptID: attemptID, name: name))
        handler?(.didOpenL2CAPChannel(id: id, attemptID: attemptID, name: name, psm: 192))
    }

    func simulateDisconnect(id: UUID) {
        let attemptID = lastAttemptID(for: id)
        let handler = lock.withLock { $0.eventHandler }
        handler?(.didDisconnect(id: id, attemptID: attemptID, errorDescription: nil))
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

private final class MockActionSynthesizer: ActionSynthesizing, @unchecked Sendable {
    private struct State: Sendable {
        var recorded: [(action: SynthesizedAction, onMainThread: Bool)] = []
        var resetCount: Int = 0
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    var actions: [SynthesizedAction] {
        lock.withLock { $0.recorded.map(\.action) }
    }

    var allPerformedOffMainThread: Bool {
        lock.withLock { $0.recorded.allSatisfy { !$0.onMainThread } }
    }

    var resetCount: Int {
        lock.withLock { $0.resetCount }
    }

    func perform(_ action: SynthesizedAction) {
        let onMain = Thread.isMainThread
        lock.withLock { $0.recorded.append((action: action, onMainThread: onMain)) }
    }

    func reset() {
        lock.withLock { $0.resetCount += 1 }
    }

    func clearActions() {
        lock.withLock { $0.recorded.removeAll() }
    }
}

@Suite("TrackpadRuntimePipeline")
@MainActor
struct TrackpadRuntimePipelineTests {
    private struct Harness {
        let defaults: UserDefaults
        let suiteName: String
        let transport: MockGestureBLETransport
        let pairedStore: PairedDeviceStore
        let coordinator: BluetoothConnectionCoordinator
        let settingsStore: TrackpadSettingsStore
        let synthesizer: MockActionSynthesizer
        let pipeline: TrackpadRuntimePipeline

        @MainActor
        func cleanup() {
            pipeline.stop()
            coordinator.stop()
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    private func makeHarness(
        initialSettings: TrackpadSettings = TrackpadSettings(),
        momentumInterval: TimeInterval = 1.0 / 60.0
    ) -> Harness {
        let suiteName = "com.itrackpad.desktop.tests.pipeline.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        defaults.set(true, forKey: TrackpadSettingsStore.defaultDidSeedFromSystemKey)
        if let encoded = try? JSONEncoder().encode(initialSettings) {
            defaults.set(encoded, forKey: TrackpadSettingsStore.defaultSettingsKey)
        }

        let transport = MockGestureBLETransport()
        let pairedStore = PairedDeviceStore(userDefaults: defaults)
        let coordinator = BluetoothConnectionCoordinator(
            transport: transport,
            pairedDeviceStore: pairedStore
        )
        let settingsStore = TrackpadSettingsStore(userDefaults: defaults)
        let synthesizer = MockActionSynthesizer()
        let pipeline = TrackpadRuntimePipeline(
            coordinator: coordinator,
            settingsStore: settingsStore,
            synthesizer: synthesizer,
            momentumInterval: momentumInterval
        )

        return Harness(
            defaults: defaults,
            suiteName: suiteName,
            transport: transport,
            pairedStore: pairedStore,
            coordinator: coordinator,
            settingsStore: settingsStore,
            synthesizer: synthesizer,
            pipeline: pipeline
        )
    }

    private func sampleTouch(id: UInt8, phase: TouchPhase, xMM: Double, yMM: Double, widthMM: Double = 142.0, heightMM: Double = 66.0) -> TouchSample {
        TouchSample(
            id: id,
            phase: phase,
            x: TouchSample.quantizeUnit(xMM / widthMM),
            y: TouchSample.quantizeUnit(yMM / heightMM)
        )
    }

    @Test("Processes TouchFrames off MainActor, updates surface size on Handshake, and forwards HapticPulse over L2CAP")
    func offMainActorProcessingHandshakeAndHaptics() async throws {
        let harness = makeHarness(
            initialSettings: TrackpadSettings(
                clickStrength: .firm,
                hapticFeedbackEnabled: true
            )
        )
        defer { harness.cleanup() }

        let phoneID = UUID()
        harness.pipeline.start()
        harness.coordinator.start()
        harness.coordinator.connect(id: phoneID)
        harness.transport.simulateConnectSuccess(id: phoneID, name: "Jason's iPhone")
        try await Task.sleep(for: .milliseconds(30))

        // Send Handshake with 150.0 x 70.0 mm Touch Surface dimensions
        let handshake = Handshake(
            protocolVersion: ProtocolConstants.protocolVersion,
            surfaceWidthTenthsMM: 1500,
            surfaceHeightTenthsMM: 700,
            capabilities: [.proMotion120Hz, .haptics]
        )
        try harness.transport.simulateIncomingMessage(.handshake(handshake), from: phoneID)
        try await Task.sleep(for: .milliseconds(30))

        harness.transport.clearSentPayloads()
        harness.synthesizer.clearActions()

        // Dispatch a 3F tap on a background queue to emulate real L2CAP stream delivery off MainActor.
        let frameDown = TouchFrame(
            sequence: 1,
            timestampMicroseconds: 100_000,
            flags: [.landscape],
            touches: [
                sampleTouch(id: 1, phase: .began, xMM: 50, yMM: 35, widthMM: 150, heightMM: 70),
                sampleTouch(id: 2, phase: .began, xMM: 75, yMM: 33, widthMM: 150, heightMM: 70),
                sampleTouch(id: 3, phase: .began, xMM: 100, yMM: 35, widthMM: 150, heightMM: 70),
            ]
        )
        let frameUp = TouchFrame(
            sequence: 2,
            timestampMicroseconds: 160_000,
            flags: [.landscape],
            touches: [
                sampleTouch(id: 1, phase: .ended, xMM: 50, yMM: 35, widthMM: 150, heightMM: 70),
                sampleTouch(id: 2, phase: .ended, xMM: 75, yMM: 33, widthMM: 150, heightMM: 70),
                sampleTouch(id: 3, phase: .ended, xMM: 100, yMM: 35, widthMM: 150, heightMM: 70),
            ]
        )

        let incomingTransport = harness.transport
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInteractive).async {
                try? incomingTransport.simulateIncomingMessage(.touchFrame(frameDown), from: phoneID)
                try? incomingTransport.simulateIncomingMessage(.touchFrame(frameUp), from: phoneID)
                continuation.resume()
            }
        }

        #expect(harness.synthesizer.actions == [.lookUp, .hapticPulse(HapticPulse(strength: .firm))])
        #expect(harness.synthesizer.allPerformedOffMainThread == true)

        let sent = try harness.transport.decodedSentMessages()
        #expect(sent.contains {
            $0.deviceID == phoneID && $0.message == .hapticPulse(HapticPulse(strength: .firm))
        })
    }

    @Test("Live settings updates sync DevicePreferences preserving flipped orientation and update GestureEngine")
    func liveSettingsAndOrientationPreservation() async throws {
        let harness = makeHarness()
        defer { harness.cleanup() }

        let phoneID = UUID()
        harness.pipeline.start()
        harness.coordinator.start()
        harness.coordinator.connect(id: phoneID)
        harness.transport.simulateConnectSuccess(id: phoneID, name: "iPhone")
        try await Task.sleep(for: .milliseconds(30))

        // Flip orientation to 90 degrees via coordinator/phone
        try harness.transport.simulateIncomingMessage(.orientationFlipRequest(.landscape90), from: phoneID)
        try await Task.sleep(for: .milliseconds(30))

        harness.transport.clearSentPayloads()
        harness.settingsStore.update {
            $0.hapticFeedbackEnabled = false
            $0.clickStrength = .light
            $0.naturalScrolling = false
        }

        let sent = try harness.transport.decodedSentMessages()
        #expect(sent.contains {
            $0.deviceID == phoneID
                && $0.message == .devicePreferences(
                    DevicePreferences(
                        hapticEnabled: false,
                        clickStrength: .light,
                        orientation: .landscape90,
                        idleDimSeconds: ProtocolConstants.defaultIdleDimSeconds
                    )
                )
        })
    }

    @Test("Disconnect and stop cleanly reset active drags, cancel momentum, and restore prior hooks")
    func disconnectAndStopResetCleanly() async throws {
        let harness = makeHarness(
            initialSettings: TrackpadSettings(threeFingerDragEnabled: true)
        )
        defer { harness.cleanup() }

        var externalHandshakeCount = 0
        var externalSettingsCount = 0
        harness.coordinator.onHandshake = { _, _ in externalHandshakeCount += 1 }
        harness.settingsStore.onSettingsChanged = { _ in externalSettingsCount += 1 }

        let phoneID = UUID()
        harness.pipeline.start()
        harness.coordinator.start()
        harness.coordinator.connect(id: phoneID)
        harness.transport.simulateConnectSuccess(id: phoneID, name: "iPhone")
        try await Task.sleep(for: .milliseconds(30))

        try harness.transport.simulateIncomingMessage(.handshake(Handshake()), from: phoneID)
        try await Task.sleep(for: .milliseconds(20))
        #expect(externalHandshakeCount == 1)

        // Start a 3F drag
        let begin3F = TouchFrame(
            sequence: 1,
            timestampMicroseconds: 10_000,
            touches: [
                sampleTouch(id: 1, phase: .began, xMM: 40, yMM: 30),
                sampleTouch(id: 2, phase: .began, xMM: 55, yMM: 30),
                sampleTouch(id: 3, phase: .began, xMM: 70, yMM: 30),
            ]
        )
        let move3F = TouchFrame(
            sequence: 2,
            timestampMicroseconds: 26_000,
            touches: [
                sampleTouch(id: 1, phase: .moved, xMM: 44, yMM: 30),
                sampleTouch(id: 2, phase: .moved, xMM: 59, yMM: 30),
                sampleTouch(id: 3, phase: .moved, xMM: 74, yMM: 30),
            ]
        )
        try harness.transport.simulateIncomingMessage(.touchFrame(begin3F), from: phoneID)
        try harness.transport.simulateIncomingMessage(.touchFrame(move3F), from: phoneID)
        #expect(harness.synthesizer.actions.contains(.leftDown))

        harness.synthesizer.clearActions()
        harness.transport.simulateDisconnect(id: phoneID)
        try await Task.sleep(for: .milliseconds(40))

        #expect(harness.synthesizer.actions == [.leftUp])
        #expect(harness.synthesizer.resetCount >= 1)

        harness.pipeline.stop()
        #expect(harness.pipeline.isRunning == false)

        // Restored external settings callback still fires after stop().
        harness.settingsStore.update { $0.scrollSpeed = 7 }
        #expect(externalSettingsCount == 1)
    }

    @Test("Live 60 Hz momentum ticker emits inertial scroll updates and stops on touch down")
    func liveMomentumTickerAndTouchStop() async throws {
        let harness = makeHarness(momentumInterval: 0.008)
        defer { harness.cleanup() }

        let phoneID = UUID()
        harness.pipeline.start()
        harness.coordinator.start()
        harness.coordinator.connect(id: phoneID)
        harness.transport.simulateConnectSuccess(id: phoneID, name: "iPhone")
        try await Task.sleep(for: .milliseconds(25))

        harness.synthesizer.clearActions()

        let frames = [
            TouchFrame(sequence: 1, timestampMicroseconds: 0, touches: [
                sampleTouch(id: 1, phase: .began, xMM: 60, yMM: 15),
                sampleTouch(id: 2, phase: .began, xMM: 75, yMM: 15),
            ]),
            TouchFrame(sequence: 2, timestampMicroseconds: 8_000, touches: [
                sampleTouch(id: 1, phase: .moved, xMM: 60, yMM: 18),
                sampleTouch(id: 2, phase: .moved, xMM: 75, yMM: 18),
            ]),
            TouchFrame(sequence: 3, timestampMicroseconds: 16_000, touches: [
                sampleTouch(id: 1, phase: .moved, xMM: 60, yMM: 28),
                sampleTouch(id: 2, phase: .moved, xMM: 75, yMM: 28),
            ]),
            TouchFrame(sequence: 4, timestampMicroseconds: 24_000, touches: [
                sampleTouch(id: 1, phase: .ended, xMM: 60, yMM: 28),
                sampleTouch(id: 2, phase: .ended, xMM: 75, yMM: 28),
            ]),
        ]
        for frame in frames {
            try harness.transport.simulateIncomingMessage(.touchFrame(frame), from: phoneID)
        }

        // Wait briefly for the live DispatchSourceTimer to fire momentum .continue ticks
        try await Task.sleep(for: .milliseconds(45))

        let hasMomentumContinue = harness.synthesizer.actions.contains {
            if case .scroll(_, let dy, .none, .continue) = $0 { return dy > 0 }
            return false
        }
        #expect(hasMomentumContinue == true)

        // Touching down halts momentum with .end
        let interrupt = TouchFrame(sequence: 5, timestampMicroseconds: 80_000, touches: [
            sampleTouch(id: 3, phase: .began, xMM: 60, yMM: 30),
        ])
        try harness.transport.simulateIncomingMessage(.touchFrame(interrupt), from: phoneID)

        #expect(harness.synthesizer.actions.last == .scroll(dx: 0, dy: 0, scrollPhase: .none, momentumPhase: .end))
    }
}
