// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import iTrackpadProtocol

/// Pure deterministic state machine converting **Touch Frames** into ``SynthesizedAction`` sequences.
public struct GestureEngine: Sendable {
    /// Active gesture recognition state.
    public enum Mode: Sendable, Equatable, Hashable {
        case idle
        case oneFinger
        case oneFingerTapDrag
        case twoFingerUndecided
        case twoFingerRightEdgeTriggered
        case twoFingerScroll
        case twoFingerPinch
        case twoFingerRotate
        case threeFingerUndecided
        case threeFingerDrag
        case multiFingerSwipeUndecided(fingerCount: Int)
        case dockSwipeVertical(fingerCount: Int)
        case dockSwipeHorizontal(fingerCount: Int)
        case dockSwipeShowDesktop
        case discreteGestureCompleted
    }

    private enum ScrollAxisMode: Sendable, Equatable {
        case phased2D
        case phasedVerticalOnly
        case unphasedHorizontal
    }

    private struct TouchPoint: Sendable {
        let id: UInt8
        let normalizedX: Double
        let normalizedY: Double
        let xMM: Double
        let yMM: Double
    }

    private struct PositionMM: Sendable {
        let xMM: Double
        let yMM: Double
    }

    /// Fallback Touch Surface width in millimeters when handshake dimensions are absent.
    public static let defaultSurfaceWidthMM: Double = 142.0

    /// Fallback Touch Surface height in millimeters when handshake dimensions are absent.
    public static let defaultSurfaceHeightMM: Double = 66.0

    private static let trackingSpeedMultipliers: [Double] = [
        0.35, 0.45, 0.56, 0.67, 0.78, 0.89, 1.00, 1.18, 1.38, 1.62,
    ]
    private static let scrollSpeedMultipliers: [Double] = [
        0.35, 0.48, 0.60, 0.73, 0.86, 1.00, 1.18, 1.38, 1.62, 1.90,
    ]

    /// Live **Trackpad Settings** governing recognition thresholds, conflict shifts, and scaling.
    public var settings: TrackpadSettings

    /// Physical Touch Surface width in millimeters used to convert normalized coordinates.
    public private(set) var surfaceWidthMM: Double

    /// Physical Touch Surface height in millimeters used to convert normalized coordinates.
    public private(set) var surfaceHeightMM: Double

    /// Current recognizer state.
    public private(set) var mode: Mode = .idle

    /// Whether two-finger scroll inertia ticks should continue via ``advanceMomentum(dt:)``.
    public private(set) var isMomentumActive: Bool = false

    private var maxFingersInSession: Int = 0
    private var sessionStartTime: Double?
    private var lastFrameTime: Double?
    private var startCentroidMM: PositionMM = PositionMM(xMM: 0, yMM: 0)
    private var startNormCentroidX: Double = 0
    private var startNormCentroidY: Double = 0
    private var totalTravelMM: Double = 0
    private var prevTouchPositions: [UInt8: PositionMM] = [:]

    // 1F tap & double-tap-and-drag state
    private var lastTapTime: Double?
    private var lastTapLocationMM: PositionMM?
    private var lastTapWasPrimary: Bool = false
    private var tapCount: Int = 0
    private var isDoubleTapDragCandidate: Bool = false

    // 2F tap (Smart Zoom), right-edge Notification Center, pinch, rotate & scroll state
    private var lastTwoFingerTapTime: Double?
    private var lastTwoFingerTapCentroidMM: PositionMM?
    private var twoFingerAnchorIDs: (UInt8, UInt8)?
    private var twoFingerStartedAtRightEdge: Bool = false
    private var startSpanMM: Double = 0
    private var lastSpanMM: Double = 0
    private var startAngleRad: Double = 0
    private var lastAngleRad: Double = 0
    private var scrollAxisMode: ScrollAxisMode = .phased2D
    private var scrollVelXPerSec: Double = 0
    private var scrollVelYPerSec: Double = 0
    private var scrollRemX: Double = 0
    private var scrollRemY: Double = 0

    // Scroll momentum state
    private var momentumVelXPerSec: Double = 0
    private var momentumVelYPerSec: Double = 0
    private var momentumRemX: Double = 0
    private var momentumRemY: Double = 0

    // DockSwipe & Show Desktop state
    private var dockCumProgress: Double = 0
    private var dockVel: Double = 0
    private var dockVerticalDirectionSign: Double = 1.0
    private var dockHorizontalSign: Double = 1.0
    private var startMeanRadiusMM: Double = 0
    private var lastMeanRadiusMM: Double = 0
    private var showDesktopTouchCount: Int = 0
    // Tracks Mission Control opened by a committed iTrackpad gesture.
    private var isMissionControlLikelyOpen: Bool = false

    /// Creates a gesture engine configured with `settings` and physical Touch Surface dimensions.
    public init(
        settings: TrackpadSettings = TrackpadSettings(),
        surfaceWidthMM: Double = GestureEngine.defaultSurfaceWidthMM,
        surfaceHeightMM: Double = GestureEngine.defaultSurfaceHeightMM
    ) {
        self.settings = settings
        self.surfaceWidthMM = Self.validDimension(surfaceWidthMM, fallback: Self.defaultSurfaceWidthMM)
        self.surfaceHeightMM = Self.validDimension(surfaceHeightMM, fallback: Self.defaultSurfaceHeightMM)
    }

    /// Updates the physical Touch Surface dimensions if both values are finite and `>= 20.0 mm`.
    public mutating func updateSurfaceSize(widthMM: Double, heightMM: Double) {
        guard widthMM.isFinite, heightMM.isFinite, widthMM >= 20.0, heightMM >= 20.0 else {
            return
        }
        surfaceWidthMM = widthMM
        surfaceHeightMM = heightMM
    }

    /// Updates physical Touch Surface dimensions from an incoming ``Handshake`` when provided.
    public mutating func updateSurfaceSize(from handshake: Handshake) {
        guard let width = handshake.surfaceWidthMillimeters,
              let height = handshake.surfaceHeightMillimeters
        else {
            return
        }
        updateSurfaceSize(widthMM: width, heightMM: height)
    }

    /// Processes a single timestamped ``TouchFrame`` and returns deterministic output actions.
    public mutating func process(_ frame: TouchFrame) -> [SynthesizedAction] {
        let now = Double(frame.timestampMicroseconds) / 1_000_000.0
        let dt: Double
        if let prevTime = lastFrameTime {
            let raw = now - prevTime
            dt = raw > 0 ? min(max(raw, 0.002), 0.1) : (1.0 / 120.0)
        } else {
            dt = 1.0 / 120.0
        }
        lastFrameTime = now

        var actions: [SynthesizedAction] = []
        let active: [TouchPoint] = frame.touches.compactMap { sample in
            guard sample.phase.isActive else { return nil }
            let nx = sample.normalizedX
            let ny = sample.normalizedY
            return TouchPoint(
                id: sample.id,
                normalizedX: nx,
                normalizedY: ny,
                xMM: nx * surfaceWidthMM,
                yMM: ny * surfaceHeightMM
            )
        }
        let hadCancel = frame.touches.contains { $0.phase == .cancelled }

        if !active.isEmpty && isMomentumActive {
            stopMomentumState()
            actions.append(.scroll(dx: 0, dy: 0, scrollPhase: .none, momentumPhase: .end))
        }

        if active.isEmpty {
            finishSession(now: now, cancelled: hadCancel, into: &actions)
            return actions
        }

        let centroid = Self.centroidMM(of: active)
        let normCentroidX = active.map(\.normalizedX).reduce(0.0, +) / Double(active.count)
        let normCentroidY = active.map(\.normalizedY).reduce(0.0, +) / Double(active.count)

        if mode == .idle {
            sessionStartTime = now
            maxFingersInSession = active.count
            startCentroidMM = centroid
            startNormCentroidX = normCentroidX
            startNormCentroidY = normCentroidY
            prevTouchPositions = Dictionary(
                active.map { ($0.id, PositionMM(xMM: $0.xMM, yMM: $0.yMM)) },
                uniquingKeysWith: { _, latest in latest }
            )
            totalTravelMM = 0
            scrollVelXPerSec = 0
            scrollVelYPerSec = 0
            scrollRemX = 0
            scrollRemY = 0
            dockCumProgress = 0
            dockVel = 0
            isDoubleTapDragCandidate = false

            if active.count == 1 {
                mode = .oneFinger
                if !settings.threeFingerDragEnabled,
                   lastTapWasPrimary,
                   let prevLoc = lastTapLocationMM,
                   Self.isElapsedWithin(from: lastTapTime, to: now, threshold: 0.24),
                   hypot(centroid.xMM - prevLoc.xMM, centroid.yMM - prevLoc.yMM) < 15.0
                {
                    isDoubleTapDragCandidate = true
                }
            } else if active.count == 2 {
                enterTwoFinger(active: active, centroid: centroid)
            } else if active.count == 3 {
                enterThreeFinger(centroid: centroid)
            } else {
                enterMultiFingerSwipe(active: active, centroid: centroid)
            }
            return actions
        }

        // Compute per-touch-ID matched delta ONLY across touches present in both consecutive frames.
        var sumDX = 0.0
        var sumDY = 0.0
        var matched = 0
        for touch in active {
            if let prev = prevTouchPositions[touch.id] {
                sumDX += (touch.xMM - prev.xMM)
                sumDY += (touch.yMM - prev.yMM)
                matched += 1
            }
        }
        let dxMM = matched > 0 ? (sumDX / Double(matched)) : 0.0
        let dyMM = matched > 0 ? (sumDY / Double(matched)) : 0.0
        prevTouchPositions = Dictionary(
            active.map { ($0.id, PositionMM(xMM: $0.xMM, yMM: $0.yMM)) },
            uniquingKeysWith: { _, latest in latest }
        )

        // Handle staggered finger landing escalation cleanly without emitting stray actions.
        if active.count > maxFingersInSession {
            maxFingersInSession = active.count
            if mode == .oneFinger && totalTravelMM < 4.0 {
                isDoubleTapDragCandidate = false
                if active.count == 2 {
                    enterTwoFinger(active: active, centroid: centroid)
                    return actions
                } else if active.count == 3 {
                    enterThreeFinger(centroid: centroid)
                    return actions
                } else if active.count >= 4 {
                    enterMultiFingerSwipe(active: active, centroid: centroid)
                    return actions
                }
            } else if (mode == .twoFingerUndecided || (mode == .twoFingerScroll && totalTravelMM < 6.0)) && active.count >= 3 {
                if mode == .twoFingerScroll && scrollAxisMode != .unphasedHorizontal {
                    actions.append(.scroll(dx: 0, dy: 0, scrollPhase: .cancelled, momentumPhase: .none))
                }
                if active.count == 3 {
                    enterThreeFinger(centroid: centroid)
                    return actions
                } else {
                    enterMultiFingerSwipe(active: active, centroid: centroid)
                    return actions
                }
            } else if (mode == .threeFingerUndecided || (mode == .threeFingerDrag && totalTravelMM < 8.0)) && active.count >= 4 {
                if mode == .threeFingerDrag {
                    actions.append(.leftUp)
                }
                enterMultiFingerSwipe(active: active, centroid: centroid)
                return actions
            } else if case .multiFingerSwipeUndecided = mode, totalTravelMM < 8.0 {
                enterMultiFingerSwipe(active: active, centroid: centroid)
                return actions
            }
        }

        let stepMM = hypot(dxMM, dyMM)
        totalTravelMM += stepMM

        switch mode {
        case .oneFinger:
            guard active.count == 1 else { return actions }
            if isDoubleTapDragCandidate {
                let heldSeconds = sessionStartTime.map { now - $0 } ?? 0.0
                if totalTravelMM >= 2.2 || heldSeconds >= 0.22 {
                    isDoubleTapDragCandidate = false
                    mode = .oneFingerTapDrag
                    isMissionControlLikelyOpen = false
                    actions.append(.leftDown)
                    if stepMM > 0.01 {
                        let gain = cursorGain(speedMMPerSec: stepMM / dt)
                        actions.append(.moveCursor(dx: dxMM * gain, dy: dyMM * gain, dragging: true))
                    }
                }
                return actions
            }

            guard stepMM > 0.01 else { return actions }
            let gain = cursorGain(speedMMPerSec: stepMM / dt)
            actions.append(.moveCursor(dx: dxMM * gain, dy: dyMM * gain, dragging: false))

        case .oneFingerTapDrag:
            guard active.count >= 1, stepMM > 0.01 else { return actions }
            let gain = cursorGain(speedMMPerSec: stepMM / dt)
            actions.append(.moveCursor(dx: dxMM * gain, dy: dyMM * gain, dragging: true))

        case .twoFingerUndecided:
            guard active.count == 2 else { return actions }
            let totalDX = centroid.xMM - startCentroidMM.xMM
            let totalDY = centroid.yMM - startCentroidMM.yMM
            let moveDist = hypot(totalDX, totalDY)

            if twoFingerStartedAtRightEdge {
                if totalDX <= -8.0 && abs(totalDX) > abs(totalDY) * 1.3 {
                    mode = .twoFingerRightEdgeTriggered
                    actions.append(.notificationCenter)
                    appendHapticIfEnabled(into: &actions)
                    return actions
                }
            }

            let guardForRightEdgeSwipe = twoFingerStartedAtRightEdge
                && totalDX < -0.5
                && abs(totalDX) >= abs(totalDY)

            if let (p0, p1) = twoFingerPair(from: active) {
                let span = hypot(p1.xMM - p0.xMM, p1.yMM - p0.yMM)
                let angle = atan2(p1.yMM - p0.yMM, p1.xMM - p0.xMM)
                let spanRatio = startSpanMM > 5.0 ? abs(span - startSpanMM) / startSpanMM : 0.0
                let angleDeg = abs(Self.normalizeAngle(angle - startAngleRad)) * 180.0 / .pi

                if settings.pinchToZoomEnabled && spanRatio > 0.075 && abs(span - startSpanMM) > 3.0 {
                    mode = .twoFingerPinch
                    lastSpanMM = span
                    actions.append(.magnify(delta: 0.0, phase: .began))
                    return actions
                } else if settings.rotateEnabled && angleDeg > 8.0 && moveDist < 4.0 {
                    mode = .twoFingerRotate
                    lastAngleRad = angle
                    actions.append(.rotate(degreesDelta: 0.0, phase: .began))
                    return actions
                }
            }

            if !guardForRightEdgeSwipe && moveDist > 1.8 {
                let pageMode = settings.effectiveSwipeBetweenPages
                let allowsTwoFingerPageSwipe = (pageMode == .twoFingerScroll || pageMode == .twoOrThreeFinger)
                if allowsTwoFingerPageSwipe {
                    scrollAxisMode = .phased2D
                    mode = .twoFingerScroll
                    actions.append(.scroll(dx: 0, dy: 0, scrollPhase: .began, momentumPhase: .none))
                } else if abs(totalDX) > abs(totalDY) * 1.15 {
                    scrollAxisMode = .unphasedHorizontal
                    mode = .twoFingerScroll
                } else {
                    scrollAxisMode = .phasedVerticalOnly
                    mode = .twoFingerScroll
                    actions.append(.scroll(dx: 0, dy: 0, scrollPhase: .began, momentumPhase: .none))
                }
            }

        case .twoFingerRightEdgeTriggered:
            break

        case .twoFingerScroll:
            guard active.count >= 2 else { return actions }
            let sign = settings.naturalScrolling ? 1.0 : -1.0
            let gain = scrollGain(speedMMPerSec: stepMM / dt)
            var pxX = dxMM * gain * sign
            var pxY = dyMM * gain * sign

            switch scrollAxisMode {
            case .phased2D:
                scrollVelXPerSec = scrollVelXPerSec * 0.55 + (pxX / dt) * 0.45
                scrollVelYPerSec = scrollVelYPerSec * 0.55 + (pxY / dt) * 0.45
            case .phasedVerticalOnly:
                pxX = 0.0
                scrollVelXPerSec = 0.0
                scrollVelYPerSec = scrollVelYPerSec * 0.55 + (pxY / dt) * 0.45
            case .unphasedHorizontal:
                pxY = 0.0
                scrollVelXPerSec = 0.0
                scrollVelYPerSec = 0.0
            }

            scrollRemX += pxX
            scrollRemY += pxY
            let emitX = scrollRemX.rounded(.towardZero)
            let emitY = scrollRemY.rounded(.towardZero)
            if emitX != 0 || emitY != 0 {
                scrollRemX -= emitX
                scrollRemY -= emitY
                let phase: ScrollPhase = (scrollAxisMode == .unphasedHorizontal) ? .none : .changed
                actions.append(.scroll(dx: emitX, dy: emitY, scrollPhase: phase, momentumPhase: .none))
            }

        case .twoFingerPinch:
            guard active.count >= 2, let (p0, p1) = twoFingerPair(from: active) else { return actions }
            let span = hypot(p1.xMM - p0.xMM, p1.yMM - p0.yMM)
            if lastSpanMM > 1.0 {
                let delta = (span - lastSpanMM) / max(startSpanMM, 25.0)
                if abs(delta) > 0.0005 {
                    actions.append(.magnify(delta: delta, phase: .changed))
                }
            }
            lastSpanMM = span

        case .twoFingerRotate:
            guard active.count >= 2, let (p0, p1) = twoFingerPair(from: active) else { return actions }
            let angle = atan2(p1.yMM - p0.yMM, p1.xMM - p0.xMM)
            let deg = -Self.normalizeAngle(angle - lastAngleRad) * 180.0 / .pi
            if abs(deg) > 0.1 {
                actions.append(.rotate(degreesDelta: deg, phase: .changed))
            }
            lastAngleRad = angle

        case .threeFingerUndecided:
            guard active.count == 3 else { return actions }
            let totalDX = centroid.xMM - startCentroidMM.xMM
            let totalDY = centroid.yMM - startCentroidMM.yMM
            let moveDist = hypot(totalDX, totalDY)

            if settings.threeFingerDragEnabled {
                if moveDist > 1.5 {
                    mode = .threeFingerDrag
                    isMissionControlLikelyOpen = false
                    actions.append(.leftDown)
                    appendHapticIfEnabled(into: &actions)
                    if stepMM > 0.01 {
                        let gain = cursorGain(speedMMPerSec: stepMM / dt)
                        actions.append(.moveCursor(dx: dxMM * gain, dy: dyMM * gain, dragging: true))
                    }
                }
                return actions
            }

            if moveDist > 3.2 {
                if abs(totalDX) > abs(totalDY) {
                    let pageMode = settings.effectiveSwipeBetweenPages
                    if pageMode == .threeFingerSwipe || pageMode == .twoOrThreeFinger {
                        if abs(totalDX) >= 8.0 && abs(totalDX) > abs(totalDY) * 1.2 {
                            let direction: NavigationSwipeDirection = totalDX < 0 ? .left : .right
                            mode = .discreteGestureCompleted
                            actions.append(.navigatePages(direction: direction))
                            appendHapticIfEnabled(into: &actions)
                        }
                    } else if settings.effectiveSwipeBetweenFullScreenApps == .threeFingers {
                        beginHorizontalDockSwipe(totalDX: totalDX, fingerCount: 3, into: &actions)
                    }
                } else {
                    routeVerticalSwipe(totalDX: totalDX, totalDY: totalDY, fingerCount: 3, into: &actions)
                }
            }

        case .threeFingerDrag:
            // Freeze immediately during 3 -> 2 -> 1 finger lift so releasing never jumps the cursor.
            guard active.count == 3, stepMM > 0.01 else { return actions }
            let gain = cursorGain(speedMMPerSec: stepMM / dt)
            actions.append(.moveCursor(dx: dxMM * gain, dy: dyMM * gain, dragging: true))

        case .multiFingerSwipeUndecided(let requiredFingers):
            guard active.count >= requiredFingers else { return actions }
            let totalDX = centroid.xMM - startCentroidMM.xMM
            let totalDY = centroid.yMM - startCentroidMM.yMM
            let moveDist = hypot(totalDX, totalDY)
            let currentRadius = Self.meanRadiusMM(of: active, centroid: centroid)
            let radiusDelta = currentRadius - startMeanRadiusMM

            if settings.showDesktopEnabled,
               abs(radiusDelta) > 4.5,
               abs(radiusDelta) / max(startMeanRadiusMM, 10.0) > 0.14,
               abs(radiusDelta) > moveDist * 0.75
            {
                mode = .dockSwipeShowDesktop
                dockCumProgress = radiusDelta / 30.0
                dockVel = 0.0
                lastMeanRadiusMM = currentRadius
                showDesktopTouchCount = active.count
                actions.append(
                    .dockSwipe(
                        motion: .showDesktop,
                        mask: .none,
                        cumulativeProgress: dockCumProgress,
                        dx: 0.0,
                        dy: 0.0,
                        phase: .began,
                        velocity: nil
                    )
                )
                return actions
            }

            if moveDist > 3.2 {
                if abs(totalDY) >= abs(totalDX) {
                    routeVerticalSwipe(totalDX: totalDX, totalDY: totalDY, fingerCount: 4, into: &actions)
                } else if settings.effectiveSwipeBetweenFullScreenApps == .fourFingers {
                    beginHorizontalDockSwipe(totalDX: totalDX, fingerCount: 4, into: &actions)
                }
            }

        case .dockSwipeVertical(let requiredFingers):
            guard active.count >= requiredFingers else { return actions }
            let step = -dyMM / 45.0
            dockCumProgress += step
            dockVel = dockVel * 0.5 + (step / dt) * 0.5
            actions.append(
                .dockSwipe(
                    motion: .missionControl,
                    mask: .none,
                    cumulativeProgress: dockCumProgress,
                    dx: dxMM / 45.0,
                    dy: -step,
                    phase: .changed,
                    velocity: nil
                )
            )

        case .dockSwipeHorizontal(let requiredFingers):
            guard active.count >= requiredFingers else { return actions }
            let signedDelta = (dxMM / 55.0) * dockHorizontalSign
            dockCumProgress += signedDelta
            dockVel = dockVel * 0.5 + (signedDelta / dt) * 0.5
            actions.append(
                .dockSwipe(
                    motion: .spaces,
                    mask: .none,
                    cumulativeProgress: dockCumProgress,
                    dx: dxMM / 55.0,
                    dy: dyMM / 55.0,
                    phase: .changed,
                    velocity: nil
                )
            )

        case .dockSwipeShowDesktop:
            guard active.count >= 4 else { return actions }
            let currentRadius = Self.meanRadiusMM(of: active, centroid: centroid)
            if active.count != showDesktopTouchCount {
                showDesktopTouchCount = active.count
                lastMeanRadiusMM = currentRadius
                return actions
            }
            let step = (currentRadius - lastMeanRadiusMM) / 30.0
            lastMeanRadiusMM = currentRadius
            dockCumProgress += step
            dockVel = dockVel * 0.5 + (step / dt) * 0.5
            actions.append(
                .dockSwipe(
                    motion: .showDesktop,
                    mask: .none,
                    cumulativeProgress: dockCumProgress,
                    dx: 0.0,
                    dy: 0.0,
                    phase: .changed,
                    velocity: nil
                )
            )

        case .discreteGestureCompleted, .idle:
            break
        }

        return actions
    }

    /// Advances active two-finger inertial scroll by `dt` seconds.
    public mutating func advanceMomentum(dt: Double) -> [SynthesizedAction] {
        guard isMomentumActive else {
            return []
        }
        let clampedDT = min(max(dt, 0.001), 0.1)
        let decay = pow(0.942, clampedDT * 60.0)
        momentumVelXPerSec *= decay
        momentumVelYPerSec *= decay

        let frameStepMag = hypot(momentumVelXPerSec, momentumVelYPerSec) / 60.0
        if frameStepMag < 0.45 {
            stopMomentumState()
            return [.scroll(dx: 0, dy: 0, scrollPhase: .none, momentumPhase: .end)]
        }

        momentumRemX += momentumVelXPerSec * clampedDT
        momentumRemY += momentumVelYPerSec * clampedDT
        let emitX = momentumRemX.rounded(.towardZero)
        let emitY = momentumRemY.rounded(.towardZero)
        guard emitX != 0 || emitY != 0 else {
            return []
        }
        momentumRemX -= emitX
        momentumRemY -= emitY
        return [.scroll(dx: emitX, dy: emitY, scrollPhase: .none, momentumPhase: .continue)]
    }

    /// Resets the state machine cleanly and returns any release/cancel actions needed to avoid stuck state.
    public mutating func reset() -> [SynthesizedAction] {
        var actions: [SynthesizedAction] = []

        switch mode {
        case .oneFingerTapDrag, .threeFingerDrag:
            actions.append(.leftUp)
        case .twoFingerScroll:
            if scrollAxisMode != .unphasedHorizontal {
                actions.append(.scroll(dx: 0, dy: 0, scrollPhase: .cancelled, momentumPhase: .none))
            }
        case .twoFingerPinch:
            actions.append(.magnify(delta: 0.0, phase: .cancelled))
        case .twoFingerRotate:
            actions.append(.rotate(degreesDelta: 0.0, phase: .cancelled))
        case .dockSwipeVertical:
            actions.append(
                .dockSwipe(
                    motion: .missionControl,
                    mask: .none,
                    cumulativeProgress: dockCumProgress,
                    dx: 0.0,
                    dy: 0.0,
                    phase: .cancelled,
                    velocity: 0.0
                )
            )
        case .dockSwipeHorizontal:
            actions.append(
                .dockSwipe(
                    motion: .spaces,
                    mask: .none,
                    cumulativeProgress: dockCumProgress,
                    dx: 0.0,
                    dy: 0.0,
                    phase: .cancelled,
                    velocity: 0.0
                )
            )
        case .dockSwipeShowDesktop:
            actions.append(
                .dockSwipe(
                    motion: .showDesktop,
                    mask: .none,
                    cumulativeProgress: dockCumProgress,
                    dx: 0.0,
                    dy: 0.0,
                    phase: .cancelled,
                    velocity: 0.0
                )
            )
        case .idle,
             .oneFinger,
             .twoFingerUndecided,
             .twoFingerRightEdgeTriggered,
             .threeFingerUndecided,
             .multiFingerSwipeUndecided,
             .discreteGestureCompleted:
            break
        }

        if isMomentumActive {
            actions.append(.scroll(dx: 0, dy: 0, scrollPhase: .none, momentumPhase: .end))
        }

        clearAllState()
        return actions
    }

    // MARK: - Transition & Finish Helpers

    private mutating func enterTwoFinger(active: [TouchPoint], centroid: PositionMM) {
        mode = .twoFingerUndecided
        startCentroidMM = centroid
        let sorted = active.sorted { $0.id < $1.id }
        if sorted.count >= 2 {
            let p0 = sorted[0]
            let p1 = sorted[1]
            twoFingerAnchorIDs = (p0.id, p1.id)
            startSpanMM = hypot(p1.xMM - p0.xMM, p1.yMM - p0.yMM)
            lastSpanMM = startSpanMM
            startAngleRad = atan2(p1.yMM - p0.yMM, p1.xMM - p0.xMM)
            lastAngleRad = startAngleRad
        } else {
            twoFingerAnchorIDs = nil
        }

        let maxNormX = active.map(\.normalizedX).max() ?? 0.0
        let meanNormX = active.map(\.normalizedX).reduce(0.0, +) / Double(max(active.count, 1))
        twoFingerStartedAtRightEdge = settings.notificationCenterEnabled
            && maxNormX >= 0.88
            && meanNormX >= 0.82
    }

    private mutating func enterThreeFinger(centroid: PositionMM) {
        mode = .threeFingerUndecided
        startCentroidMM = centroid
    }

    private mutating func enterMultiFingerSwipe(active: [TouchPoint], centroid: PositionMM) {
        mode = .multiFingerSwipeUndecided(fingerCount: active.count)
        startCentroidMM = centroid
        startMeanRadiusMM = Self.meanRadiusMM(of: active, centroid: centroid)
        lastMeanRadiusMM = startMeanRadiusMM
        showDesktopTouchCount = active.count
    }

    private mutating func routeVerticalSwipe(
        totalDX: Double,
        totalDY: Double,
        fingerCount: Int,
        into actions: inout [SynthesizedAction]
    ) {
        let swipeSetting: MultiFingerSwipeMode = fingerCount == 3 ? .threeFingers : .fourFingers
        let missionControlMatches = settings.effectiveMissionControl == swipeSetting
        let appExposeMatches = settings.effectiveAppExpose == swipeSetting
        if missionControlMatches,
           totalDY < 0 || (totalDY > 0 && (!appExposeMatches || isMissionControlLikelyOpen))
        {
            beginVerticalMissionControl(totalDY: totalDY, fingerCount: fingerCount, into: &actions)
        } else if appExposeMatches, totalDY >= 8.0, totalDY > abs(totalDX) * 1.2 {
            mode = .discreteGestureCompleted
            actions.append(.appExpose)
            appendHapticIfEnabled(into: &actions)
        }
    }

    private mutating func beginVerticalMissionControl(
        totalDY: Double,
        fingerCount: Int,
        into actions: inout [SynthesizedAction]
    ) {
        mode = .dockSwipeVertical(fingerCount: fingerCount)
        dockVerticalDirectionSign = totalDY < 0 ? 1.0 : -1.0
        let step = -totalDY / 45.0
        dockCumProgress = step
        dockVel = 0.0
        actions.append(
            .dockSwipe(
                motion: .missionControl,
                mask: .none,
                cumulativeProgress: dockCumProgress,
                dx: 0.0,
                dy: -step,
                phase: .began,
                velocity: nil
            )
        )
    }

    private mutating func beginHorizontalDockSwipe(
        totalDX: Double,
        fingerCount: Int,
        into actions: inout [SynthesizedAction]
    ) {
        mode = .dockSwipeHorizontal(fingerCount: fingerCount)
        let mask: DockSwipeDirectionMask = totalDX >= 0 ? .right : .left
        dockHorizontalSign = totalDX >= 0 ? 1.0 : -1.0
        let step = abs(totalDX) / 55.0
        dockCumProgress = step
        dockVel = 0.0
        actions.append(
            .dockSwipe(
                motion: .spaces,
                mask: mask,
                cumulativeProgress: dockCumProgress,
                dx: totalDX / 55.0,
                dy: 0.0,
                phase: .began,
                velocity: nil
            )
        )
    }

    private mutating func finishSession(
        now: Double,
        cancelled: Bool,
        into actions: inout [SynthesizedAction]
    ) {
        switch mode {
        case .oneFinger:
            if !cancelled,
               maxFingersInSession == 1,
               Self.isElapsedWithin(from: sessionStartTime, to: now, threshold: 0.22),
               totalTravelMM < 3.5
            {
                isMissionControlLikelyOpen = false
                if isCornerSecondaryClick(normX: startNormCentroidX, normY: startNormCentroidY) {
                    tapCount = 0
                    lastTapTime = nil
                    lastTapLocationMM = nil
                    lastTapWasPrimary = false
                    actions.append(.rightClick)
                } else {
                    if lastTapWasPrimary,
                       let prevLoc = lastTapLocationMM,
                       Self.isElapsedWithin(from: lastTapTime, to: now, threshold: 0.30),
                       hypot(startCentroidMM.xMM - prevLoc.xMM, startCentroidMM.yMM - prevLoc.yMM) < 15.0
                    {
                        tapCount += 1
                    } else {
                        tapCount = 1
                    }
                    lastTapTime = now
                    lastTapLocationMM = startCentroidMM
                    lastTapWasPrimary = true
                    actions.append(.leftClick(clickCount: tapCount))
                }
            }

        case .oneFingerTapDrag, .threeFingerDrag:
            tapCount = 0
            lastTapWasPrimary = false
            actions.append(.leftUp)

        case .twoFingerUndecided:
            if !cancelled,
               maxFingersInSession == 2,
               Self.isElapsedWithin(from: sessionStartTime, to: now, threshold: 0.24),
               totalTravelMM < 4.5
            {
                let isDoubleTwoFingerTap: Bool
                if let prevLoc = lastTwoFingerTapCentroidMM,
                   Self.isElapsedWithin(from: lastTwoFingerTapTime, to: now, threshold: 0.32),
                   hypot(startCentroidMM.xMM - prevLoc.xMM, startCentroidMM.yMM - prevLoc.yMM) < 20.0
                {
                    isDoubleTwoFingerTap = true
                } else {
                    isDoubleTwoFingerTap = false
                }

                if isDoubleTwoFingerTap {
                    if settings.smartZoomEnabled {
                        lastTwoFingerTapTime = nil
                        lastTwoFingerTapCentroidMM = nil
                        actions.append(.smartZoom)
                        appendHapticIfEnabled(into: &actions)
                    } else if settings.secondaryClickMode == .twoFingerTap {
                        lastTwoFingerTapTime = now
                        lastTwoFingerTapCentroidMM = startCentroidMM
                        isMissionControlLikelyOpen = false
                        actions.append(.rightClick)
                        appendHapticIfEnabled(into: &actions)
                    }
                } else {
                    lastTwoFingerTapTime = now
                    lastTwoFingerTapCentroidMM = startCentroidMM
                    if settings.secondaryClickMode == .twoFingerTap {
                        isMissionControlLikelyOpen = false
                        actions.append(.rightClick)
                        appendHapticIfEnabled(into: &actions)
                    }
                }
            }

        case .twoFingerScroll:
            if scrollAxisMode != .unphasedHorizontal {
                actions.append(.scroll(dx: 0, dy: 0, scrollPhase: cancelled ? .cancelled : .ended, momentumPhase: .none))
                if !cancelled {
                    beginMomentum(vxPerSec: scrollVelXPerSec, vyPerSec: scrollVelYPerSec, into: &actions)
                }
            }

        case .twoFingerPinch:
            actions.append(.magnify(delta: 0.0, phase: cancelled ? .cancelled : .ended))

        case .twoFingerRotate:
            actions.append(.rotate(degreesDelta: 0.0, phase: cancelled ? .cancelled : .ended))

        case .threeFingerUndecided:
            if !cancelled,
               maxFingersInSession == 3,
               Self.isElapsedWithin(from: sessionStartTime, to: now, threshold: 0.24),
               totalTravelMM < 4.5
            {
                if settings.lookUpWithThreeFingerTap {
                    actions.append(.lookUp)
                    appendHapticIfEnabled(into: &actions)
                }
            }

        case .dockSwipeVertical:
            let signedProgress = dockCumProgress * dockVerticalDirectionSign
            let signedVelocity = dockVel * dockVerticalDirectionSign
            let shouldCancel = cancelled || signedProgress <= 0.0 || (signedProgress < 0.25 && signedVelocity < 1.2)
            if !shouldCancel {
                isMissionControlLikelyOpen = dockVerticalDirectionSign > 0
            }
            actions.append(
                .dockSwipe(
                    motion: .missionControl,
                    mask: .none,
                    cumulativeProgress: dockCumProgress,
                    dx: 0.0,
                    dy: 0.0,
                    phase: shouldCancel ? .cancelled : .ended,
                    velocity: shouldCancel ? 0.0 : dockVel
                )
            )

        case .dockSwipeHorizontal:
            let shouldCancel = cancelled || dockCumProgress <= 0.0 || (dockCumProgress < 0.25 && dockVel < 1.2)
            if !shouldCancel {
                isMissionControlLikelyOpen = false
            }
            actions.append(
                .dockSwipe(
                    motion: .spaces,
                    mask: .none,
                    cumulativeProgress: dockCumProgress,
                    dx: 0.0,
                    dy: 0.0,
                    phase: shouldCancel ? .cancelled : .ended,
                    velocity: shouldCancel ? 0.0 : dockVel
                )
            )

        case .dockSwipeShowDesktop:
            let shouldCancel = cancelled || (abs(dockCumProgress) < 0.25 && abs(dockVel) < 1.2)
            if shouldCancel {
                actions.append(
                    .dockSwipe(
                        motion: .showDesktop,
                        mask: .none,
                        cumulativeProgress: dockCumProgress,
                        dx: 0.0,
                        dy: 0.0,
                        phase: .cancelled,
                        velocity: 0.0
                    )
                )
            } else {
                isMissionControlLikelyOpen = false
                let alignedVelocity = (dockVel * dockCumProgress > 0 && abs(dockVel) >= 1.5)
                    ? dockVel
                    : copysign(3.5, dockCumProgress)
                actions.append(
                    .dockSwipe(
                        motion: .showDesktop,
                        mask: .none,
                        cumulativeProgress: dockCumProgress,
                        dx: 0.0,
                        dy: 0.0,
                        phase: .ended,
                        velocity: alignedVelocity
                    )
                )
            }

        case .idle,
             .twoFingerRightEdgeTriggered,
             .multiFingerSwipeUndecided,
             .discreteGestureCompleted:
            break
        }

        clearSessionState()
    }

    private mutating func beginMomentum(
        vxPerSec: Double,
        vyPerSec: Double,
        into actions: inout [SynthesizedAction]
    ) {
        var stepX = vxPerSec / 60.0
        var stepY = vyPerSec / 60.0
        let mag = hypot(stepX, stepY)
        guard mag > 2.0 else {
            return
        }

        var scaledVX = vxPerSec
        var scaledVY = vyPerSec
        if mag > 160.0 {
            let scale = 160.0 / mag
            stepX *= scale
            stepY *= scale
            scaledVX *= scale
            scaledVY *= scale
        }

        isMomentumActive = true
        momentumVelXPerSec = scaledVX
        momentumVelYPerSec = scaledVY
        momentumRemX = 0.0
        momentumRemY = 0.0

        let emitX = stepX.rounded(.towardZero)
        let emitY = stepY.rounded(.towardZero)
        momentumRemX = stepX - emitX
        momentumRemY = stepY - emitY

        actions.append(.scroll(dx: emitX, dy: emitY, scrollPhase: .none, momentumPhase: .begin))
    }

    private mutating func stopMomentumState() {
        isMomentumActive = false
        momentumVelXPerSec = 0
        momentumVelYPerSec = 0
        momentumRemX = 0
        momentumRemY = 0
    }

    private mutating func clearSessionState() {
        mode = .idle
        maxFingersInSession = 0
        sessionStartTime = nil
        totalTravelMM = 0
        prevTouchPositions.removeAll()
        isDoubleTapDragCandidate = false
        twoFingerAnchorIDs = nil
        twoFingerStartedAtRightEdge = false
        scrollAxisMode = .phased2D
        scrollVelXPerSec = 0
        scrollVelYPerSec = 0
        scrollRemX = 0
        scrollRemY = 0
        dockCumProgress = 0
        dockVel = 0
        dockVerticalDirectionSign = 1.0
        startMeanRadiusMM = 0
        lastMeanRadiusMM = 0
        showDesktopTouchCount = 0
    }

    private mutating func clearAllState() {
        clearSessionState()
        isMissionControlLikelyOpen = false
        stopMomentumState()
        lastFrameTime = nil
        lastTapTime = nil
        lastTapLocationMM = nil
        lastTapWasPrimary = false
        tapCount = 0
        lastTwoFingerTapTime = nil
        lastTwoFingerTapCentroidMM = nil
    }

    private func isCornerSecondaryClick(normX: Double, normY: Double) -> Bool {
        switch settings.secondaryClickMode {
        case .bottomRightCorner:
            return normX >= 0.72 && normY >= 0.72
        case .bottomLeftCorner:
            return normX <= 0.28 && normY >= 0.72
        case .twoFingerTap, .off:
            return false
        }
    }

    private func twoFingerPair(from active: [TouchPoint]) -> (TouchPoint, TouchPoint)? {
        guard active.count >= 2 else {
            return nil
        }
        if let (id0, id1) = twoFingerAnchorIDs,
           let t0 = active.first(where: { $0.id == id0 }),
           let t1 = active.first(where: { $0.id == id1 })
        {
            return (t0, t1)
        }
        let sorted = active.sorted { $0.id < $1.id }
        return (sorted[0], sorted[1])
    }

    private func appendHapticIfEnabled(into actions: inout [SynthesizedAction]) {
        guard settings.hapticFeedbackEnabled else {
            return
        }
        actions.append(.hapticPulse(HapticPulse(strength: settings.clickStrength)))
    }

    private func cursorGain(speedMMPerSec: Double) -> Double {
        let v = max(speedMMPerSec, 0.0)
        let base: Double
        if v < 20.0 {
            base = 6.0 + 0.12 * v
        } else if v < 120.0 {
            base = 8.4 + 0.16 * (v - 20.0)
        } else {
            base = min(24.4 + 0.06 * (v - 120.0), 34.0)
        }
        let multiplier = Self.trackingSpeedMultipliers[settings.trackingSpeed]
        return base * multiplier
    }

    private func scrollGain(speedMMPerSec: Double) -> Double {
        let v = max(speedMMPerSec, 0.0)
        let base: Double
        if v < 25.0 {
            base = 12.0 + 0.16 * v
        } else if v < 120.0 {
            base = 16.0 + 0.28 * (v - 25.0)
        } else {
            base = min(42.6 + 0.22 * (v - 120.0), 82.0)
        }
        let multiplier = Self.scrollSpeedMultipliers[settings.scrollSpeed]
        return base * multiplier
    }

    private static func centroidMM(of touches: [TouchPoint]) -> PositionMM {
        let count = Double(max(touches.count, 1))
        let sumX = touches.reduce(0.0) { $0 + $1.xMM }
        let sumY = touches.reduce(0.0) { $0 + $1.yMM }
        return PositionMM(xMM: sumX / count, yMM: sumY / count)
    }

    private static func meanRadiusMM(of touches: [TouchPoint], centroid: PositionMM) -> Double {
        guard !touches.isEmpty else { return 0.0 }
        let total = touches.reduce(0.0) { partial, touch in
            partial + hypot(touch.xMM - centroid.xMM, touch.yMM - centroid.yMM)
        }
        return total / Double(touches.count)
    }

    private static func normalizeAngle(_ angle: Double) -> Double {
        var r = angle
        while r > .pi { r -= 2.0 * .pi }
        while r < -.pi { r += 2.0 * .pi }
        return r
    }

    private static func isElapsedWithin(
        from start: Double?,
        to end: Double,
        threshold: Double
    ) -> Bool {
        guard let start else { return false }
        let delta = end - start
        return delta >= 0.0 && delta < threshold
    }

    private static func validDimension(_ value: Double, fallback: Double) -> Double {
        guard value.isFinite, value >= 20.0 else {
            return fallback
        }
        return value
    }
}
