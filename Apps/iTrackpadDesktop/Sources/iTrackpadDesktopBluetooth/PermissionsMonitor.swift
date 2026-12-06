// Copyright (c) 2026 iTrackpad contributors. MIT License.

import AppKit
import ApplicationServices
import CoreBluetooth
import Foundation
import Observation
import os

/// Effective Bluetooth authorization and radio power state on macOS.
public enum BluetoothAuthorizationState: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    case authorized
    case denied
    case restricted
    case notDetermined
    case poweredOff
    case unsupported

    /// Maps `CBManagerAuthorization` into ``BluetoothAuthorizationState``.
    public static func from(authorization: CBManagerAuthorization) -> BluetoothAuthorizationState {
        switch authorization {
        case .allowedAlways:
            return .authorized
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    /// Maps live `CBCentralManager` radio state and TCC authorization into ``BluetoothAuthorizationState``.
    public static func from(
        centralState: CBManagerState,
        authorization: CBManagerAuthorization = CBManager.authorization
    ) -> BluetoothAuthorizationState {
        switch centralState {
        case .unsupported:
            return .unsupported
        case .poweredOff:
            return .poweredOff
        case .poweredOn:
            return .authorized
        case .unauthorized:
            return authorization == .restricted ? .restricted : .denied
        case .unknown, .resetting:
            return from(authorization: authorization)
        @unknown default:
            return from(authorization: authorization)
        }
    }
}

/// Combined Accessibility and Bluetooth permission snapshot for the **Paired Devices** permission gate.
public struct PermissionStatus: Sendable, Equatable, Hashable {
    public var accessibilityGranted: Bool
    public var bluetoothState: BluetoothAuthorizationState

    /// Whether Bluetooth is authorized and powered on.
    public var bluetoothReady: Bool {
        bluetoothState == .authorized
    }

    /// Whether both Accessibility and Bluetooth are ready for **iTrackpad Desktop** to operate.
    public var allReady: Bool {
        accessibilityGranted && bluetoothState == .authorized
    }

    /// Creates a permission status snapshot.
    public init(accessibilityGranted: Bool, bluetoothState: BluetoothAuthorizationState) {
        self.accessibilityGranted = accessibilityGranted
        self.bluetoothState = bluetoothState
    }
}

/// Abstraction for monitoring and requesting macOS Accessibility and Bluetooth permissions.
@MainActor
public protocol PermissionsMonitoring: AnyObject {
    var status: PermissionStatus { get }
    var isPolling: Bool { get }

    @discardableResult
    func refresh() -> PermissionStatus

    func updateBluetoothState(_ state: BluetoothAuthorizationState)

    @discardableResult
    func requestAccessibilityPrompt() -> Bool

    @discardableResult
    func openAccessibilitySettings() -> Bool

    @discardableResult
    func openBluetoothSettings() -> Bool

    func startPolling(interval: Duration?)
    func stopPolling()
}

extension PermissionsMonitoring {
    /// Starts polling using the monitor's default cadence.
    public func startPolling() {
        startPolling(interval: nil)
    }
}

/// Monitors macOS Accessibility (`AXIsProcessTrusted`) and Bluetooth authorization state, with deep links and polling.
@MainActor
@Observable
public final class SystemPermissionsMonitor: PermissionsMonitoring {
    /// macOS System Settings deep link to Privacy & Security -> Accessibility.
    public static let accessibilitySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    )!

    /// macOS System Settings deep link to Privacy & Security -> Bluetooth.
    public static let bluetoothSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth"
    )!

    /// Current Accessibility and Bluetooth readiness status.
    public private(set) var status: PermissionStatus

    /// Whether periodic permission polling is currently active.
    public private(set) var isPolling: Bool = false

    /// Invoked on the main actor whenever ``status`` changes.
    @ObservationIgnored public var onStatusChange: (@MainActor (PermissionStatus) -> Void)?

    @ObservationIgnored private let defaultPollInterval: Duration
    @ObservationIgnored private let checkAccessibility: @Sendable () -> Bool
    @ObservationIgnored private let requestAccessibility: @Sendable () -> Bool
    @ObservationIgnored private let checkBluetoothAuthorization: @Sendable () -> BluetoothAuthorizationState
    @ObservationIgnored private let openURL: @MainActor (URL) -> Bool

    @ObservationIgnored private var reportedBluetoothState: BluetoothAuthorizationState?
    @ObservationIgnored private var lastSystemBluetoothAuthorization: BluetoothAuthorizationState

    @ObservationIgnored nonisolated private let pollingTaskLock = OSAllocatedUnfairLock<Task<Void, Never>?>(
        initialState: nil
    )

    /// Creates a system permissions monitor using real macOS APIs by default.
    public init(
        defaultPollInterval: Duration = .seconds(1),
        checkAccessibility: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
        requestAccessibility: @escaping @Sendable () -> Bool = {
            AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        },
        checkBluetoothAuthorization: @escaping @Sendable () -> BluetoothAuthorizationState = {
            SystemPermissionsMonitor.currentSystemBluetoothAuthorization()
        },
        openURL: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) {
        self.defaultPollInterval = defaultPollInterval
        self.checkAccessibility = checkAccessibility
        self.requestAccessibility = requestAccessibility
        self.checkBluetoothAuthorization = checkBluetoothAuthorization
        self.openURL = openURL

        let initialBluetooth = checkBluetoothAuthorization()
        self.lastSystemBluetoothAuthorization = initialBluetooth
        self.status = PermissionStatus(
            accessibilityGranted: checkAccessibility(),
            bluetoothState: initialBluetooth
        )
    }

    deinit {
        let task = pollingTaskLock.withLock { current -> Task<Void, Never>? in
            let existing = current
            current = nil
            return existing
        }
        task?.cancel()
    }

    /// Reads the process's current TCC Bluetooth authorization without instantiating a `CBCentralManager`.
    public nonisolated static func currentSystemBluetoothAuthorization() -> BluetoothAuthorizationState {
        BluetoothAuthorizationState.from(authorization: CBManager.authorization)
    }

    /// Re-evaluates Accessibility and Bluetooth status and returns the updated ``PermissionStatus``.
    @discardableResult
    public func refresh() -> PermissionStatus {
        let currentSystemAuth = checkBluetoothAuthorization()
        if currentSystemAuth != lastSystemBluetoothAuthorization {
            lastSystemBluetoothAuthorization = currentSystemAuth
            if reportedBluetoothState != .poweredOff && reportedBluetoothState != .unsupported {
                reportedBluetoothState = nil
            }
        }

        let resolvedBluetooth = reportedBluetoothState ?? currentSystemAuth
        let nextStatus = PermissionStatus(
            accessibilityGranted: checkAccessibility(),
            bluetoothState: resolvedBluetooth
        )
        applyStatus(nextStatus)
        return status
    }

    /// Updates the Bluetooth state reported by the BLE central transport.
    public func updateBluetoothState(_ state: BluetoothAuthorizationState) {
        reportedBluetoothState = state
        lastSystemBluetoothAuthorization = checkBluetoothAuthorization()
        let nextStatus = PermissionStatus(
            accessibilityGranted: checkAccessibility(),
            bluetoothState: state
        )
        applyStatus(nextStatus)
    }

    /// Triggers the macOS Accessibility trust prompt if not yet trusted and updates ``status``.
    @discardableResult
    public func requestAccessibilityPrompt() -> Bool {
        let granted = requestAccessibility()
        let nextStatus = PermissionStatus(
            accessibilityGranted: granted || checkAccessibility(),
            bluetoothState: status.bluetoothState
        )
        applyStatus(nextStatus)
        return nextStatus.accessibilityGranted
    }

    /// Opens System Settings directly to Privacy & Security -> Accessibility.
    @discardableResult
    public func openAccessibilitySettings() -> Bool {
        openURL(Self.accessibilitySettingsURL)
    }

    /// Opens System Settings directly to Privacy & Security -> Bluetooth.
    @discardableResult
    public func openBluetoothSettings() -> Bool {
        openURL(Self.bluetoothSettingsURL)
    }

    /// Begins periodically calling ``refresh()`` until ``stopPolling()`` is invoked.
    public func startPolling(interval: Duration? = nil) {
        cancelPollingTask()
        _ = refresh()
        isPolling = true

        let effectiveInterval = interval ?? defaultPollInterval
        let task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: effectiveInterval)
                } catch {
                    break
                }
                guard !Task.isCancelled, let self else {
                    break
                }
                _ = self.refresh()
            }
        }
        pollingTaskLock.withLock { $0 = task }
    }

    /// Stops periodic permission polling.
    public func stopPolling() {
        cancelPollingTask()
        isPolling = false
    }

    private func applyStatus(_ nextStatus: PermissionStatus) {
        guard nextStatus != status else { return }
        status = nextStatus
        onStatusChange?(nextStatus)
    }

    private func cancelPollingTask() {
        let previous = pollingTaskLock.withLock { current -> Task<Void, Never>? in
            let existing = current
            current = nil
            return existing
        }
        previous?.cancel()
    }
}
