// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import Observation
import iTrackpadProtocol

/// Persistent `UserDefaults`-backed store of trusted **Paired iPhones** and the most recently connected device.
@MainActor
@Observable
public final class PairedDeviceStore {
    /// Default `UserDefaults` key storing the JSON-encoded array of **Paired iPhones**.
    public static let defaultDevicesKey = "com.itrackpad.desktop.pairedDevices"

    /// Default `UserDefaults` key storing the UUID string of the last-connected **Paired iPhone**.
    public static let defaultLastConnectedDeviceIDKey = "com.itrackpad.desktop.lastConnectedDeviceID"

    /// Trusted **Paired iPhones**, sorted by `lastConnectedAt` descending, then name, then UUID.
    public private(set) var pairedDevices: [PairedDevice]

    /// Identifier of the last-connected **Paired iPhone** eligible for launch/wake auto-reconnect.
    public private(set) var lastConnectedDeviceID: UUID?

    /// Convenience lookup for the last-connected **Paired iPhone**, if present.
    public var lastConnectedDevice: PairedDevice? {
        lastConnectedDeviceID.flatMap { device(id: $0) }
    }

    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let devicesKey: String
    @ObservationIgnored private let lastConnectedDeviceIDKey: String

    /// Loads persisted **Paired iPhones** from `userDefaults`.
    public init(
        userDefaults: UserDefaults = .standard,
        devicesKey: String = PairedDeviceStore.defaultDevicesKey,
        lastConnectedDeviceIDKey: String = PairedDeviceStore.defaultLastConnectedDeviceIDKey
    ) {
        self.userDefaults = userDefaults
        self.devicesKey = devicesKey
        self.lastConnectedDeviceIDKey = lastConnectedDeviceIDKey

        let loadedDevices = Self.decodeDevices(from: userDefaults, key: devicesKey)
        let sortedDevices = Self.sorted(loadedDevices)
        self.pairedDevices = sortedDevices

        if let storedIDString = userDefaults.string(forKey: lastConnectedDeviceIDKey),
           let storedID = UUID(uuidString: storedIDString),
           sortedDevices.contains(where: { $0.id == storedID })
        {
            self.lastConnectedDeviceID = storedID
        } else {
            self.lastConnectedDeviceID = nil
            if userDefaults.object(forKey: lastConnectedDeviceIDKey) != nil {
                userDefaults.removeObject(forKey: lastConnectedDeviceIDKey)
            }
        }
    }

    /// Returns whether `id` belongs to a trusted **Paired iPhone**.
    public func isPaired(_ id: UUID) -> Bool {
        pairedDevices.contains { $0.id == id }
    }

    /// Returns the **Paired iPhone** matching `id`, if present.
    public func device(id: UUID) -> PairedDevice? {
        pairedDevices.first { $0.id == id }
    }

    /// Inserts a new **Paired iPhone** or updates an existing record with the same `id`.
    public func addOrUpdatePaired(_ device: PairedDevice) {
        if let index = pairedDevices.firstIndex(where: { $0.id == device.id }) {
            pairedDevices[index] = device
        } else {
            pairedDevices.append(device)
        }
        pairedDevices = Self.sorted(pairedDevices)
        persist()
    }

    /// Marks an existing **Paired iPhone** as connected at `date` and records it as `lastConnectedDeviceID`.
    public func markConnected(_ id: UUID, at date: Date = Date()) {
        guard let index = pairedDevices.firstIndex(where: { $0.id == id }) else {
            return
        }
        pairedDevices[index].lastConnectedAt = date
        pairedDevices = Self.sorted(pairedDevices)
        lastConnectedDeviceID = id
        persist()
    }

    /// Updates the stored landscape orientation for an existing **Paired iPhone**.
    public func updateOrientation(_ orientation: LandscapeOrientation, for id: UUID) {
        guard let index = pairedDevices.firstIndex(where: { $0.id == id }) else {
            return
        }
        guard pairedDevices[index].orientation != orientation else {
            return
        }
        pairedDevices[index].orientation = orientation
        persist()
    }

    /// Removes the **Paired iPhone** with `id` and clears `lastConnectedDeviceID` if it matched.
    public func forget(id: UUID) {
        let countBefore = pairedDevices.count
        pairedDevices.removeAll { $0.id == id }
        let clearedLastConnected = lastConnectedDeviceID == id
        if clearedLastConnected {
            lastConnectedDeviceID = nil
        }
        if pairedDevices.count != countBefore || clearedLastConnected {
            persist()
        }
    }

    private func persist() {
        if let encoded = try? JSONEncoder().encode(pairedDevices) {
            userDefaults.set(encoded, forKey: devicesKey)
        }
        if let lastConnectedDeviceID {
            userDefaults.set(lastConnectedDeviceID.uuidString, forKey: lastConnectedDeviceIDKey)
        } else {
            userDefaults.removeObject(forKey: lastConnectedDeviceIDKey)
        }
    }

    private static func decodeDevices(from userDefaults: UserDefaults, key: String) -> [PairedDevice] {
        guard let data = userDefaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([PairedDevice].self, from: data)
        else {
            return []
        }

        var deduplicated: [UUID: PairedDevice] = [:]
        for device in decoded {
            deduplicated[device.id] = device
        }
        return Array(deduplicated.values)
    }

    private static func sorted(_ devices: [PairedDevice]) -> [PairedDevice] {
        devices.sorted { lhs, rhs in
            switch (lhs.lastConnectedAt, rhs.lastConnectedAt) {
            case let (lDate?, rDate?) where lDate != rDate:
                return lDate > rDate
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                if nameOrder != .orderedSame {
                    return nameOrder == .orderedAscending
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }
    }
}
