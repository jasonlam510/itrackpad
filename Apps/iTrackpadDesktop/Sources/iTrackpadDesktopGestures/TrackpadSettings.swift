// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import iTrackpadProtocol

/// Secondary-click behavior configured in the **Point & Click** tab of **Trackpad Settings**.
public enum SecondaryClickMode: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case twoFingerTap
    case bottomRightCorner
    case bottomLeftCorner
    case off

    /// Localized macOS System Settings display label for this option.
    public var displayName: String {
        switch self {
        case .twoFingerTap:
            return "Click or Tap with Two Fingers"
        case .bottomRightCorner:
            return "Click in Bottom Right Corner"
        case .bottomLeftCorner:
            return "Click in Bottom Left Corner"
        case .off:
            return "Off"
        }
    }
}

/// Page-navigation gesture configured in the **More Gestures** tab of **Trackpad Settings**.
public enum SwipeBetweenPagesMode: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case twoFingerScroll
    case threeFingerSwipe
    case twoOrThreeFinger
    case off

    /// Localized macOS System Settings display label for this option.
    public var displayName: String {
        switch self {
        case .twoFingerScroll:
            return "Scroll Left or Right with Two Fingers"
        case .threeFingerSwipe:
            return "Swipe with Three Fingers"
        case .twoOrThreeFinger:
            return "Swipe with Two or Three Fingers"
        case .off:
            return "Off"
        }
    }
}

/// Multi-finger swipe assignment for **Mission Control**, **App Exposé**, and **Swipe between full-screen applications**.
public enum MultiFingerSwipeMode: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case threeFingers
    case fourFingers
    case off

    /// Required simultaneous finger count (`3`, `4`), or `nil` when disabled.
    public var fingerCount: Int? {
        switch self {
        case .threeFingers:
            return 3
        case .fourFingers:
            return 4
        case .off:
            return nil
        }
    }

    /// Short display label describing the finger count or disabled state.
    public var displayName: String {
        switch self {
        case .threeFingers:
            return "Swipe with Three Fingers"
        case .fourFingers:
            return "Swipe with Four Fingers"
        case .off:
            return "Off"
        }
    }
}

/// Apple-Trackpad-style preference model owned exclusively by **iTrackpad Desktop**.
public struct TrackpadSettings: Sendable, Equatable, Hashable, Codable {
    public static let trackingSpeedRange: ClosedRange<Int> = 0...9
    public static let scrollSpeedRange: ClosedRange<Int> = 0...9
    public static let defaultTrackingSpeed: Int = 6
    public static let defaultScrollSpeed: Int = 5

    // MARK: - Point & Click

    /// Cursor tracking speed tick (`0...9`, default `6`).
    public var trackingSpeed: Int {
        didSet {
            trackingSpeed = Self.clamp(trackingSpeed, to: Self.trackingSpeedRange)
        }
    }

    /// Taptic click intensity synced to **iTrackpad** via **Device Preferences**.
    public var clickStrength: ClickStrength

    /// Whether Taptic feedback pulses are enabled on **iTrackpad**.
    public var hapticFeedbackEnabled: Bool

    /// Whether tapping with three fingers triggers **Look up & data detectors**.
    public var lookUpWithThreeFingerTap: Bool

    /// Secondary-click trigger mode.
    public var secondaryClickMode: SecondaryClickMode

    /// Tap-to-click with one finger; always `true` because the **Touch Surface** has no physical switch.
    public var tapToClickEnabled: Bool {
        didSet {
            if !tapToClickEnabled {
                tapToClickEnabled = true
            }
        }
    }

    /// Whether three-finger dragging is enabled (shifts 3-finger swipes in **More Gestures** to 4 fingers).
    public var threeFingerDragEnabled: Bool

    // MARK: - Scroll & Zoom

    /// Whether scroll content tracks finger direction (`Natural scrolling`).
    public var naturalScrolling: Bool

    /// Scroll speed tick (`0...9`, default `5`).
    public var scrollSpeed: Int {
        didSet {
            scrollSpeed = Self.clamp(scrollSpeed, to: Self.scrollSpeedRange)
        }
    }

    /// Whether two-finger pinch-to-zoom is enabled.
    public var pinchToZoomEnabled: Bool

    /// Whether two-finger double-tap Smart Zoom is enabled.
    public var smartZoomEnabled: Bool

    /// Whether two-finger rotation is enabled.
    public var rotateEnabled: Bool

    // MARK: - More Gestures

    /// Raw stored preference for **Swipe between pages**.
    public var swipeBetweenPages: SwipeBetweenPagesMode

    /// Raw stored preference for **Swipe between full-screen applications** (Spaces).
    public var swipeBetweenFullScreenApps: MultiFingerSwipeMode

    /// Whether swiping left from the right edge with two fingers toggles Notification Center.
    public var notificationCenterEnabled: Bool

    /// Raw stored preference for **Mission Control**.
    public var missionControl: MultiFingerSwipeMode

    /// Raw stored preference for **App Exposé**.
    public var appExpose: MultiFingerSwipeMode

    /// Whether spreading with thumb and three fingers reveals the desktop (**Show Desktop**).
    public var showDesktopEnabled: Bool

    /// Creates a **Trackpad Settings** value with v1.0 defaults and enforced bounds.
    public init(
        trackingSpeed: Int = TrackpadSettings.defaultTrackingSpeed,
        clickStrength: ClickStrength = .medium,
        hapticFeedbackEnabled: Bool = true,
        lookUpWithThreeFingerTap: Bool = true,
        secondaryClickMode: SecondaryClickMode = .twoFingerTap,
        tapToClickEnabled: Bool = true,
        threeFingerDragEnabled: Bool = false,
        naturalScrolling: Bool = true,
        scrollSpeed: Int = TrackpadSettings.defaultScrollSpeed,
        pinchToZoomEnabled: Bool = true,
        smartZoomEnabled: Bool = true,
        rotateEnabled: Bool = true,
        swipeBetweenPages: SwipeBetweenPagesMode = .twoFingerScroll,
        swipeBetweenFullScreenApps: MultiFingerSwipeMode = .threeFingers,
        notificationCenterEnabled: Bool = true,
        missionControl: MultiFingerSwipeMode = .threeFingers,
        appExpose: MultiFingerSwipeMode = .off,
        showDesktopEnabled: Bool = true
    ) {
        self.trackingSpeed = Self.clamp(trackingSpeed, to: Self.trackingSpeedRange)
        self.clickStrength = clickStrength
        self.hapticFeedbackEnabled = hapticFeedbackEnabled
        self.lookUpWithThreeFingerTap = lookUpWithThreeFingerTap
        self.secondaryClickMode = secondaryClickMode
        self.tapToClickEnabled = true
        self.threeFingerDragEnabled = threeFingerDragEnabled
        self.naturalScrolling = naturalScrolling
        self.scrollSpeed = Self.clamp(scrollSpeed, to: Self.scrollSpeedRange)
        self.pinchToZoomEnabled = pinchToZoomEnabled
        self.smartZoomEnabled = smartZoomEnabled
        self.rotateEnabled = rotateEnabled
        self.swipeBetweenPages = swipeBetweenPages
        self.swipeBetweenFullScreenApps = swipeBetweenFullScreenApps
        self.notificationCenterEnabled = notificationCenterEnabled
        self.missionControl = missionControl
        self.appExpose = appExpose
        self.showDesktopEnabled = showDesktopEnabled
        _ = tapToClickEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case trackingSpeed
        case clickStrength
        case hapticFeedbackEnabled
        case lookUpWithThreeFingerTap
        case secondaryClickMode
        case tapToClickEnabled
        case threeFingerDragEnabled
        case naturalScrolling
        case scrollSpeed
        case pinchToZoomEnabled
        case smartZoomEnabled
        case rotateEnabled
        case swipeBetweenPages
        case swipeBetweenFullScreenApps
        case notificationCenterEnabled
        case missionControl
        case appExpose
        case showDesktopEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = TrackpadSettings()

        let rawTrackingSpeed = try container.decodeIfPresent(Int.self, forKey: .trackingSpeed) ?? defaults.trackingSpeed
        let rawScrollSpeed = try container.decodeIfPresent(Int.self, forKey: .scrollSpeed) ?? defaults.scrollSpeed

        self.init(
            trackingSpeed: rawTrackingSpeed,
            clickStrength: try container.decodeIfPresent(ClickStrength.self, forKey: .clickStrength) ?? defaults.clickStrength,
            hapticFeedbackEnabled: try container.decodeIfPresent(Bool.self, forKey: .hapticFeedbackEnabled) ?? defaults.hapticFeedbackEnabled,
            lookUpWithThreeFingerTap: try container.decodeIfPresent(Bool.self, forKey: .lookUpWithThreeFingerTap) ?? defaults.lookUpWithThreeFingerTap,
            secondaryClickMode: try container.decodeIfPresent(SecondaryClickMode.self, forKey: .secondaryClickMode) ?? defaults.secondaryClickMode,
            tapToClickEnabled: true,
            threeFingerDragEnabled: try container.decodeIfPresent(Bool.self, forKey: .threeFingerDragEnabled) ?? defaults.threeFingerDragEnabled,
            naturalScrolling: try container.decodeIfPresent(Bool.self, forKey: .naturalScrolling) ?? defaults.naturalScrolling,
            scrollSpeed: rawScrollSpeed,
            pinchToZoomEnabled: try container.decodeIfPresent(Bool.self, forKey: .pinchToZoomEnabled) ?? defaults.pinchToZoomEnabled,
            smartZoomEnabled: try container.decodeIfPresent(Bool.self, forKey: .smartZoomEnabled) ?? defaults.smartZoomEnabled,
            rotateEnabled: try container.decodeIfPresent(Bool.self, forKey: .rotateEnabled) ?? defaults.rotateEnabled,
            swipeBetweenPages: try container.decodeIfPresent(SwipeBetweenPagesMode.self, forKey: .swipeBetweenPages) ?? defaults.swipeBetweenPages,
            swipeBetweenFullScreenApps: try container.decodeIfPresent(MultiFingerSwipeMode.self, forKey: .swipeBetweenFullScreenApps) ?? defaults.swipeBetweenFullScreenApps,
            notificationCenterEnabled: try container.decodeIfPresent(Bool.self, forKey: .notificationCenterEnabled) ?? defaults.notificationCenterEnabled,
            missionControl: try container.decodeIfPresent(MultiFingerSwipeMode.self, forKey: .missionControl) ?? defaults.missionControl,
            appExpose: try container.decodeIfPresent(MultiFingerSwipeMode.self, forKey: .appExpose) ?? defaults.appExpose,
            showDesktopEnabled: try container.decodeIfPresent(Bool.self, forKey: .showDesktopEnabled) ?? defaults.showDesktopEnabled
        )
    }

    // MARK: - Conflict Resolution Helpers

    /// Whether three-finger swipe options in **More Gestures** should be disabled in the UI due to **Three-finger drag**.
    public var isThreeFingerOptionDisabled: Bool {
        threeFingerDragEnabled
    }

    /// Runtime page-swipe mode after applying **Three-finger drag** conflict rules.
    public var effectiveSwipeBetweenPages: SwipeBetweenPagesMode {
        guard threeFingerDragEnabled else {
            return swipeBetweenPages
        }
        switch swipeBetweenPages {
        case .twoFingerScroll, .twoOrThreeFinger:
            return .twoFingerScroll
        case .threeFingerSwipe, .off:
            return .off
        }
    }

    /// Runtime Spaces swipe mode after shifting `.threeFingers` -> `.fourFingers` when **Three-finger drag** is enabled.
    public var effectiveSwipeBetweenFullScreenApps: MultiFingerSwipeMode {
        effectiveMultiFingerMode(swipeBetweenFullScreenApps)
    }

    /// Runtime **Mission Control** mode after shifting `.threeFingers` -> `.fourFingers` when **Three-finger drag** is enabled.
    public var effectiveMissionControl: MultiFingerSwipeMode {
        effectiveMultiFingerMode(missionControl)
    }

    /// Runtime **App Exposé** mode after shifting `.threeFingers` -> `.fourFingers` when **Three-finger drag** is enabled.
    public var effectiveAppExpose: MultiFingerSwipeMode {
        effectiveMultiFingerMode(appExpose)
    }

    /// Projects the iPhone-side **Device Preferences** subset for L2CAP sync.
    public func devicePreferences(
        orientation: LandscapeOrientation = .landscape270,
        idleDimSeconds: UInt16 = ProtocolConstants.defaultIdleDimSeconds
    ) -> DevicePreferences {
        DevicePreferences(
            hapticEnabled: hapticFeedbackEnabled,
            clickStrength: clickStrength,
            orientation: orientation,
            idleDimSeconds: idleDimSeconds
        )
    }

    private func effectiveMultiFingerMode(_ mode: MultiFingerSwipeMode) -> MultiFingerSwipeMode {
        if threeFingerDragEnabled && mode == .threeFingers {
            return .fourFingers
        }
        return mode
    }

    private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
