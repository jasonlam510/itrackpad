// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import Testing
import iTrackpadProtocol
@testable import iTrackpadDesktopGestures

private final class MockSystemDefaultsReader: SystemDefaultsReader, @unchecked Sendable {
    var bools: [String: Bool] = [:]
    var integers: [String: Int] = [:]
    var doubles: [String: Double] = [:]

    private func compositeKey(_ key: String, domain: String) -> String {
        "\(domain)::\(key)"
    }

    func setBool(_ value: Bool, forKey key: String, domain: String) {
        bools[compositeKey(key, domain: domain)] = value
    }

    func setInteger(_ value: Int, forKey key: String, domain: String) {
        integers[compositeKey(key, domain: domain)] = value
    }

    func setDouble(_ value: Double, forKey key: String, domain: String) {
        doubles[compositeKey(key, domain: domain)] = value
    }

    func bool(forKey key: String, domain: String) -> Bool? {
        bools[compositeKey(key, domain: domain)]
    }

    func integer(forKey key: String, domain: String) -> Int? {
        integers[compositeKey(key, domain: domain)]
    }

    func double(forKey key: String, domain: String) -> Double? {
        doubles[compositeKey(key, domain: domain)]
    }
}

@Suite("TrackpadSettingsStore")
@MainActor
struct TrackpadSettingsStoreTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "com.itrackpad.desktop.tests.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    @Test("Default TrackpadSettings values, speed clamping, and locked Tap to click")
    func defaultsAndClamping() throws {
        var settings = TrackpadSettings(
            trackingSpeed: 42,
            tapToClickEnabled: false,
            scrollSpeed: -5
        )
        #expect(settings.trackingSpeed == 9)
        #expect(settings.scrollSpeed == 0)
        #expect(settings.tapToClickEnabled == true)

        settings.trackingSpeed = -2
        settings.scrollSpeed = 99
        settings.tapToClickEnabled = false
        #expect(settings.trackingSpeed == 0)
        #expect(settings.scrollSpeed == 9)
        #expect(settings.tapToClickEnabled == true)

        // Decoding corrupted/out-of-range JSON also clamps bounds and keeps tap-to-click enabled.
        let json = """
        {
            "trackingSpeed": 18,
            "scrollSpeed": -4,
            "tapToClickEnabled": false,
            "naturalScrolling": false
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(TrackpadSettings.self, from: json)
        #expect(decoded.trackingSpeed == 9)
        #expect(decoded.scrollSpeed == 0)
        #expect(decoded.tapToClickEnabled == true)
        #expect(decoded.naturalScrolling == false)
        #expect(decoded.clickStrength == .medium)
        #expect(decoded.appExpose == .off)
    }

    @Test("Three-finger drag shifts More Gestures 3F options to 4F without mutating raw stored preferences")
    func conflictResolutionHelpers() {
        var settings = TrackpadSettings(
            threeFingerDragEnabled: false,
            swipeBetweenPages: .twoOrThreeFinger,
            swipeBetweenFullScreenApps: .threeFingers,
            missionControl: .threeFingers,
            appExpose: .threeFingers
        )

        #expect(settings.isThreeFingerOptionDisabled == false)
        #expect(settings.effectiveSwipeBetweenPages == .twoOrThreeFinger)
        #expect(settings.effectiveSwipeBetweenFullScreenApps == .threeFingers)
        #expect(settings.effectiveMissionControl == .threeFingers)
        #expect(settings.effectiveAppExpose == .threeFingers)

        settings.threeFingerDragEnabled = true
        #expect(settings.isThreeFingerOptionDisabled == true)
        #expect(settings.effectiveSwipeBetweenPages == .twoFingerScroll)
        #expect(settings.effectiveSwipeBetweenFullScreenApps == .fourFingers)
        #expect(settings.effectiveMissionControl == .fourFingers)
        #expect(settings.effectiveAppExpose == .fourFingers)

        // Raw stored choices remain preserved if user toggles 3F drag back off later.
        #expect(settings.swipeBetweenPages == .twoOrThreeFinger)
        #expect(settings.swipeBetweenFullScreenApps == .threeFingers)
        #expect(settings.missionControl == .threeFingers)
        #expect(settings.appExpose == .threeFingers)

        settings.swipeBetweenPages = .threeFingerSwipe
        settings.missionControl = .off
        #expect(settings.effectiveSwipeBetweenPages == .off)
        #expect(settings.effectiveMissionControl == .off)

        let prefs = settings.devicePreferences(orientation: .landscape90, idleDimSeconds: 45)
        #expect(prefs == DevicePreferences(hapticEnabled: true, clickStrength: .medium, orientation: .landscape90, idleDimSeconds: 45))
    }

    @Test("Seeds once from macOS defaults on first launch and never overwrites user changes on reload")
    func oneTimeFirstLaunchSeedingAndPersistence() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let reader = MockSystemDefaultsReader()
        reader.setBool(false, forKey: "com.apple.swipescrolldirection", domain: SystemDefaultsDomain.global)
        reader.setDouble(3.0, forKey: "com.apple.trackpad.scaling", domain: SystemDefaultsDomain.global)
        reader.setBool(false, forKey: "AppleEnableSwipeNavigateWithScrolls", domain: SystemDefaultsDomain.global)

        reader.setInteger(2, forKey: "FirstClickThreshold", domain: SystemDefaultsDomain.appleMultitouchTrackpad)
        reader.setBool(false, forKey: "ActuateDetents", domain: SystemDefaultsDomain.appleMultitouchTrackpad)
        reader.setInteger(0, forKey: "TrackpadThreeFingerTapGesture", domain: SystemDefaultsDomain.appleMultitouchTrackpad)
        reader.setInteger(2, forKey: "TrackpadCornerSecondaryClick", domain: SystemDefaultsDomain.appleMultitouchTrackpad)
        reader.setBool(true, forKey: "TrackpadThreeFingerDrag", domain: SystemDefaultsDomain.appleMultitouchTrackpad)
        reader.setBool(false, forKey: "TrackpadPinch", domain: SystemDefaultsDomain.appleMultitouchTrackpad)
        reader.setBool(false, forKey: "TrackpadTwoFingerDoubleTapGesture", domain: SystemDefaultsDomain.appleMultitouchTrackpad)
        reader.setBool(false, forKey: "TrackpadRotate", domain: SystemDefaultsDomain.appleMultitouchTrackpad)
        reader.setBool(false, forKey: "TrackpadTwoFingerFromRightEdgeSwipeGesture", domain: SystemDefaultsDomain.appleMultitouchTrackpad)
        reader.setBool(false, forKey: "TrackpadFiveFingerPinchGesture", domain: SystemDefaultsDomain.appleMultitouchTrackpad)
        reader.setInteger(1, forKey: "TrackpadThreeFingerHorizSwipeGesture", domain: SystemDefaultsDomain.appleMultitouchTrackpad)
        reader.setInteger(2, forKey: "TrackpadFourFingerHorizSwipeGesture", domain: SystemDefaultsDomain.appleMultitouchTrackpad)
        reader.setInteger(0, forKey: "TrackpadThreeFingerVertSwipeGesture", domain: SystemDefaultsDomain.appleMultitouchTrackpad)
        reader.setInteger(2, forKey: "TrackpadFourFingerVertSwipeGesture", domain: SystemDefaultsDomain.appleMultitouchTrackpad)
        reader.setBool(true, forKey: "showAppExposeGestureEnabled", domain: SystemDefaultsDomain.dock)

        let store = TrackpadSettingsStore(userDefaults: defaults, systemDefaultsReader: reader)
        #expect(store.didSeedFromSystemDefaults == true)
        #expect(store.settings.naturalScrolling == false)
        #expect(store.settings.trackingSpeed == 9)
        #expect(store.settings.clickStrength == .firm)
        #expect(store.settings.hapticFeedbackEnabled == false)
        #expect(store.settings.lookUpWithThreeFingerTap == false)
        #expect(store.settings.secondaryClickMode == .bottomRightCorner)
        #expect(store.settings.tapToClickEnabled == true)
        #expect(store.settings.threeFingerDragEnabled == true)
        #expect(store.settings.pinchToZoomEnabled == false)
        #expect(store.settings.smartZoomEnabled == false)
        #expect(store.settings.rotateEnabled == false)
        #expect(store.settings.notificationCenterEnabled == false)
        #expect(store.settings.showDesktopEnabled == false)
        #expect(store.settings.swipeBetweenPages == .threeFingerSwipe)
        #expect(store.settings.swipeBetweenFullScreenApps == .fourFingers)
        #expect(store.settings.missionControl == .fourFingers)
        #expect(store.settings.appExpose == .fourFingers)

        var notifications: [TrackpadSettings] = []
        store.onSettingsChanged = { notifications.append($0) }

        store.update {
            $0.naturalScrolling = true
            $0.clickStrength = .light
            $0.scrollSpeed = 8
        }
        #expect(notifications.count == 1)
        #expect(notifications[0].scrollSpeed == 8)

        // Mutate mock system defaults; reloading the store must preserve persisted desktop settings.
        reader.setBool(false, forKey: "com.apple.swipescrolldirection", domain: SystemDefaultsDomain.global)
        reader.setInteger(0, forKey: "TrackpadCornerSecondaryClick", domain: SystemDefaultsDomain.appleMultitouchTrackpad)

        let reloaded = TrackpadSettingsStore(userDefaults: defaults, systemDefaultsReader: reader)
        #expect(reloaded.didSeedFromSystemDefaults == true)
        #expect(reloaded.settings.naturalScrolling == true)
        #expect(reloaded.settings.clickStrength == .light)
        #expect(reloaded.settings.scrollSpeed == 8)
        #expect(reloaded.settings.secondaryClickMode == .bottomRightCorner)

        reloaded.resetToDefaults()
        #expect(reloaded.settings == TrackpadSettings())
    }

    @Test("Already-seeded store falls back to defaults instead of re-seeding when data is corrupted")
    func corruptedDataWhenAlreadySeededDoesNotReseed() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(true, forKey: TrackpadSettingsStore.defaultDidSeedFromSystemKey)
        defaults.set(Data("corrupt".utf8), forKey: TrackpadSettingsStore.defaultSettingsKey)

        let reader = MockSystemDefaultsReader()
        reader.setBool(false, forKey: "com.apple.swipescrolldirection", domain: SystemDefaultsDomain.global)

        let store = TrackpadSettingsStore(userDefaults: defaults, systemDefaultsReader: reader)
        #expect(store.didSeedFromSystemDefaults == true)
        #expect(store.settings == TrackpadSettings())
    }
}
