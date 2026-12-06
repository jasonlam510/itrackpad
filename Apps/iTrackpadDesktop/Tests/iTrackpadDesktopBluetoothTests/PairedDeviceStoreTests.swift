// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import Testing
import iTrackpadProtocol
@testable import iTrackpadDesktopBluetooth

@Suite("PairedDeviceStore")
@MainActor
struct PairedDeviceStoreTests {
    private func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "com.itrackpad.desktop.tests.store.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    @Test("Starts empty when no persisted paired devices exist")
    func startsEmpty() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PairedDeviceStore(userDefaults: defaults)
        #expect(store.pairedDevices.isEmpty)
        #expect(store.lastConnectedDeviceID == nil)
        #expect(store.lastConnectedDevice == nil)
    }

    @Test("Persists paired devices, updates existing entries, and restores across reload")
    func addUpdateAndPersistAcrossReload() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let id1 = UUID()
        let id2 = UUID()

        let store = PairedDeviceStore(userDefaults: defaults)
        store.addOrUpdatePaired(PairedDevice(id: id1, name: "Jason's iPhone", orientation: .landscape90))
        store.addOrUpdatePaired(PairedDevice(id: id2, name: "Work iPhone", orientation: .landscape270))

        #expect(store.pairedDevices.count == 2)
        #expect(store.isPaired(id1))
        #expect(store.isPaired(id2))
        #expect(!store.isPaired(UUID()))

        // Updating name preserves uniqueness by UUID
        store.addOrUpdatePaired(PairedDevice(id: id1, name: "Jason's iPhone 16", orientation: .landscape90))
        #expect(store.pairedDevices.count == 2)
        #expect(store.device(id: id1)?.name == "Jason's iPhone 16")

        let reloaded = PairedDeviceStore(userDefaults: defaults)
        #expect(reloaded.pairedDevices.count == 2)
        #expect(reloaded.device(id: id1)?.name == "Jason's iPhone 16")
        #expect(reloaded.device(id: id1)?.orientation == .landscape90)
        #expect(reloaded.device(id: id2)?.orientation == .landscape270)
    }

    @Test("markConnected tracks lastConnectedDeviceID, sorts most recent first, and ignores unpaired IDs")
    func markConnectedUpdatesOrderAndLastConnected() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let idA = UUID()
        let idB = UUID()
        let unknownID = UUID()
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)

        let store = PairedDeviceStore(userDefaults: defaults)
        store.addOrUpdatePaired(PairedDevice(id: idA, name: "Alpha iPhone"))
        store.addOrUpdatePaired(PairedDevice(id: idB, name: "Beta iPhone"))

        store.markConnected(unknownID, at: t1)
        #expect(store.lastConnectedDeviceID == nil)

        store.markConnected(idA, at: t1)
        #expect(store.lastConnectedDeviceID == idA)
        #expect(store.pairedDevices.map(\.id) == [idA, idB])

        store.markConnected(idB, at: t2)
        #expect(store.lastConnectedDeviceID == idB)
        #expect(store.lastConnectedDevice?.id == idB)
        #expect(store.pairedDevices.map(\.id) == [idB, idA])
        #expect(store.device(id: idB)?.lastConnectedAt == t2)

        let reloaded = PairedDeviceStore(userDefaults: defaults)
        #expect(reloaded.lastConnectedDeviceID == idB)
        #expect(reloaded.pairedDevices.map(\.id) == [idB, idA])
    }

    @Test("updateOrientation persists per-device landscape orientation")
    func updateOrientationPersists() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let id = UUID()
        let store = PairedDeviceStore(userDefaults: defaults)
        store.addOrUpdatePaired(PairedDevice(id: id, name: "iPhone 15 Pro", orientation: .landscape270))

        store.updateOrientation(.landscape90, for: id)
        #expect(store.device(id: id)?.orientation == .landscape90)

        store.updateOrientation(.landscape90, for: UUID()) // unknown device ignored

        let reloaded = PairedDeviceStore(userDefaults: defaults)
        #expect(reloaded.device(id: id)?.orientation == .landscape90)
    }

    @Test("forget removes device and clears lastConnectedDeviceID only when matching")
    func forgetDeviceClearsLastConnectedAppropriately() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let id1 = UUID()
        let id2 = UUID()
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)

        let store = PairedDeviceStore(userDefaults: defaults)
        store.addOrUpdatePaired(PairedDevice(id: id1, name: "iPhone One"))
        store.addOrUpdatePaired(PairedDevice(id: id2, name: "iPhone Two"))
        store.markConnected(id1, at: t1)
        store.markConnected(id2, at: t2)

        // Forgetting id1 keeps id2 as lastConnectedDeviceID
        store.forget(id: id1)
        #expect(!store.isPaired(id1))
        #expect(store.isPaired(id2))
        #expect(store.lastConnectedDeviceID == id2)

        // Forgetting id2 clears lastConnectedDeviceID
        store.forget(id: id2)
        #expect(store.pairedDevices.isEmpty)
        #expect(store.lastConnectedDeviceID == nil)

        let reloaded = PairedDeviceStore(userDefaults: defaults)
        #expect(reloaded.pairedDevices.isEmpty)
        #expect(reloaded.lastConnectedDeviceID == nil)
    }

    @Test("Recovers gracefully from corrupted data and dangling lastConnectedDeviceID")
    func recoversFromCorruptedDataAndDanglingLastID() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(Data([0xFF, 0x00, 0xAB]), forKey: PairedDeviceStore.defaultDevicesKey)
        defaults.set(UUID().uuidString, forKey: PairedDeviceStore.defaultLastConnectedDeviceIDKey)

        let store = PairedDeviceStore(userDefaults: defaults)
        #expect(store.pairedDevices.isEmpty)
        #expect(store.lastConnectedDeviceID == nil)
        #expect(defaults.object(forKey: PairedDeviceStore.defaultLastConnectedDeviceIDKey) == nil)
    }
}
