// Copyright (c) 2026 iTrackpad contributors. MIT License.

import CoreBluetooth
import Foundation
import Testing
@testable import iTrackpadDesktopBluetooth

@Suite("CoreBluetoothCentralStateMachine")
struct CoreBluetoothTransportStateTests {
    @Test("Preserves pendingConnect across transient unknown and resetting transitions until poweredOn")
    func preservesPendingConnectAcrossUnknownAndResetting() {
        var machine = CentralTransportStateMachine()
        machine.wantsScan = true

        let targetID = UUID()
        let attemptID: UInt64 = 42

        // Connect requested before CoreBluetooth finishes initializing (.unknown) -> deferred
        let firstDecision = machine.requestConnect(id: targetID, attemptID: attemptID, centralState: .unknown)
        #expect(firstDecision == .deferred)
        #expect(machine.pendingConnect == CentralTransportStateMachine.PendingConnectRequest(id: targetID, attemptID: attemptID))

        // Transient .unknown state update keeps pendingConnect intact
        let unknownAction = machine.handleStateUpdate(centralState: .unknown)
        #expect(unknownAction == .transientUnknown)
        #expect(machine.pendingConnect == CentralTransportStateMachine.PendingConnectRequest(id: targetID, attemptID: attemptID))

        // Transient .resetting state update also preserves pendingConnect
        let resettingAction = machine.handleStateUpdate(centralState: .resetting)
        #expect(resettingAction == .resetting(disconnectedActive: nil))
        #expect(machine.pendingConnect == CentralTransportStateMachine.PendingConnectRequest(id: targetID, attemptID: attemptID))

        // Once .poweredOn arrives, pendingConnect is handed back with its original attemptID
        let poweredOnAction = machine.handleStateUpdate(centralState: .poweredOn)
        #expect(
            poweredOnAction
                == .poweredOn(
                    shouldScan: true,
                    pendingConnect: CentralTransportStateMachine.PendingConnectRequest(id: targetID, attemptID: attemptID)
                )
        )
    }

    @Test("Resetting clears active connection while preserving pending connect for next poweredOn")
    func resettingClearsActiveAndKeepsQueuedPendingConnect() {
        var machine = CentralTransportStateMachine()
        let activeID = UUID()
        let queuedID = UUID()

        _ = machine.beginAttempt(id: activeID, attemptID: 1)
        let queuedDecision = machine.requestConnect(id: queuedID, attemptID: 2, centralState: .resetting)
        #expect(queuedDecision == .deferred)

        let resettingAction = machine.handleStateUpdate(centralState: .resetting)
        #expect(
            resettingAction
                == .resetting(
                    disconnectedActive: CentralTransportStateMachine.PendingConnectRequest(id: activeID, attemptID: 1)
                )
        )
        #expect(machine.activeConnection == nil)
        #expect(machine.pendingConnect == CentralTransportStateMachine.PendingConnectRequest(id: queuedID, attemptID: 2))

        let poweredOnAction = machine.handleStateUpdate(centralState: .poweredOn)
        #expect(
            poweredOnAction
                == .poweredOn(
                    shouldScan: false,
                    pendingConnect: CentralTransportStateMachine.PendingConnectRequest(id: queuedID, attemptID: 2)
                )
        )
    }

    @Test("Terminal non-powered states clear pendingConnect and fail new connect requests immediately")
    func terminalStatesClearPendingConnect() {
        for terminalState in [CBManagerState.poweredOff, .unauthorized, .unsupported] {
            var machine = CentralTransportStateMachine()
            let targetID = UUID()

            #expect(machine.requestConnect(id: targetID, attemptID: 10, centralState: .unknown) == .deferred)
            let action = machine.handleStateUpdate(centralState: terminalState)
            #expect(action == .terminalUnavailable(disconnectedActive: nil))
            #expect(machine.pendingConnect == nil)

            // Subsequent poweredOn must NOT execute a stale connect
            #expect(machine.handleStateUpdate(centralState: .poweredOn) == .poweredOn(shouldScan: false, pendingConnect: nil))

            // New connect request while in terminal state fails immediately without queuing
            let immediateDecision = machine.requestConnect(id: targetID, attemptID: 11, centralState: terminalState)
            #expect(immediateDecision == .failImmediately("Bluetooth is not powered on"))
            #expect(machine.pendingConnect == nil)
        }
    }

    @Test("Attempt IDs and serialized cancel-to-reconnect disambiguate cancelled and active attempts")
    func attemptIDsDisambiguateCancelledAndActiveAttempts() {
        var machine = CentralTransportStateMachine()
        let phoneID = UUID()

        // Start attempt 1, then cancel while peripheral is connected (expectsDisconnectCallback == true)
        _ = machine.beginAttempt(id: phoneID, attemptID: 1)
        let cancelled = machine.recordCancel(for: phoneID, expectsDisconnectCallback: true)
        #expect(cancelled == CentralTransportStateMachine.PendingConnectRequest(id: phoneID, attemptID: 1))

        // Rapid reconnect to same UUID while attempt 1 cancellation is still in flight defers attempt 2
        let reconnectDecision = machine.requestConnect(id: phoneID, attemptID: 2, centralState: .poweredOn)
        #expect(reconnectDecision == .deferred)
        #expect(machine.pendingConnect == CentralTransportStateMachine.PendingConnectRequest(id: phoneID, attemptID: 2))

        // Delayed didDisconnect resolves attempt 1 and dispatches deferred attempt 2
        let disconnectResolution = machine.resolveDidDisconnect(for: phoneID)
        #expect(
            disconnectResolution
                == CentralTransportStateMachine.DisconnectResolution(
                    attemptID: 1,
                    nextPendingConnect: CentralTransportStateMachine.PendingConnectRequest(id: phoneID, attemptID: 2)
                )
        )

        // Start attempt 2, verify connecting -> streaming, then disconnect attempt 2
        _ = machine.beginAttempt(id: phoneID, attemptID: 2)
        #expect(
            machine.activeConnection
                == CentralTransportStateMachine.ActiveConnection(id: phoneID, attemptID: 2, phase: .connecting)
        )
        #expect(machine.resolveDidConnect(for: phoneID) == 2)
        #expect(
            machine.resolveDidDisconnect(for: phoneID)
                == CentralTransportStateMachine.DisconnectResolution(attemptID: 2, nextPendingConnect: nil)
        )
        #expect(machine.activeConnection == nil)
    }

    @Test("Serialized cancel resolving via didFailToConnect dispatches deferred attempt and avoids ghost cancellations")
    func serializedCancelResolvesViaDidFailToConnectAndAvoidsGhostCancellations() {
        var machine = CentralTransportStateMachine()
        let phoneID = UUID()

        // Attempt 1 cancelled while .connecting, then attempt 2 requested while cancellation pending
        _ = machine.beginAttempt(id: phoneID, attemptID: 1)
        _ = machine.recordCancel(for: phoneID, expectsDisconnectCallback: true)
        #expect(machine.requestConnect(id: phoneID, attemptID: 2, centralState: .poweredOn) == .deferred)

        // If CoreBluetooth emits didFailToConnect for attempt 1, it resolves attempt 1 and hands back attempt 2
        let failResolution = machine.resolveDidFailToConnect(for: phoneID)
        #expect(
            failResolution
                == CentralTransportStateMachine.DisconnectResolution(
                    attemptID: 1,
                    nextPendingConnect: CentralTransportStateMachine.PendingConnectRequest(id: phoneID, attemptID: 2)
                )
        )

        // Cancelling when peripheral.state == .disconnected (expectsDisconnectCallback == false) leaves no ghost entry
        _ = machine.beginAttempt(id: phoneID, attemptID: 2)
        _ = machine.recordCancel(for: phoneID, expectsDisconnectCallback: false)
        #expect(!machine.hasPendingCancellation(for: phoneID))
        #expect(machine.requestConnect(id: phoneID, attemptID: 3, centralState: .poweredOn) == .initiateNow)
    }

    @Test("GATT and L2CAP callbacks are strictly gated by ConnectionPhase")
    func phaseGatesGATTAndL2CAPCallbacks() {
        var machine = CentralTransportStateMachine()
        let phoneID = UUID()

        _ = machine.beginAttempt(id: phoneID, attemptID: 7)

        // Cannot advance GATT or open L2CAP before didConnect moves phase out of .connecting
        let advancedTooEarly = machine.advancePhase(
            for: phoneID,
            from: .discoveringServices,
            to: .discoveringCharacteristics
        )
        #expect(!advancedTooEarly)
        #expect(machine.resolveDidOpenL2CAP(for: phoneID) == nil)
        #expect(machine.resolveFailToOpenL2CAP(for: phoneID, expectedPhase: .readingPSM) == nil)

        // Normal progression: connecting -> discoveringServices -> discoveringCharacteristics -> readingPSM -> openingL2CAP -> streaming
        #expect(machine.resolveDidConnect(for: phoneID) == 7)
        #expect(machine.activeConnection?.phase == .discoveringServices)

        // Duplicate didConnect or out-of-phase failure is rejected
        #expect(machine.resolveDidConnect(for: phoneID) == nil)
        #expect(machine.resolveDidFailToConnect(for: phoneID) == nil)
        #expect(machine.resolveFailToOpenL2CAP(for: phoneID, expectedPhase: .openingL2CAP) == nil)

        let movedToChars = machine.advancePhase(
            for: phoneID,
            from: .discoveringServices,
            to: .discoveringCharacteristics
        )
        let movedToPSM = machine.advancePhase(
            for: phoneID,
            from: .discoveringCharacteristics,
            to: .readingPSM
        )
        let movedToOpenL2CAP = machine.advancePhase(
            for: phoneID,
            from: .readingPSM,
            to: .openingL2CAP
        )
        #expect(movedToChars)
        #expect(movedToPSM)
        #expect(movedToOpenL2CAP)

        // Out-of-phase GATT failure in .openingL2CAP is rejected
        #expect(machine.resolveFailToOpenL2CAP(for: phoneID, expectedPhase: .discoveringServices) == nil)
        #expect(machine.resolveDidOpenL2CAP(for: phoneID) == 7)
        #expect(machine.activeConnection?.phase == .streaming)

        // Duplicate didOpen while already .streaming is rejected
        #expect(machine.resolveDidOpenL2CAP(for: phoneID) == nil)
    }
}
