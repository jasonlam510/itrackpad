// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import Testing
import iTrackpadProtocol
@testable import iTrackpadDesktopGestures

@Suite("GestureEngine")
struct GestureEngineTests {
    private static let widthMM = GestureEngine.defaultSurfaceWidthMM
    private static let heightMM = GestureEngine.defaultSurfaceHeightMM

    private func makeTouch(
        id: UInt8,
        phase: TouchPhase,
        xMM: Double,
        yMM: Double,
        widthMM: Double = GestureEngineTests.widthMM,
        heightMM: Double = GestureEngineTests.heightMM
    ) -> TouchSample {
        TouchSample(
            id: id,
            phase: phase,
            x: TouchSample.quantizeUnit(xMM / widthMM),
            y: TouchSample.quantizeUnit(yMM / heightMM)
        )
    }

    private func makeFrame(
        sequence: UInt16 = 1,
        timeSeconds: Double,
        touches: [TouchSample]
    ) -> TouchFrame {
        TouchFrame(
            sequence: sequence,
            timestampMicroseconds: UInt64((timeSeconds * 1_000_000.0).rounded()),
            flags: [.landscape],
            touches: touches
        )
    }

    // MARK: - Surface Dimensions & Cursor Ballistics

    @Test("Updates physical Touch Surface dimensions from Handshake while ignoring invalid sizes")
    func handshakeSurfaceDimensions() {
        var engine = GestureEngine()
        #expect(engine.surfaceWidthMM == 142.0)
        #expect(engine.surfaceHeightMM == 66.0)

        engine.updateSurfaceSize(from: Handshake(surfaceWidthTenthsMM: 0, surfaceHeightTenthsMM: 0))
        #expect(engine.surfaceWidthMM == 142.0)
        #expect(engine.surfaceHeightMM == 66.0)

        engine.updateSurfaceSize(from: Handshake(surfaceWidthTenthsMM: 1470, surfaceHeightTenthsMM: 680))
        #expect(engine.surfaceWidthMM == 147.0)
        #expect(engine.surfaceHeightMM == 68.0)

        engine.updateSurfaceSize(widthMM: 10.0, heightMM: 50.0)
        #expect(engine.surfaceWidthMM == 147.0)
    }

    @Test("1F cursor ballistic curve scales monotonically across trackingSpeed ticks and velocity")
    func cursorBallisticScaling() {
        func deltaX(trackingSpeed: Int, moveMM: Double, dt: Double) -> Double {
            var engine = GestureEngine(settings: TrackpadSettings(trackingSpeed: trackingSpeed))
            _ = engine.process(makeFrame(timeSeconds: 0.0, touches: [
                makeTouch(id: 1, phase: .began, xMM: 40.0, yMM: 33.0),
            ]))
            let actions = engine.process(makeFrame(timeSeconds: dt, touches: [
                makeTouch(id: 1, phase: .moved, xMM: 40.0 + moveMM, yMM: 33.0),
            ]))
            guard case .moveCursor(let dx, _, let dragging) = actions.first else {
                Issue.record("Expected moveCursor, got \(actions)")
                return 0
            }
            #expect(dragging == false)
            return dx
        }

        let slowTick = deltaX(trackingSpeed: 0, moveMM: 2.0, dt: 0.02)
        let defaultTick = deltaX(trackingSpeed: 6, moveMM: 2.0, dt: 0.02)
        let fastTick = deltaX(trackingSpeed: 9, moveMM: 2.0, dt: 0.02)
        #expect(slowTick > 0)
        #expect(defaultTick > slowTick)
        #expect(fastTick > defaultTick)

        let slowVelocityPerMM = deltaX(trackingSpeed: 6, moveMM: 0.2, dt: 0.02) / 0.2
        let fastVelocityPerMM = deltaX(trackingSpeed: 6, moveMM: 3.0, dt: 0.02) / 3.0
        #expect(fastVelocityPerMM > slowVelocityPerMM)
    }

    // MARK: - 1F Tap, Double/Triple Click, Corner Secondary Click & 1F Double-Tap-and-Drag

    @Test("1F tap-to-click supports single, double, and triple clicks without remote haptic leakage")
    func oneFingerMultiClick() {
        var engine = GestureEngine()

        // Tap 1 at t=0.00 -> 0.06
        _ = engine.process(makeFrame(timeSeconds: 0.00, touches: [makeTouch(id: 1, phase: .began, xMM: 70, yMM: 30)]))
        let tap1 = engine.process(makeFrame(timeSeconds: 0.06, touches: [makeTouch(id: 1, phase: .ended, xMM: 70, yMM: 30)]))
        #expect(tap1 == [.leftClick(clickCount: 1)])

        // Tap 2 at t=0.16 -> 0.21
        _ = engine.process(makeFrame(timeSeconds: 0.16, touches: [makeTouch(id: 1, phase: .began, xMM: 71, yMM: 30)]))
        let tap2 = engine.process(makeFrame(timeSeconds: 0.21, touches: [makeTouch(id: 1, phase: .ended, xMM: 71, yMM: 30)]))
        #expect(tap2 == [.leftClick(clickCount: 2)])

        // Tap 3 at t=0.31 -> 0.36
        _ = engine.process(makeFrame(timeSeconds: 0.31, touches: [makeTouch(id: 1, phase: .began, xMM: 71, yMM: 31)]))
        let tap3 = engine.process(makeFrame(timeSeconds: 0.36, touches: [makeTouch(id: 1, phase: .ended, xMM: 71, yMM: 31)]))
        #expect(tap3 == [.leftClick(clickCount: 3)])
    }

    @Test("Corner secondary click modes trigger rightClick only inside the configured bottom corner")
    func cornerSecondaryClickModes() {
        var rightCornerEngine = GestureEngine(
            settings: TrackpadSettings(secondaryClickMode: .bottomRightCorner)
        )
        _ = rightCornerEngine.process(makeFrame(timeSeconds: 0.00, touches: [
            makeTouch(id: 1, phase: .began, xMM: Self.widthMM * 0.85, yMM: Self.heightMM * 0.85),
        ]))
        let rightCornerActions = rightCornerEngine.process(makeFrame(timeSeconds: 0.07, touches: [
            makeTouch(id: 1, phase: .ended, xMM: Self.widthMM * 0.85, yMM: Self.heightMM * 0.85),
        ]))
        #expect(rightCornerActions == [.rightClick])

        // Center tap with bottomRightCorner stays a normal left click.
        _ = rightCornerEngine.process(makeFrame(timeSeconds: 0.40, touches: [
            makeTouch(id: 2, phase: .began, xMM: Self.widthMM * 0.50, yMM: Self.heightMM * 0.50),
        ]))
        let centerActions = rightCornerEngine.process(makeFrame(timeSeconds: 0.46, touches: [
            makeTouch(id: 2, phase: .ended, xMM: Self.widthMM * 0.50, yMM: Self.heightMM * 0.50),
        ]))
        #expect(centerActions == [.leftClick(clickCount: 1)])

        // Bottom-left corner mode.
        var leftCornerEngine = GestureEngine(
            settings: TrackpadSettings(secondaryClickMode: .bottomLeftCorner)
        )
        _ = leftCornerEngine.process(makeFrame(timeSeconds: 0.00, touches: [
            makeTouch(id: 1, phase: .began, xMM: Self.widthMM * 0.15, yMM: Self.heightMM * 0.85),
        ]))
        let leftCornerActions = leftCornerEngine.process(makeFrame(timeSeconds: 0.07, touches: [
            makeTouch(id: 1, phase: .ended, xMM: Self.widthMM * 0.15, yMM: Self.heightMM * 0.85),
        ]))
        #expect(leftCornerActions == [.rightClick])
    }

    @Test("1F double-tap-and-drag fallback engages drag when Three-finger drag is OFF and disables when ON")
    func oneFingerDoubleTapAndDragFallback() {
        var engine = GestureEngine(settings: TrackpadSettings(threeFingerDragEnabled: false))

        // First tap
        _ = engine.process(makeFrame(timeSeconds: 0.00, touches: [makeTouch(id: 1, phase: .began, xMM: 60, yMM: 30)]))
        let firstTap = engine.process(makeFrame(timeSeconds: 0.05, touches: [makeTouch(id: 1, phase: .ended, xMM: 60, yMM: 30)]))
        #expect(firstTap == [.leftClick(clickCount: 1)])

        // Second touch quickly follows and moves > 2.2mm -> commits .leftDown and drags
        let secondDown = engine.process(makeFrame(timeSeconds: 0.14, touches: [makeTouch(id: 2, phase: .began, xMM: 60, yMM: 30)]))
        #expect(secondDown.isEmpty)

        let dragMove = engine.process(makeFrame(timeSeconds: 0.16, touches: [makeTouch(id: 2, phase: .moved, xMM: 64, yMM: 30)]))
        #expect(dragMove.first == .leftDown)
        #expect(dragMove.contains {
            if case .moveCursor(_, _, let dragging) = $0 { return dragging }
            return false
        })

        let release = engine.process(makeFrame(timeSeconds: 0.25, touches: [makeTouch(id: 2, phase: .ended, xMM: 64, yMM: 30)]))
        #expect(release == [.leftUp])

        // When Three-finger drag is enabled, 1F double-tap-and-drag is disabled.
        var threeFDragEngine = GestureEngine(settings: TrackpadSettings(threeFingerDragEnabled: true))
        _ = threeFDragEngine.process(makeFrame(timeSeconds: 0.00, touches: [makeTouch(id: 1, phase: .began, xMM: 60, yMM: 30)]))
        _ = threeFDragEngine.process(makeFrame(timeSeconds: 0.05, touches: [makeTouch(id: 1, phase: .ended, xMM: 60, yMM: 30)]))
        _ = threeFDragEngine.process(makeFrame(timeSeconds: 0.14, touches: [makeTouch(id: 2, phase: .began, xMM: 60, yMM: 30)]))
        let normalMove = threeFDragEngine.process(makeFrame(timeSeconds: 0.16, touches: [makeTouch(id: 2, phase: .moved, xMM: 64, yMM: 30)]))
        #expect(!normalMove.contains(.leftDown))
        #expect(normalMove.contains {
            if case .moveCursor(_, _, let dragging) = $0 { return !dragging }
            return false
        })
    }

    // MARK: - 2F Secondary Click, Smart Zoom, Inertial Scroll, Pinch, Rotate & Right-Edge NC

    @Test("2F tap secondary click and 2F double-tap Smart Zoom respect settings and haptics")
    func twoFingerTapAndSmartZoom() {
        var engine = GestureEngine(
            settings: TrackpadSettings(
                clickStrength: .firm,
                hapticFeedbackEnabled: true,
                secondaryClickMode: .twoFingerTap,
                smartZoomEnabled: true
            )
        )

        // First 2F tap -> rightClick + firm haptic
        _ = engine.process(makeFrame(timeSeconds: 0.00, touches: [
            makeTouch(id: 1, phase: .began, xMM: 60, yMM: 30),
            makeTouch(id: 2, phase: .began, xMM: 75, yMM: 30),
        ]))
        let tap1 = engine.process(makeFrame(timeSeconds: 0.06, touches: [
            makeTouch(id: 1, phase: .ended, xMM: 60, yMM: 30),
            makeTouch(id: 2, phase: .ended, xMM: 75, yMM: 30),
        ]))
        #expect(tap1 == [.rightClick, .hapticPulse(HapticPulse(strength: .firm))])

        // Second 2F tap within 320ms -> Smart Zoom + firm haptic
        _ = engine.process(makeFrame(timeSeconds: 0.18, touches: [
            makeTouch(id: 3, phase: .began, xMM: 61, yMM: 30),
            makeTouch(id: 4, phase: .began, xMM: 76, yMM: 30),
        ]))
        let tap2 = engine.process(makeFrame(timeSeconds: 0.24, touches: [
            makeTouch(id: 3, phase: .ended, xMM: 61, yMM: 30),
            makeTouch(id: 4, phase: .ended, xMM: 76, yMM: 30),
        ]))
        #expect(tap2 == [.smartZoom, .hapticPulse(HapticPulse(strength: .firm))])

        // Disabled secondary click & disabled Smart Zoom emit nothing
        engine.settings.secondaryClickMode = .off
        engine.settings.smartZoomEnabled = false
        _ = engine.process(makeFrame(timeSeconds: 1.00, touches: [
            makeTouch(id: 5, phase: .began, xMM: 60, yMM: 30),
            makeTouch(id: 6, phase: .began, xMM: 75, yMM: 30),
        ]))
        let suppressed1 = engine.process(makeFrame(timeSeconds: 1.06, touches: [
            makeTouch(id: 5, phase: .ended, xMM: 60, yMM: 30),
            makeTouch(id: 6, phase: .ended, xMM: 75, yMM: 30),
        ]))
        #expect(suppressed1.isEmpty)

        _ = engine.process(makeFrame(timeSeconds: 1.18, touches: [
            makeTouch(id: 7, phase: .began, xMM: 60, yMM: 30),
            makeTouch(id: 8, phase: .began, xMM: 75, yMM: 30),
        ]))
        let suppressed2 = engine.process(makeFrame(timeSeconds: 1.24, touches: [
            makeTouch(id: 7, phase: .ended, xMM: 60, yMM: 30),
            makeTouch(id: 8, phase: .ended, xMM: 75, yMM: 30),
        ]))
        #expect(suppressed2.isEmpty)
    }

    @Test("2F inertial scroll honors Natural scrolling, sub-pixel remainder, momentum decay, and touch interruption")
    func twoFingerScrollAndMomentum() {
        var engine = GestureEngine(
            settings: TrackpadSettings(naturalScrolling: true, scrollSpeed: 5)
        )

        _ = engine.process(makeFrame(timeSeconds: 0.00, touches: [
            makeTouch(id: 1, phase: .began, xMM: 60, yMM: 20),
            makeTouch(id: 2, phase: .began, xMM: 74, yMM: 20),
        ]))

        // Cross 1.8mm threshold -> begins scroll
        let began = engine.process(makeFrame(timeSeconds: 0.01, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 60, yMM: 22.5),
            makeTouch(id: 2, phase: .moved, xMM: 74, yMM: 22.5),
        ]))
        #expect(began == [.scroll(dx: 0, dy: 0, scrollPhase: .began, momentumPhase: .none)])

        // Fast downward flick -> positive dy under naturalScrolling == true
        var scrollChangedDYs: [Double] = []
        for step in 1...6 {
            let y = 22.5 + Double(step) * 3.0
            let t = 0.01 + Double(step) * 0.01
            let actions = engine.process(makeFrame(timeSeconds: t, touches: [
                makeTouch(id: 1, phase: .moved, xMM: 60, yMM: y),
                makeTouch(id: 2, phase: .moved, xMM: 74, yMM: y),
            ]))
            for action in actions {
                if case .scroll(_, let dy, .changed, .none) = action {
                    scrollChangedDYs.append(dy)
                }
            }
        }
        #expect(!scrollChangedDYs.isEmpty)
        #expect(scrollChangedDYs.allSatisfy { $0 > 0 })

        // Lift fingers -> ended + momentum begin
        let endActions = engine.process(makeFrame(timeSeconds: 0.08, touches: [
            makeTouch(id: 1, phase: .ended, xMM: 60, yMM: 40.5),
            makeTouch(id: 2, phase: .ended, xMM: 74, yMM: 40.5),
        ]))
        #expect(endActions.count == 2)
        #expect(endActions[0] == .scroll(dx: 0, dy: 0, scrollPhase: .ended, momentumPhase: .none))
        if case .scroll(_, let initialDY, .none, .begin) = endActions[1] {
            #expect(initialDY > 0)
        } else {
            Issue.record("Expected momentum begin, got \(endActions[1])")
        }
        #expect(engine.isMomentumActive == true)

        // Advance momentum a couple of ticks -> .continue, then touch down -> immediate .end
        let tick1 = engine.advanceMomentum(dt: 1.0 / 60.0)
        #expect(tick1.contains {
            if case .scroll(_, let dy, .none, .continue) = $0 { return dy > 0 }
            return false
        })

        let interrupt = engine.process(makeFrame(timeSeconds: 0.20, touches: [
            makeTouch(id: 3, phase: .began, xMM: 60, yMM: 30),
        ]))
        #expect(interrupt == [.scroll(dx: 0, dy: 0, scrollPhase: .none, momentumPhase: .end)])
        #expect(engine.isMomentumActive == false)

        // Sub-pixel remainder accumulation and standard (non-natural) direction flip
        engine.settings.naturalScrolling = false
        engine.settings.scrollSpeed = 0
        _ = engine.process(makeFrame(timeSeconds: 0.30, touches: [
            makeTouch(id: 4, phase: .began, xMM: 60, yMM: 30),
            makeTouch(id: 5, phase: .began, xMM: 74, yMM: 30),
        ]))
        _ = engine.process(makeFrame(timeSeconds: 0.31, touches: [
            makeTouch(id: 4, phase: .moved, xMM: 60, yMM: 32.5),
            makeTouch(id: 5, phase: .moved, xMM: 74, yMM: 32.5),
        ]))

        var emittedSmallScroll = false
        for i in 1...10 {
            let y = 32.5 + Double(i) * 0.08 // sub-pixel delta per frame accumulates cleanly
            let acts = engine.process(makeFrame(timeSeconds: 0.31 + Double(i) * 0.008, touches: [
                makeTouch(id: 4, phase: .moved, xMM: 60, yMM: y),
                makeTouch(id: 5, phase: .moved, xMM: 74, yMM: y),
            ]))
            for act in acts {
                if case .scroll(_, let dy, .changed, .none) = act {
                    #expect(dy < 0) // standard scrolling inverts sign
                    emittedSmallScroll = true
                }
            }
        }
        #expect(emittedSmallScroll == true)
    }

    @Test("2F horizontal scroll omits ScrollPhase when Swipe between pages is Three Fingers or Off")
    func twoFingerScrollRespectsSwipeBetweenPagesMode() {
        var engine = GestureEngine(
            settings: TrackpadSettings(swipeBetweenPages: .threeFingerSwipe)
        )
        _ = engine.process(makeFrame(timeSeconds: 0.00, touches: [
            makeTouch(id: 1, phase: .began, xMM: 50, yMM: 30),
            makeTouch(id: 2, phase: .began, xMM: 50, yMM: 42),
        ]))
        let enter = engine.process(makeFrame(timeSeconds: 0.01, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 53, yMM: 30),
            makeTouch(id: 2, phase: .moved, xMM: 53, yMM: 42),
        ]))
        #expect(enter.isEmpty) // no .began phase sent to Safari for horizontal 2F scroll

        let move = engine.process(makeFrame(timeSeconds: 0.02, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 57, yMM: 30),
            makeTouch(id: 2, phase: .moved, xMM: 57, yMM: 42),
        ]))
        #expect(move.contains {
            if case .scroll(let dx, let dy, .none, .none) = $0 {
                return dx > 0 && dy == 0
            }
            return false
        })

        let lift = engine.process(makeFrame(timeSeconds: 0.04, touches: [
            makeTouch(id: 1, phase: .ended, xMM: 57, yMM: 30),
            makeTouch(id: 2, phase: .ended, xMM: 57, yMM: 42),
        ]))
        #expect(lift.isEmpty)
    }

    @Test("2F pinch and rotate handle continuous deltas, touch-order changes, cancellation, and toggles")
    func twoFingerPinchAndRotate() {
        var engine = GestureEngine()

        // Pinch open then cancel
        _ = engine.process(makeFrame(timeSeconds: 0.00, touches: [
            makeTouch(id: 1, phase: .began, xMM: 60, yMM: 33),
            makeTouch(id: 2, phase: .began, xMM: 80, yMM: 33),
        ]))
        let pinchBegan = engine.process(makeFrame(timeSeconds: 0.02, touches: [
            makeTouch(id: 2, phase: .moved, xMM: 86, yMM: 33), // reversed order
            makeTouch(id: 1, phase: .moved, xMM: 54, yMM: 33),
        ]))
        #expect(pinchBegan == [.magnify(delta: 0.0, phase: .began)])

        let pinchChanged = engine.process(makeFrame(timeSeconds: 0.04, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 50, yMM: 33),
            makeTouch(id: 2, phase: .moved, xMM: 90, yMM: 33),
        ]))
        #expect(pinchChanged.contains {
            if case .magnify(let delta, .changed) = $0 { return delta > 0 }
            return false
        })

        let pinchCancelled = engine.process(makeFrame(timeSeconds: 0.06, touches: [
            makeTouch(id: 1, phase: .cancelled, xMM: 50, yMM: 33),
            makeTouch(id: 2, phase: .ended, xMM: 90, yMM: 33),
        ]))
        #expect(pinchCancelled == [.magnify(delta: 0.0, phase: .cancelled)])

        // Rotate clockwise around center (70, 33) at constant radius 10 mm then end
        _ = engine.process(makeFrame(timeSeconds: 0.20, touches: [
            makeTouch(id: 3, phase: .began, xMM: 60.0, yMM: 33.0),
            makeTouch(id: 4, phase: .began, xMM: 80.0, yMM: 33.0),
        ]))
        let rotateBegan = engine.process(makeFrame(timeSeconds: 0.22, touches: [
            makeTouch(id: 4, phase: .moved, xMM: 78.66, yMM: 38.0),
            makeTouch(id: 3, phase: .moved, xMM: 61.34, yMM: 28.0),
        ]))
        #expect(rotateBegan == [.rotate(degreesDelta: 0.0, phase: .began)])

        let rotateChanged = engine.process(makeFrame(timeSeconds: 0.24, touches: [
            makeTouch(id: 3, phase: .moved, xMM: 65.0, yMM: 24.34),
            makeTouch(id: 4, phase: .moved, xMM: 75.0, yMM: 41.66),
        ]))
        #expect(rotateChanged.contains {
            if case .rotate(let deg, .changed) = $0 { return abs(deg) > 1.0 }
            return false
        })

        let rotateEnded = engine.process(makeFrame(timeSeconds: 0.26, touches: [
            makeTouch(id: 3, phase: .ended, xMM: 65.0, yMM: 24.34),
            makeTouch(id: 4, phase: .ended, xMM: 75.0, yMM: 41.66),
        ]))
        #expect(rotateEnded == [.rotate(degreesDelta: 0.0, phase: .ended)])

        // Disabled pinch & rotate produce no magnify/rotate actions
        engine.settings.pinchToZoomEnabled = false
        engine.settings.rotateEnabled = false
        _ = engine.process(makeFrame(timeSeconds: 0.40, touches: [
            makeTouch(id: 5, phase: .began, xMM: 60.0, yMM: 33.0),
            makeTouch(id: 6, phase: .began, xMM: 80.0, yMM: 33.0),
        ]))
        let disabledSpread = engine.process(makeFrame(timeSeconds: 0.42, touches: [
            makeTouch(id: 5, phase: .moved, xMM: 52.0, yMM: 33.0),
            makeTouch(id: 6, phase: .moved, xMM: 88.0, yMM: 33.0),
        ]))
        #expect(!disabledSpread.contains {
            if case .magnify = $0 { return true }
            if case .rotate = $0 { return true }
            return false
        })
    }

    @Test("2F right-edge swipe left triggers Notification Center without leaking scroll")
    func rightEdgeNotificationCenterSwipe() {
        var engine = GestureEngine(
            settings: TrackpadSettings(notificationCenterEnabled: true)
        )

        let startX = Self.widthMM * 0.92
        _ = engine.process(makeFrame(timeSeconds: 0.00, touches: [
            makeTouch(id: 1, phase: .began, xMM: startX, yMM: 24),
            makeTouch(id: 2, phase: .began, xMM: startX + 3, yMM: 38),
        ]))

        let step1 = engine.process(makeFrame(timeSeconds: 0.02, touches: [
            makeTouch(id: 1, phase: .moved, xMM: startX - 4, yMM: 24),
            makeTouch(id: 2, phase: .moved, xMM: startX - 1, yMM: 38),
        ]))
        #expect(step1.isEmpty) // zero scroll leakage before threshold

        let step2 = engine.process(makeFrame(timeSeconds: 0.04, touches: [
            makeTouch(id: 1, phase: .moved, xMM: startX - 10, yMM: 24),
            makeTouch(id: 2, phase: .moved, xMM: startX - 7, yMM: 38),
        ]))
        #expect(step2 == [.notificationCenter, .hapticPulse(HapticPulse(strength: .medium))])

        let lift = engine.process(makeFrame(timeSeconds: 0.08, touches: [
            makeTouch(id: 1, phase: .ended, xMM: startX - 12, yMM: 24),
            makeTouch(id: 2, phase: .ended, xMM: startX - 9, yMM: 38),
        ]))
        #expect(lift.isEmpty)

        // When disabled, right-edge swipe scrolls normally instead.
        engine.settings.notificationCenterEnabled = false
        _ = engine.process(makeFrame(timeSeconds: 0.50, touches: [
            makeTouch(id: 3, phase: .began, xMM: startX, yMM: 24),
            makeTouch(id: 4, phase: .began, xMM: startX + 3, yMM: 38),
        ]))
        let scrollEnter = engine.process(makeFrame(timeSeconds: 0.52, touches: [
            makeTouch(id: 3, phase: .moved, xMM: startX - 4, yMM: 24),
            makeTouch(id: 4, phase: .moved, xMM: startX - 1, yMM: 38),
        ]))
        #expect(scrollEnter == [.scroll(dx: 0, dy: 0, scrollPhase: .began, momentumPhase: .none)])
    }

    // MARK: - 3F Look Up & Zero-Jump 3F Drag

    @Test("3F tap triggers Look up cleanly even when Three-finger drag is enabled")
    func threeFingerTapLookUp() {
        for threeFingerDrag in [false, true] {
            var engine = GestureEngine(
                settings: TrackpadSettings(
                    lookUpWithThreeFingerTap: true,
                    threeFingerDragEnabled: threeFingerDrag
                )
            )
            let down = engine.process(makeFrame(timeSeconds: 0.00, touches: [
                makeTouch(id: 1, phase: .began, xMM: 50, yMM: 30),
                makeTouch(id: 2, phase: .began, xMM: 65, yMM: 28),
                makeTouch(id: 3, phase: .began, xMM: 80, yMM: 30),
            ]))
            #expect(down.isEmpty)

            let up = engine.process(makeFrame(timeSeconds: 0.07, touches: [
                makeTouch(id: 1, phase: .ended, xMM: 50, yMM: 30),
                makeTouch(id: 2, phase: .ended, xMM: 65, yMM: 28),
                makeTouch(id: 3, phase: .ended, xMM: 80, yMM: 30),
            ]))
            #expect(up == [.lookUp, .hapticPulse(HapticPulse(strength: .medium))])
        }
    }

    @Test("3F drag freezes cursor during staggered 3->2->1 finger lift and cleanly emits leftUp")
    func threeFingerDragZeroJumpOnStaggeredRelease() {
        var engine = GestureEngine(
            settings: TrackpadSettings(threeFingerDragEnabled: true)
        )

        _ = engine.process(makeFrame(timeSeconds: 0.00, touches: [
            makeTouch(id: 1, phase: .began, xMM: 40, yMM: 30),
            makeTouch(id: 2, phase: .began, xMM: 55, yMM: 28),
            makeTouch(id: 3, phase: .began, xMM: 70, yMM: 30),
        ]))

        // Move > 1.5mm with all 3 fingers down -> begins 3F drag
        let beginDrag = engine.process(makeFrame(timeSeconds: 0.016, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 43, yMM: 30),
            makeTouch(id: 2, phase: .moved, xMM: 58, yMM: 28),
            makeTouch(id: 3, phase: .moved, xMM: 73, yMM: 30),
        ]))
        #expect(beginDrag.count == 3)
        #expect(beginDrag[0] == .leftDown)
        #expect(beginDrag[1] == .hapticPulse(HapticPulse(strength: .medium)))
        if case .moveCursor(let dx, let dy, let dragging) = beginDrag[2] {
            #expect(dx > 0)
            #expect(abs(dy) < 0.05)
            #expect(dragging == true)
        } else {
            Issue.record("Expected moveCursor while dragging")
        }

        // Lift finger 3 while remaining 2 fingers jitter slightly -> MUST freeze cursor (zero moveCursor!)
        let liftOne = engine.process(makeFrame(timeSeconds: 0.032, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 45, yMM: 32),
            makeTouch(id: 2, phase: .moved, xMM: 60, yMM: 30),
            makeTouch(id: 3, phase: .ended, xMM: 73, yMM: 30),
        ]))
        #expect(liftOne.isEmpty)

        // Lift finger 2 while last finger shifts -> MUST freeze cursor
        let liftTwo = engine.process(makeFrame(timeSeconds: 0.048, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 48, yMM: 35),
            makeTouch(id: 2, phase: .ended, xMM: 60, yMM: 30),
        ]))
        #expect(liftTwo.isEmpty)

        // Lift final finger -> clean leftUp
        let liftAll = engine.process(makeFrame(timeSeconds: 0.064, touches: [
            makeTouch(id: 1, phase: .ended, xMM: 48, yMM: 35),
        ]))
        #expect(liftAll == [.leftUp])
    }

    // MARK: - More Gestures (3F Page Swipe, Mission Control, Spaces, App Exposé, Show Desktop)

    @Test("3F horizontal swipe triggers discrete page navigation when configured")
    func threeFingerPageSwipe() {
        var engine = GestureEngine(
            settings: TrackpadSettings(
                threeFingerDragEnabled: false,
                swipeBetweenPages: .threeFingerSwipe
            )
        )

        _ = engine.process(makeFrame(timeSeconds: 0.00, touches: [
            makeTouch(id: 1, phase: .began, xMM: 60, yMM: 30),
            makeTouch(id: 2, phase: .began, xMM: 75, yMM: 28),
            makeTouch(id: 3, phase: .began, xMM: 90, yMM: 30),
        ]))
        let leftActions = engine.process(makeFrame(timeSeconds: 0.03, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 50, yMM: 30),
            makeTouch(id: 2, phase: .moved, xMM: 65, yMM: 28),
            makeTouch(id: 3, phase: .moved, xMM: 80, yMM: 30),
        ]))
        #expect(leftActions == [.navigatePages(direction: .left), .hapticPulse(HapticPulse(strength: .medium))])
        _ = engine.process(makeFrame(timeSeconds: 0.06, touches: [
            makeTouch(id: 1, phase: .ended, xMM: 48, yMM: 30),
            makeTouch(id: 2, phase: .ended, xMM: 63, yMM: 28),
            makeTouch(id: 3, phase: .ended, xMM: 78, yMM: 30),
        ]))

        // Swipe right
        _ = engine.process(makeFrame(timeSeconds: 0.20, touches: [
            makeTouch(id: 4, phase: .began, xMM: 50, yMM: 30),
            makeTouch(id: 5, phase: .began, xMM: 65, yMM: 28),
            makeTouch(id: 6, phase: .began, xMM: 80, yMM: 30),
        ]))
        let rightActions = engine.process(makeFrame(timeSeconds: 0.23, touches: [
            makeTouch(id: 4, phase: .moved, xMM: 62, yMM: 30),
            makeTouch(id: 5, phase: .moved, xMM: 77, yMM: 28),
            makeTouch(id: 6, phase: .moved, xMM: 92, yMM: 30),
        ]))
        #expect(rightActions == [.navigatePages(direction: .right), .hapticPulse(HapticPulse(strength: .medium))])
    }

    @Test("Mission Control, Spaces, and App Exposé honor automatic 3F->4F shift when Three-finger drag is ON")
    func multiFingerSwipesAndConflictShift() {
        var engine = GestureEngine(
            settings: TrackpadSettings(
                threeFingerDragEnabled: true,
                swipeBetweenPages: .twoFingerScroll,
                swipeBetweenFullScreenApps: .threeFingers,
                missionControl: .threeFingers,
                appExpose: .threeFingers,
                showDesktopEnabled: false
            )
        )

        // 4F swipe up -> Mission Control commit
        _ = engine.process(makeFrame(timeSeconds: 0.00, touches: [
            makeTouch(id: 1, phase: .began, xMM: 40, yMM: 50),
            makeTouch(id: 2, phase: .began, xMM: 55, yMM: 48),
            makeTouch(id: 3, phase: .began, xMM: 70, yMM: 48),
            makeTouch(id: 4, phase: .began, xMM: 85, yMM: 50),
        ]))
        let mcBegan = engine.process(makeFrame(timeSeconds: 0.015, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 40, yMM: 44),
            makeTouch(id: 2, phase: .moved, xMM: 55, yMM: 42),
            makeTouch(id: 3, phase: .moved, xMM: 70, yMM: 42),
            makeTouch(id: 4, phase: .moved, xMM: 85, yMM: 44),
        ]))
        if case .dockSwipe(.missionControl, .none, let progress, 0, let dy, .began, nil) = mcBegan.first {
            #expect(abs(progress - (6.0 / 45.0)) < 0.001)
            #expect(abs(dy + (6.0 / 45.0)) < 0.001)
        } else {
            Issue.record("Expected Mission Control .began, got \(mcBegan)")
        }

        let mcChanged = engine.process(makeFrame(timeSeconds: 0.030, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 40, yMM: 30),
            makeTouch(id: 2, phase: .moved, xMM: 55, yMM: 28),
            makeTouch(id: 3, phase: .moved, xMM: 70, yMM: 28),
            makeTouch(id: 4, phase: .moved, xMM: 85, yMM: 30),
        ]))
        #expect(mcChanged.contains {
            if case .dockSwipe(.missionControl, .none, let progress, _, _, .changed, nil) = $0 {
                return progress > 0.35
            }
            return false
        })

        let mcEnded = engine.process(makeFrame(timeSeconds: 0.045, touches: [
            makeTouch(id: 1, phase: .ended, xMM: 40, yMM: 30),
            makeTouch(id: 2, phase: .ended, xMM: 55, yMM: 28),
            makeTouch(id: 3, phase: .ended, xMM: 70, yMM: 28),
            makeTouch(id: 4, phase: .ended, xMM: 85, yMM: 30),
        ]))
        #expect(mcEnded.contains {
            if case .dockSwipe(.missionControl, .none, _, 0, 0, .ended, let vel?) = $0 {
                return vel > 0
            }
            return false
        })

        // 4F drag back down cancels Mission Control
        _ = engine.process(makeFrame(timeSeconds: 0.20, touches: [
            makeTouch(id: 1, phase: .began, xMM: 40, yMM: 50),
            makeTouch(id: 2, phase: .began, xMM: 55, yMM: 48),
            makeTouch(id: 3, phase: .began, xMM: 70, yMM: 48),
            makeTouch(id: 4, phase: .began, xMM: 85, yMM: 50),
        ]))
        _ = engine.process(makeFrame(timeSeconds: 0.22, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 40, yMM: 45),
            makeTouch(id: 2, phase: .moved, xMM: 55, yMM: 43),
            makeTouch(id: 3, phase: .moved, xMM: 70, yMM: 43),
            makeTouch(id: 4, phase: .moved, xMM: 85, yMM: 45),
        ]))
        let mcCancelled = engine.process(makeFrame(timeSeconds: 0.50, touches: [
            makeTouch(id: 1, phase: .ended, xMM: 40, yMM: 45),
            makeTouch(id: 2, phase: .ended, xMM: 55, yMM: 43),
            makeTouch(id: 3, phase: .ended, xMM: 70, yMM: 43),
            makeTouch(id: 4, phase: .ended, xMM: 85, yMM: 45),
        ]))
        #expect(mcCancelled.contains {
            if case .dockSwipe(.missionControl, .none, _, 0, 0, .cancelled, 0.0) = $0 {
                return true
            }
            return false
        })

        // A click closes Mission Control before the next swipe down.
        _ = engine.process(makeFrame(timeSeconds: 0.70, touches: [
            makeTouch(id: 1, phase: .began, xMM: 40, yMM: 20),
        ]))
        #expect(engine.process(makeFrame(timeSeconds: 0.75, touches: [])) == [.leftClick(clickCount: 1)])

        // 4F swipe down -> discrete App Exposé
        _ = engine.process(makeFrame(timeSeconds: 1.00, touches: [
            makeTouch(id: 1, phase: .began, xMM: 40, yMM: 20),
            makeTouch(id: 2, phase: .began, xMM: 55, yMM: 18),
            makeTouch(id: 3, phase: .began, xMM: 70, yMM: 18),
            makeTouch(id: 4, phase: .began, xMM: 85, yMM: 20),
        ]))
        let expose = engine.process(makeFrame(timeSeconds: 1.03, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 40, yMM: 31),
            makeTouch(id: 2, phase: .moved, xMM: 55, yMM: 29),
            makeTouch(id: 3, phase: .moved, xMM: 70, yMM: 29),
            makeTouch(id: 4, phase: .moved, xMM: 85, yMM: 31),
        ]))
        #expect(expose == [.appExpose, .hapticPulse(HapticPulse(strength: .medium))])
        _ = engine.process(makeFrame(timeSeconds: 1.05, touches: [
            makeTouch(id: 1, phase: .ended, xMM: 40, yMM: 31),
            makeTouch(id: 2, phase: .ended, xMM: 55, yMM: 29),
            makeTouch(id: 3, phase: .ended, xMM: 70, yMM: 29),
            makeTouch(id: 4, phase: .ended, xMM: 85, yMM: 31),
        ]))

        // 4F horizontal swipe right -> Spaces
        _ = engine.process(makeFrame(timeSeconds: 1.30, touches: [
            makeTouch(id: 1, phase: .began, xMM: 40, yMM: 33),
            makeTouch(id: 2, phase: .began, xMM: 50, yMM: 31),
            makeTouch(id: 3, phase: .began, xMM: 60, yMM: 31),
            makeTouch(id: 4, phase: .began, xMM: 70, yMM: 33),
        ]))
        let spacesBegan = engine.process(makeFrame(timeSeconds: 1.32, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 46, yMM: 33),
            makeTouch(id: 2, phase: .moved, xMM: 56, yMM: 31),
            makeTouch(id: 3, phase: .moved, xMM: 66, yMM: 31),
            makeTouch(id: 4, phase: .moved, xMM: 76, yMM: 33),
        ]))
        if case .dockSwipe(.spaces, .right, let progress, _, _, .began, nil) = spacesBegan.first {
            #expect(progress > 0)
        } else {
            Issue.record("Expected Spaces .began, got \(spacesBegan)")
        }
    }

    private func verticalSwipeActions(
        _ engine: inout GestureEngine,
        fingers: Int,
        offsets: [Double],
        startTime: Double = 0
    ) -> [SynthesizedAction] {
        var actions: [SynthesizedAction] = []
        for (index, offset) in ([0.0] + offsets).enumerated() {
            let touches = (0..<fingers).map { finger in
                makeTouch(id: UInt8(finger), phase: index == 0 ? .began : .moved,
                          xMM: 40 + Double(finger) * 10, yMM: 30 + offset)
            }
            actions += engine.process(makeFrame(timeSeconds: startTime + Double(index) * 0.02, touches: touches))
        }
        actions += engine.process(makeFrame(timeSeconds: startTime + Double(offsets.count + 1) * 0.02, touches: []))
        return actions
    }

    @Test("Fresh Mission Control swipe down emits negative progress and commits",
          arguments: [3, 4])
    func missionControlSwipeDown(fingers: Int) {
        var engine = GestureEngine(settings: TrackpadSettings(
            missionControl: fingers == 3 ? .threeFingers : .fourFingers,
            appExpose: .off
        ))
        let actions = verticalSwipeActions(&engine, fingers: fingers, offsets: [5, 9])
        guard actions.count == 3,
              case .dockSwipe(.missionControl, .none, let beganProgress, _, let beganDY, .began, nil) = actions[0],
              case .dockSwipe(.missionControl, .none, let changedProgress, _, let changedDY, .changed, nil) = actions[1],
              case .dockSwipe(.missionControl, .none, let endedProgress, 0, 0, .ended, let velocity?) = actions[2]
        else {
            Issue.record("Expected a continuous Mission Control commit, got \(actions)")
            return
        }
        #expect(beganProgress < 0)
        #expect(beganDY > 0)
        #expect(changedProgress < beganProgress)
        #expect(changedDY > 0)
        #expect(endedProgress == changedProgress)
        #expect(velocity < -1.2)
    }

    @Test("Mission Control cancels short or reversed swipes in both directions",
          arguments: [3, 4], [-1.0, 1.0])
    func missionControlSwipeCancellation(fingers: Int, direction: Double) {
        var engine = GestureEngine(settings: TrackpadSettings(
            missionControl: fingers == 3 ? .threeFingers : .fourFingers,
            appExpose: .off
        ))
        let short = verticalSwipeActions(&engine, fingers: fingers, offsets: [5 * direction])
        if case .dockSwipe(.missionControl, .none, let progress, 0, 0, .cancelled, 0) = short.last {
            #expect(progress * direction < 0)
        } else {
            Issue.record("Expected a short swipe to cancel, got \(short)")
        }

        let reversed = verticalSwipeActions(
            &engine, fingers: fingers, offsets: [6 * direction, 18 * direction, -3 * direction], startTime: 1
        )
        if case .dockSwipe(.missionControl, .none, let progress, 0, 0, .cancelled, 0) = reversed.last {
            #expect(progress * direction > 0)
        } else {
            Issue.record("Expected reversal past zero to cancel, got \(reversed)")
        }
    }

    @Test("Shared swipe setting dismisses Mission Control before triggering App Exposé",
          arguments: [3, 4])
    func missionControlAndAppExposeRouting(fingers: Int) {
        let fingerSetting: MultiFingerSwipeMode = fingers == 3 ? .threeFingers : .fourFingers
        var engine = GestureEngine(settings: TrackpadSettings(
            hapticFeedbackEnabled: false,
            missionControl: fingerSetting,
            appExpose: fingerSetting
        ))
        let opened = verticalSwipeActions(&engine, fingers: fingers, offsets: [-5, -20])
        guard case .dockSwipe(.missionControl, .none, _, 0, 0, .ended, let openVelocity?) = opened.last else {
            Issue.record("Expected Mission Control to open, got \(opened)")
            return
        }
        #expect(openVelocity > 0)

        let dismissed = verticalSwipeActions(&engine, fingers: fingers, offsets: [5, 20], startTime: 1)
        if case .dockSwipe(.missionControl, .none, let progress, 0, 0, .ended, let closeVelocity?) = dismissed.last {
            #expect(progress < 0)
            #expect(closeVelocity < 0)
        } else {
            Issue.record("Expected Mission Control to dismiss, got \(dismissed)")
        }

        #expect(verticalSwipeActions(&engine, fingers: fingers, offsets: [6], startTime: 2).isEmpty)
        #expect(verticalSwipeActions(&engine, fingers: fingers, offsets: [6, 10, 20], startTime: 3) == [.appExpose])

        engine.settings.missionControl = .off
        #expect(verticalSwipeActions(&engine, fingers: fingers, offsets: [-5, -20], startTime: 4).isEmpty)
        #expect(verticalSwipeActions(&engine, fingers: fingers, offsets: [5, 20], startTime: 5) == [.appExpose])
    }

    @Test("4F Show Desktop supports spread commit, reverse pinch-in commit, and mid-gesture cancel")
    func fourFingerShowDesktop() {
        var engine = GestureEngine(settings: TrackpadSettings(showDesktopEnabled: true))

        // 1. Spread open -> commit with positive velocity
        _ = engine.process(makeFrame(timeSeconds: 0.00, touches: [
            makeTouch(id: 1, phase: .began, xMM: 60, yMM: 30),
            makeTouch(id: 2, phase: .began, xMM: 75, yMM: 30),
            makeTouch(id: 3, phase: .began, xMM: 60, yMM: 40),
            makeTouch(id: 4, phase: .began, xMM: 75, yMM: 40),
        ]))
        let spreadBegan = engine.process(makeFrame(timeSeconds: 0.02, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 50, yMM: 22),
            makeTouch(id: 2, phase: .moved, xMM: 85, yMM: 22),
            makeTouch(id: 3, phase: .moved, xMM: 50, yMM: 48),
            makeTouch(id: 4, phase: .moved, xMM: 85, yMM: 48),
        ]))
        if case .dockSwipe(.showDesktop, .none, let prog, _, _, .began, nil) = spreadBegan.first {
            #expect(prog > 0)
        } else {
            Issue.record("Expected Show Desktop .began, got \(spreadBegan)")
        }

        let spreadChanged = engine.process(makeFrame(timeSeconds: 0.04, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 42, yMM: 16),
            makeTouch(id: 2, phase: .moved, xMM: 93, yMM: 16),
            makeTouch(id: 3, phase: .moved, xMM: 42, yMM: 54),
            makeTouch(id: 4, phase: .moved, xMM: 93, yMM: 54),
        ]))
        #expect(spreadChanged.contains {
            if case .dockSwipe(.showDesktop, .none, let prog, 0, 0, .changed, nil) = $0 {
                return prog > 0.25
            }
            return false
        })

        let spreadEnded = engine.process(makeFrame(timeSeconds: 0.06, touches: [
            makeTouch(id: 1, phase: .ended, xMM: 42, yMM: 16),
            makeTouch(id: 2, phase: .ended, xMM: 93, yMM: 16),
            makeTouch(id: 3, phase: .ended, xMM: 42, yMM: 54),
            makeTouch(id: 4, phase: .ended, xMM: 93, yMM: 54),
        ]))
        #expect(spreadEnded.contains {
            if case .dockSwipe(.showDesktop, .none, _, 0, 0, .ended, let vel?) = $0 {
                return vel > 0
            }
            return false
        })

        // 2. Reverse pinch-in -> commit with negative progress & negative velocity
        _ = engine.process(makeFrame(timeSeconds: 0.30, touches: [
            makeTouch(id: 1, phase: .began, xMM: 40, yMM: 16),
            makeTouch(id: 2, phase: .began, xMM: 95, yMM: 16),
            makeTouch(id: 3, phase: .began, xMM: 40, yMM: 54),
            makeTouch(id: 4, phase: .began, xMM: 95, yMM: 54),
        ]))
        let pinchInBegan = engine.process(makeFrame(timeSeconds: 0.32, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 52, yMM: 24),
            makeTouch(id: 2, phase: .moved, xMM: 83, yMM: 24),
            makeTouch(id: 3, phase: .moved, xMM: 52, yMM: 46),
            makeTouch(id: 4, phase: .moved, xMM: 83, yMM: 46),
        ]))
        if case .dockSwipe(.showDesktop, .none, let prog, _, _, .began, nil) = pinchInBegan.first {
            #expect(prog < 0)
        } else {
            Issue.record("Expected negative Show Desktop .began, got \(pinchInBegan)")
        }

        let pinchInEnded = engine.process(makeFrame(timeSeconds: 0.34, touches: [
            makeTouch(id: 1, phase: .ended, xMM: 52, yMM: 24),
            makeTouch(id: 2, phase: .ended, xMM: 83, yMM: 24),
            makeTouch(id: 3, phase: .ended, xMM: 52, yMM: 46),
            makeTouch(id: 4, phase: .ended, xMM: 83, yMM: 46),
        ]))
        #expect(pinchInEnded.contains {
            if case .dockSwipe(.showDesktop, .none, let prog, 0, 0, .ended, let vel?) = $0 {
                return prog < 0 && vel < 0
            }
            return false
        })

        // 3. Mid-gesture cancel returns Cancelled + 0.0 velocity
        _ = engine.process(makeFrame(timeSeconds: 0.60, touches: [
            makeTouch(id: 1, phase: .began, xMM: 60, yMM: 30),
            makeTouch(id: 2, phase: .began, xMM: 75, yMM: 30),
            makeTouch(id: 3, phase: .began, xMM: 60, yMM: 40),
            makeTouch(id: 4, phase: .began, xMM: 75, yMM: 40),
        ]))
        _ = engine.process(makeFrame(timeSeconds: 0.62, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 52, yMM: 24),
            makeTouch(id: 2, phase: .moved, xMM: 83, yMM: 24),
            makeTouch(id: 3, phase: .moved, xMM: 52, yMM: 46),
            makeTouch(id: 4, phase: .moved, xMM: 83, yMM: 46),
        ]))
        let cancelled = engine.process(makeFrame(timeSeconds: 0.64, touches: [
            makeTouch(id: 1, phase: .cancelled, xMM: 52, yMM: 24),
            makeTouch(id: 2, phase: .cancelled, xMM: 83, yMM: 24),
            makeTouch(id: 3, phase: .cancelled, xMM: 52, yMM: 46),
            makeTouch(id: 4, phase: .cancelled, xMM: 83, yMM: 46),
        ]))
        #expect(cancelled == [.dockSwipe(
            motion: .showDesktop,
            mask: .none,
            cumulativeProgress: cancelled.first.flatMap {
                if case .dockSwipe(_, _, let p, _, _, _, _) = $0 { return p }
                return nil
            } ?? 0.0,
            dx: 0,
            dy: 0,
            phase: .cancelled,
            velocity: 0.0
        )])
    }

    // MARK: - Reset & Staggered Landing Escalation

    @Test("reset() emits release/cancel actions for active drags, gestures, and momentum")
    func resetReleasesActiveState() {
        var engine = GestureEngine(settings: TrackpadSettings(threeFingerDragEnabled: true))
        _ = engine.process(makeFrame(timeSeconds: 0.00, touches: [
            makeTouch(id: 1, phase: .began, xMM: 40, yMM: 30),
            makeTouch(id: 2, phase: .began, xMM: 55, yMM: 30),
            makeTouch(id: 3, phase: .began, xMM: 70, yMM: 30),
        ]))
        _ = engine.process(makeFrame(timeSeconds: 0.02, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 44, yMM: 30),
            makeTouch(id: 2, phase: .moved, xMM: 59, yMM: 30),
            makeTouch(id: 3, phase: .moved, xMM: 74, yMM: 30),
        ]))
        #expect(engine.mode == .threeFingerDrag)
        let dragReset = engine.reset()
        #expect(dragReset == [.leftUp])
        #expect(engine.mode == .idle)

        // Reset during active momentum
        _ = engine.process(makeFrame(timeSeconds: 0.10, touches: [
            makeTouch(id: 1, phase: .began, xMM: 60, yMM: 20),
            makeTouch(id: 2, phase: .began, xMM: 75, yMM: 20),
        ]))
        _ = engine.process(makeFrame(timeSeconds: 0.11, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 60, yMM: 23),
            makeTouch(id: 2, phase: .moved, xMM: 75, yMM: 23),
        ]))
        _ = engine.process(makeFrame(timeSeconds: 0.12, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 60, yMM: 32),
            makeTouch(id: 2, phase: .moved, xMM: 75, yMM: 32),
        ]))
        _ = engine.process(makeFrame(timeSeconds: 0.13, touches: [
            makeTouch(id: 1, phase: .ended, xMM: 60, yMM: 32),
            makeTouch(id: 2, phase: .ended, xMM: 75, yMM: 32),
        ]))
        #expect(engine.isMomentumActive == true)
        let momentumReset = engine.reset()
        #expect(momentumReset == [.scroll(dx: 0, dy: 0, scrollPhase: .none, momentumPhase: .end)])
        #expect(engine.isMomentumActive == false)
    }

    @Test("Staggered finger landing 1->2->3->4 escalates cleanly to 4F Mission Control")
    func staggeredLandingEscalation() {
        var engine = GestureEngine(
            settings: TrackpadSettings(
                threeFingerDragEnabled: true,
                missionControl: .threeFingers,
                showDesktopEnabled: false
            )
        )

        _ = engine.process(makeFrame(timeSeconds: 0.000, touches: [
            makeTouch(id: 1, phase: .began, xMM: 40, yMM: 50),
        ]))
        _ = engine.process(makeFrame(timeSeconds: 0.008, touches: [
            makeTouch(id: 1, phase: .stationary, xMM: 40, yMM: 50),
            makeTouch(id: 2, phase: .began, xMM: 55, yMM: 48),
        ]))
        _ = engine.process(makeFrame(timeSeconds: 0.016, touches: [
            makeTouch(id: 1, phase: .stationary, xMM: 40, yMM: 50),
            makeTouch(id: 2, phase: .stationary, xMM: 55, yMM: 48),
            makeTouch(id: 3, phase: .began, xMM: 70, yMM: 48),
        ]))
        let fourthLand = engine.process(makeFrame(timeSeconds: 0.024, touches: [
            makeTouch(id: 1, phase: .stationary, xMM: 40, yMM: 50),
            makeTouch(id: 2, phase: .stationary, xMM: 55, yMM: 48),
            makeTouch(id: 3, phase: .stationary, xMM: 70, yMM: 48),
            makeTouch(id: 4, phase: .began, xMM: 85, yMM: 50),
        ]))
        #expect(fourthLand.isEmpty)
        #expect(engine.mode == .multiFingerSwipeUndecided(fingerCount: 4))

        let swipeUp = engine.process(makeFrame(timeSeconds: 0.040, touches: [
            makeTouch(id: 1, phase: .moved, xMM: 40, yMM: 42),
            makeTouch(id: 2, phase: .moved, xMM: 55, yMM: 40),
            makeTouch(id: 3, phase: .moved, xMM: 70, yMM: 40),
            makeTouch(id: 4, phase: .moved, xMM: 85, yMM: 42),
        ]))
        #expect(swipeUp.contains {
            if case .dockSwipe(.missionControl, .none, _, _, _, .began, nil) = $0 { return true }
            return false
        })
    }

    @Test("Backward timestamp jumps never falsely trigger tap, double-click, double-tap-drag, or Smart Zoom")
    func backwardTimestampJumpGuard() {
        var engine = GestureEngine(
            settings: TrackpadSettings(
                lookUpWithThreeFingerTap: true,
                threeFingerDragEnabled: false,
                smartZoomEnabled: true
            )
        )

        // 1. Backward timestamp between taps must not trigger 1F double-click
        _ = engine.process(makeFrame(timeSeconds: 10.00, touches: [makeTouch(id: 1, phase: .began, xMM: 60, yMM: 30)]))
        let firstTap = engine.process(makeFrame(timeSeconds: 10.05, touches: [makeTouch(id: 1, phase: .ended, xMM: 60, yMM: 30)]))
        #expect(firstTap == [.leftClick(clickCount: 1)])

        _ = engine.process(makeFrame(timeSeconds: 1.00, touches: [makeTouch(id: 2, phase: .began, xMM: 60, yMM: 30)]))
        let jumpedSecondTap = engine.process(makeFrame(timeSeconds: 1.05, touches: [makeTouch(id: 2, phase: .ended, xMM: 60, yMM: 30)]))
        #expect(jumpedSecondTap == [.leftClick(clickCount: 1)])

        // 2. Backward timestamp before second touch-and-move must not engage 1F double-tap-and-drag
        _ = engine.process(makeFrame(timeSeconds: 20.00, touches: [makeTouch(id: 3, phase: .began, xMM: 60, yMM: 30)]))
        _ = engine.process(makeFrame(timeSeconds: 20.05, touches: [makeTouch(id: 3, phase: .ended, xMM: 60, yMM: 30)]))
        _ = engine.process(makeFrame(timeSeconds: 2.00, touches: [makeTouch(id: 4, phase: .began, xMM: 60, yMM: 30)]))
        let jumpedMove = engine.process(makeFrame(timeSeconds: 2.02, touches: [makeTouch(id: 4, phase: .moved, xMM: 65, yMM: 30)]))
        #expect(!jumpedMove.contains(.leftDown))
        #expect(jumpedMove.contains {
            if case .moveCursor(_, _, let dragging) = $0 { return !dragging }
            return false
        })
        let endNormalMove = engine.process(makeFrame(timeSeconds: 2.04, touches: [makeTouch(id: 4, phase: .ended, xMM: 65, yMM: 30)]))
        #expect(endNormalMove.isEmpty)

        // 3. Backward timestamp between 2F taps must not trigger Smart Zoom
        _ = engine.process(makeFrame(timeSeconds: 30.00, touches: [
            makeTouch(id: 5, phase: .began, xMM: 60, yMM: 30),
            makeTouch(id: 6, phase: .began, xMM: 75, yMM: 30),
        ]))
        let firstTwoFinger = engine.process(makeFrame(timeSeconds: 30.05, touches: [
            makeTouch(id: 5, phase: .ended, xMM: 60, yMM: 30),
            makeTouch(id: 6, phase: .ended, xMM: 75, yMM: 30),
        ]))
        #expect(firstTwoFinger == [.rightClick, .hapticPulse(HapticPulse(strength: .medium))])

        _ = engine.process(makeFrame(timeSeconds: 3.00, touches: [
            makeTouch(id: 7, phase: .began, xMM: 60, yMM: 30),
            makeTouch(id: 8, phase: .began, xMM: 75, yMM: 30),
        ]))
        let jumpedTwoFinger = engine.process(makeFrame(timeSeconds: 3.05, touches: [
            makeTouch(id: 7, phase: .ended, xMM: 60, yMM: 30),
            makeTouch(id: 8, phase: .ended, xMM: 75, yMM: 30),
        ]))
        #expect(jumpedTwoFinger == [.rightClick, .hapticPulse(HapticPulse(strength: .medium))])

        // 4. Backward timestamp within a single 1F / 2F / 3F session must not complete as a tap
        _ = engine.process(makeFrame(timeSeconds: 10.00, touches: [makeTouch(id: 9, phase: .began, xMM: 60, yMM: 30)]))
        let jumped1FUp = engine.process(makeFrame(timeSeconds: 1.00, touches: [makeTouch(id: 9, phase: .ended, xMM: 60, yMM: 30)]))
        #expect(jumped1FUp.isEmpty)

        _ = engine.process(makeFrame(timeSeconds: 10.00, touches: [
            makeTouch(id: 10, phase: .began, xMM: 60, yMM: 30),
            makeTouch(id: 11, phase: .began, xMM: 75, yMM: 30),
        ]))
        let jumped2FUp = engine.process(makeFrame(timeSeconds: 1.00, touches: [
            makeTouch(id: 10, phase: .ended, xMM: 60, yMM: 30),
            makeTouch(id: 11, phase: .ended, xMM: 75, yMM: 30),
        ]))
        #expect(jumped2FUp.isEmpty)

        _ = engine.process(makeFrame(timeSeconds: 10.00, touches: [
            makeTouch(id: 12, phase: .began, xMM: 50, yMM: 30),
            makeTouch(id: 13, phase: .began, xMM: 65, yMM: 28),
            makeTouch(id: 14, phase: .began, xMM: 80, yMM: 30),
        ]))
        let jumped3FUp = engine.process(makeFrame(timeSeconds: 1.00, touches: [
            makeTouch(id: 12, phase: .ended, xMM: 50, yMM: 30),
            makeTouch(id: 13, phase: .ended, xMM: 65, yMM: 28),
            makeTouch(id: 14, phase: .ended, xMM: 80, yMM: 30),
        ]))
        #expect(jumped3FUp.isEmpty)
    }
}
