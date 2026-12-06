// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation

/// Navigation destinations listed in the left sidebar of the **iTrackpad Desktop** popover.
public enum SidebarSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case configuration
    case pairedDevices
    case about

    /// Stable identifier matching the raw section case.
    public var id: String {
        rawValue
    }

    /// Display label rendered in the sidebar navigation list.
    public var title: String {
        switch self {
        case .configuration:
            return "Configuration"
        case .pairedDevices:
            return "Paired Devices"
        case .about:
            return "About"
        }
    }

    /// SF Symbol name rendered alongside the sidebar item.
    public var systemImage: String {
        switch self {
        case .configuration:
            return "hand.tap"
        case .pairedDevices:
            return "iphone.radiowaves.left.and.right"
        case .about:
            return "info.circle"
        }
    }
}
