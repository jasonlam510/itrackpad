// Copyright (c) 2026 iTrackpad contributors. MIT License.

import CoreBluetooth
import Foundation
import os
import Testing
@testable import iTrackpadDesktopBluetooth

@Suite("PermissionsMonitor")
@MainActor
struct PermissionsMonitorTests {
    @Test("PermissionStatus.allReady requires both Accessibility and authorized Bluetooth")
    func permissionStatusReadinessMatrix() {
        for btState in BluetoothAuthorizationState.allCases {
            let withoutAX = PermissionStatus(accessibilityGranted: false, bluetoothState: btState)
            #expect(!withoutAX.allReady)

            let withAX = PermissionStatus(accessibilityGranted: true, bluetoothState: btState)
            #expect(withAX.bluetoothReady == (btState == .authorized))
            #expect(withAX.allReady == (btState == .authorized))
        }
    }

    @Test("BluetoothAuthorizationState maps CBManagerAuthorization and CBManagerState accurately")
    func coreBluetoothMapping() {
        #expect(BluetoothAuthorizationState.from(authorization: .allowedAlways) == .authorized)
        #expect(BluetoothAuthorizationState.from(authorization: .denied) == .denied)
        #expect(BluetoothAuthorizationState.from(authorization: .restricted) == .restricted)
        #expect(BluetoothAuthorizationState.from(authorization: .notDetermined) == .notDetermined)

        #expect(BluetoothAuthorizationState.from(centralState: .poweredOn, authorization: .allowedAlways) == .authorized)
        #expect(BluetoothAuthorizationState.from(centralState: .poweredOff, authorization: .allowedAlways) == .poweredOff)
        #expect(BluetoothAuthorizationState.from(centralState: .unsupported, authorization: .allowedAlways) == .unsupported)
        #expect(BluetoothAuthorizationState.from(centralState: .unauthorized, authorization: .denied) == .denied)
        #expect(BluetoothAuthorizationState.from(centralState: .unauthorized, authorization: .restricted) == .restricted)
        #expect(BluetoothAuthorizationState.from(centralState: .unknown, authorization: .notDetermined) == .notDetermined)
        #expect(BluetoothAuthorizationState.from(centralState: .resetting, authorization: .allowedAlways) == .authorized)
    }

    @Test("System Settings deep links target Accessibility and Bluetooth panes")
    func systemSettingsDeepLinks() {
        #expect(
            SystemPermissionsMonitor.accessibilitySettingsURL.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )
        #expect(
            SystemPermissionsMonitor.bluetoothSettingsURL.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth"
        )

        var openedURLs: [URL] = []
        let monitor = SystemPermissionsMonitor(
            checkAccessibility: { false },
            requestAccessibility: { false },
            checkBluetoothAuthorization: { .notDetermined },
            openURL: { url in
                openedURLs.append(url)
                return true
            }
        )

        #expect(monitor.openAccessibilitySettings())
        #expect(monitor.openBluetoothSettings())
        #expect(openedURLs == [
            SystemPermissionsMonitor.accessibilitySettingsURL,
            SystemPermissionsMonitor.bluetoothSettingsURL,
        ])
    }

    @Test("requestAccessibilityPrompt and refresh update status and notify observers")
    func promptAndRefreshFlow() {
        let axState = OSAllocatedUnfairLock(initialState: false)
        let btState = OSAllocatedUnfairLock<BluetoothAuthorizationState>(initialState: .denied)
        let promptCallCount = OSAllocatedUnfairLock(initialState: 0)

        let monitor = SystemPermissionsMonitor(
            checkAccessibility: { axState.withLock { $0 } },
            requestAccessibility: {
                promptCallCount.withLock { $0 += 1 }
                return axState.withLock { $0 }
            },
            checkBluetoothAuthorization: { btState.withLock { $0 } },
            openURL: { _ in true }
        )

        var observedChanges: [PermissionStatus] = []
        monitor.onStatusChange = { observedChanges.append($0) }

        #expect(!monitor.status.allReady)
        #expect(!monitor.requestAccessibilityPrompt())
        #expect(promptCallCount.withLock { $0 } == 1)
        #expect(observedChanges.isEmpty)

        // Accessibility is granted by user in System Settings
        axState.withLock { $0 = true }
        let refreshedAfterAX = monitor.refresh()
        #expect(refreshedAfterAX.accessibilityGranted)
        #expect(!refreshedAfterAX.allReady)

        // Transport reported denied earlier, then TCC flips to authorized
        monitor.updateBluetoothState(.denied)
        btState.withLock { $0 = .authorized }
        let refreshedAfterBT = monitor.refresh()
        #expect(refreshedAfterBT.allReady)
        #expect(observedChanges.last?.allReady == true)

        // Radio poweredOff remains reported even when TCC is authorized
        monitor.updateBluetoothState(.poweredOff)
        let afterPowerOff = monitor.refresh()
        #expect(afterPowerOff.bluetoothState == .poweredOff)
        #expect(!afterPowerOff.allReady)
    }

    @Test("Polling automatically detects newly granted permissions and stops cleanly")
    func pollingAutoClearsGate() async {
        let axState = OSAllocatedUnfairLock(initialState: false)
        let btState = OSAllocatedUnfairLock<BluetoothAuthorizationState>(initialState: .notDetermined)

        let monitor = SystemPermissionsMonitor(
            defaultPollInterval: .milliseconds(15),
            checkAccessibility: { axState.withLock { $0 } },
            requestAccessibility: { false },
            checkBluetoothAuthorization: { btState.withLock { $0 } },
            openURL: { _ in true }
        )

        #expect(!monitor.status.allReady)
        monitor.startPolling(interval: .milliseconds(15))
        #expect(monitor.isPolling)

        axState.withLock { $0 = true }
        btState.withLock { $0 = .authorized }

        for _ in 0..<40 {
            if monitor.status.allReady {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }

        #expect(monitor.status.allReady)
        monitor.stopPolling()
        #expect(!monitor.isPolling)
    }
}
