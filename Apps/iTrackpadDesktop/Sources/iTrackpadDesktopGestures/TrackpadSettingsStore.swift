// Copyright (c) 2026 iTrackpad contributors. MIT License.

import CoreFoundation
import Foundation
import Observation
import iTrackpadProtocol

/// Known macOS preference domains read once when seeding **Trackpad Settings** on first launch.
public enum SystemDefaultsDomain {
    public static let global = UserDefaults.globalDomain
    public static let appleMultitouchTrackpad = "com.apple.AppleMultitouchTrackpad"
    public static let dock = "com.apple.dock"
}

/// Injectable reader over macOS system defaults for deterministic testing of first-launch seeding.
public protocol SystemDefaultsReader: Sendable {
    func bool(forKey key: String, domain: String) -> Bool?
    func integer(forKey key: String, domain: String) -> Int?
    func double(forKey key: String, domain: String) -> Double?
}

/// Production reader querying macOS `UserDefaults` persistent domains and `CFPreferences`.
public struct MacOSSystemDefaultsReader: SystemDefaultsReader {
    public init() {}

    public func bool(forKey key: String, domain: String) -> Bool? {
        guard let value = rawValue(forKey: key, domain: domain) else {
            return nil
        }
        if let boolValue = value as? Bool {
            return boolValue
        }
        if let number = value as? NSNumber {
            return number.intValue != 0
        }
        return nil
    }

    public func integer(forKey key: String, domain: String) -> Int? {
        guard let value = rawValue(forKey: key, domain: domain) else {
            return nil
        }
        if let intValue = value as? Int {
            return intValue
        }
        if let number = value as? NSNumber {
            return number.intValue
        }
        return nil
    }

    public func double(forKey key: String, domain: String) -> Double? {
        guard let value = rawValue(forKey: key, domain: domain) else {
            return nil
        }
        if let doubleValue = value as? Double {
            return doubleValue
        }
        if let number = value as? NSNumber {
            return number.doubleValue
        }
        return nil
    }

    private func rawValue(forKey key: String, domain: String) -> Any? {
        if let persistentValue = UserDefaults.standard.persistentDomain(forName: domain)?[key] {
            return persistentValue
        }
        let appID: CFString = domain == SystemDefaultsDomain.global
            ? kCFPreferencesAnyApplication
            : (domain as CFString)
        return CFPreferencesCopyAppValue(key as CFString, appID)
    }
}

/// Persistent `UserDefaults`-backed store owning **iTrackpad Desktop**'s **Trackpad Settings**.
@MainActor
@Observable
public final class TrackpadSettingsStore {
    /// Default `UserDefaults` key storing JSON-encoded ``TrackpadSettings``.
    public static let defaultSettingsKey = "com.itrackpad.desktop.trackpadSettings"

    /// Default `UserDefaults` key recording whether one-time seeding from macOS defaults has run.
    public static let defaultDidSeedFromSystemKey = "com.itrackpad.desktop.didSeedTrackpadSettingsFromSystem"

    /// Active **Trackpad Settings**; mutations persist immediately and notify ``onSettingsChanged``.
    public var settings: TrackpadSettings {
        didSet {
            guard settings != oldValue else { return }
            persistSettings(settings)
            onSettingsChanged?(settings)
        }
    }

    /// Whether first-launch seeding from macOS system trackpad defaults has already been completed.
    public private(set) var didSeedFromSystemDefaults: Bool

    /// Invoked on `@MainActor` whenever ``settings`` changes.
    @ObservationIgnored public var onSettingsChanged: (@MainActor (TrackpadSettings) -> Void)?

    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let settingsKey: String
    @ObservationIgnored private let didSeedKey: String

    /// Loads persisted **Trackpad Settings**, or seeds once from macOS defaults on first launch.
    public init(
        userDefaults: UserDefaults = .standard,
        settingsKey: String = TrackpadSettingsStore.defaultSettingsKey,
        didSeedKey: String = TrackpadSettingsStore.defaultDidSeedFromSystemKey,
        systemDefaultsReader: any SystemDefaultsReader = MacOSSystemDefaultsReader()
    ) {
        self.userDefaults = userDefaults
        self.settingsKey = settingsKey
        self.didSeedKey = didSeedKey

        let alreadySeeded = userDefaults.bool(forKey: didSeedKey)
        if let data = userDefaults.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(TrackpadSettings.self, from: data)
        {
            self.settings = decoded
            self.didSeedFromSystemDefaults = alreadySeeded
        } else if !alreadySeeded {
            let seeded = Self.seedFromSystemDefaults(using: systemDefaultsReader)
            self.settings = seeded
            self.didSeedFromSystemDefaults = true
            persistSettings(seeded)
            userDefaults.set(true, forKey: didSeedKey)
        } else {
            let defaults = TrackpadSettings()
            self.settings = defaults
            self.didSeedFromSystemDefaults = true
            persistSettings(defaults)
        }
    }

    /// Applies a batched transformation so persistence and ``onSettingsChanged`` fire once.
    public func update(_ transform: (inout TrackpadSettings) -> Void) {
        var updated = settings
        transform(&updated)
        settings = updated
    }

    /// Restores all **Trackpad Settings** to v1.0 factory defaults.
    public func resetToDefaults() {
        let defaults = TrackpadSettings()
        if settings == defaults {
            persistSettings(defaults)
        } else {
            settings = defaults
        }
    }

    /// Projects the iPhone-side **Device Preferences** subset from the current settings.
    public func devicePreferences(
        orientation: LandscapeOrientation = .landscape270,
        idleDimSeconds: UInt16 = ProtocolConstants.defaultIdleDimSeconds
    ) -> DevicePreferences {
        settings.devicePreferences(orientation: orientation, idleDimSeconds: idleDimSeconds)
    }

    /// Derives initial **Trackpad Settings** from existing macOS Trackpad/Dock defaults when present.
    public static func seedFromSystemDefaults(using reader: any SystemDefaultsReader) -> TrackpadSettings {
        var seeded = TrackpadSettings()

        let globalDomain = SystemDefaultsDomain.global
        let trackpadDomain = SystemDefaultsDomain.appleMultitouchTrackpad
        let dockDomain = SystemDefaultsDomain.dock

        if let natural = reader.bool(forKey: "com.apple.swipescrolldirection", domain: globalDomain) {
            seeded.naturalScrolling = natural
        }

        if let scaling = reader.double(forKey: "com.apple.trackpad.scaling", domain: globalDomain),
           scaling.isFinite
        {
            let clamped = min(max(scaling, 0.0), 3.0)
            seeded.trackingSpeed = Int((clamped / 3.0 * 9.0).rounded())
        }

        if let clickThreshold = reader.integer(forKey: "FirstClickThreshold", domain: trackpadDomain) {
            switch clickThreshold {
            case 0:
                seeded.clickStrength = .light
            case 1:
                seeded.clickStrength = .medium
            case 2:
                seeded.clickStrength = .firm
            default:
                break
            }
        }

        if let detents = reader.bool(forKey: "ActuateDetents", domain: trackpadDomain) {
            seeded.hapticFeedbackEnabled = detents
        }

        if let threeTap = reader.integer(forKey: "TrackpadThreeFingerTapGesture", domain: trackpadDomain) {
            if threeTap == 2 {
                seeded.lookUpWithThreeFingerTap = true
            } else if threeTap == 0 {
                seeded.lookUpWithThreeFingerTap = false
            }
        }

        let cornerSecondary = reader.integer(forKey: "TrackpadCornerSecondaryClick", domain: trackpadDomain)
        let rightClick = reader.bool(forKey: "TrackpadRightClick", domain: trackpadDomain)
        if cornerSecondary == 2 {
            seeded.secondaryClickMode = .bottomRightCorner
        } else if cornerSecondary == 1 {
            seeded.secondaryClickMode = .bottomLeftCorner
        } else if let rightClick {
            seeded.secondaryClickMode = rightClick ? .twoFingerTap : .off
        }

        if let threeDrag = reader.bool(forKey: "TrackpadThreeFingerDrag", domain: trackpadDomain) {
            seeded.threeFingerDragEnabled = threeDrag
        }

        if let pinch = reader.bool(forKey: "TrackpadPinch", domain: trackpadDomain) {
            seeded.pinchToZoomEnabled = pinch
        }

        if let smartZoom = reader.bool(forKey: "TrackpadTwoFingerDoubleTapGesture", domain: trackpadDomain) {
            seeded.smartZoomEnabled = smartZoom
        }

        if let rotate = reader.bool(forKey: "TrackpadRotate", domain: trackpadDomain) {
            seeded.rotateEnabled = rotate
        }

        if let notificationCenter = reader.bool(forKey: "TrackpadTwoFingerFromRightEdgeSwipeGesture", domain: trackpadDomain) {
            seeded.notificationCenterEnabled = notificationCenter
        }

        if let fivePinch = reader.bool(forKey: "TrackpadFiveFingerPinchGesture", domain: trackpadDomain) {
            seeded.showDesktopEnabled = fivePinch
        } else if let fourPinch = reader.bool(forKey: "TrackpadFourFingerPinchGesture", domain: trackpadDomain) {
            seeded.showDesktopEnabled = fourPinch
        }

        let threeHoriz = reader.integer(forKey: "TrackpadThreeFingerHorizSwipeGesture", domain: trackpadDomain)
        let fourHoriz = reader.integer(forKey: "TrackpadFourFingerHorizSwipeGesture", domain: trackpadDomain)
        let scrollNav = reader.bool(forKey: "AppleEnableSwipeNavigateWithScrolls", domain: globalDomain)

        if scrollNav != nil || threeHoriz == 1 {
            let twoFingerEnabled = scrollNav ?? true
            let threeFingerEnabled = (threeHoriz == 1)
            switch (twoFingerEnabled, threeFingerEnabled) {
            case (true, true):
                seeded.swipeBetweenPages = .twoOrThreeFinger
            case (false, true):
                seeded.swipeBetweenPages = .threeFingerSwipe
            case (true, false):
                seeded.swipeBetweenPages = .twoFingerScroll
            case (false, false):
                seeded.swipeBetweenPages = .off
            }
        }

        if threeHoriz == 2 {
            seeded.swipeBetweenFullScreenApps = .threeFingers
        } else if fourHoriz == 2 {
            seeded.swipeBetweenFullScreenApps = .fourFingers
        } else if threeHoriz != nil && fourHoriz != nil {
            seeded.swipeBetweenFullScreenApps = .off
        }

        let threeVert = reader.integer(forKey: "TrackpadThreeFingerVertSwipeGesture", domain: trackpadDomain)
        let fourVert = reader.integer(forKey: "TrackpadFourFingerVertSwipeGesture", domain: trackpadDomain)

        if threeVert == 2 {
            seeded.missionControl = .threeFingers
        } else if fourVert == 2 {
            seeded.missionControl = .fourFingers
        } else if threeVert != nil && fourVert != nil {
            seeded.missionControl = .off
        }

        if let appExposeEnabled = reader.bool(forKey: "showAppExposeGestureEnabled", domain: dockDomain) {
            seeded.appExpose = appExposeEnabled
                ? (threeVert == 2 ? .threeFingers : .fourFingers)
                : .off
        }

        seeded.tapToClickEnabled = true
        return seeded
    }

    private func persistSettings(_ value: TrackpadSettings) {
        if let encoded = try? JSONEncoder().encode(value) {
            userDefaults.set(encoded, forKey: settingsKey)
        }
    }
}
