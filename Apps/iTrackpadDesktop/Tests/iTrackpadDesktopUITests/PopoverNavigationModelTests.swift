// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import Testing
import iTrackpadDesktopBluetooth
@testable import iTrackpadDesktopUI

@Suite("PopoverNavigationModel")
@MainActor
struct PopoverNavigationModelTests {
    private let readyStatus = PermissionStatus(accessibilityGranted: true, bluetoothState: .authorized)
    private let missingAXStatus = PermissionStatus(accessibilityGranted: false, bluetoothState: .authorized)
    private let sampleDevices = [PairedDevice(id: UUID(), name: "Jason's iPhone")]

    @Test("Defaults to Paired Devices when Accessibility or Bluetooth permission is missing")
    func defaultsToPairedDevicesWhenPermissionsMissing() {
        #expect(
            PopoverNavigationModel.defaultSection(
                permissionsStatus: missingAXStatus,
                pairedDevices: sampleDevices
            ) == .pairedDevices
        )

        for bluetoothState in BluetoothAuthorizationState.allCases where bluetoothState != .authorized {
            let status = PermissionStatus(accessibilityGranted: true, bluetoothState: bluetoothState)
            #expect(
                PopoverNavigationModel.defaultSection(
                    permissionsStatus: status,
                    pairedDevices: sampleDevices
                ) == .pairedDevices
            )
        }
    }

    @Test("Defaults to Paired Devices when 0 Paired iPhones exist, and Configuration when ready and paired")
    func defaultsBasedOnPairedDeviceCount() {
        let noDevicesModel = PopoverNavigationModel(permissionsStatus: readyStatus, pairedDeviceCount: 0)
        #expect(noDevicesModel.selectedSection == .pairedDevices)

        let pairedModel = PopoverNavigationModel(permissionsStatus: readyStatus, pairedDevices: sampleDevices)
        #expect(pairedModel.selectedSection == .configuration)

        pairedModel.applyDefaultSelection(permissionsStatus: missingAXStatus, pairedDevices: sampleDevices)
        #expect(pairedModel.selectedSection == .pairedDevices)

        pairedModel.applyDefaultSelection(permissionsStatus: readyStatus, pairedDevices: sampleDevices)
        #expect(pairedModel.selectedSection == .configuration)
    }

    @Test("Permission gate applies ONLY to Paired Devices so Configuration and About remain accessible")
    func permissionGateScopedStrictlyToPairedDevices() {
        let deniedAll = PermissionStatus(accessibilityGranted: false, bluetoothState: .denied)
        let model = PopoverNavigationModel(permissionsStatus: deniedAll, pairedDeviceCount: 1)

        #expect(model.shouldShowPermissionGate(for: .pairedDevices, status: deniedAll) == true)
        #expect(model.shouldShowPermissionGate(for: .pairedDevices, status: missingAXStatus) == true)
        #expect(model.shouldShowPermissionGate(for: .configuration, status: deniedAll) == false)
        #expect(model.shouldShowPermissionGate(for: .about, status: deniedAll) == false)

        #expect(model.shouldShowPermissionGate(for: .pairedDevices, status: readyStatus) == false)
        #expect(model.shouldShowPermissionGate(for: .configuration, status: readyStatus) == false)
        #expect(model.shouldShowPermissionGate(for: .about, status: readyStatus) == false)
    }

    @Test("Notifies onSelectionChange only when selectedSection actually changes")
    func notifiesOnSelectionChange() {
        let model = PopoverNavigationModel(permissionsStatus: readyStatus, pairedDevices: sampleDevices)
        var changes: [SidebarSection] = []
        model.onSelectionChange = { changes.append($0) }

        model.selectedSection = .configuration // same value -> no notification
        model.selectedSection = .pairedDevices
        model.selectedSection = .pairedDevices // same value -> no notification
        model.applyDefaultSelection(permissionsStatus: readyStatus, pairedDevices: sampleDevices) // -> .configuration

        #expect(changes == [.pairedDevices, .configuration])
    }
}
