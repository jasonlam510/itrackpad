// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import iTrackpadProtocol

/// A **Paired iPhone** trusted by **iTrackpad Desktop** and eligible for automatic reconnection.
public struct PairedDevice: Codable, Identifiable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var name: String
    public var lastConnectedAt: Date?
    public var orientation: LandscapeOrientation

    /// Creates a **Paired iPhone** record.
    public init(
        id: UUID,
        name: String,
        lastConnectedAt: Date? = nil,
        orientation: LandscapeOrientation = .landscape270
    ) {
        self.id = id
        self.name = name
        self.lastConnectedAt = lastConnectedAt
        self.orientation = orientation
    }
}

/// An unpaired nearby iPhone advertising the **iTrackpad** BLE service.
public struct DiscoveredDevice: Identifiable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var name: String
    public var rssi: Int
    public var lastSeenAt: Date

    /// Creates a discovered nearby device snapshot.
    public init(
        id: UUID,
        name: String,
        rssi: Int,
        lastSeenAt: Date
    ) {
        self.id = id
        self.name = name
        self.rssi = rssi
        self.lastSeenAt = lastSeenAt
    }
}
