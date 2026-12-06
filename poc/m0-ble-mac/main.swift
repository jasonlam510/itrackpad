import AppKit
import ApplicationServices
import CoreBluetooth
import CoreGraphics
import Foundation
import IOKit

// Clean-room Probe M0 macOS Pure-BLE CBL2CAPChannel Receiver + Proven M1 Native Gesture Engine.
// Connects to iTrackpad-M0 on iPhone over pure Bluetooth LE (zero Wi-Fi/LAN) and translates
// raw 120 Hz multi-touch frames into native macOS 27.2.1 gestures.

// MARK: - Proven M1 Native Event Bridge (macOS 27.2.1)

typealias IOHIDEventRef = UnsafeMutableRawPointer

let kIOHIDEventTypeDockSwipe: UInt32   = 23
let kIOHIDEventPhaseBegan: UInt32      = 1
let kIOHIDEventPhaseChanged: UInt32    = 2
let kIOHIDEventPhaseEnded: UInt32      = 4
let kIOHIDEventPhaseCancelled: UInt32  = 8

func hidField(_ type: UInt32, _ idx: UInt32) -> UInt32 { (type << 16) | idx }
let kDockSwipeMask      = hidField(kIOHIDEventTypeDockSwipe, 0)
let kDockSwipeMotion    = hidField(kIOHIDEventTypeDockSwipe, 1)
let kDockSwipeProgress  = hidField(kIOHIDEventTypeDockSwipe, 2)
let kDockSwipePosX      = hidField(kIOHIDEventTypeDockSwipe, 3)
let kDockSwipePosY      = hidField(kIOHIDEventTypeDockSwipe, 4)
let kDockSwipeFlavor    = hidField(kIOHIDEventTypeDockSwipe, 5)

final class NativeGestureInjector {
    typealias FnCreate = @convention(c) (CFAllocator?, UInt32, UInt64, UInt32) -> IOHIDEventRef?
    typealias FnCreateScale = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> IOHIDEventRef?
    typealias FnCreateRotation = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> IOHIDEventRef?
    typealias FnCreateVelocity = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> IOHIDEventRef?
    typealias FnAppend = @convention(c) (IOHIDEventRef, IOHIDEventRef, UInt32) -> Void
    typealias FnSetPhase = @convention(c) (IOHIDEventRef, UInt32) -> Void
    typealias FnSetInt = @convention(c) (IOHIDEventRef, UInt32, Int) -> Void
    typealias FnSetDouble = @convention(c) (IOHIDEventRef, UInt32, Double) -> Void
    typealias FnSLSetHID = @convention(c) (CGEvent, IOHIDEventRef) -> Void
    typealias FnCFRelease = @convention(c) (UnsafeRawPointer) -> Void

    let createEvent: FnCreate
    let createScale: FnCreateScale
    let createRotation: FnCreateRotation
    let createVelocity: FnCreateVelocity
    let appendEvent: FnAppend
    let setPhase: FnSetPhase
    let setInt: FnSetInt
    let setDouble: FnSetDouble
    let slSetHID: FnSLSetHID
    let cfRelease: FnCFRelease

    init?() {
        let rtld = UnsafeMutableRawPointer(bitPattern: -2)
        func load<T>(_ s: String) -> T? {
            guard let p = dlsym(rtld, s) else { print("Missing symbol: \(s)"); return nil }
            return unsafeBitCast(p, to: T.self)
        }
        guard
            let c1: FnCreate = load("IOHIDEventCreate"),
            let c2: FnCreateScale = load("IOHIDEventCreateScaleEvent"),
            let c3: FnCreateRotation = load("IOHIDEventCreateRotationEvent"),
            let c4: FnCreateVelocity = load("IOHIDEventCreateVelocityEvent"),
            let ap: FnAppend = load("IOHIDEventAppendEvent"),
            let sp: FnSetPhase = load("IOHIDEventSetPhase"),
            let si: FnSetInt = load("IOHIDEventSetIntegerValue"),
            let sd: FnSetDouble = load("IOHIDEventSetDoubleValue"),
            let sl: FnSLSetHID = load("SLEventSetIOHIDEvent"),
            let rel: FnCFRelease = load("CFRelease")
        else { return nil }
        createEvent = c1; createScale = c2; createRotation = c3; createVelocity = c4
        appendEvent = ap; setPhase = sp; setInt = si; setDouble = sd
        slSetHID = sl; cfRelease = rel
    }

    func currentCursor() -> CGPoint {
        CGEvent(source: nil)?.location ?? CGPoint(x: 500, y: 500)
    }

    func clampToDisplays(_ pt: CGPoint) -> CGPoint {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        guard count > 0 else { return pt }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &displays, &count)

        var best = pt
        var bestDist = Double.greatestFiniteMagnitude
        for d in displays {
            let r = CGDisplayBounds(d)
            if r.contains(pt) { return pt }
            let cx = min(max(pt.x, r.minX), r.maxX - 1)
            let cy = min(max(pt.y, r.minY), r.maxY - 1)
            let dist = hypot(pt.x - cx, pt.y - cy)
            if dist < bestDist {
                bestDist = dist
                best = CGPoint(x: cx, y: cy)
            }
        }
        return best
    }

    func moveCursor(dx: Double, dy: Double, dragging: Bool) {
        let cur = currentCursor()
        let next = clampToDisplays(CGPoint(x: cur.x + dx, y: cur.y + dy))
        let type: CGEventType = dragging ? .leftMouseDragged : .mouseMoved
        if let ev = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: next, mouseButton: .left) {
            ev.setDoubleValueField(.mouseEventDeltaX, value: dx)
            ev.setDoubleValueField(.mouseEventDeltaY, value: dy)
            ev.post(tap: .cghidEventTap)
        }
    }

    func leftClick(clickCount: Int64 = 1) {
        let pt = currentCursor()
        if let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left),
           let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left) {
            down.setIntegerValueField(.mouseEventClickState, value: clickCount)
            up.setIntegerValueField(.mouseEventClickState, value: clickCount)
            down.post(tap: .cghidEventTap)
            usleep(12_000)
            up.post(tap: .cghidEventTap)
        }
    }

    func leftDown() {
        let pt = currentCursor()
        if let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left) {
            down.post(tap: .cghidEventTap)
        }
    }

    func leftUp() {
        let pt = currentCursor()
        if let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left) {
            up.post(tap: .cghidEventTap)
        }
    }

    func rightClick() {
        let pt = currentCursor()
        if let down = CGEvent(mouseEventSource: nil, mouseType: .rightMouseDown, mouseCursorPosition: pt, mouseButton: .right),
           let up = CGEvent(mouseEventSource: nil, mouseType: .rightMouseUp, mouseCursorPosition: pt, mouseButton: .right) {
            down.post(tap: .cghidEventTap)
            usleep(12_000)
            up.post(tap: .cghidEventTap)
        }
    }

    func postScroll(dx: Double, dy: Double, scrollPhase: Int64, momentumPhase: Int64) {
        guard let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                               wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0) else { return }
        ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: dy)
        ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: dx)
        ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: scrollPhase)
        ev.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentumPhase)
        ev.post(tap: .cghidEventTap)
    }

    func postPinch(delta: Double, phase: UInt32) {
        let ts = mach_absolute_time()
        guard let hid = createScale(kCFAllocatorDefault, ts, delta, 0, 0, 0),
              let cg = CGEvent(source: nil) else { return }
        setPhase(hid, phase)
        cg.setIntegerValueField(.init(rawValue: 55)!, value: 29)
        cg.setIntegerValueField(.init(rawValue: 110)!, value: 8)
        cg.setDoubleValueField(.init(rawValue: 113)!, value: delta)
        cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(phase))
        slSetHID(cg, hid)
        cg.post(tap: .cghidEventTap)
        cfRelease(hid)
    }

    func postRotate(degreesDelta: Double, phase: UInt32) {
        let ts = mach_absolute_time()
        guard let hid = createRotation(kCFAllocatorDefault, ts, 0, 0, degreesDelta, 0),
              let cg = CGEvent(source: nil) else { return }
        setPhase(hid, phase)
        cg.setIntegerValueField(.init(rawValue: 55)!, value: 29)
        cg.setIntegerValueField(.init(rawValue: 110)!, value: 5)
        cg.setDoubleValueField(.init(rawValue: 113)!, value: degreesDelta)
        cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(phase))
        slSetHID(cg, hid)
        cg.post(tap: .cghidEventTap)
        cfRelease(hid)
    }

    // Exact empirically verified macOS 27.2.1 DockSwipe payload (from real MacBook capture)
    func postDockSwipe(motion: Int, mask: Int, cumProgress: Double, dx: Double, dy: Double, phase: UInt32, velocity: Double?) {
        let ts = mach_absolute_time()
        guard let cg = CGEvent(source: nil),
              let hid = createEvent(kCFAllocatorDefault, kIOHIDEventTypeDockSwipe, ts, 0) else { return }

        cg.setIntegerValueField(.init(rawValue: 55)!, value: 30)
        cg.setIntegerValueField(.init(rawValue: 110)!, value: 23)
        if mask != 0 {
            cg.setIntegerValueField(.init(rawValue: 115)!, value: Int64(mask))
            cg.setIntegerValueField(.init(rawValue: 117)!, value: Int64(mask))
            cg.setIntegerValueField(.init(rawValue: 164)!, value: Int64(mask))
        }
        cg.setIntegerValueField(.init(rawValue: 123)!, value: Int64(motion))
        cg.setDoubleValueField(.init(rawValue: 124)!, value: -cumProgress)
        cg.setDoubleValueField(.init(rawValue: 125)!, value: -dx)
        cg.setDoubleValueField(.init(rawValue: 126)!, value: -dy)
        if let v = velocity {
            cg.setDoubleValueField(.init(rawValue: 129)!, value: -v)
            cg.setDoubleValueField(.init(rawValue: 130)!, value: -v)
        }
        cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(phase))
        cg.setIntegerValueField(.init(rawValue: 134)!, value: Int64(phase))
        cg.setIntegerValueField(.init(rawValue: 136)!, value: 1)
        cg.setIntegerValueField(.init(rawValue: 138)!, value: 3)
        cg.setIntegerValueField(.init(rawValue: 165)!, value: Int64(motion))

        setInt(hid, kDockSwipeMask, mask)
        setInt(hid, kDockSwipeMotion, motion)
        setDouble(hid, kDockSwipeProgress, cumProgress)
        setDouble(hid, kDockSwipePosX, dx)
        setDouble(hid, kDockSwipePosY, dy)
        setInt(hid, kDockSwipeFlavor, 3)
        setPhase(hid, phase)
        if let v = velocity, let velEv = createVelocity(kCFAllocatorDefault, ts, v, v, 0, 0) {
            appendEvent(hid, velEv, 0)
            cfRelease(velEv)
        }
        slSetHID(cg, hid)
        cg.post(tap: .cghidEventTap)
        cfRelease(hid)
    }
}

// MARK: - Multi-Touch Frame Model & Apple-Like Gesture Engine

struct RemoteTouch {
    let id: UInt8
    let phase: UInt8 // 0=began, 1=moved, 2=stationary, 3=ended, 4=cancelled
    let xMM: Double
    let yMM: Double
    var isActive: Bool { phase <= 2 }
}

final class TrackpadGestureEngine {
    enum Mode {
        case idle
        case oneFinger
        case oneFingerTapDrag
        case twoFingerUndecided
        case twoFingerScroll
        case twoFingerPinch
        case twoFingerRotate
        case threeFingerDrag
        case dockSwipeUndecided
        case dockSwipeVertical   // Mission Control / App Exposé
        case dockSwipeHorizontal // Spaces
    }

    private let injector: NativeGestureInjector
    private let swipeFingerCount: Int
    private let naturalScroll: Bool
    private let scrollSpeed: Double

    private var mode: Mode = .idle
    private var maxFingersInSession: Int = 0
    private var sessionStartTime: Double = 0
    private var lastFrameTime: Double = 0
    private var lastCentroid: CGPoint = .zero
    private var startCentroid: CGPoint = .zero
    private var totalTravelMM: Double = 0
    private var prevTouchPos: [UInt8: CGPoint] = [:] // per-touch-ID tracking eliminates centroid jump on finger add/lift

    // Double-tap / tap-drag state
    private var lastTapTime: Double = 0
    private var tapCount: Int64 = 0

    // Two-finger pinch/rotate reference
    private var startSpanMM: Double = 0
    private var lastSpanMM: Double = 0
    private var startAngleRad: Double = 0
    private var lastAngleRad: Double = 0

    // Scroll velocity (px/sec), sub-pixel remainder, & inertia
    private var scrollVelXPerSec: Double = 0
    private var scrollVelYPerSec: Double = 0
    private var scrollRemX: Double = 0
    private var scrollRemY: Double = 0
    private var momentumTimer: DispatchSourceTimer?
    private var momentumActive: Bool = false

    // DockSwipe tracking
    private var dockCumProgress: Double = 0
    private var dockVel: Double = 0
    private var dockHorizontalSign: Double = 1.0

    // 120 Hz micro-pacing buffer for silky cursor smoothness over 15ms BLE slots
    private var pendingCursorDX: Double = 0
    private var pendingCursorDY: Double = 0
    private var pendingCursorDragging: Bool = false
    private var cursorPacerTimer: DispatchSourceTimer?

    init(injector: NativeGestureInjector, swipeFingerCount: Int = 4, naturalScroll: Bool = true, scrollSpeed: Double = 1.0) {
        self.injector = injector
        self.swipeFingerCount = swipeFingerCount
        self.naturalScroll = naturalScroll
        self.scrollSpeed = scrollSpeed

        // 120 Hz (8.3ms) micro-pacer: spreads 15ms BLE bursts smoothly across 2 display frames
        let pacer = DispatchSource.makeTimerSource(queue: .main)
        pacer.schedule(deadline: .now() + .microseconds(8333), repeating: .microseconds(8333), leeway: .microseconds(500))
        pacer.setEventHandler { [weak self] in
            guard let self else { return }
            let dx = self.pendingCursorDX
            let dy = self.pendingCursorDY
            if abs(dx) < 0.05 && abs(dy) < 0.05 {
                self.pendingCursorDX = 0
                self.pendingCursorDY = 0
                return
            }
            // Emit 60% of remaining delta per 8.3ms tick (sub-frame smooth, <8ms added lag)
            let emitX = abs(dx) < 1.0 ? dx : dx * 0.62
            let emitY = abs(dy) < 1.0 ? dy : dy * 0.62
            self.pendingCursorDX -= emitX
            self.pendingCursorDY -= emitY
            self.injector.moveCursor(dx: emitX, dy: emitY, dragging: self.pendingCursorDragging)
        }
        cursorPacerTimer = pacer
        pacer.resume()
    }

    private func stopMomentum() {
        if let t = momentumTimer {
            t.cancel()
            momentumTimer = nil
        }
        if momentumActive {
            momentumActive = false
            injector.postScroll(dx: 0, dy: 0, scrollPhase: 0, momentumPhase: 3)
        }
    }

    private func startMomentum(vxPerSec: Double, vyPerSec: Double) {
        stopMomentum()
        var curX = vxPerSec * 0.016
        var curY = vyPerSec * 0.016
        // Clamp extreme flick spikes while keeping fast flicks genuinely fast
        let mag = hypot(curX, curY)
        guard mag > 2.0 else { return }
        if mag > 160.0 {
            let s = 160.0 / mag
            curX *= s; curY *= s
        }
        momentumActive = true
        injector.postScroll(dx: curX, dy: curY, scrollPhase: 0, momentumPhase: 1)

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(16), repeating: .milliseconds(16))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            curX *= 0.942
            curY *= 0.942
            if hypot(curX, curY) < 0.45 {
                self.stopMomentum()
                return
            }
            self.injector.postScroll(dx: curX, dy: curY, scrollPhase: 0, momentumPhase: 2)
        }
        momentumTimer = timer
        timer.resume()
    }

    private func scrollGain(speedMMPerSec: Double) -> Double {
        // Apple Magic Trackpad-style progressive scroll acceleration (px per mm)
        let v = max(speedMMPerSec, 0.0)
        let base: Double
        if v < 25.0 {
            base = 12.0 + 0.16 * v
        } else if v < 120.0 {
            base = 16.0 + 0.28 * (v - 25.0)
        } else {
            base = min(42.6 + 0.22 * (v - 120.0), 82.0)
        }
        return base * scrollSpeed
    }

    private func cursorGain(speedMMPerSec: Double) -> Double {
        // Apple-inspired smooth non-linear cursor acceleration curve (px per mm)
        let v = max(speedMMPerSec, 0.0)
        if v < 20.0 {
            return 6.0 + 0.12 * v
        } else if v < 120.0 {
            return 8.4 + 0.16 * (v - 20.0)
        } else {
            return min(24.4 + 0.06 * (v - 120.0), 34.0)
        }
    }

    func process(touches: [RemoteTouch], timestampMs: UInt32) {
        let now = Double(timestampMs) / 1000.0
        let dt = lastFrameTime > 0 ? max(min(now - lastFrameTime, 0.1), 0.004) : 0.016
        lastFrameTime = now

        let active = touches.filter { $0.isActive }
        let hadCancel = touches.contains { $0.phase == 4 }

        // Stop any active scroll inertia the instant a finger touches down
        if !active.isEmpty && momentumActive {
            stopMomentum()
        }

        // All fingers lifted -> finalize current gesture
        if active.isEmpty {
            finishSession(now: now, cancelled: hadCancel)
            return
        }

        let centroid = CGPoint(
            x: active.map(\.xMM).reduce(0, +) / Double(active.count),
            y: active.map(\.yMM).reduce(0, +) / Double(active.count)
        )

        if mode == .idle {
            sessionStartTime = now
            maxFingersInSession = active.count
            startCentroid = centroid
            lastCentroid = centroid
            prevTouchPos = Dictionary(uniqueKeysWithValues: active.map { ($0.id, CGPoint(x: $0.xMM, y: $0.yMM)) })
            totalTravelMM = 0
            scrollVelXPerSec = 0; scrollVelYPerSec = 0
            scrollRemX = 0; scrollRemY = 0
            dockCumProgress = 0; dockVel = 0

            if active.count == 1 {
                // Check quick tap-and-drag (within 240ms of previous tap)
                if now - lastTapTime < 0.24 {
                    mode = .oneFingerTapDrag
                    injector.leftDown()
                } else {
                    mode = .oneFinger
                }
            } else if active.count == 2 {
                enterTwoFinger(active: active, centroid: centroid)
            } else if active.count == 3 && swipeFingerCount == 4 {
                mode = .threeFingerDrag
                injector.leftDown()
            } else if active.count >= swipeFingerCount {
                mode = .dockSwipeUndecided
            }
            return
        }

        // Compute per-finger-ID matched delta (ONLY across fingers present in both frames -> zero centroid jump on add/lift!)
        var sumDX = 0.0
        var sumDY = 0.0
        var matched = 0
        for t in active {
            if let prev = prevTouchPos[t.id] {
                sumDX += (t.xMM - prev.x)
                sumDY += (t.yMM - prev.y)
                matched += 1
            }
        }
        let dxMM = matched > 0 ? (sumDX / Double(matched)) : 0.0
        let dyMM = matched > 0 ? (sumDY / Double(matched)) : 0.0
        prevTouchPos = Dictionary(uniqueKeysWithValues: active.map { ($0.id, CGPoint(x: $0.xMM, y: $0.yMM)) })

        // Handle finger count escalation cleanly (e.g. 1F -> 2F -> 3F -> 4F during landing)
        if active.count > maxFingersInSession {
            maxFingersInSession = active.count
            // Cleanly end any premature lower-finger mode if barely moved
            if mode == .oneFinger && totalTravelMM < 4.0 {
                if active.count == 2 {
                    enterTwoFinger(active: active, centroid: centroid)
                    return
                } else if active.count == 3 && swipeFingerCount == 4 {
                    mode = .threeFingerDrag
                    lastCentroid = centroid
                    injector.leftDown()
                    return
                } else if active.count >= swipeFingerCount {
                    mode = .dockSwipeUndecided
                    startCentroid = centroid
                    lastCentroid = centroid
                    return
                }
            } else if (mode == .twoFingerUndecided || (mode == .twoFingerScroll && totalTravelMM < 6.0)) && active.count >= 3 {
                if mode == .twoFingerScroll { injector.postScroll(dx: 0, dy: 0, scrollPhase: 8, momentumPhase: 0) }
                if active.count == 3 && swipeFingerCount == 4 {
                    mode = .threeFingerDrag
                    lastCentroid = centroid
                    injector.leftDown()
                    return
                } else if active.count >= swipeFingerCount {
                    mode = .dockSwipeUndecided
                    startCentroid = centroid
                    lastCentroid = centroid
                    return
                }
            } else if mode == .threeFingerDrag && active.count >= swipeFingerCount && totalTravelMM < 8.0 {
                pendingCursorDX = 0; pendingCursorDY = 0
                injector.leftUp()
                mode = .dockSwipeUndecided
                startCentroid = centroid
                lastCentroid = centroid
                return
            }
        }

        let stepMM = hypot(dxMM, dyMM)
        totalTravelMM += stepMM
        lastCentroid = centroid

        switch mode {
        case .oneFinger:
            guard active.count == 1, stepMM > 0.01 else { return }
            let gain = cursorGain(speedMMPerSec: stepMM / dt)
            pendingCursorDragging = false
            pendingCursorDX += dxMM * gain
            pendingCursorDY += dyMM * gain

        case .oneFingerTapDrag:
            guard active.count >= 1, stepMM > 0.01 else { return }
            let gain = cursorGain(speedMMPerSec: stepMM / dt)
            pendingCursorDragging = true
            pendingCursorDX += dxMM * gain
            pendingCursorDY += dyMM * gain

        case .threeFingerDrag:
            // Only drag while all 3 fingers remain down; ignore staggered finger-lift frames completely
            guard active.count == 3, stepMM > 0.01 else { return }
            let gain = cursorGain(speedMMPerSec: stepMM / dt)
            pendingCursorDragging = true
            pendingCursorDX += dxMM * gain
            pendingCursorDY += dyMM * gain

        case .twoFingerUndecided:
            guard active.count == 2 else { return }
            let span = hypot(active[1].xMM - active[0].xMM, active[1].yMM - active[0].yMM)
            let angle = atan2(active[1].yMM - active[0].yMM, active[1].xMM - active[0].xMM)
            let spanRatio = startSpanMM > 5.0 ? abs(span - startSpanMM) / startSpanMM : 0
            let angleDeg = abs(normalizeAngle(angle - startAngleRad)) * 180.0 / .pi
            let moveDist = hypot(centroid.x - startCentroid.x, centroid.y - startCentroid.y)

            if spanRatio > 0.075 && abs(span - startSpanMM) > 3.0 {
                mode = .twoFingerPinch
                lastSpanMM = span
                injector.postPinch(delta: 0.0, phase: kIOHIDEventPhaseBegan)
            } else if angleDeg > 8.0 && moveDist < 4.0 {
                mode = .twoFingerRotate
                lastAngleRad = angle
                injector.postRotate(degreesDelta: 0.0, phase: kIOHIDEventPhaseBegan)
            } else if moveDist > 1.8 {
                mode = .twoFingerScroll
                injector.postScroll(dx: 0, dy: 0, scrollPhase: 1, momentumPhase: 0)
            }

        case .twoFingerScroll:
            guard active.count >= 2 else { return }
            let sign = naturalScroll ? 1.0 : -1.0
            let gain = scrollGain(speedMMPerSec: stepMM / dt)
            let pxX = dxMM * gain * sign
            let pxY = dyMM * gain * sign
            // Track true time-normalized velocity (px/sec) so 150-200Hz BLE gives full-speed 60Hz momentum
            scrollVelXPerSec = scrollVelXPerSec * 0.55 + (pxX / dt) * 0.45
            scrollVelYPerSec = scrollVelYPerSec * 0.55 + (pxY / dt) * 0.45
            // Accumulate sub-pixel remainders so high-Hz small deltas never truncate to 0
            scrollRemX += pxX
            scrollRemY += pxY
            let emitX = scrollRemX.rounded(.towardZero)
            let emitY = scrollRemY.rounded(.towardZero)
            if emitX != 0 || emitY != 0 {
                scrollRemX -= emitX
                scrollRemY -= emitY
                injector.postScroll(dx: emitX, dy: emitY, scrollPhase: 2, momentumPhase: 0)
            }

        case .twoFingerPinch:
            guard active.count >= 2 else { return }
            let span = hypot(active[1].xMM - active[0].xMM, active[1].yMM - active[0].yMM)
            if lastSpanMM > 1.0 {
                let delta = (span - lastSpanMM) / max(startSpanMM, 25.0)
                if abs(delta) > 0.0005 {
                    injector.postPinch(delta: delta, phase: kIOHIDEventPhaseChanged)
                }
            }
            lastSpanMM = span

        case .twoFingerRotate:
            guard active.count >= 2 else { return }
            let angle = atan2(active[1].yMM - active[0].yMM, active[1].xMM - active[0].xMM)
            let deg = -normalizeAngle(angle - lastAngleRad) * 180.0 / .pi
            if abs(deg) > 0.1 {
                injector.postRotate(degreesDelta: deg, phase: kIOHIDEventPhaseChanged)
            }
            lastAngleRad = angle

        case .dockSwipeUndecided:
            let totalDX = centroid.x - startCentroid.x
            let totalDY = centroid.y - startCentroid.y
            if hypot(totalDX, totalDY) > 3.2 {
                if abs(totalDY) >= abs(totalDX) {
                    mode = .dockSwipeVertical
                    let step = -totalDY / 45.0
                    dockCumProgress = step
                    injector.postDockSwipe(motion: 2, mask: 0, cumProgress: dockCumProgress,
                                           dx: 0, dy: -step, phase: kIOHIDEventPhaseBegan, velocity: nil)
                } else {
                    mode = .dockSwipeHorizontal
                    let mask = totalDX >= 0 ? 8 : 4 // 8=Right, 4=Left
                    dockHorizontalSign = totalDX >= 0 ? 1.0 : -1.0
                    let step = abs(totalDX) / 55.0
                    dockCumProgress = step
                    injector.postDockSwipe(motion: 1, mask: mask, cumProgress: dockCumProgress,
                                           dx: totalDX / 55.0, dy: 0, phase: kIOHIDEventPhaseBegan, velocity: nil)
                }
            }

        case .dockSwipeVertical:
            let step = -dyMM / 45.0
            dockCumProgress += step
            dockVel = dockVel * 0.5 + (step / dt) * 0.5
            injector.postDockSwipe(motion: 2, mask: 0, cumProgress: dockCumProgress,
                                   dx: dxMM / 45.0, dy: -step, phase: kIOHIDEventPhaseChanged, velocity: nil)

        case .dockSwipeHorizontal:
            let signedDelta = (dxMM / 55.0) * dockHorizontalSign
            dockCumProgress += signedDelta
            dockVel = dockVel * 0.5 + (signedDelta / dt) * 0.5
            injector.postDockSwipe(motion: 1, mask: 0, cumProgress: dockCumProgress,
                                   dx: dxMM / 55.0, dy: dyMM / 55.0, phase: kIOHIDEventPhaseChanged, velocity: nil)

        case .idle:
            break
        }
    }

    private func enterTwoFinger(active: [RemoteTouch], centroid: CGPoint) {
        mode = .twoFingerUndecided
        startCentroid = centroid
        lastCentroid = centroid
        if active.count >= 2 {
            startSpanMM = hypot(active[1].xMM - active[0].xMM, active[1].yMM - active[0].yMM)
            lastSpanMM = startSpanMM
            startAngleRad = atan2(active[1].yMM - active[0].yMM, active[1].xMM - active[0].xMM)
            lastAngleRad = startAngleRad
        }
    }

    private func finishSession(now: Double, cancelled: Bool) {
        let elapsed = now - sessionStartTime
        switch mode {
        case .oneFinger:
            if maxFingersInSession == 1 && elapsed < 0.22 && totalTravelMM < 3.5 {
                if now - lastTapTime < 0.30 { tapCount += 1 } else { tapCount = 1 }
                lastTapTime = now
                injector.leftClick(clickCount: tapCount)
            }
        case .oneFingerTapDrag, .threeFingerDrag:
            pendingCursorDX = 0
            pendingCursorDY = 0
            injector.leftUp()
        case .twoFingerUndecided:
            if maxFingersInSession == 2 && elapsed < 0.24 && totalTravelMM < 4.5 {
                injector.rightClick()
            }
        case .twoFingerScroll:
            injector.postScroll(dx: 0, dy: 0, scrollPhase: cancelled ? 8 : 4, momentumPhase: 0)
            if !cancelled {
                startMomentum(vxPerSec: scrollVelXPerSec, vyPerSec: scrollVelYPerSec)
            }
        case .twoFingerPinch:
            injector.postPinch(delta: 0.0, phase: cancelled ? kIOHIDEventPhaseCancelled : kIOHIDEventPhaseEnded)
        case .twoFingerRotate:
            injector.postRotate(degreesDelta: 0.0, phase: cancelled ? kIOHIDEventPhaseCancelled : kIOHIDEventPhaseEnded)
        case .dockSwipeVertical:
            let shouldCancel = cancelled || (abs(dockCumProgress) < 0.25 && abs(dockVel) < 1.2)
            injector.postDockSwipe(
                motion: 2, mask: 0, cumProgress: dockCumProgress, dx: 0, dy: 0,
                phase: shouldCancel ? kIOHIDEventPhaseCancelled : kIOHIDEventPhaseEnded,
                velocity: shouldCancel ? 0.0 : dockVel
            )
        case .dockSwipeHorizontal:
            let shouldCancel = cancelled || (abs(dockCumProgress) < 0.25 && abs(dockVel) < 1.2)
            injector.postDockSwipe(
                motion: 1, mask: 0, cumProgress: dockCumProgress, dx: 0, dy: 0,
                phase: shouldCancel ? kIOHIDEventPhaseCancelled : kIOHIDEventPhaseEnded,
                velocity: shouldCancel ? 0.0 : dockVel
            )
        case .idle, .dockSwipeUndecided:
            break
        }
        mode = .idle
        maxFingersInSession = 0
        totalTravelMM = 0
        prevTouchPos.removeAll()
    }

    private func normalizeAngle(_ a: Double) -> Double {
        var r = a
        while r > .pi { r -= 2 * .pi }
        while r < -.pi { r += 2 * .pi }
        return r
    }
}

// MARK: - CoreBluetooth L2CAP Central Receiver

final class BLETouchClient: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, StreamDelegate {
    static let serviceUUID = CBUUID(string: "7E2A0001-8C4B-4F3A-9D1E-6A5B4C3D2E1F")
    static let psmCharUUID = CBUUID(string: "7E2A0002-8C4B-4F3A-9D1E-6A5B4C3D2E1F")

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var channel: CBL2CAPChannel?
    private var inputStream: InputStream?
    private var outputStream: OutputStream?
    private var rxBuffer = Data()

    private let engine: TrackpadGestureEngine
    private var framesInWindow = 0
    private var lastSeq: UInt16?
    private var seqGaps = 0
    private var lastStatsTime = CFAbsoluteTimeGetCurrent()

    init(engine: TrackpadGestureEngine) {
        self.engine = engine
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            print("[BLE] Scanning for iTrackpad-M0 (\(Self.serviceUUID.uuidString))...")
            fflush(stdout)
            central.scanForPeripherals(withServices: [Self.serviceUUID], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        default:
            print("[BLE] Central state = \(central.state.rawValue)")
            fflush(stdout)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = p.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "Unknown"
        print("[BLE] Discovered '\(name)' RSSI=\(RSSI) — connecting...")
        fflush(stdout)
        central.stopScan()
        peripheral = p
        p.delegate = self
        central.connect(p, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        print("[BLE] Connected to '\(p.name ?? "iPhone")' — discovering L2CAP PSM service...")
        fflush(stdout)
        p.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        print("[BLE] Disconnected (\(error?.localizedDescription ?? "clean")). Re-scanning...")
        fflush(stdout)
        closeChannel()
        peripheral = nil
        central.scanForPeripherals(withServices: [Self.serviceUUID], options: nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let svc = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else { return }
        peripheral.discoverCharacteristics([Self.psmCharUUID], for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let ch = service.characteristics?.first(where: { $0.uuid == Self.psmCharUUID }) else { return }
        peripheral.readValue(for: ch)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value, data.count >= 2 else { return }
        let psm = CBL2CAPPSM(UInt16(data[0]) | (UInt16(data[1]) << 8))
        print("[BLE] Read L2CAP PSM = \(psm) — opening CBL2CAPChannel...")
        fflush(stdout)
        peripheral.openL2CAPChannel(psm)
    }

    func peripheral(_ peripheral: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: Error?) {
        if let error {
            print("[BLE] openL2CAPChannel failed: \(error.localizedDescription)")
            fflush(stdout)
            return
        }
        guard let channel else { return }
        closeChannel()
        self.channel = channel
        inputStream = channel.inputStream
        outputStream = channel.outputStream
        inputStream?.delegate = self
        outputStream?.delegate = self
        inputStream?.schedule(in: .main, forMode: .common)
        outputStream?.schedule(in: .main, forMode: .common)
        inputStream?.open()
        outputStream?.open()
        print("[BLE] LIVE! CBL2CAPChannel open — iPhone trackpad is active! (3F=drag, 4F=Mission Control & Spaces)")
        fflush(stdout)
    }

    private func closeChannel() {
        inputStream?.close(); outputStream?.close()
        inputStream?.remove(from: .main, forMode: .common)
        outputStream?.remove(from: .main, forMode: .common)
        inputStream = nil; outputStream = nil; channel = nil
        rxBuffer.removeAll()
        lastSeq = nil
    }

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        switch eventCode {
        case .hasBytesAvailable:
            guard let inp = aStream as? InputStream else { return }
            var chunk = [UInt8](repeating: 0, count: 1024)
            let n = inp.read(&chunk, maxLength: chunk.count)
            if n > 0 {
                rxBuffer.append(chunk, count: n)
                parseFrames()
            }
        case .endEncountered, .errorOccurred:
            print("[BLE] Stream closed/error — reconnecting...")
            fflush(stdout)
            closeChannel()
            if let p = peripheral { central.cancelPeripheralConnection(p) }
        default:
            break
        }
    }

    private func parseFrames() {
        while rxBuffer.count >= 1 {
            let payloadLen = Int(rxBuffer[rxBuffer.startIndex])
            guard rxBuffer.count >= 1 + payloadLen else { break }
            let start = rxBuffer.startIndex + 1
            let payload = rxBuffer.subdata(in: start..<(start + payloadLen))
            rxBuffer.removeSubrange(rxBuffer.startIndex..<(start + payloadLen))

            guard payload.count >= 9, payload[0] == 0xA5 else { continue }
            let seq = UInt16(payload[1]) | (UInt16(payload[2]) << 8)
            let tsMs = UInt32(payload[3]) | (UInt32(payload[4]) << 8) | (UInt32(payload[5]) << 16) | (UInt32(payload[6]) << 24)
            let flags = payload[7]
            let count = Int(payload[8])
            guard payload.count >= 9 + count * 9 else { continue }

            if let prev = lastSeq {
                let expected = prev &+ 1
                if seq != expected { seqGaps += 1 }
            }
            lastSeq = seq

            let isLandscape = (flags & 0x02) != 0
            // iPhone 15 Pro active touch surface approx 68mm x 147mm
            let wMM = isLandscape ? 147.0 : 68.0
            let hMM = isLandscape ? 68.0 : 147.0

            var touches: [RemoteTouch] = []
            touches.reserveCapacity(count)
            for i in 0..<count {
                let o = 9 + i * 9
                let id = payload[o]
                let phase = payload[o + 1]
                let xRaw = UInt16(payload[o + 2]) | (UInt16(payload[o + 3]) << 8)
                let yRaw = UInt16(payload[o + 4]) | (UInt16(payload[o + 5]) << 8)
                touches.append(RemoteTouch(
                    id: id,
                    phase: phase,
                    xMM: (Double(xRaw) / 65535.0) * wMM,
                    yMM: (Double(yRaw) / 65535.0) * hMM
                ))
            }

            engine.process(touches: touches, timestampMs: tsMs)

            framesInWindow += 1
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastStatsTime >= 2.0 {
                let hz = Double(framesInWindow) / (now - lastStatsTime)
                print(String(format: "[BLE Stats] RX=%.1f Hz | gaps=%d | activeFingers=%d", hz, seqGaps, touches.filter(\.isActive).count))
                fflush(stdout)
                framesInWindow = 0
                lastStatsTime = now
            }
        }
    }
}

@main
struct M0MacReceiver {
    static var client: BLETouchClient?

    static func main() {
        let args = CommandLine.arguments
        let swipeFingers = args.firstIndex(of: "--swipe-fingers").flatMap { args.indices.contains($0 + 1) ? Int(args[$0 + 1]) : nil } ?? 4
        let scrollSpeed = args.firstIndex(of: "--scroll-speed").flatMap { args.indices.contains($0 + 1) ? Double(args[$0 + 1]) : nil } ?? 1.0
        let natural = !args.contains("--classic-scroll")

        print("=== iTrackpad Probe M0 — Pure-BLE Mac Receiver ===")
        print("AXIsProcessTrusted() = \(AXIsProcessTrusted())")
        guard AXIsProcessTrusted() else {
            print("ERROR: Grant Accessibility permission to this terminal/host app first.")
            exit(2)
        }
        guard let injector = NativeGestureInjector() else {
            print("ERROR: Failed to bind macOS 27.2.1 IOHIDEvent / SkyLight bridge.")
            exit(1)
        }
        print("Gesture config: 1F=cursor/tap, 2F=right-click/scroll(x\(scrollSpeed))/pinch/rotate, 3F=drag, \(swipeFingers)F=Mission Control & Spaces")
        fflush(stdout)

        let engine = TrackpadGestureEngine(injector: injector, swipeFingerCount: swipeFingers, naturalScroll: natural, scrollSpeed: scrollSpeed)
        client = BLETouchClient(engine: engine)
        RunLoop.main.run()
    }
}
