// Copyright (c) 2026 iTrackpad contributors. MIT License.

import AppKit
import Foundation
import os
import Testing
import iTrackpadProtocol
@testable import iTrackpadDesktopBluetooth

@Suite("BluetoothConnectionCoordinator")
@MainActor
struct BluetoothConnectionCoordinatorTests {
    private struct Harness {
        let defaults: UserDefaults
        let suiteName: String
        let clock: ManualClock
        let wakeCenter: NotificationCenter
        let transport: MockBLETransport
        let store: PairedDeviceStore
        let coordinator: BluetoothConnectionCoordinator

        @MainActor
        func cleanup() {
            coordinator.stop()
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    private func makeHarness(
        bluetoothState: BluetoothAuthorizationState = .authorized,
        seedDevices: [PairedDevice] = [],
        lastConnectedID: UUID? = nil,
        initialPreferences: DevicePreferences = DevicePreferences(),
        configuration: BluetoothCoordinatorConfiguration = BluetoothCoordinatorConfiguration(
            nearbyAdvertisementTimeout: 10.0,
            maintenanceInterval: 0,
            heartbeatInterval: 3.0,
            maxMissedHeartbeats: 3,
            rxRateWindow: 1.0,
            observeSystemWakeNotifications: true
        ),
        onTouchFrame: (@Sendable (TouchFrame) -> Void)? = nil
    ) -> Harness {
        let suiteName = "com.itrackpad.desktop.tests.coordinator.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        let clock = ManualClock()
        let wakeCenter = NotificationCenter()
        let transport = MockBLETransport(initialBluetoothState: bluetoothState)
        let store = PairedDeviceStore(userDefaults: defaults)

        for device in seedDevices {
            store.addOrUpdatePaired(device)
        }
        if let lastConnectedID {
            store.markConnected(lastConnectedID, at: clock.now())
        }

        let coordinator = BluetoothConnectionCoordinator(
            transport: transport,
            pairedDeviceStore: store,
            initialPreferences: initialPreferences,
            configuration: configuration,
            onTouchFrame: onTouchFrame,
            now: { clock.now() },
            wakeNotificationCenter: wakeCenter,
            scheduleMainActor: { work in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        work()
                    }
                } else {
                    Task { @MainActor in
                        work()
                    }
                }
            }
        )

        return Harness(
            defaults: defaults,
            suiteName: suiteName,
            clock: clock,
            wakeCenter: wakeCenter,
            transport: transport,
            store: store,
            coordinator: coordinator
        )
    }

    @Test("Never auto-connects to unpaired nearby devices, separates lists, and prunes stale advertisements")
    func nearbyDiscoveryNeverAutoConnectsAndPrunesStale() {
        let pairedID = UUID()
        let nearbyStrongID = UUID()
        let nearbyWeakID = UUID()

        let harness = makeHarness(
            seedDevices: [PairedDevice(id: pairedID, name: "My Paired iPhone")]
        )
        defer { harness.cleanup() }

        harness.coordinator.start()
        #expect(harness.transport.startScanningCount == 1)
        #expect(harness.coordinator.connectionState == .scanning)
        #expect(harness.transport.connectCalls.isEmpty)

        harness.transport.simulateDiscovery(id: nearbyWeakID, name: "Guest iPhone", rssi: -75)
        harness.transport.simulateDiscovery(id: nearbyStrongID, name: "Desk iPhone", rssi: -45)
        harness.transport.simulateDiscovery(id: pairedID, name: "My Paired iPhone", rssi: -40)

        // Paired iPhone stays strictly in My Devices (never Nearby Devices), and no auto-connect happens
        #expect(harness.transport.connectCalls.isEmpty)
        #expect(harness.coordinator.pairedDevices.map(\.id) == [pairedID])
        #expect(harness.coordinator.nearbyDevices.map(\.id) == [nearbyStrongID, nearbyWeakID])

        // Refresh strong device at t + 6s; weak device expires after t + 11s (> 10s timeout)
        harness.clock.advance(by: 6.0)
        harness.transport.simulateDiscovery(id: nearbyStrongID, name: "Desk iPhone", rssi: -48)

        harness.clock.advance(by: 5.0)
        harness.coordinator.performMaintenanceTick()

        #expect(harness.coordinator.nearbyDevices.map(\.id) == [nearbyStrongID])
        #expect(harness.coordinator.nearbyDevices.first?.rssi == -48)
    }

    @Test("Auto-reconnects on launch, delayed authorization, and system wake ONLY to last-connected Paired iPhone")
    func autoReconnectsOnlyToLastConnectedOnLaunchAndWake() {
        let olderID = UUID()
        let lastID = UUID()

        let harness = makeHarness(
            bluetoothState: .notDetermined,
            seedDevices: [
                PairedDevice(id: olderID, name: "Older iPhone"),
                PairedDevice(id: lastID, name: "Primary iPhone"),
            ]
        )
        harness.store.markConnected(olderID, at: harness.clock.now().addingTimeInterval(-500))
        harness.store.markConnected(lastID, at: harness.clock.now().addingTimeInterval(-100))
        defer { harness.cleanup() }

        // Starts before Bluetooth reports poweredOn -> no premature connect
        harness.coordinator.start()
        #expect(harness.coordinator.connectionState == .disconnected)
        #expect(harness.transport.connectCalls.isEmpty)

        // Bluetooth powers on -> auto-reconnects ONLY to lastID
        harness.transport.simulateBluetoothStateChange(.authorized)
        #expect(harness.transport.connectCalls == [lastID])
        #expect(harness.coordinator.connectionState == .connecting(lastID))

        harness.transport.simulateConnectSuccess(id: lastID, name: "Primary iPhone")
        #expect(harness.coordinator.connectionState == .connected(lastID))

        // Unexpected sleep/drop -> returns to scanning, then system wake reconnects ONLY to lastID
        harness.transport.simulateDidDisconnect(id: lastID, errorDescription: nil)
        #expect(harness.coordinator.connectionState == .scanning)

        harness.wakeCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(harness.transport.connectCalls == [lastID, lastID])
        #expect(harness.coordinator.connectionState == .connecting(lastID))
    }

    @Test("Explicit disconnect suppresses auto-reconnect for multi-Mac handoff until user reconnects or relaunches")
    func explicitDisconnectSuppressesAutoReconnectUntilManualReconnectOrRelaunch() {
        let lastID = UUID()
        let harness = makeHarness(
            seedDevices: [PairedDevice(id: lastID, name: "Jason's iPhone")],
            lastConnectedID: lastID
        )
        defer { harness.cleanup() }

        harness.coordinator.start()
        #expect(harness.transport.connectCalls == [lastID])

        harness.transport.simulateConnectSuccess(id: lastID, name: "Jason's iPhone")
        #expect(harness.coordinator.connectionState == .connected(lastID))

        // User clicks Disconnect for multi-Mac handoff
        harness.coordinator.disconnect()
        #expect(harness.coordinator.isAutoReconnectSuppressed)
        #expect(harness.transport.disconnectCalls == [lastID])
        #expect(harness.coordinator.connectionState == .scanning)

        // Subsequent advertisements and system wakes do NOT re-grab the iPhone
        harness.transport.simulateDiscovery(id: lastID, name: "Jason's iPhone", rssi: -42)
        harness.coordinator.handleSystemWake()
        harness.wakeCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(harness.transport.connectCalls == [lastID])
        #expect(harness.coordinator.connectionState == .scanning)

        // Explicit user Connect clears suppression and reconnects
        harness.coordinator.connect(id: lastID)
        #expect(!harness.coordinator.isAutoReconnectSuppressed)
        #expect(harness.transport.connectCalls == [lastID, lastID])
        #expect(harness.coordinator.connectionState == .connecting(lastID))
        harness.transport.simulateConnectSuccess(id: lastID, name: "Jason's iPhone")
        #expect(harness.coordinator.connectionState == .connected(lastID))

        // Disconnect again, then simulate app relaunch with a fresh coordinator sharing UserDefaults
        harness.coordinator.disconnect()
        #expect(harness.coordinator.isAutoReconnectSuppressed)

        let relaunchedTransport = MockBLETransport(initialBluetoothState: .authorized)
        let relaunchedStore = PairedDeviceStore(userDefaults: harness.defaults)
        let clock = harness.clock
        let relaunchedCoordinator = BluetoothConnectionCoordinator(
            transport: relaunchedTransport,
            pairedDeviceStore: relaunchedStore,
            configuration: BluetoothCoordinatorConfiguration(maintenanceInterval: 0, observeSystemWakeNotifications: false),
            now: { clock.now() },
            wakeNotificationCenter: harness.wakeCenter,
            scheduleMainActor: { work in
                MainActor.assumeIsolated { work() }
            }
        )
        defer { relaunchedCoordinator.stop() }

        relaunchedCoordinator.start()
        #expect(!relaunchedCoordinator.isAutoReconnectSuppressed)
        #expect(relaunchedTransport.connectCalls == [lastID])
    }

    @Test("Native encrypted L2CAP open promotes nearby device to PairedDeviceStore and pushes DevicePreferences")
    func nativePairingPromotionAndPreferencesSync() throws {
        let nearbyID = UUID()
        let initialPrefs = DevicePreferences(
            hapticEnabled: true,
            clickStrength: .firm,
            orientation: .landscape90,
            idleDimSeconds: 45
        )
        let harness = makeHarness(initialPreferences: initialPrefs)
        defer { harness.cleanup() }

        harness.coordinator.start()
        harness.transport.simulateDiscovery(id: nearbyID, name: "New iPhone 16", rssi: -50)
        #expect(harness.coordinator.nearbyDevices.map(\.id) == [nearbyID])

        // Initiate user connection -> didConnect alone does NOT promote yet
        harness.coordinator.connect(id: nearbyID)
        #expect(harness.coordinator.connectionState == .connecting(nearbyID))
        harness.transport.simulateDidConnect(id: nearbyID, name: "New iPhone 16")
        #expect(!harness.store.isPaired(nearbyID))

        // Simulate user cancelling pairing / L2CAP failure -> stays unpaired
        harness.transport.simulateDidFailToOpenL2CAPChannel(id: nearbyID, errorDescription: "Pairing cancelled")
        #expect(!harness.store.isPaired(nearbyID))
        #expect(harness.coordinator.connectionState == .scanning)
        #expect(harness.coordinator.lastErrorMessage == "Pairing cancelled")

        // Retry connect and succeed L2CAP channel open -> promotes to Paired iPhone + pushes DevicePreferences
        harness.coordinator.connect(id: nearbyID)
        harness.transport.simulateConnectSuccess(id: nearbyID, name: "New iPhone 16", psm: 192)

        #expect(harness.coordinator.connectionState == .connected(nearbyID))
        #expect(harness.store.isPaired(nearbyID))
        #expect(harness.store.lastConnectedDeviceID == nearbyID)
        #expect(harness.store.device(id: nearbyID)?.orientation == .landscape90)
        #expect(harness.coordinator.nearbyDevices.isEmpty)
        #expect(harness.coordinator.connectedDevice?.id == nearbyID)

        var sentMessages = try harness.transport.decodedSentMessages()
        #expect(sentMessages.count == 1)
        #expect(sentMessages[0].deviceID == nearbyID)
        #expect(sentMessages[0].message == .devicePreferences(initialPrefs))

        // Updating preferences pushes immediately
        let updatedPrefs = DevicePreferences(
            hapticEnabled: false,
            clickStrength: .light,
            orientation: .landscape270,
            idleDimSeconds: 90
        )
        harness.coordinator.updateDevicePreferences(updatedPrefs)

        sentMessages = try harness.transport.decodedSentMessages()
        #expect(sentMessages.count == 2)
        #expect(sentMessages[1].message == .devicePreferences(updatedPrefs))
        #expect(harness.store.device(id: nearbyID)?.orientation == .landscape270)

        // flipOrientation toggles and pushes updated DevicePreferences
        harness.coordinator.flipOrientation(for: nearbyID)
        sentMessages = try harness.transport.decodedSentMessages()
        #expect(sentMessages.count == 3)
        #expect(sentMessages[2].message == .devicePreferences(
            DevicePreferences(hapticEnabled: false, clickStrength: .light, orientation: .landscape90, idleDimSeconds: 90)
        ))

        // Forget This Device disconnects and removes from store
        harness.coordinator.forgetDevice(id: nearbyID)
        #expect(!harness.store.isPaired(nearbyID))
        #expect(harness.coordinator.pairedDevices.isEmpty)
        #expect(harness.coordinator.connectionState == .scanning)
        #expect(harness.transport.disconnectCalls.contains(nearbyID))
    }

    @Test("Public convenience init coordinates L2CAP connect and DevicePreferences sync asynchronously")
    func publicConvenienceInitWorksAsynchronously() async throws {
        let suiteName = "com.itrackpad.desktop.tests.publicinit.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let deviceID = UUID()
        let transport = MockBLETransport(initialBluetoothState: .authorized)
        let store = PairedDeviceStore(userDefaults: defaults)
        let coordinator = BluetoothConnectionCoordinator(
            transport: transport,
            pairedDeviceStore: store,
            configuration: BluetoothCoordinatorConfiguration(maintenanceInterval: 0, observeSystemWakeNotifications: false)
        )
        defer { coordinator.stop() }

        coordinator.start()
        coordinator.connect(id: deviceID)
        transport.simulateConnectSuccess(id: deviceID, name: "Public Init iPhone")

        for _ in 0..<50 {
            if coordinator.connectionState == .connected(deviceID) {
                break
            }
            await Task.yield()
        }

        #expect(coordinator.connectionState == .connected(deviceID))
        let sent = try transport.decodedSentMessages()
        #expect(sent.first?.message == .devicePreferences(DevicePreferences()))
    }

    @Test("Delivers TouchFrames on background L2CAP thread without MainActor hop and computes rxHz")
    func offMainActorTouchFrameHotPathAndRxHz() async throws {
        let frameCapture = OSAllocatedUnfairLock<[(frame: TouchFrame, onMainThread: Bool)]>(initialState: [])

        let deviceID = UUID()
        let harness = makeHarness(
            seedDevices: [PairedDevice(id: deviceID, name: "Trackpad iPhone")],
            lastConnectedID: deviceID,
            onTouchFrame: { frame in
                let isMain = Thread.isMainThread
                frameCapture.withLock { $0.append((frame, isMain)) }
            }
        )
        defer { harness.cleanup() }

        var receivedHandshake: Handshake?
        harness.coordinator.onHandshake = { _, hs in
            receivedHandshake = hs
        }

        harness.coordinator.start()
        harness.transport.simulateConnectSuccess(id: deviceID, name: "Trackpad iPhone")
        #expect(harness.coordinator.connectionState == .connected(deviceID))

        // Build 120 TouchFrames + 1 Handshake + 1 TouchFrame coalesced and split across arbitrary boundaries
        let handshake = Handshake(
            protocolVersion: 1,
            surfaceWidthTenthsMM: 1470,
            surfaceHeightTenthsMM: 680,
            capabilities: [.proMotion120Hz, .haptics, .encryptedL2CAP]
        )

        var streamBuffer = Data([0x99, 0x00]) // noise bytes recovered cleanly by ProtocolStreamDecoder
        try ProtocolCodec.encode(.handshake(handshake), into: &streamBuffer)
        var expectedFrames: [TouchFrame] = []
        expectedFrames.reserveCapacity(120)
        for idx in 0..<120 {
            let phase: TouchPhase = idx == 0 ? .began : .moved
            let sample = TouchSample(id: 1, phase: phase, x: UInt16(idx * 100), y: 20_000)
            let frame = TouchFrame(
                sequence: UInt16(idx),
                timestampMicroseconds: UInt64(idx) * 8_333,
                flags: [.coalesced, .landscape],
                touches: [sample]
            )
            expectedFrames.append(frame)
            try ProtocolCodec.encode(.touchFrame(frame), into: &streamBuffer)
        }

        let firstBatchStream = streamBuffer
        let transport = harness.transport
        let backgroundQueue = DispatchQueue(label: "com.itrackpad.desktop.tests.l2cap.bg")
        let chunkSize = 17 // deliberately unaligned across headers and payloads
        await withCheckedContinuation { continuation in
            backgroundQueue.async {
                var offset = 0
                while offset < firstBatchStream.count {
                    let end = min(offset + chunkSize, firstBatchStream.count)
                    transport.simulateIncomingData(firstBatchStream.subdata(in: offset..<end), from: deviceID)
                    offset = end
                }
                continuation.resume()
            }
        }

        // Wait for @MainActor handshake callback from background L2CAP stream
        for _ in 0..<50 {
            if receivedHandshake != nil {
                break
            }
            await Task.yield()
        }

        #expect(receivedHandshake == handshake)
        #expect(harness.coordinator.lastHandshake == handshake)

        // Advance clock by 1.0s and send one more TouchFrame to complete the 1s rxHz measurement window
        harness.clock.advance(by: 1.0)
        let closingFrame = TouchFrame(
            sequence: 120,
            timestampMicroseconds: 1_000_000,
            flags: [.landscape],
            touches: [TouchSample(id: 1, phase: .ended, x: 12_000, y: 20_000)]
        )
        let closingData = try ProtocolCodec.encode(.touchFrame(closingFrame))
        await withCheckedContinuation { continuation in
            backgroundQueue.async {
                transport.simulateIncomingData(closingData, from: deviceID)
                continuation.resume()
            }
        }

        for _ in 0..<50 {
            if harness.coordinator.rxHz > 0 {
                break
            }
            await Task.yield()
        }

        let captured = frameCapture.withLock { $0 }
        #expect(captured.count == 121)
        #expect(captured.allSatisfy { !$0.onMainThread })
        #expect(captured.prefix(120).map(\.frame) == expectedFrames)
        #expect(captured.last?.frame == closingFrame)
        #expect(harness.coordinator.rxHz == 121)

        // Idle decay: after another full window with zero incoming frames, maintenance decays rxHz to 0
        harness.clock.advance(by: 1.1)
        harness.coordinator.performMaintenanceTick()
        #expect(harness.coordinator.rxHz == 0)
    }

    @Test("Handles orientationFlipRequest, sendHapticPulse, incoming ping, RTT pong, and stale-link timeout")
    func bidirectionalControlMessagesAndHeartbeatTimeout() throws {
        let deviceID = UUID()
        let harness = makeHarness(
            seedDevices: [PairedDevice(id: deviceID, name: "Jason's iPhone", orientation: .landscape270)],
            lastConnectedID: deviceID,
            configuration: BluetoothCoordinatorConfiguration(
                nearbyAdvertisementTimeout: 10.0,
                maintenanceInterval: 0,
                heartbeatInterval: 3.0,
                maxMissedHeartbeats: 3,
                rxRateWindow: 1.0,
                observeSystemWakeNotifications: false
            )
        )
        defer { harness.cleanup() }

        var flippedEvents: [(UUID, LandscapeOrientation)] = []
        harness.coordinator.onOrientationFlip = { id, orientation in
            flippedEvents.append((id, orientation))
        }

        // Haptic pulse fails when disconnected
        #expect(!harness.coordinator.sendHapticPulse(HapticPulse(strength: .medium)))

        harness.coordinator.start()
        harness.transport.simulateConnectSuccess(id: deviceID, name: "Jason's iPhone")
        harness.transport.clearSentPayloads()

        // Incoming orientation flip from iPhone updates store, preferences, and callback
        try harness.transport.simulateIncomingMessage(.orientationFlipRequest(.landscape90), from: deviceID)
        #expect(harness.store.device(id: deviceID)?.orientation == .landscape90)
        #expect(harness.coordinator.devicePreferences.orientation == .landscape90)
        #expect(flippedEvents.count == 1)
        #expect(flippedEvents[0] == (deviceID, .landscape90))

        // Outbound haptic pulse
        #expect(harness.coordinator.sendHapticPulse(HapticPulse(strength: .firm, intensity: 210)))
        var sent = try harness.transport.decodedSentMessages()
        #expect(sent.last?.message == .hapticPulse(HapticPulse(strength: .firm, intensity: 210)))

        // Incoming ping gets immediate pong reply
        try harness.transport.simulateIncomingMessage(.ping(0x1234_ABCD), from: deviceID)
        sent = try harness.transport.decodedSentMessages()
        #expect(sent.last?.message == .pong(0x1234_ABCD))

        // Heartbeat ping + pong RTT measurement
        harness.transport.clearSentPayloads()
        harness.clock.advance(by: 3.0)
        harness.coordinator.performMaintenanceTick()
        sent = try harness.transport.decodedSentMessages()
        guard case .ping(let pingToken)? = sent.last?.message else {
            Issue.record("Expected heartbeat ping")
            return
        }

        harness.clock.advance(by: 0.025)
        try harness.transport.simulateIncomingMessage(.pong(pingToken), from: deviceID)
        let rtt = try #require(harness.coordinator.lastRTTMilliseconds)
        #expect(abs(rtt - 25.0) < 0.5)

        // Stale link: 3 unanswered heartbeats trigger automatic disconnect
        harness.clock.advance(by: 3.0)
        harness.coordinator.performMaintenanceTick() // sends ping #1 (pending)
        harness.clock.advance(by: 3.0)
        harness.coordinator.performMaintenanceTick() // missed 1, sends ping #2
        harness.clock.advance(by: 3.0)
        harness.coordinator.performMaintenanceTick() // missed 2, sends ping #3
        harness.clock.advance(by: 3.0)
        harness.coordinator.performMaintenanceTick() // missed 3 -> disconnects stale link

        #expect(harness.coordinator.connectionState == .scanning)
        #expect(harness.transport.disconnectCalls == [deviceID])
        #expect(harness.coordinator.lastErrorMessage?.contains("missed heartbeats") == true)
    }

    @Test("Buffers early L2CAP handshake and split TouchFrames arriving before MainActor channel activation")
    func earlyL2CAPHandshakeBeforeMainActorActivationIsNotDropped() async throws {
        final class DeferredMainActorScheduler: @unchecked Sendable {
            private let lock = OSAllocatedUnfairLock<[@MainActor @Sendable () -> Void]>(initialState: [])

            func enqueue(_ work: @escaping @MainActor @Sendable () -> Void) {
                lock.withLock { $0.append(work) }
            }

            @MainActor
            func drain() {
                while true {
                    let pending = lock.withLock { queue -> [@MainActor @Sendable () -> Void] in
                        let items = queue
                        queue.removeAll()
                        return items
                    }
                    if pending.isEmpty { break }
                    for work in pending {
                        work()
                    }
                }
            }
        }

        let suiteName = "com.itrackpad.desktop.tests.earlyl2cap.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let clock = ManualClock()
        let wakeCenter = NotificationCenter()
        let transport = MockBLETransport(initialBluetoothState: .authorized)
        let store = PairedDeviceStore(userDefaults: defaults)
        let scheduler = DeferredMainActorScheduler()
        let deliveredFrames = OSAllocatedUnfairLock<[TouchFrame]>(initialState: [])

        let coordinator = BluetoothConnectionCoordinator(
            transport: transport,
            pairedDeviceStore: store,
            configuration: BluetoothCoordinatorConfiguration(
                maintenanceInterval: 0,
                observeSystemWakeNotifications: false
            ),
            onTouchFrame: { frame in
                deliveredFrames.withLock { $0.append(frame) }
            },
            now: { clock.now() },
            wakeNotificationCenter: wakeCenter,
            scheduleMainActor: { work in
                scheduler.enqueue(work)
            }
        )
        defer { coordinator.stop() }

        let phoneID = UUID()
        let expectedHandshake = Handshake(
            protocolVersion: 1,
            surfaceWidthTenthsMM: 1470,
            surfaceHeightTenthsMM: 680,
            capabilities: [.proMotion120Hz, .haptics, .orientationFlip, .encryptedL2CAP]
        )
        let earlyTouchFrame = TouchFrame(
            sequence: 1,
            timestampMicroseconds: 8_333,
            flags: [.coalesced, .landscape],
            touches: [TouchSample(id: 1, phase: .began, x: 10_000, y: 20_000)]
        )
        let liveTouchFrame = TouchFrame(
            sequence: 2,
            timestampMicroseconds: 16_666,
            flags: [.coalesced, .landscape],
            touches: [TouchSample(id: 1, phase: .moved, x: 12_000, y: 20_000)]
        )

        var receivedHandshake: Handshake?
        coordinator.onHandshake = { _, hs in
            receivedHandshake = hs
        }

        coordinator.start()
        coordinator.connect(id: phoneID)

        let handshakeBytes = try ProtocolCodec.encode(.handshake(expectedHandshake))
        let earlyFrameBytes = try ProtocolCodec.encode(.touchFrame(earlyTouchFrame))
        let splitIndex = earlyFrameBytes.count / 2
        let earlyChunk = handshakeBytes + earlyFrameBytes.prefix(splitIndex)
        let completionChunk = earlyFrameBytes.dropFirst(splitIndex) + (try ProtocolCodec.encode(.touchFrame(liveTouchFrame)))

        // Simulate L2CAP stream thread delivering .handshake + partial TouchFrame BEFORE @MainActor handles didOpenL2CAPChannel
        let backgroundQueue = DispatchQueue(label: "com.itrackpad.desktop.tests.earlyl2cap.bg")
        await withCheckedContinuation { continuation in
            backgroundQueue.async {
                transport.simulateConnectSuccess(id: phoneID, name: "Early Handshake iPhone")
                transport.simulateIncomingData(earlyChunk, from: phoneID)
                continuation.resume()
            }
        }

        // Before MainActor drains, connectionState is still .connecting and no callbacks fired prematurely
        #expect(coordinator.connectionState == .connecting(phoneID))
        #expect(coordinator.lastHandshake == nil)
        #expect(deliveredFrames.withLock { $0.isEmpty })

        // Now @MainActor activates the channel and atomically flushes the buffered early bytes
        scheduler.drain()
        #expect(coordinator.connectionState == .connected(phoneID))
        #expect(coordinator.lastHandshake == expectedHandshake)
        #expect(receivedHandshake == expectedHandshake)

        // Remaining half of split TouchFrame + live TouchFrame arrive afterward and decode in exact order
        await withCheckedContinuation { continuation in
            backgroundQueue.async {
                transport.simulateIncomingData(Data(completionChunk), from: phoneID)
                continuation.resume()
            }
        }

        #expect(deliveredFrames.withLock { $0 } == [earlyTouchFrame, liveTouchFrame])

        // Also verify rejected/disconnected connection drops buffered early chunks without firing callbacks
        let rejectedID = UUID()
        coordinator.disconnect()
        coordinator.connect(id: rejectedID)
        await withCheckedContinuation { continuation in
            backgroundQueue.async {
                transport.simulateConnectSuccess(id: rejectedID, name: "Cancelled iPhone")
                transport.simulateIncomingData(handshakeBytes, from: rejectedID)
                continuation.resume()
            }
        }
        coordinator.disconnect()
        scheduler.drain()
        #expect(coordinator.connectionState == .scanning)
        #expect(transport.disconnectCalls.contains(rejectedID))
    }

    @Test("Clearing pending connects on poweredOff, disconnect, and forget prevents stale connect on power-on")
    func poweredOffWithDisconnectOrForgetDoesNotTriggerStaleConnectOnPowerOn() {
        let firstID = UUID()
        let harness = makeHarness(
            bluetoothState: .authorized,
            seedDevices: [PairedDevice(id: firstID, name: "Primary iPhone")],
            lastConnectedID: firstID
        )
        defer { harness.cleanup() }

        // Auto-reconnect starts while radio is authorized, then Bluetooth powers off before L2CAP opens
        harness.coordinator.start()
        #expect(harness.transport.connectCalls == [firstID])
        #expect(harness.coordinator.connectionState == .connecting(firstID))

        harness.transport.simulateBluetoothStateChange(.poweredOff)
        #expect(harness.coordinator.connectionState == .disconnected)
        #expect(harness.transport.disconnectCalls == [firstID])

        // Explicit disconnect() while already .disconnected still suppresses stale auto-reconnect on future power-on
        harness.coordinator.disconnect()
        #expect(harness.coordinator.isAutoReconnectSuppressed)

        harness.transport.simulateBluetoothStateChange(.authorized)
        #expect(harness.coordinator.connectionState == .scanning)
        #expect(harness.transport.connectCalls == [firstID])

        // Repeat with forgetDevice(id:) while poweredOff
        let secondID = UUID()
        harness.store.addOrUpdatePaired(PairedDevice(id: secondID, name: "Secondary iPhone"))
        harness.store.markConnected(secondID, at: harness.clock.now())
        harness.coordinator.connect(id: secondID)
        #expect(harness.transport.connectCalls == [firstID, secondID])

        harness.transport.simulateBluetoothStateChange(.poweredOff)
        #expect(harness.coordinator.connectionState == .disconnected)
        #expect(harness.transport.disconnectCalls == [firstID, secondID])

        harness.coordinator.forgetDevice(id: secondID)
        #expect(!harness.store.isPaired(secondID))

        harness.transport.simulateBluetoothStateChange(.authorized)
        #expect(harness.coordinator.connectionState == .scanning)
        #expect(harness.transport.connectCalls == [firstID, secondID])
    }

    @Test("Rapid disconnect or forget followed by reconnect absorbs delayed didDisconnect for the same UUID")
    func rapidDisconnectOrForgetThenReconnectAbsorbsDelayedDidDisconnect() throws {
        let phoneID = UUID()
        let harness = makeHarness(
            seedDevices: [PairedDevice(id: phoneID, name: "Jason's iPhone")],
            lastConnectedID: phoneID
        )
        defer { harness.cleanup() }

        harness.coordinator.start()
        harness.transport.simulateConnectSuccess(id: phoneID, name: "Jason's iPhone")
        #expect(harness.coordinator.connectionState == .connected(phoneID))

        // Rapid disconnect() -> immediate connect(sameID) before delayed didDisconnect(sameID) arrives
        harness.coordinator.disconnect()
        #expect(harness.coordinator.connectionState == .scanning)
        let firstAttempt = harness.transport.lastAttemptID(for: phoneID)
        harness.coordinator.connect(id: phoneID)
        #expect(harness.coordinator.connectionState == .connecting(phoneID))
        let secondAttempt = harness.transport.lastAttemptID(for: phoneID)
        #expect(secondAttempt > firstAttempt)

        // Delayed didDisconnect from the cancelled session must be absorbed cleanly
        harness.transport.simulateDidDisconnect(
            id: phoneID,
            errorDescription: "Previous session closed",
            attemptID: firstAttempt
        )
        #expect(harness.coordinator.connectionState == .connecting(phoneID))
        #expect(harness.coordinator.lastErrorMessage == nil)

        // New session succeeds cleanly
        harness.transport.clearSentPayloads()
        harness.transport.simulateConnectSuccess(id: phoneID, name: "Jason's iPhone", attemptID: secondAttempt)
        #expect(harness.coordinator.connectionState == .connected(phoneID))
        let prefsSent = try harness.transport.decodedSentMessages()
        #expect(prefsSent.count == 1)

        // Genuine unexpected disconnect on the active session is NOT swallowed
        harness.transport.simulateDidDisconnect(id: phoneID, errorDescription: "Link lost", attemptID: secondAttempt)
        #expect(harness.coordinator.connectionState == .scanning)
        #expect(harness.coordinator.lastErrorMessage == "Link lost")

        // Rapid forgetDevice(sameID) -> immediate connect(sameID) -> delayed didDisconnect -> re-pair succeeds
        harness.coordinator.connect(id: phoneID)
        let thirdAttempt = harness.transport.lastAttemptID(for: phoneID)
        harness.transport.simulateConnectSuccess(id: phoneID, name: "Jason's iPhone", attemptID: thirdAttempt)
        #expect(harness.coordinator.connectionState == .connected(phoneID))

        harness.coordinator.forgetDevice(id: phoneID)
        #expect(!harness.store.isPaired(phoneID))
        harness.coordinator.connect(id: phoneID)
        let fourthAttempt = harness.transport.lastAttemptID(for: phoneID)
        #expect(harness.coordinator.connectionState == .connecting(phoneID))

        harness.transport.simulateDidDisconnect(id: phoneID, errorDescription: nil, attemptID: thirdAttempt)
        #expect(harness.coordinator.connectionState == .connecting(phoneID))

        harness.transport.simulateConnectSuccess(id: phoneID, name: "Jason's iPhone", attemptID: fourthAttempt)
        #expect(harness.coordinator.connectionState == .connected(phoneID))
        #expect(harness.store.isPaired(phoneID))
    }

    @Test("Stale in-flight didConnect plus delayed didDisconnect from cancelled attempt do not abort new reconnect")
    func staleInFlightDidConnectAndDelayedDidDisconnectDoNotAbortNewAttempt() throws {
        let phoneID = UUID()
        let harness = makeHarness(
            seedDevices: [PairedDevice(id: phoneID, name: "Jason's iPhone")],
            lastConnectedID: phoneID
        )
        defer { harness.cleanup() }

        harness.coordinator.start()
        let oldAttempt = harness.transport.lastAttemptID(for: phoneID)
        #expect(harness.coordinator.connectionState == .connecting(phoneID))

        // Cancel attempt 1 before its didConnect arrives, then immediately start attempt 2
        harness.coordinator.disconnect()
        harness.coordinator.connect(id: phoneID)
        let newAttempt = harness.transport.lastAttemptID(for: phoneID)
        #expect(newAttempt > oldAttempt)
        #expect(harness.coordinator.connectionState == .connecting(phoneID))

        // Stale didConnect(oldAttempt) followed by delayed didDisconnect(oldAttempt) must BOTH be ignored
        harness.transport.simulateDidConnect(id: phoneID, name: "Stale Name", attemptID: oldAttempt)
        harness.transport.simulateDidDisconnect(
            id: phoneID,
            errorDescription: "Cancelled old session",
            attemptID: oldAttempt
        )
        #expect(harness.coordinator.connectionState == .connecting(phoneID))
        #expect(harness.coordinator.lastErrorMessage == nil)

        // Attempt 2 completes cleanly
        harness.transport.simulateConnectSuccess(id: phoneID, name: "Jason's iPhone", attemptID: newAttempt)
        #expect(harness.coordinator.connectionState == .connected(phoneID))
        let sent = try harness.transport.decodedSentMessages()
        #expect(sent.count == 1)
    }

    @Test("Stale in-flight didFailToOpenL2CAPChannel and didFailToConnect do not abort rapid reconnect")
    func staleInFlightFailuresDoNotAbortRapidReconnect() {
        let phoneID = UUID()
        let harness = makeHarness(
            seedDevices: [PairedDevice(id: phoneID, name: "Jason's iPhone")],
            lastConnectedID: phoneID
        )
        defer { harness.cleanup() }

        harness.coordinator.start()
        let firstAttempt = harness.transport.lastAttemptID(for: phoneID)
        harness.transport.simulateDidConnect(id: phoneID, name: "Jason's iPhone", attemptID: firstAttempt)

        // Rapid disconnect() -> immediate connect(sameID) -> stale didFailToOpenL2CAPChannel(firstAttempt)
        harness.coordinator.disconnect()
        harness.coordinator.connect(id: phoneID)
        let secondAttempt = harness.transport.lastAttemptID(for: phoneID)
        #expect(secondAttempt > firstAttempt)

        harness.transport.simulateDidFailToOpenL2CAPChannel(
            id: phoneID,
            errorDescription: "Old channel cancelled",
            attemptID: firstAttempt
        )
        harness.transport.simulateDidFailToConnect(
            id: phoneID,
            errorDescription: "Old connect aborted",
            attemptID: firstAttempt
        )
        #expect(harness.coordinator.connectionState == .connecting(phoneID))
        #expect(harness.coordinator.lastErrorMessage == nil)

        // Also test rapid forgetDevice(id:) -> connect(sameID) -> stale L2CAP failure
        harness.transport.simulateConnectSuccess(id: phoneID, name: "Jason's iPhone", attemptID: secondAttempt)
        #expect(harness.coordinator.connectionState == .connected(phoneID))

        harness.coordinator.forgetDevice(id: phoneID)
        harness.coordinator.connect(id: phoneID)
        let thirdAttempt = harness.transport.lastAttemptID(for: phoneID)
        #expect(thirdAttempt > secondAttempt)

        harness.transport.simulateDidFailToOpenL2CAPChannel(
            id: phoneID,
            errorDescription: "Forgotten session error",
            attemptID: secondAttempt
        )
        #expect(harness.coordinator.connectionState == .connecting(phoneID))
        #expect(harness.coordinator.lastErrorMessage == nil)

        harness.transport.simulateConnectSuccess(id: phoneID, name: "Jason's iPhone", attemptID: thirdAttempt)
        #expect(harness.coordinator.connectionState == .connected(phoneID))
        #expect(harness.store.isPaired(phoneID))
    }

    @Test("Stale attempt L2CAP bytes and queued MainActor control updates are ignored after rapid reconnect")
    func staleAttemptL2CAPDataAndQueuedControlUpdatesAreIgnoredAfterRapidReconnect() throws {
        final class DeferredMainActorScheduler: @unchecked Sendable {
            private let lock = OSAllocatedUnfairLock<[@MainActor @Sendable () -> Void]>(initialState: [])

            func enqueue(_ work: @escaping @MainActor @Sendable () -> Void) {
                lock.withLock { $0.append(work) }
            }

            @MainActor
            func drain() {
                while true {
                    let pending = lock.withLock { queue -> [@MainActor @Sendable () -> Void] in
                        let items = queue
                        queue.removeAll()
                        return items
                    }
                    if pending.isEmpty { break }
                    for work in pending {
                        work()
                    }
                }
            }
        }

        let suiteName = "com.itrackpad.desktop.tests.staledata.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let clock = ManualClock()
        let wakeCenter = NotificationCenter()
        let transport = MockBLETransport(initialBluetoothState: .authorized)
        let store = PairedDeviceStore(userDefaults: defaults)
        let scheduler = DeferredMainActorScheduler()
        let deliveredFrames = OSAllocatedUnfairLock<[TouchFrame]>(initialState: [])

        let coordinator = BluetoothConnectionCoordinator(
            transport: transport,
            pairedDeviceStore: store,
            initialPreferences: DevicePreferences(orientation: .landscape270),
            configuration: BluetoothCoordinatorConfiguration(
                maintenanceInterval: 0,
                observeSystemWakeNotifications: false
            ),
            onTouchFrame: { frame in
                deliveredFrames.withLock { $0.append(frame) }
            },
            now: { clock.now() },
            wakeNotificationCenter: wakeCenter,
            scheduleMainActor: { work in
                scheduler.enqueue(work)
            }
        )
        defer { coordinator.stop() }

        let phoneID = UUID()
        var orientationFlipCallbacks: [LandscapeOrientation] = []
        coordinator.onOrientationFlip = { _, orientation in
            orientationFlipCallbacks.append(orientation)
        }

        // Connect attempt 1
        coordinator.start()
        coordinator.connect(id: phoneID)
        let attempt1 = transport.lastAttemptID(for: phoneID)
        transport.simulateConnectSuccess(id: phoneID, name: "Jason's iPhone", attemptID: attempt1)
        scheduler.drain()
        #expect(coordinator.connectionState == .connected(phoneID))

        // Send a ping on attempt 1 so pendingPings is populated
        let pingToken = try #require(coordinator.sendPing())

        // Attempt 1 receives .orientationFlipRequest(.landscape90) + .pong(pingToken), queuing MainActor control update
        try transport.simulateIncomingMessage(.orientationFlipRequest(.landscape90), from: phoneID, attemptID: attempt1)
        try transport.simulateIncomingMessage(.pong(pingToken), from: phoneID, attemptID: attempt1)

        // BEFORE that queued MainActor update drains, user rapidly disconnects and starts attempt 2!
        coordinator.disconnect()
        coordinator.connect(id: phoneID)
        let attempt2 = transport.lastAttemptID(for: phoneID)
        #expect(attempt2 > attempt1)

        // Late L2CAP bytes from attempt 1 arrive while attempt 2 is connecting -> must NOT enter attempt 2's EarlyBuffer
        let staleTouch1 = TouchFrame(
            sequence: 99,
            timestampMicroseconds: 9_999,
            flags: [.landscape],
            touches: [TouchSample(id: 1, phase: .began, x: 1000, y: 2000)]
        )
        try transport.simulateIncomingMessage(.touchFrame(staleTouch1), from: phoneID, attemptID: attempt1)
        try transport.simulateIncomingMessage(.orientationFlipRequest(.landscape90), from: phoneID, attemptID: attempt1)

        // Drain queued MainActor tasks -> attempt 1's queued control update MUST be ignored
        scheduler.drain()
        #expect(coordinator.devicePreferences.orientation == .landscape270)
        #expect(store.device(id: phoneID)?.orientation == .landscape270)
        #expect(orientationFlipCallbacks.isEmpty)
        #expect(coordinator.lastRTTMilliseconds == nil)

        // Now attempt 2 opens L2CAP and connects -> stale attempt 1 bytes did NOT leak into attempt 2
        transport.simulateConnectSuccess(id: phoneID, name: "Jason's iPhone", attemptID: attempt2)
        scheduler.drain()
        #expect(coordinator.connectionState == .connected(phoneID))
        #expect(deliveredFrames.withLock { $0.isEmpty })

        // Even after attempt 2 is .connected(phoneID), stale attempt 1 L2CAP bytes remain rejected
        try transport.simulateIncomingMessage(.touchFrame(staleTouch1), from: phoneID, attemptID: attempt1)
        try transport.simulateIncomingMessage(.orientationFlipRequest(.landscape90), from: phoneID, attemptID: attempt1)
        scheduler.drain()

        #expect(deliveredFrames.withLock { $0.isEmpty })
        #expect(coordinator.devicePreferences.orientation == .landscape270)
        #expect(orientationFlipCallbacks.isEmpty)

        // Live attempt 2 TouchFrame delivers cleanly
        let liveTouch2 = TouchFrame(
            sequence: 1,
            timestampMicroseconds: 10_000,
            flags: [.landscape],
            touches: [TouchSample(id: 2, phase: .began, x: 5000, y: 6000)]
        )
        try transport.simulateIncomingMessage(.touchFrame(liveTouch2), from: phoneID, attemptID: attempt2)
        #expect(deliveredFrames.withLock { $0 } == [liveTouch2])
    }

    @Test("Pauses BLE scanning when connected unless discovery scanning is enabled, and resumes on disconnect/timeout/forget")
    func discoveryScanningPausesWhileConnectedAndResumesOnDisconnectTimeoutAndForget() {
        let phoneID = UUID()
        let nearbyID = UUID()
        let harness = makeHarness(
            seedDevices: [PairedDevice(id: phoneID, name: "Jason's iPhone")],
            configuration: BluetoothCoordinatorConfiguration(
                nearbyAdvertisementTimeout: 10.0,
                maintenanceInterval: 0,
                heartbeatInterval: 3.0,
                maxMissedHeartbeats: 2,
                rxRateWindow: 1.0,
                observeSystemWakeNotifications: false
            )
        )
        defer { harness.cleanup() }

        // Start while disconnected -> scanning active
        harness.coordinator.start()
        #expect(harness.coordinator.isScanningActive == true)
        #expect(harness.coordinator.isDiscoveryScanningEnabled == false)
        #expect(harness.transport.startScanningCount == 1)
        #expect(harness.transport.stopScanningCount == 0)

        // Toggling discovery scanning while disconnected does not interrupt or duplicate active scanning
        harness.coordinator.setDiscoveryScanningEnabled(true)
        harness.coordinator.setDiscoveryScanningEnabled(false)
        #expect(harness.coordinator.isScanningActive == true)
        #expect(harness.transport.startScanningCount == 1)
        #expect(harness.transport.stopScanningCount == 0)

        // Nearby unpaired device discovered before connecting
        harness.transport.simulateDiscovery(id: nearbyID, name: "Guest iPhone", rssi: -52)
        #expect(harness.coordinator.nearbyDevices.map(\.id) == [nearbyID])

        // While connecting (before L2CAP opens), scanning stays active
        harness.coordinator.connect(id: phoneID)
        #expect(harness.coordinator.connectionState == .connecting(phoneID))
        #expect(harness.coordinator.isScanningActive == true)
        #expect(harness.transport.stopScanningCount == 0)

        // Opening L2CAP with discovery disabled pauses scanning and clears stale nearby entries
        harness.transport.simulateConnectSuccess(id: phoneID, name: "Jason's iPhone")
        #expect(harness.coordinator.connectionState == .connected(phoneID))
        #expect(harness.coordinator.isScanningActive == false)
        #expect(harness.transport.startScanningCount == 1)
        #expect(harness.transport.stopScanningCount == 1)
        #expect(harness.coordinator.nearbyDevices.isEmpty)

        // Late in-flight advertisement arriving while paused must not re-populate nearbyDevices
        harness.transport.simulateDiscovery(id: nearbyID, name: "Guest iPhone", rssi: -50)
        #expect(harness.coordinator.nearbyDevices.isEmpty)

        // System wake while connected and discovery disabled must NOT restart idle scanning
        harness.coordinator.handleSystemWake()
        #expect(harness.coordinator.isScanningActive == false)
        #expect(harness.transport.startScanningCount == 1)
        #expect(harness.transport.stopScanningCount == 1)

        // Enabling discovery scanning while connected resumes scanning idempotently
        harness.coordinator.setDiscoveryScanningEnabled(true)
        harness.coordinator.setDiscoveryScanningEnabled(true)
        #expect(harness.coordinator.isDiscoveryScanningEnabled == true)
        #expect(harness.coordinator.isScanningActive == true)
        #expect(harness.transport.startScanningCount == 2)
        #expect(harness.transport.stopScanningCount == 1)

        // Disabling discovery scanning while connected pauses scanning idempotently
        harness.coordinator.setDiscoveryScanningEnabled(false)
        harness.coordinator.setDiscoveryScanningEnabled(false)
        #expect(harness.coordinator.isDiscoveryScanningEnabled == false)
        #expect(harness.coordinator.isScanningActive == false)
        #expect(harness.transport.startScanningCount == 2)
        #expect(harness.transport.stopScanningCount == 2)

        // 1) Unexpected disconnect resumes scanning immediately
        harness.transport.simulateDidDisconnect(id: phoneID, errorDescription: "Link lost")
        #expect(harness.coordinator.connectionState == .scanning)
        #expect(harness.coordinator.isScanningActive == true)
        #expect(harness.transport.startScanningCount == 3)
        #expect(harness.transport.stopScanningCount == 2)

        // System wake while disconnected refreshes scanning
        harness.coordinator.handleSystemWake()
        #expect(harness.transport.startScanningCount == 4)

        // 2) Reconnect -> pause -> explicit disconnect() resumes scanning immediately
        harness.coordinator.connect(id: phoneID)
        harness.transport.simulateConnectSuccess(id: phoneID, name: "Jason's iPhone")
        #expect(harness.coordinator.isScanningActive == false)
        #expect(harness.transport.stopScanningCount == 3)

        harness.coordinator.disconnect()
        #expect(harness.coordinator.connectionState == .scanning)
        #expect(harness.coordinator.isScanningActive == true)
        #expect(harness.transport.startScanningCount == 5)

        // 3) Reconnect -> pause -> heartbeat timeout resumes scanning immediately
        harness.coordinator.connect(id: phoneID)
        harness.transport.simulateConnectSuccess(id: phoneID, name: "Jason's iPhone")
        #expect(harness.coordinator.isScanningActive == false)
        #expect(harness.transport.stopScanningCount == 4)

        harness.clock.advance(by: 3.0)
        harness.coordinator.performMaintenanceTick() // ping #1
        harness.clock.advance(by: 3.0)
        harness.coordinator.performMaintenanceTick() // missed 1, ping #2
        harness.clock.advance(by: 3.0)
        harness.coordinator.performMaintenanceTick() // missed 2 -> timeout
        #expect(harness.coordinator.connectionState == .scanning)
        #expect(harness.coordinator.isScanningActive == true)
        #expect(harness.transport.startScanningCount == 6)

        // 4) Reconnect -> pause -> forgetDevice(id:) resumes scanning immediately
        harness.coordinator.connect(id: phoneID)
        harness.transport.simulateConnectSuccess(id: phoneID, name: "Jason's iPhone")
        #expect(harness.coordinator.isScanningActive == false)
        #expect(harness.transport.stopScanningCount == 5)

        harness.coordinator.forgetDevice(id: phoneID)
        #expect(harness.coordinator.connectionState == .scanning)
        #expect(harness.coordinator.isScanningActive == true)
        #expect(harness.transport.startScanningCount == 7)
    }
}
