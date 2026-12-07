// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import Observation
import iTrackpadDesktopBluetooth

/// Navigation state and permission-gate scoping for the **iTrackpad Desktop** menu bar popover.
@MainActor
@Observable
public final class PopoverNavigationModel {
    /// Currently active sidebar destination displayed in the right content pane.
    public var selectedSection: SidebarSection {
        didSet {
            if selectedSection != oldValue {
                onSelectionChange?(selectedSection)
            }
        }
    }

    /// Invoked on `@MainActor` whenever ``selectedSection`` changes.
    @ObservationIgnored public var onSelectionChange: (@MainActor (SidebarSection) -> Void)?

    /// Initializes navigation selection from current permission readiness and **Paired iPhone** count.
    public init(permissionsStatus: PermissionStatus, pairedDeviceCount: Int) {
        self.selectedSection = Self.defaultSection(
            permissionsStatus: permissionsStatus,
            pairedDeviceCount: pairedDeviceCount
        )
    }

    /// Convenience initializer accepting an array of **Paired iPhones**.
    public convenience init(permissionsStatus: PermissionStatus, pairedDevices: [PairedDevice]) {
        self.init(permissionsStatus: permissionsStatus, pairedDeviceCount: pairedDevices.count)
    }

    /// Resolves `.pairedDevices` when permissions are missing or zero **Paired iPhones** exist; otherwise `.configuration`.
    public static func defaultSection(
        permissionsStatus: PermissionStatus,
        pairedDeviceCount: Int
    ) -> SidebarSection {
        (!permissionsStatus.allReady || pairedDeviceCount <= 0) ? .pairedDevices : .configuration
    }

    /// Resolves `.pairedDevices` when permissions are missing or `pairedDevices` is empty; otherwise `.configuration`.
    public static func defaultSection(
        permissionsStatus: PermissionStatus,
        pairedDevices: [PairedDevice]
    ) -> SidebarSection {
        defaultSection(permissionsStatus: permissionsStatus, pairedDeviceCount: pairedDevices.count)
    }

    /// Updates ``selectedSection`` using the default opening rule.
    public func applyDefaultSelection(
        permissionsStatus: PermissionStatus,
        pairedDeviceCount: Int
    ) {
        selectedSection = Self.defaultSection(
            permissionsStatus: permissionsStatus,
            pairedDeviceCount: pairedDeviceCount
        )
    }

    /// Updates ``selectedSection`` using the default opening rule for `pairedDevices`.
    public func applyDefaultSelection(
        permissionsStatus: PermissionStatus,
        pairedDevices: [PairedDevice]
    ) {
        applyDefaultSelection(permissionsStatus: permissionsStatus, pairedDeviceCount: pairedDevices.count)
    }

    /// Returns `true` ONLY when `section == .pairedDevices` and required macOS permissions are not yet ready.
    public static func shouldShowPermissionGate(
        for section: SidebarSection,
        status: PermissionStatus
    ) -> Bool {
        section == .pairedDevices && !status.allReady
    }

    /// Returns `true` ONLY when `section == .pairedDevices` and required macOS permissions are not yet ready.
    public func shouldShowPermissionGate(
        for section: SidebarSection,
        status: PermissionStatus
    ) -> Bool {
        Self.shouldShowPermissionGate(for: section, status: status)
    }
}
