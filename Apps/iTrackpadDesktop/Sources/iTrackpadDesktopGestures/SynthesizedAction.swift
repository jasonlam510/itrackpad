// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import iTrackpadProtocol

/// HID gesture lifecycle phase matching `IOHIDEventPhaseBits` on macOS.
public enum GesturePhase: UInt32, Sendable, Equatable, Hashable, CaseIterable {
    case began = 1
    case changed = 2
    case ended = 4
    case cancelled = 8
}

/// CoreGraphics scroll phase values for `CGEventField.scrollWheelEventScrollPhase`.
public enum ScrollPhase: Int64, Sendable, Equatable, Hashable, CaseIterable {
    case none = 0
    case began = 1
    case changed = 2
    case ended = 4
    case cancelled = 8
    case mayBegin = 128
}

/// CoreGraphics momentum phase values for `CGEventField.scrollWheelEventMomentumPhase`.
public enum ScrollMomentumPhase: Int64, Sendable, Equatable, Hashable, CaseIterable {
    case none = 0
    case begin = 1
    case `continue` = 2
    case end = 3
}

/// Horizontal direction for three-finger page navigation swipes (`Swipe between pages`).
public enum NavigationSwipeDirection: Sendable, Equatable, Hashable, CaseIterable {
    case left
    case right
}

/// macOS `IOHIDEventTypeDockSwipe` motion axis selector (`field 123` / `kIOHIDEventFieldDockSwipeMotion`).
public enum DockSwipeMotion: Int, Sendable, Equatable, Hashable, CaseIterable {
    case spaces = 1
    case missionControl = 2
    case showDesktop = 3
}

/// Direction bitmask applied on `DockSwipe` begin frames (`field 115/117/164` / `kIOHIDEventFieldDockSwipeMask`).
public enum DockSwipeDirectionMask: Int, Sendable, Equatable, Hashable, CaseIterable {
    case none = 0
    case up = 1
    case down = 2
    case left = 4
    case right = 8
}

/// Deterministic macOS input or iPhone haptic action emitted by ``GestureEngine``.
public enum SynthesizedAction: Sendable, Equatable {
    case moveCursor(dx: Double, dy: Double, dragging: Bool)
    case leftClick(clickCount: Int)
    case leftDown
    case leftUp
    case rightClick
    case scroll(dx: Double, dy: Double, scrollPhase: ScrollPhase, momentumPhase: ScrollMomentumPhase)
    case magnify(delta: Double, phase: GesturePhase)
    case rotate(degreesDelta: Double, phase: GesturePhase)
    case smartZoom
    case lookUp
    case navigatePages(direction: NavigationSwipeDirection)
    case dockSwipe(
        motion: DockSwipeMotion,
        mask: DockSwipeDirectionMask,
        cumulativeProgress: Double,
        dx: Double,
        dy: Double,
        phase: GesturePhase,
        velocity: Double?
    )
    case appExpose
    case notificationCenter
    case hapticPulse(HapticPulse)
}

/// Sink that translates ``SynthesizedAction`` values into macOS HID/CG events or records them in tests.
public protocol ActionSynthesizing: AnyObject, Sendable {
    func perform(_ action: SynthesizedAction)
    func perform(_ actions: [SynthesizedAction])
    func reset()
}

extension ActionSynthesizing {
    /// Performs an ordered batch of synthesized actions sequentially.
    public func perform(_ actions: [SynthesizedAction]) {
        for action in actions {
            perform(action)
        }
    }
}
