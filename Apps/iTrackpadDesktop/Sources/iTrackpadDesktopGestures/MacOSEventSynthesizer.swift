// Copyright (c) 2026 iTrackpad contributors. MIT License.

import CoreGraphics
import Darwin
import Foundation
import os
import iTrackpadProtocol

/// Synthesizes macOS `CGEvent` and `IOHIDEvent` actions via Accessibility (`SLEventSetIOHIDEvent`).
public final class MacOSEventSynthesizer: ActionSynthesizing, @unchecked Sendable {
    private typealias IOHIDEventRef = UnsafeMutableRawPointer

    private static let kIOHIDEventTypeZoom: UInt32 = 8
    private static let kIOHIDEventTypeRotation: UInt32 = 5
    private static let kIOHIDEventTypeNavigationSwipe: UInt32 = 16
    private static let kIOHIDEventTypeZoomToggle: UInt32 = 22
    private static let kIOHIDEventTypeDockSwipe: UInt32 = 23

    private struct PrivateEventBridge: @unchecked Sendable {
        typealias FnCreate = @convention(c) (CFAllocator?, UInt32, UInt64, UInt32) -> IOHIDEventRef?
        typealias FnCreateScale = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> IOHIDEventRef?
        typealias FnCreateRotation = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> IOHIDEventRef?
        typealias FnCreateZoomToggle = @convention(c) (CFAllocator?, UInt64, UInt32) -> IOHIDEventRef?
        typealias FnCreateNavSwipe = @convention(c) (CFAllocator?, UInt64, UInt32, UInt32, Double, UInt32) -> IOHIDEventRef?
        typealias FnCreateVelocity = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> IOHIDEventRef?
        typealias FnAppend = @convention(c) (IOHIDEventRef, IOHIDEventRef, UInt32) -> Void
        typealias FnSetPhase = @convention(c) (IOHIDEventRef, UInt32) -> Void
        typealias FnSetInt = @convention(c) (IOHIDEventRef, UInt32, Int) -> Void
        typealias FnSetDouble = @convention(c) (IOHIDEventRef, UInt32, Double) -> Void
        typealias FnSLSetIOHIDEvent = @convention(c) (CGEvent, IOHIDEventRef) -> Void
        typealias FnCFRelease = @convention(c) (UnsafeRawPointer) -> Void
        typealias FnCoreDockSendNotification = @convention(c) (CFString, UnsafeMutableRawPointer?) -> Void

        let createEvent: FnCreate
        let createScale: FnCreateScale
        let createRotation: FnCreateRotation
        let createZoomToggle: FnCreateZoomToggle
        let createNavSwipe: FnCreateNavSwipe
        let createVelocity: FnCreateVelocity
        let appendEvent: FnAppend
        let setPhase: FnSetPhase
        let setInt: FnSetInt
        let setDouble: FnSetDouble
        let slSetIOHIDEvent: FnSLSetIOHIDEvent
        let cfRelease: FnCFRelease
        let coreDockSendNotification: FnCoreDockSendNotification?

        init?() {
            let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
            func resolve<T>(_ name: String) -> T? {
                guard let pointer = dlsym(rtldDefault, name) else {
                    return nil
                }
                return unsafeBitCast(pointer, to: T.self)
            }

            guard
                let createEvent: FnCreate = resolve("IOHIDEventCreate"),
                let createScale: FnCreateScale = resolve("IOHIDEventCreateScaleEvent"),
                let createRotation: FnCreateRotation = resolve("IOHIDEventCreateRotationEvent"),
                let createZoomToggle: FnCreateZoomToggle = resolve("IOHIDEventCreateZoomToggleEvent"),
                let createNavSwipe: FnCreateNavSwipe = resolve("IOHIDEventCreateNavigationSwipeEvent"),
                let createVelocity: FnCreateVelocity = resolve("IOHIDEventCreateVelocityEvent"),
                let appendEvent: FnAppend = resolve("IOHIDEventAppendEvent"),
                let setPhase: FnSetPhase = resolve("IOHIDEventSetPhase"),
                let setInt: FnSetInt = resolve("IOHIDEventSetIntegerValue"),
                let setDouble: FnSetDouble = resolve("IOHIDEventSetDoubleValue"),
                let slSetIOHIDEvent: FnSLSetIOHIDEvent = resolve("SLEventSetIOHIDEvent"),
                let cfRelease: FnCFRelease = resolve("CFRelease")
            else {
                return nil
            }

            self.createEvent = createEvent
            self.createScale = createScale
            self.createRotation = createRotation
            self.createZoomToggle = createZoomToggle
            self.createNavSwipe = createNavSwipe
            self.createVelocity = createVelocity
            self.appendEvent = appendEvent
            self.setPhase = setPhase
            self.setInt = setInt
            self.setDouble = setDouble
            self.slSetIOHIDEvent = slSetIOHIDEvent
            self.cfRelease = cfRelease
            self.coreDockSendNotification = resolve("CoreDockSendNotification")
        }
    }

    private struct CursorState: Sendable {
        var pendingDX: Double = 0
        var pendingDY: Double = 0
        var dragging: Bool = false
        var pacerActive: Bool = false
    }

    private struct ScrollRemainderState: Sendable {
        var x: Double = 0
        var y: Double = 0
    }

    private struct PacerTimerBox: @unchecked Sendable {
        var timer: DispatchSourceTimer?
    }

    private let bridge: PrivateEventBridge?
    private let onHapticPulse: (@Sendable (HapticPulse) -> Void)?

    private let pacerQueue = DispatchQueue(
        label: "com.itrackpad.desktop.gestures.pacer",
        qos: .userInteractive
    )
    private let asyncEventQueue = DispatchQueue(
        label: "com.itrackpad.desktop.gestures.async",
        qos: .userInteractive
    )

    private let cursorLock = OSAllocatedUnfairLock<CursorState>(initialState: CursorState())
    private let pacerTimerLock = OSAllocatedUnfairLock<PacerTimerBox>(initialState: PacerTimerBox())
    private let scrollRemainderLock = OSAllocatedUnfairLock<ScrollRemainderState>(
        initialState: ScrollRemainderState()
    )
    private let shortcutGenerationLock = OSAllocatedUnfairLock<UInt64>(initialState: 0)

    /// Creates a live macOS event synthesizer using dynamically resolved `IOHIDEvent` and `SkyLight` entry points.
    public init(onHapticPulse: (@Sendable (HapticPulse) -> Void)? = nil) {
        self.bridge = PrivateEventBridge()
        self.onHapticPulse = onHapticPulse
    }

    deinit {
        let timer = pacerTimerLock.withLock { box -> DispatchSourceTimer? in
            let existing = box.timer
            box.timer = nil
            return existing
        }
        timer?.cancel()
    }

    /// Translates and posts a single ``SynthesizedAction`` to `.cghidEventTap`.
    public func perform(_ action: SynthesizedAction) {
        switch action {
        case .moveCursor(let dx, let dy, let dragging):
            enqueueCursorMove(dx: dx, dy: dy, dragging: dragging)

        case .leftClick(let clickCount):
            postLeftClick(clickCount: Int64(max(1, clickCount)))

        case .leftDown:
            postLeftDown()

        case .leftUp:
            postLeftUp()

        case .rightClick:
            postRightClick()

        case .scroll(let dx, let dy, let scrollPhase, let momentumPhase):
            postScroll(dx: dx, dy: dy, scrollPhase: scrollPhase, momentumPhase: momentumPhase)

        case .magnify(let delta, let phase):
            postPinch(delta: delta, phase: phase)

        case .rotate(let degreesDelta, let phase):
            postRotate(degreesDelta: degreesDelta, phase: phase)

        case .smartZoom:
            postSmartZoom()

        case .lookUp:
            postKey(virtualKey: 2, flags: [.maskControl, .maskCommand])

        case .navigatePages(let direction):
            postNavigatePages(direction: direction)

        case .dockSwipe(let motion, let mask, let cumulativeProgress, let dx, let dy, let phase, let velocity):
            postDockSwipe(
                motion: motion,
                mask: mask,
                cumulativeProgress: cumulativeProgress,
                dx: dx,
                dy: dy,
                phase: phase,
                velocity: velocity
            )

        case .appExpose:
            postAppExpose()

        case .notificationCenter:
            postKey(virtualKey: 45, flags: .maskSecondaryFn)

        case .hapticPulse(let pulse):
            onHapticPulse?(pulse)
        }
    }

    /// Cancels pending micro-paced cursor movement and resets remainder accumulators.
    public func reset() {
        cursorLock.withLock { state in
            state.pendingDX = 0
            state.pendingDY = 0
            state.dragging = false
            state.pacerActive = false
        }
        pacerQueue.sync {
            cancelPacerTimerLocked()
        }
        scrollRemainderLock.withLock { state in
            state.x = 0
            state.y = 0
        }
    }

    // MARK: - 120 Hz Micro-Paced Cursor & Mouse Clicks

    private func enqueueCursorMove(dx: Double, dy: Double, dragging: Bool) {
        let shouldStartTimer = cursorLock.withLock { state -> Bool in
            state.pendingDX += dx
            state.pendingDY += dy
            state.dragging = dragging
            guard !state.pacerActive else {
                return false
            }
            state.pacerActive = true
            return true
        }

        if shouldStartTimer {
            pacerQueue.async { [weak self] in
                self?.startPacerTimerOnQueue()
            }
        }
    }

    private func startPacerTimerOnQueue() {
        let stillActive = cursorLock.withLock { state -> Bool in
            guard state.pacerActive else { return false }
            if abs(state.pendingDX) < 0.05 && abs(state.pendingDY) < 0.05 {
                state.pendingDX = 0
                state.pendingDY = 0
                state.pacerActive = false
                return false
            }
            return true
        }

        guard stillActive else {
            cancelPacerTimerLocked()
            return
        }

        let alreadyScheduled = pacerTimerLock.withLock { $0.timer != nil }
        guard !alreadyScheduled else {
            return
        }

        let timer = DispatchSource.makeTimerSource(queue: pacerQueue)
        timer.schedule(
            deadline: .now() + .microseconds(8_333),
            repeating: .microseconds(8_333),
            leeway: .microseconds(500)
        )
        timer.setEventHandler { [weak self] in
            self?.pacerTickOnQueue()
        }
        pacerTimerLock.withLock { $0.timer = timer }
        timer.resume()
    }

    private func pacerTickOnQueue() {
        let step = cursorLock.withLock { state -> (dx: Double, dy: Double, dragging: Bool)? in
            let dx = state.pendingDX
            let dy = state.pendingDY
            if abs(dx) < 0.05 && abs(dy) < 0.05 {
                state.pendingDX = 0
                state.pendingDY = 0
                state.pacerActive = false
                return nil
            }
            let emitX = abs(dx) < 1.0 ? dx : dx * 0.62
            let emitY = abs(dy) < 1.0 ? dy : dy * 0.62
            state.pendingDX -= emitX
            state.pendingDY -= emitY
            return (emitX, emitY, state.dragging)
        }

        guard let step else {
            cancelPacerTimerLocked()
            return
        }
        postImmediateCursorMove(dx: step.dx, dy: step.dy, dragging: step.dragging)
    }

    private func cancelPacerTimerLocked() {
        let timer = pacerTimerLock.withLock { box -> DispatchSourceTimer? in
            let existing = box.timer
            box.timer = nil
            return existing
        }
        timer?.cancel()
    }

    private func flushPendingCursorAndStopPacer() {
        pacerQueue.sync {
            let pending = cursorLock.withLock { state -> (dx: Double, dy: Double, dragging: Bool)? in
                let dx = state.pendingDX
                let dy = state.pendingDY
                let dragging = state.dragging
                state.pendingDX = 0
                state.pendingDY = 0
                state.pacerActive = false
                guard abs(dx) >= 0.05 || abs(dy) >= 0.05 else {
                    return nil
                }
                return (dx, dy, dragging)
            }
            cancelPacerTimerLocked()
            if let pending {
                postImmediateCursorMove(dx: pending.dx, dy: pending.dy, dragging: pending.dragging)
            }
        }
    }

    private func clearPendingCursorAndStopPacer() {
        cursorLock.withLock { state in
            state.pendingDX = 0
            state.pendingDY = 0
            state.dragging = false
            state.pacerActive = false
        }
        pacerQueue.sync {
            cancelPacerTimerLocked()
        }
    }

    private func currentCursor() -> CGPoint {
        CGEvent(source: nil)?.location ?? CGPoint(x: 500, y: 500)
    }

    private func clampToDisplays(_ point: CGPoint) -> CGPoint {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        guard count > 0 else { return point }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &displays, &count)

        var bestPoint = point
        var bestDistance = Double.greatestFiniteMagnitude
        for display in displays.prefix(Int(count)) {
            let bounds = CGDisplayBounds(display)
            if bounds.contains(point) {
                return point
            }
            let clampedX = min(max(point.x, bounds.minX), max(bounds.minX, bounds.maxX - 1))
            let clampedY = min(max(point.y, bounds.minY), max(bounds.minY, bounds.maxY - 1))
            let distance = hypot(point.x - clampedX, point.y - clampedY)
            if distance < bestDistance {
                bestDistance = distance
                bestPoint = CGPoint(x: clampedX, y: clampedY)
            }
        }
        return bestPoint
    }

    private func postImmediateCursorMove(dx: Double, dy: Double, dragging: Bool) {
        let current = currentCursor()
        let next = clampToDisplays(CGPoint(x: current.x + dx, y: current.y + dy))
        let eventType: CGEventType = dragging ? .leftMouseDragged : .mouseMoved
        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: eventType,
            mouseCursorPosition: next,
            mouseButton: .left
        ) else {
            return
        }
        event.setDoubleValueField(.mouseEventDeltaX, value: dx)
        event.setDoubleValueField(.mouseEventDeltaY, value: dy)
        event.post(tap: .cghidEventTap)
    }

    private func postLeftDown() {
        flushPendingCursorAndStopPacer()
        let point = currentCursor()
        if let down = CGEvent(
            mouseEventSource: nil,
            mouseType: .leftMouseDown,
            mouseCursorPosition: point,
            mouseButton: .left
        ) {
            down.post(tap: .cghidEventTap)
        }
    }

    private func postLeftUp() {
        clearPendingCursorAndStopPacer()
        let point = currentCursor()
        if let up = CGEvent(
            mouseEventSource: nil,
            mouseType: .leftMouseUp,
            mouseCursorPosition: point,
            mouseButton: .left
        ) {
            up.post(tap: .cghidEventTap)
        }
    }

    private func postLeftClick(clickCount: Int64) {
        flushPendingCursorAndStopPacer()
        let point = currentCursor()
        if let down = CGEvent(
            mouseEventSource: nil,
            mouseType: .leftMouseDown,
            mouseCursorPosition: point,
            mouseButton: .left
        ) {
            down.setIntegerValueField(.mouseEventClickState, value: clickCount)
            down.post(tap: .cghidEventTap)
        }

        asyncEventQueue.asyncAfter(deadline: .now() + .milliseconds(12)) {
            guard let up = CGEvent(
                mouseEventSource: nil,
                mouseType: .leftMouseUp,
                mouseCursorPosition: point,
                mouseButton: .left
            ) else {
                return
            }
            up.setIntegerValueField(.mouseEventClickState, value: clickCount)
            up.post(tap: .cghidEventTap)
        }
    }

    private func postRightClick() {
        flushPendingCursorAndStopPacer()
        let point = currentCursor()
        if let down = CGEvent(
            mouseEventSource: nil,
            mouseType: .rightMouseDown,
            mouseCursorPosition: point,
            mouseButton: .right
        ) {
            down.post(tap: .cghidEventTap)
        }

        asyncEventQueue.asyncAfter(deadline: .now() + .milliseconds(12)) {
            guard let up = CGEvent(
                mouseEventSource: nil,
                mouseType: .rightMouseUp,
                mouseCursorPosition: point,
                mouseButton: .right
            ) else {
                return
            }
            up.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Scroll & Native HID Gestures

    private func postScroll(
        dx: Double,
        dy: Double,
        scrollPhase: ScrollPhase,
        momentumPhase: ScrollMomentumPhase
    ) {
        let isBoundary = scrollPhase == .began
            || scrollPhase == .ended
            || scrollPhase == .cancelled
            || momentumPhase == .begin
            || momentumPhase == .end

        let (emitX, emitY): (Double, Double) = scrollRemainderLock.withLock { state in
            if scrollPhase == .began || scrollPhase == .ended || scrollPhase == .cancelled || momentumPhase == .end {
                state.x = 0
                state.y = 0
                return (dx, dy)
            }
            state.x += dx
            state.y += dy
            let roundedX = state.x.rounded(.towardZero)
            let roundedY = state.y.rounded(.towardZero)
            state.x -= roundedX
            state.y -= roundedY
            return (roundedX, roundedY)
        }

        if !isBoundary && emitX == 0 && emitY == 0 {
            return
        }

        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: Int32(clamping: Int(emitY.rounded())),
            wheel2: Int32(clamping: Int(emitX.rounded())),
            wheel3: 0
        ) else {
            return
        }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: emitY)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: emitX)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: scrollPhase.rawValue)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentumPhase.rawValue)
        event.post(tap: .cghidEventTap)
    }

    private func postPinch(delta: Double, phase: GesturePhase) {
        guard let bridge else { return }
        let timestamp = mach_absolute_time()
        guard let hid = bridge.createScale(kCFAllocatorDefault, timestamp, delta, 0, 0, 0) else {
            return
        }
        defer { bridge.cfRelease(hid) }

        guard let cg = CGEvent(source: nil) else { return }
        bridge.setPhase(hid, phase.rawValue)
        setField(cg, 55, int: 29)
        setField(cg, 110, int: Int64(Self.kIOHIDEventTypeZoom))
        setField(cg, 113, double: delta)
        setField(cg, 132, int: Int64(phase.rawValue))
        bridge.slSetIOHIDEvent(cg, hid)
        cg.post(tap: .cghidEventTap)
    }

    private func postRotate(degreesDelta: Double, phase: GesturePhase) {
        guard let bridge else { return }
        let timestamp = mach_absolute_time()
        guard let hid = bridge.createRotation(kCFAllocatorDefault, timestamp, 0, 0, degreesDelta, 0) else {
            return
        }
        defer { bridge.cfRelease(hid) }

        guard let cg = CGEvent(source: nil) else { return }
        bridge.setPhase(hid, phase.rawValue)
        setField(cg, 55, int: 29)
        setField(cg, 110, int: Int64(Self.kIOHIDEventTypeRotation))
        setField(cg, 113, double: degreesDelta)
        setField(cg, 132, int: Int64(phase.rawValue))
        bridge.slSetIOHIDEvent(cg, hid)
        cg.post(tap: .cghidEventTap)
    }

    private func postSmartZoom() {
        guard let bridge else { return }
        let timestamp = mach_absolute_time()
        guard let hid = bridge.createZoomToggle(kCFAllocatorDefault, timestamp, 0) else {
            return
        }
        defer { bridge.cfRelease(hid) }

        guard let cg = CGEvent(source: nil) else { return }
        cg.location = currentCursor()
        setField(cg, 55, int: 29)
        setField(cg, 110, int: Int64(Self.kIOHIDEventTypeZoomToggle))
        setField(cg, 132, int: 0)
        bridge.slSetIOHIDEvent(cg, hid)
        cg.post(tap: .cghidEventTap)
    }

    private func postNavigatePages(direction: NavigationSwipeDirection) {
        guard let bridge else { return }
        let mask: UInt32 = (direction == .left) ? 4 : 8
        let timestamp = mach_absolute_time()
        guard let hid = bridge.createNavSwipe(kCFAllocatorDefault, timestamp, mask, 1, 1.0, 0) else {
            return
        }
        defer { bridge.cfRelease(hid) }

        guard let cg = CGEvent(source: nil) else { return }
        cg.location = currentCursor()
        setField(cg, 55, int: 29)
        setField(cg, 110, int: Int64(Self.kIOHIDEventTypeNavigationSwipe))
        setField(cg, 115, int: Int64(mask))
        setField(cg, 123, int: 1)
        setField(cg, 124, double: 1.0)
        setField(cg, 132, int: 0)
        bridge.slSetIOHIDEvent(cg, hid)
        cg.post(tap: .cghidEventTap)
    }

    private func postDockSwipe(
        motion: DockSwipeMotion,
        mask: DockSwipeDirectionMask,
        cumulativeProgress: Double,
        dx: Double,
        dy: Double,
        phase: GesturePhase,
        velocity: Double?
    ) {
        guard let bridge else { return }
        let timestamp = mach_absolute_time()
        guard let hid = bridge.createEvent(kCFAllocatorDefault, Self.kIOHIDEventTypeDockSwipe, timestamp, 0) else {
            return
        }
        defer { bridge.cfRelease(hid) }

        guard let cg = CGEvent(source: nil) else { return }

        setField(cg, 55, int: 30)
        setField(cg, 110, int: Int64(Self.kIOHIDEventTypeDockSwipe))
        if mask.rawValue != 0 {
            let rawMask = Int64(mask.rawValue)
            setField(cg, 115, int: rawMask)
            setField(cg, 117, int: rawMask)
            setField(cg, 164, int: rawMask)
        }
        setField(cg, 123, int: Int64(motion.rawValue))
        setField(cg, 124, double: -cumulativeProgress)
        setField(cg, 125, double: -dx)
        setField(cg, 126, double: -dy)
        if let velocity {
            setField(cg, 129, double: -velocity)
            setField(cg, 130, double: -velocity)
        }
        setField(cg, 132, int: Int64(phase.rawValue))
        setField(cg, 134, int: Int64(phase.rawValue))
        setField(cg, 136, int: 1)
        setField(cg, 138, int: 3)
        setField(cg, 165, int: Int64(motion.rawValue))

        bridge.setInt(hid, Self.hidField(Self.kIOHIDEventTypeDockSwipe, 0), mask.rawValue)
        bridge.setInt(hid, Self.hidField(Self.kIOHIDEventTypeDockSwipe, 1), motion.rawValue)
        bridge.setDouble(hid, Self.hidField(Self.kIOHIDEventTypeDockSwipe, 2), cumulativeProgress)
        bridge.setDouble(hid, Self.hidField(Self.kIOHIDEventTypeDockSwipe, 3), dx)
        bridge.setDouble(hid, Self.hidField(Self.kIOHIDEventTypeDockSwipe, 4), dy)
        bridge.setInt(hid, Self.hidField(Self.kIOHIDEventTypeDockSwipe, 5), 3)
        bridge.setPhase(hid, phase.rawValue)

        if let velocity, let velocityHID = bridge.createVelocity(kCFAllocatorDefault, timestamp, velocity, velocity, 0, 0) {
            bridge.appendEvent(hid, velocityHID, 0)
            bridge.cfRelease(velocityHID)
        }

        bridge.slSetIOHIDEvent(cg, hid)
        cg.post(tap: .cghidEventTap)
    }

    private func postAppExpose() {
        if let coreDockSendNotification = bridge?.coreDockSendNotification {
            coreDockSendNotification("com.apple.expose.front.awake" as CFString, nil)
        } else {
            postKey(virtualKey: 125, flags: [.maskControl, .maskSecondaryFn])
        }
    }

    // MARK: - Modifier-Safe Discrete Shortcut Posting

    private func postKey(virtualKey: CGKeyCode, flags: CGEventFlags) {
        let generation = shortcutGenerationLock.withLock { value -> UInt64 in
            value &+= 1
            return value
        }
        let rawFlags = flags.rawValue

        if let down = CGEvent(keyboardEventSource: nil, virtualKey: virtualKey, keyDown: true) {
            down.flags = flags
            down.post(tap: .cghidEventTap)
        }

        asyncEventQueue.asyncAfter(deadline: .now() + .milliseconds(20)) {
            guard let up = CGEvent(keyboardEventSource: nil, virtualKey: virtualKey, keyDown: false) else {
                return
            }
            up.flags = CGEventFlags(rawValue: rawFlags)
            up.post(tap: .cghidEventTap)
        }

        // Clear hidSystemState modifier bits 60 ms after keyUp with no pre-keyDown .flagsChanged.
        if rawFlags != 0 {
            let lock = shortcutGenerationLock
            asyncEventQueue.asyncAfter(deadline: .now() + .milliseconds(80)) {
                guard lock.withLock({ $0 == generation }),
                      let flagsClear = CGEvent(source: nil)
                else {
                    return
                }
                flagsClear.type = .flagsChanged
                flagsClear.flags = []
                flagsClear.post(tap: .cghidEventTap)
            }
        }
    }

    private func setField(_ event: CGEvent, _ rawField: UInt32, int value: Int64) {
        guard let field = CGEventField(rawValue: rawField) else { return }
        event.setIntegerValueField(field, value: value)
    }

    private func setField(_ event: CGEvent, _ rawField: UInt32, double value: Double) {
        guard let field = CGEventField(rawValue: rawField) else { return }
        event.setDoubleValueField(field, value: value)
    }

    private static func hidField(_ eventType: UInt32, _ index: UInt32) -> UInt32 {
        (eventType << 16) | index
    }
}
