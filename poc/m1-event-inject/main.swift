import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import IOKit

// Clean-room minimal Phase 0 PoC (Probe M1) for macOS 27.2.1 native multi-touch gesture injection.
// Tests:
//   1. Public CGEvent pixel scroll + momentum phases
//   2. IOHIDEvent + SLEventSetIOHIDEvent bridge (Scale/Pinch, Rotation, DockSwipe)
//   3. Legacy CGEvent numeric field dock-swipe path (for empirical A/B comparison on macOS 27.2.1)
//   4. Continuous gesture tracking + explicit mid-gesture cancellation

// MARK: - Dynamic Runtime Symbols (empirically verified via dlsym on macOS 27.2.1)

typealias IOHIDEventRef = UnsafeMutableRawPointer

// IOHIDEventType constants (from Apple APSL IOHIDEventTypes.h)
let kIOHIDEventTypeScroll: UInt32          = 6
let kIOHIDEventTypeZoom: UInt32            = 8   // Scale / Magnify
let kIOHIDEventTypeRotation: UInt32        = 5
let kIOHIDEventTypeNavigationSwipe: UInt32 = 16
let kIOHIDEventTypeDockSwipe: UInt32       = 23
let kIOHIDEventTypeFluidTouch: UInt32      = 27
let kIOHIDEventTypeGesture: UInt32         = 29

// IOHIDEventPhaseBits (Apple APSL IOHIDEventTypes.h)
let kIOHIDEventPhaseBegan: UInt32     = 1 << 0 // 1
let kIOHIDEventPhaseChanged: UInt32   = 1 << 1 // 2
let kIOHIDEventPhaseEnded: UInt32     = 1 << 2 // 4
let kIOHIDEventPhaseCancelled: UInt32 = 1 << 3 // 8

// IOHIDEventField helpers: field = (eventType << 16) | fieldIndex
func hidField(_ type: UInt32, _ index: UInt32) -> UInt32 { (type << 16) | index }

// DockSwipe / NavigationSwipe fields (eventType 23)
let kIOHIDEventFieldDockSwipeMask: UInt32          = hidField(kIOHIDEventTypeDockSwipe, 0)
let kIOHIDEventFieldDockSwipeMotion: UInt32        = hidField(kIOHIDEventTypeDockSwipe, 1) // 1=horiz, 2=vert, 3=pinch
let kIOHIDEventFieldDockSwipeProgress: UInt32      = hidField(kIOHIDEventTypeDockSwipe, 2) // float progress/delta
let kIOHIDEventFieldDockSwipePositionX: UInt32     = hidField(kIOHIDEventTypeDockSwipe, 3)
let kIOHIDEventFieldDockSwipePositionY: UInt32     = hidField(kIOHIDEventTypeDockSwipe, 4)
let kIOHIDEventFieldDockSwipeFlavor: UInt32        = hidField(kIOHIDEventTypeDockSwipe, 5)

// Scroll fields (eventType 6)
let kIOHIDEventFieldScrollX: UInt32                = hidField(kIOHIDEventTypeScroll, 0)
let kIOHIDEventFieldScrollY: UInt32                = hidField(kIOHIDEventTypeScroll, 1)
let kIOHIDEventFieldScrollIsPixels: UInt32         = hidField(kIOHIDEventTypeScroll, 3)

// Scale/Zoom fields (eventType 8)
let kIOHIDEventFieldScaleX: UInt32                 = hidField(kIOHIDEventTypeZoom, 0)
let kIOHIDEventFieldScaleY: UInt32                 = hidField(kIOHIDEventTypeZoom, 1)
let kIOHIDEventFieldScaleZ: UInt32                 = hidField(kIOHIDEventTypeZoom, 2)

// Dynamic symbol loader
final class PrivateEventBridge {
    typealias FnIOHIDEventCreate = @convention(c) (CFAllocator?, UInt32, UInt64, UInt32) -> IOHIDEventRef?
    typealias FnIOHIDEventCreateScale = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> IOHIDEventRef?
    typealias FnIOHIDEventCreateRotation = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> IOHIDEventRef?
    typealias FnIOHIDEventCreateScroll = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> IOHIDEventRef?
    typealias FnIOHIDEventCreateVelocity = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> IOHIDEventRef?
    typealias FnIOHIDEventAppend = @convention(c) (IOHIDEventRef, IOHIDEventRef, UInt32) -> Void
    typealias FnIOHIDEventSetPhase = @convention(c) (IOHIDEventRef, UInt32) -> Void
    typealias FnIOHIDEventSetInt = @convention(c) (IOHIDEventRef, UInt32, Int) -> Void
    typealias FnIOHIDEventSetDouble = @convention(c) (IOHIDEventRef, UInt32, Double) -> Void
    typealias FnIOHIDEventSetFlags = @convention(c) (IOHIDEventRef, UInt32) -> Void
    typealias FnIOHIDEventSetSenderID = @convention(c) (IOHIDEventRef, UInt64) -> Void
    typealias FnIOHIDEventSetScrollMomentum = @convention(c) (IOHIDEventRef, UInt32) -> Void
    typealias FnIOHIDEventCopyDesc = @convention(c) (IOHIDEventRef) -> Unmanaged<CFString>?
    typealias FnSLEventSetIOHIDEvent = @convention(c) (CGEvent, IOHIDEventRef) -> Void
    typealias FnCGEventCopyIOHIDEvent = @convention(c) (CGEvent) -> IOHIDEventRef?
    typealias FnCFRelease = @convention(c) (UnsafeRawPointer) -> Void

    let createEvent: FnIOHIDEventCreate
    let createScale: FnIOHIDEventCreateScale
    let createRotation: FnIOHIDEventCreateRotation
    let createScroll: FnIOHIDEventCreateScroll
    let createVelocity: FnIOHIDEventCreateVelocity
    let appendEvent: FnIOHIDEventAppend
    let setPhase: FnIOHIDEventSetPhase
    let setInt: FnIOHIDEventSetInt
    let setDouble: FnIOHIDEventSetDouble
    let setFlags: FnIOHIDEventSetFlags
    let setSenderID: FnIOHIDEventSetSenderID
    let setScrollMomentum: FnIOHIDEventSetScrollMomentum
    let copyDescription: FnIOHIDEventCopyDesc
    let slSetIOHIDEvent: FnSLEventSetIOHIDEvent
    let cgCopyIOHIDEvent: FnCGEventCopyIOHIDEvent
    let cfRelease: FnCFRelease

    init?() {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        func load<T>(_ name: String) -> T? {
            guard let ptr = dlsym(rtldDefault, name) else {
                print("[Bridge] Missing symbol: \(name)")
                return nil
            }
            return unsafeBitCast(ptr, to: T.self)
        }
        guard
            let c1: FnIOHIDEventCreate = load("IOHIDEventCreate"),
            let c2: FnIOHIDEventCreateScale = load("IOHIDEventCreateScaleEvent"),
            let c2r: FnIOHIDEventCreateRotation = load("IOHIDEventCreateRotationEvent"),
            let c3: FnIOHIDEventCreateScroll = load("IOHIDEventCreateScrollEvent"),
            let c4: FnIOHIDEventCreateVelocity = load("IOHIDEventCreateVelocityEvent"),
            let ap: FnIOHIDEventAppend = load("IOHIDEventAppendEvent"),
            let s1: FnIOHIDEventSetPhase = load("IOHIDEventSetPhase"),
            let s2: FnIOHIDEventSetInt = load("IOHIDEventSetIntegerValue"),
            let s3: FnIOHIDEventSetDouble = load("IOHIDEventSetDoubleValue"),
            let s4: FnIOHIDEventSetFlags = load("IOHIDEventSetEventFlags"),
            let s4b: FnIOHIDEventSetSenderID = load("IOHIDEventSetSenderID"),
            let s5: FnIOHIDEventSetScrollMomentum = load("IOHIDEventSetScrollMomentum"),
            let d1: FnIOHIDEventCopyDesc = load("IOHIDEventCopyDescription"),
            let sl: FnSLEventSetIOHIDEvent = load("SLEventSetIOHIDEvent"),
            let cg: FnCGEventCopyIOHIDEvent = load("CGEventCopyIOHIDEvent"),
            let rel: FnCFRelease = load("CFRelease")
        else { return nil }

        createEvent = c1
        createScale = c2
        createRotation = c2r
        createScroll = c3
        createVelocity = c4
        appendEvent = ap
        setPhase = s1
        setInt = s2
        setDouble = s3
        setFlags = s4
        setSenderID = s4b
        setScrollMomentum = s5
        copyDescription = d1
        slSetIOHIDEvent = sl
        cgCopyIOHIDEvent = cg
        cfRelease = rel
    }

    func describe(_ ev: IOHIDEventRef) -> String {
        copyDescription(ev)?.takeRetainedValue() as String? ?? "<nil>"
    }

    func makeScaleHIDEvent(scaleDelta: Double, phase: UInt32, senderID: UInt64 = 0) -> IOHIDEventRef? {
        let ts = mach_absolute_time()
        guard let ev = createScale(kCFAllocatorDefault, ts, scaleDelta, 0, 0, 0) else { return nil }
        setPhase(ev, phase)
        if senderID != 0 { setSenderID(ev, senderID) }
        return ev
    }

    func makeRotationHIDEvent(degreesDelta: Double, phase: UInt32, senderID: UInt64 = 0) -> IOHIDEventRef? {
        let ts = mach_absolute_time()
        guard let ev = createRotation(kCFAllocatorDefault, ts, 0, 0, degreesDelta, 0) else { return nil }
        setPhase(ev, phase)
        if senderID != 0 { setSenderID(ev, senderID) }
        return ev
    }

    func makeDockSwipeHIDEvent(motion: Int, progressDelta: Double, phase: UInt32, mask: Int = 0, flavor: Int = 2, senderID: UInt64 = 0) -> IOHIDEventRef? {
        let ts = mach_absolute_time()
        guard let ev = createEvent(kCFAllocatorDefault, kIOHIDEventTypeDockSwipe, ts, 0) else { return nil }
        setInt(ev, kIOHIDEventFieldDockSwipeMask, mask)
        setInt(ev, kIOHIDEventFieldDockSwipeMotion, motion)
        setDouble(ev, kIOHIDEventFieldDockSwipeProgress, progressDelta)
        setInt(ev, kIOHIDEventFieldDockSwipeFlavor, flavor)
        setPhase(ev, phase)
        if senderID != 0 { setSenderID(ev, senderID) }
        return ev
    }
}

// MARK: - Synthetic Gesture Injectors

func postGestureMarker(phase: Int64) {
    guard let marker = CGEvent(source: nil) else { return }
    marker.setIntegerValueField(.init(rawValue: 55)!, value: 29) // NSEventTypeGesture = 29
    marker.setIntegerValueField(.init(rawValue: 110)!, value: 0) // subtype 0 (gesture lifecycle)
    marker.setIntegerValueField(.init(rawValue: 132)!, value: phase)
    marker.post(tap: .cghidEventTap)
}

func runInspect(bridge: PrivateEventBridge) {
    print("=== M1 IOHIDEvent Structural Inspection ===")
    if let scale = bridge.makeScaleHIDEvent(scaleDelta: 0.05, phase: kIOHIDEventPhaseChanged) {
        print("\n[Scale / Pinch IOHIDEvent]:\n\(bridge.describe(scale))")
        if let cg = CGEvent(source: nil) {
            bridge.slSetIOHIDEvent(cg, scale)
            if let roundTrip = bridge.cgCopyIOHIDEvent(cg) {
                print("[SLEventSetIOHIDEvent -> CGEventCopyIOHIDEvent roundtrip]: OK\n\(bridge.describe(roundTrip))")
                bridge.cfRelease(roundTrip)
            } else {
                print("[SLEventSetIOHIDEvent roundtrip]: FAILED (nil)")
            }
        }
        bridge.cfRelease(scale)
    }

    if let swipe = bridge.makeDockSwipeHIDEvent(motion: 1, progressDelta: 0.04, phase: kIOHIDEventPhaseChanged, mask: 4) {
        print("\n[DockSwipe IOHIDEvent]:\n\(bridge.describe(swipe))")
        if let cg = CGEvent(source: nil) {
            bridge.slSetIOHIDEvent(cg, swipe)
            if let roundTrip = bridge.cgCopyIOHIDEvent(cg) {
                print("[DockSwipe SLEventSetIOHIDEvent roundtrip]: OK\n\(bridge.describe(roundTrip))")
                bridge.cfRelease(roundTrip)
            } else {
                print("[DockSwipe roundtrip]: FAILED (nil)")
            }
        }
        bridge.cfRelease(swipe)
    }
}

func runCursorTest() {
    print("=== M1 Test: Smooth Cursor Arc (60 frames @ 60Hz) ===")
    let start = CGEvent(source: nil)?.location ?? CGPoint(x: 400, y: 400)
    for i in 0..<60 {
        let angle = Double(i) / 60.0 * .pi * 2.0
        let pt = CGPoint(x: start.x + cos(angle) * 60.0, y: start.y + sin(angle) * 60.0)
        if let ev = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left) {
            ev.post(tap: .cghidEventTap)
        }
        usleep(16_666)
    }
    print("Done.")
}

func runInertialScrollTest() {
    print("=== M1 Test: Pixel-Precise 2F Inertial Scroll ===")
    // Field 99 = kCGScrollWheelEventScrollPhase, Field 123 = kCGScrollWheelEventMomentumPhase, Field 88 = isContinuous
    func postScroll(dy: Int32, scrollPhase: Int64, momentumPhase: Int64) {
        guard let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: 0, wheel3: 0) else { return }
        ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: scrollPhase)
        ev.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentumPhase)
        ev.post(tap: .cghidEventTap)
    }

    // Active finger scroll phase: Began(1) -> Changed(2) -> Ended(4)
    postScroll(dy: 0, scrollPhase: 1, momentumPhase: 0)
    for _ in 0..<25 {
        postScroll(dy: -12, scrollPhase: 2, momentumPhase: 0)
        usleep(16_666)
    }
    postScroll(dy: 0, scrollPhase: 4, momentumPhase: 0)

    // Momentum phase: Begin(1) -> Continue(2) -> End(3)
    var vel: Double = -14.0
    postScroll(dy: Int32(vel), scrollPhase: 0, momentumPhase: 1)
    usleep(16_666)
    while abs(vel) > 0.6 {
        vel *= 0.90
        postScroll(dy: Int32(vel.rounded()), scrollPhase: 0, momentumPhase: 2)
        usleep(16_666)
    }
    postScroll(dy: 0, scrollPhase: 0, momentumPhase: 3)
    print("Done.")
}

func runPinchTest(bridge: PrivateEventBridge, cancelMidway: Bool, senderID: UInt64) {
    print("=== M1 Test: Continuous 1:1 Pinch-to-Zoom (cancel=\(cancelMidway), senderID=0x\(String(senderID, radix: 16))) ===")
    func postScale(_ delta: Double, phase: UInt32) {
        guard let hid = bridge.makeScaleHIDEvent(scaleDelta: delta, phase: phase, senderID: senderID),
              let cg = CGEvent(source: nil) else { return }
        cg.setIntegerValueField(.init(rawValue: 55)!, value: 29) // NSEventTypeGesture
        cg.setIntegerValueField(.init(rawValue: 110)!, value: 8) // kIOHIDEventTypeZoom = 8
        cg.setDoubleValueField(.init(rawValue: 113)!, value: delta)
        cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(phase))
        bridge.slSetIOHIDEvent(cg, hid)
        cg.post(tap: .cghidEventTap)
        bridge.cfRelease(hid)
    }

    postScale(0.0, phase: kIOHIDEventPhaseBegan)
    usleep(16_666)
    for _ in 0..<20 {
        postScale(0.025, phase: kIOHIDEventPhaseChanged)
        usleep(16_666)
    }
    if cancelMidway {
        print("Sending CANCELLED phase mid-pinch...")
        postScale(0.0, phase: kIOHIDEventPhaseCancelled)
    } else {
        postScale(0.0, phase: kIOHIDEventPhaseEnded)
    }
    print("Done.")
}

func runRotateTest(bridge: PrivateEventBridge, cancelMidway: Bool, senderID: UInt64) {
    print("=== M1 Test: Continuous 1:1 Rotate (cancel=\(cancelMidway)) ===")
    func postRot(_ deg: Double, phase: UInt32) {
        guard let hid = bridge.makeRotationHIDEvent(degreesDelta: deg, phase: phase, senderID: senderID),
              let cg = CGEvent(source: nil) else { return }
        cg.setIntegerValueField(.init(rawValue: 55)!, value: 29) // NSEventTypeGesture
        cg.setIntegerValueField(.init(rawValue: 110)!, value: 5) // kIOHIDEventTypeRotation = 5
        cg.setDoubleValueField(.init(rawValue: 113)!, value: deg)
        cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(phase))
        bridge.slSetIOHIDEvent(cg, hid)
        cg.post(tap: .cghidEventTap)
        bridge.cfRelease(hid)
    }
    postRot(0.0, phase: kIOHIDEventPhaseBegan)
    usleep(16_666)
    for _ in 0..<20 {
        postRot(2.0, phase: kIOHIDEventPhaseChanged)
        usleep(16_666)
    }
    postRot(0.0, phase: cancelMidway ? kIOHIDEventPhaseCancelled : kIOHIDEventPhaseEnded)
    print("Done.")
}

func runDockSwipeTest(bridge: PrivateEventBridge, motion: Int, deltaPerStep: Double, cancelMidway: Bool, useHIDAttach: Bool, senderID: UInt64) {
    let label = motion == 1 ? "Spaces (Horizontal)" : "Mission Control (Vertical)"
    print("=== M1 Test: Continuous 1:1 \(label) | cancel=\(cancelMidway) | useHIDAttach=\(useHIDAttach) | senderID=0x\(String(senderID, radix: 16)) ===")

    let mask = (motion == 1) ? 4 : 1 // 4 = Left (Spaces), 1 = Up (Mission Control)

    func postStep(_ delta: Double, phase: UInt32) {
        postGestureMarker(phase: Int64(phase))
        guard let cg = CGEvent(source: nil) else { return }
        cg.setIntegerValueField(.init(rawValue: 55)!, value: 30)  // Dock control event
        cg.setIntegerValueField(.init(rawValue: 110)!, value: 23) // kIOHIDEventTypeDockSwipe
        cg.setIntegerValueField(.init(rawValue: 123)!, value: Int64(motion))
        cg.setDoubleValueField(.init(rawValue: 124)!, value: delta)
        cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(phase))
        if useHIDAttach, let hid = bridge.makeDockSwipeHIDEvent(motion: motion, progressDelta: delta, phase: phase, mask: mask, senderID: senderID) {
            bridge.slSetIOHIDEvent(cg, hid)
            cg.post(tap: .cghidEventTap)
            bridge.cfRelease(hid)
        } else {
            cg.post(tap: .cghidEventTap)
        }
    }

    postStep(0.0, phase: kIOHIDEventPhaseBegan)
    usleep(16_666)
    let steps = cancelMidway ? 18 : 25
    for _ in 0..<steps {
        postStep(deltaPerStep, phase: kIOHIDEventPhaseChanged)
        usleep(16_666)
    }
    if cancelMidway {
        print("Holding mid-transition 350ms, then sending CANCELLED phase...")
        usleep(350_000)
        postStep(0.0, phase: kIOHIDEventPhaseCancelled)
    } else {
        postStep(0.0, phase: kIOHIDEventPhaseEnded)
    }
    print("Done.")
}

func runEventListener(seconds: Double) {
    print("=== M1 CGEventTap Listener (\(seconds)s) — capturing mouse, scroll, magnify, rotate, gesture, dock-swipe ===")
    fflush(stdout)

    let callback: CGEventTapCallBack = { _, type, cgEvent, _ in
        if type == .mouseMoved {
            // Sample only every ~20th mouse move to avoid flooding
            struct Counter { static var n = 0 }
            Counter.n += 1
            if Counter.n % 20 == 1 {
                let p = cgEvent.location
                print(String(format: "[TAP] mouseMoved (%.1f, %.1f) [#%d]", p.x, p.y, Counter.n))
                fflush(stdout)
            }
            return Unmanaged.passUnretained(cgEvent)
        }
        let rawType = type.rawValue
        let subtype = cgEvent.getIntegerValueField(.init(rawValue: 110)!)
        let phase = cgEvent.getIntegerValueField(.init(rawValue: 132)!)
        if type == .scrollWheel {
            let ns = NSEvent(cgEvent: cgEvent)
            print(String(format: "[TAP->NSEvent] scrollWheel precise=%d dx=%.2f dy=%.2f phase=%lu momentum=%lu",
                         ns?.hasPreciseScrollingDeltas == true ? 1 : 0,
                         ns?.scrollingDeltaX ?? 0, ns?.scrollingDeltaY ?? 0,
                         ns?.phase.rawValue ?? 0, ns?.momentumPhase.rawValue ?? 0))
            fflush(stdout)
        } else if rawType == 29 || rawType == 30 {
            let ns = NSEvent(cgEvent: cgEvent)
            let nsType = ns?.type.rawValue ?? 0
            let nsMag = (ns?.type == .magnify) ? (ns?.magnification ?? 0) : 0
            let nsRot = (ns?.type == .rotate) ? Double(ns?.rotation ?? 0) : 0
            let nsPhase = ns?.phase.rawValue ?? 0
            let motion = cgEvent.getIntegerValueField(.init(rawValue: 123)!)
            let prog = cgEvent.getDoubleValueField(.init(rawValue: 124)!)
            let hasHID = (PrivateEventBridge()?.cgCopyIOHIDEvent(cgEvent) != nil)
            print(String(format: "[TAP] cgType=%u sub=%lld phase=%lld motion=%lld prog=%.3f hasHID=%d | NSEvent type=%lu mag=%.4f rot=%.2f nsPhase=%lu",
                         rawType, subtype, phase, motion, prog, hasHID ? 1 : 0, nsType, nsMag, nsRot, nsPhase))
            fflush(stdout)
        }
        return Unmanaged.passUnretained(cgEvent)
    }

    guard let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap,
        place: .headInsertEventTap,
        options: .listenOnly,
        eventsOfInterest: ~CGEventMask(0),
        callback: callback,
        userInfo: nil
    ) else {
        print("ERROR: CGEvent.tapCreate returned nil (check Accessibility / Input Monitoring permission)")
        exit(3)
    }

    let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)

    DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
        print("=== Listener finished ===")
        fflush(stdout)
        exit(0)
    }
    CFRunLoopRun()
}

func runSelfVerify(bridge: PrivateEventBridge) {
    print("=== M1 Self-Verify: Posting to .cghidEventTap and observing at .cgSessionEventTap ===")
    var seenEvents: [String] = []
    let lock = NSLock()

    let callback: CGEventTapCallBack = { _, type, cgEvent, userInfo in
        if type == .mouseMoved { return Unmanaged.passUnretained(cgEvent) }
        let rawType = type.rawValue
        let subtype = cgEvent.getIntegerValueField(.init(rawValue: 110)!)
        let phase = cgEvent.getIntegerValueField(.init(rawValue: 132)!)
        let ns = NSEvent(cgEvent: cgEvent)
        var line = "cgType=\(rawType) sub=\(subtype) phase=\(phase)"
        if type == .scrollWheel {
            line += String(format: " SCROLL precise=%d dy=%.1f nsPhase=%lu nsMom=%lu",
                           ns?.hasPreciseScrollingDeltas == true ? 1 : 0,
                           ns?.scrollingDeltaY ?? 0,
                           ns?.phase.rawValue ?? 0,
                           ns?.momentumPhase.rawValue ?? 0)
        } else {
            let nsType = ns?.type.rawValue ?? 0
            let mag = (ns?.type == .magnify) ? (ns?.magnification ?? 0) : 0
            let rot = (ns?.type == .rotate) ? Double(ns?.rotation ?? 0) : 0
            let hasHID = (PrivateEventBridge()?.cgCopyIOHIDEvent(cgEvent) != nil)
            line += String(format: " nsType=%lu mag=%.4f rot=%.2f hasHID=%d", nsType, mag, rot, hasHID ? 1 : 0)
        }
        let box = Unmanaged<NSMutableArray>.fromOpaque(userInfo!).takeUnretainedValue()
        box.add(line)
        print("  [OBSERVED] \(line)")
        fflush(stdout)
        return Unmanaged.passUnretained(cgEvent)
    }

    let box = NSMutableArray()
    let userInfo = Unmanaged.passUnretained(box).toOpaque()
    guard let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap,
        place: .headInsertEventTap,
        options: .listenOnly,
        eventsOfInterest: ~CGEventMask(0),
        callback: callback,
        userInfo: userInfo
    ) else {
        print("ERROR: CGEvent.tapCreate returned nil!")
        exit(3)
    }

    let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)

    DispatchQueue.global().async {
        usleep(150_000)

        // 1. Scroll via .cghidEventTap
        print("[POST 1] ScrollWheel (.cghidEventTap)")
        if let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -10, wheel2: 0, wheel3: 0) {
            ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
            ev.post(tap: .cghidEventTap)
        }
        usleep(150_000)

        // 2. Pinch/Scale via .cghidEventTap (CGEvent fields + SLEventSetIOHIDEvent)
        print("[POST 2] Pinch/Scale with SLEventSetIOHIDEvent (.cghidEventTap)")
        if let hid = bridge.makeScaleHIDEvent(scaleDelta: 0.05, phase: kIOHIDEventPhaseChanged, senderID: 0x100000001),
           let cg = CGEvent(source: nil) {
            cg.setIntegerValueField(.init(rawValue: 55)!, value: 29)
            cg.setIntegerValueField(.init(rawValue: 110)!, value: 8)
            cg.setDoubleValueField(.init(rawValue: 113)!, value: 0.05)
            cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(kIOHIDEventPhaseChanged))
            bridge.slSetIOHIDEvent(cg, hid)
            cg.post(tap: .cghidEventTap)
            bridge.cfRelease(hid)
        }
        usleep(150_000)

        // 3. Pinch/Scale WITHOUT SLEventSetIOHIDEvent (legacy CGEvent fields only, .cghidEventTap)
        print("[POST 3] Pinch/Scale legacy fields only (.cghidEventTap)")
        if let cg = CGEvent(source: nil) {
            cg.setIntegerValueField(.init(rawValue: 55)!, value: 29)
            cg.setIntegerValueField(.init(rawValue: 110)!, value: 8)
            cg.setDoubleValueField(.init(rawValue: 113)!, value: 0.05)
            cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(kIOHIDEventPhaseChanged))
            cg.post(tap: .cghidEventTap)
        }
        usleep(150_000)

        // 4. DockSwipe via .cghidEventTap (with SLEventSetIOHIDEvent)
        print("[POST 4] DockSwipe with SLEventSetIOHIDEvent (.cghidEventTap)")
        if let hid = bridge.makeDockSwipeHIDEvent(motion: 2, progressDelta: 0.01, phase: kIOHIDEventPhaseCancelled, senderID: 0x100000001),
           let cg = CGEvent(source: nil) {
            cg.setIntegerValueField(.init(rawValue: 55)!, value: 30)
            cg.setIntegerValueField(.init(rawValue: 110)!, value: 23)
            cg.setIntegerValueField(.init(rawValue: 123)!, value: 2)
            cg.setDoubleValueField(.init(rawValue: 124)!, value: 0.01)
            cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(kIOHIDEventPhaseCancelled))
            bridge.slSetIOHIDEvent(cg, hid)
            cg.post(tap: .cghidEventTap)
            bridge.cfRelease(hid)
        }
        usleep(150_000)

        // 5. DockSwipe legacy fields only (.cghidEventTap)
        print("[POST 5] DockSwipe legacy fields only (.cghidEventTap)")
        if let cg = CGEvent(source: nil) {
            cg.setIntegerValueField(.init(rawValue: 55)!, value: 30)
            cg.setIntegerValueField(.init(rawValue: 110)!, value: 23)
            cg.setIntegerValueField(.init(rawValue: 123)!, value: 2)
            cg.setDoubleValueField(.init(rawValue: 124)!, value: 0.01)
            cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(kIOHIDEventPhaseCancelled))
            cg.post(tap: .cghidEventTap)
        }
        usleep(300_000)

        lock.lock()
        seenEvents = box.compactMap { $0 as? String }
        lock.unlock()
        print("=== Self-Verify Complete: observed \(seenEvents.count) non-mouse events ===")
        fflush(stdout)
        exit(0)
    }

    CFRunLoopRun()
}

// MARK: - Objective Programmatic Verifiers (Real AppKit Responder + Dock Window List)

final class GestureTestView: NSView {
    var scrollCount = 0
    var scrollPreciseCount = 0
    var scrollMomentumCount = 0
    var scrollPhases: [UInt] = []
    var magnifyCount = 0
    var magnifyTotal: CGFloat = 0
    var magnifyPhases: [UInt] = []
    var rotateCount = 0
    var rotateTotal: Float = 0
    var rotatePhases: [UInt] = []

    override var acceptsFirstResponder: Bool { true }

    override func scrollWheel(with event: NSEvent) {
        scrollCount += 1
        if event.hasPreciseScrollingDeltas { scrollPreciseCount += 1 }
        if event.momentumPhase != [] { scrollMomentumCount += 1 }
        if scrollPhases.last != event.phase.rawValue { scrollPhases.append(event.phase.rawValue) }
    }

    override func magnify(with event: NSEvent) {
        magnifyCount += 1
        magnifyTotal += event.magnification
        if magnifyPhases.last != event.phase.rawValue { magnifyPhases.append(event.phase.rawValue) }
    }

    override func rotate(with event: NSEvent) {
        rotateCount += 1
        rotateTotal += event.rotation
        if rotatePhases.last != event.phase.rawValue { rotatePhases.append(event.phase.rawValue) }
    }
}

func runVerifyAppKit(bridge: PrivateEventBridge, senderID: UInt64) {
    print("=== M1 Objective AppKit Responder Verification ===")
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)

    let screenFrame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
    let winRect = NSRect(x: screenFrame.midX - 180, y: screenFrame.midY - 140, width: 360, height: 280)
    let win = NSWindow(contentRect: winRect, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    win.title = "iTrackpad M1 Verifier"
    win.level = .floating
    let view = GestureTestView(frame: NSRect(origin: .zero, size: winRect.size))
    win.contentView = view
    win.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)

    // Compute CG display coordinates for the window center (origin top-left of primary display)
    let primaryHeight = NSScreen.screens.first?.frame.height ?? screenFrame.height
    let centerCG = CGPoint(x: winRect.midX, y: primaryHeight - winRect.midY)

    DispatchQueue.global().async {
        usleep(300_000)
        // Move cursor to center of our verifier window
        if let mv = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: centerCG, mouseButton: .left) {
            mv.post(tap: .cghidEventTap)
        }
        usleep(100_000)

        // 1. Scroll
        runInertialScrollTest()
        usleep(150_000)

        // 2. Pinch + Pinch-Cancel
        runPinchTest(bridge: bridge, cancelMidway: false, senderID: senderID)
        usleep(150_000)
        runPinchTest(bridge: bridge, cancelMidway: true, senderID: senderID)
        usleep(150_000)

        // 3. Rotate
        runRotateTest(bridge: bridge, cancelMidway: false, senderID: senderID)
        usleep(200_000)

        DispatchQueue.main.async {
            print("\n--- AppKit NSView Responder Summary ---")
            print("scrollWheel: count=\(view.scrollCount), precise=\(view.scrollPreciseCount), momentumEvents=\(view.scrollMomentumCount), phases=\(view.scrollPhases)")
            print(String(format: "magnify:     count=%d, totalMagnification=%.4f, phases=%@", view.magnifyCount, view.magnifyTotal, "\(view.magnifyPhases)"))
            print(String(format: "rotate:      count=%d, totalDegrees=%.2f, phases=%@", view.rotateCount, view.rotateTotal, "\(view.rotatePhases)"))
            win.close()
            exit(0)
        }
    }

    app.run()
}

func snapshotAllWindows() -> [String] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
        return []
    }
    return list.compactMap { info in
        let owner = info[kCGWindowOwnerName as String] as? String ?? "?"
        let layer = info[kCGWindowLayer as String] as? Int ?? 0
        let num = info[kCGWindowNumber as String] as? Int ?? 0
        let bounds = info[kCGWindowBounds as String] as? [String: Any]
        let x = bounds?["X"] as? Double ?? 0
        let y = bounds?["Y"] as? Double ?? 0
        let w = bounds?["Width"] as? Double ?? 0
        let h = bounds?["Height"] as? Double ?? 0
        return "\(owner)#\(num) L=\(layer) (\(Int(x)),\(Int(y)),\(Int(w))x\(Int(h)))"
    }
}

func runVerifyDock(bridge: PrivateEventBridge, senderID: UInt64) {
    print("=== M1 Objective Dock / Mission Control Verification Matrix (macOS 27.2.1) ===")
    let baseline = Set(snapshotAllWindows())
    print("[Baseline total on-screen windows: \(baseline.count)]")

    func probeDockVariant(label: String, tap: CGEventTapLocation, cgType: Int64, motion: Int, stepDelta: Double, cumulative: Bool, flavor: Int, useHIDAttach: Bool, endWithCancel: Bool) {
        let mask = (motion == 1) ? (stepDelta >= 0 ? 4 : 8) : (stepDelta >= 0 ? 1 : 2)

        func post(_ val: Double, phase: UInt32) {
            // Clean companion gesture marker (type 29, sub 0, NO DockSwipe HID attached!)
            if let m = CGEvent(source: nil) {
                m.setIntegerValueField(.init(rawValue: 55)!, value: 29)
                m.setIntegerValueField(.init(rawValue: 110)!, value: 0)
                m.setIntegerValueField(.init(rawValue: 132)!, value: Int64(phase))
                m.post(tap: tap)
            }
            guard let cg = CGEvent(source: nil) else { return }
            cg.setIntegerValueField(.init(rawValue: 55)!, value: cgType)
            cg.setIntegerValueField(.init(rawValue: 110)!, value: 23)
            cg.setIntegerValueField(.init(rawValue: 123)!, value: Int64(motion))
            cg.setDoubleValueField(.init(rawValue: 124)!, value: val)
            cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(phase))
            cg.setIntegerValueField(.init(rawValue: 134)!, value: Int64(flavor))
            if useHIDAttach, let hid = bridge.makeDockSwipeHIDEvent(motion: motion, progressDelta: val, phase: phase, mask: mask, flavor: flavor, senderID: senderID) {
                // Also populate PositionY / PositionX for completeness
                if motion == 2 {
                    bridge.setDouble(hid, kIOHIDEventFieldDockSwipePositionY, val)
                } else {
                    bridge.setDouble(hid, kIOHIDEventFieldDockSwipePositionX, val)
                }
                bridge.slSetIOHIDEvent(cg, hid)
                cg.post(tap: tap)
                bridge.cfRelease(hid)
            } else {
                cg.post(tap: tap)
            }
        }

        let before = Set(snapshotAllWindows())
        post(0.0, phase: kIOHIDEventPhaseBegan)
        usleep(16_666)
        var acc = 0.0
        for _ in 0..<24 {
            acc += stepDelta
            post(cumulative ? acc : stepDelta, phase: kIOHIDEventPhaseChanged)
            usleep(16_666)
        }
        usleep(250_000)
        let mid = Set(snapshotAllWindows())
        let diffMid = mid.symmetricDifference(before)

        // End or Cancel
        post(0.0, phase: endWithCancel ? kIOHIDEventPhaseCancelled : kIOHIDEventPhaseEnded)
        usleep(350_000)
        let after = Set(snapshotAllWindows())
        let diffAfter = after.symmetricDifference(before)

        let dockMid = mid.filter { $0.hasPrefix("Dock#") }
        let dockAfter = after.filter { $0.hasPrefix("Dock#") }
        print("[\(label)]")
        print("  mid:   dockWindows=\(dockMid.count), changedEntries=\(diffMid.count)")
        for w in diffMid.sorted().prefix(4) { print("    ~ \(w)") }
        print("  after: dockWindows=\(dockAfter.count), remainingDiff=\(diffAfter.count)")
    }

    // Clean companion marker tests across flavor 0/1/2, tap, delta/cumul
    probeDockVariant(label: "C1: sessionTap, type=30, +delta, flavor=0, HID", tap: .cgSessionEventTap, cgType: 30, motion: 2, stepDelta:  0.03, cumulative: false, flavor: 0, useHIDAttach: true, endWithCancel: true)
    probeDockVariant(label: "C2: hidTap,     type=30, +delta, flavor=0, HID", tap: .cghidEventTap,     cgType: 30, motion: 2, stepDelta:  0.03, cumulative: false, flavor: 0, useHIDAttach: true, endWithCancel: true)
    probeDockVariant(label: "C3: sessionTap, type=30, +delta, flavor=2, HID", tap: .cgSessionEventTap, cgType: 30, motion: 2, stepDelta:  0.03, cumulative: false, flavor: 2, useHIDAttach: true, endWithCancel: true)
    probeDockVariant(label: "C4: hidTap,     type=30, +delta, flavor=2, HID", tap: .cghidEventTap,     cgType: 30, motion: 2, stepDelta:  0.03, cumulative: false, flavor: 2, useHIDAttach: true, endWithCancel: true)
    probeDockVariant(label: "C5: sessionTap, type=30, +cumul, flavor=0, HID", tap: .cgSessionEventTap, cgType: 30, motion: 2, stepDelta:  0.03, cumulative: true,  flavor: 0, useHIDAttach: true, endWithCancel: true)
    probeDockVariant(label: "C6: hidTap,     type=30, -delta, flavor=2, HID", tap: .cghidEventTap,     cgType: 30, motion: 2, stepDelta: -0.03, cumulative: false, flavor: 2, useHIDAttach: true, endWithCancel: true)
    probeDockVariant(label: "C7: sessionTap, type=29, +delta, flavor=2, HID", tap: .cgSessionEventTap, cgType: 29, motion: 2, stepDelta:  0.03, cumulative: false, flavor: 2, useHIDAttach: true, endWithCancel: true)
    probeDockVariant(label: "C8: hidTap,     type=29, +delta, flavor=2, HID", tap: .cghidEventTap,     cgType: 29, motion: 2, stepDelta:  0.03, cumulative: false, flavor: 2, useHIDAttach: true, endWithCancel: true)
}

func runVerifyMCCommit(bridge: PrivateEventBridge, senderID: UInt64) {
    print("=== M1 Mission Control Commit Test (detects settled Dock windows, auto-exits via Esc if opened) ===")

    func sendEscape() {
        if let down = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true),
           let up = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false) {
            down.post(tap: .cghidEventTap)
            usleep(20_000)
            up.post(tap: .cghidEventTap)
        }
    }

    func testCommit(label: String, tap: CGEventTapLocation, cgType: Int64, stepDelta: Double, cumulative: Bool, flavor: Int, attachHIDBeforeFields: Bool, attachHIDAfterFields: Bool, mask: Int, useSenderID: UInt64) {
        let before = Set(snapshotAllWindows())
        func post(_ val: Double, phase: UInt32) {
            // Companion marker (type 29, sub 0)
            if let m = CGEvent(source: nil) {
                m.setIntegerValueField(.init(rawValue: 55)!, value: 29)
                m.setIntegerValueField(.init(rawValue: 110)!, value: 0)
                m.setIntegerValueField(.init(rawValue: 132)!, value: Int64(phase))
                m.post(tap: tap)
            }
            guard let cg = CGEvent(source: nil) else { return }
            var hid: IOHIDEventRef? = nil
            if attachHIDBeforeFields || attachHIDAfterFields {
                hid = bridge.makeDockSwipeHIDEvent(motion: 2, progressDelta: val, phase: phase, mask: mask, flavor: flavor, senderID: useSenderID)
                if let h = hid {
                    bridge.setDouble(h, kIOHIDEventFieldDockSwipePositionY, val)
                }
            }
            if attachHIDBeforeFields, let h = hid {
                bridge.slSetIOHIDEvent(cg, h)
            }
            cg.setIntegerValueField(.init(rawValue: 55)!, value: cgType)
            cg.setIntegerValueField(.init(rawValue: 110)!, value: 23)
            cg.setDoubleValueField(.init(rawValue: 119)!, value: val)
            cg.setIntegerValueField(.init(rawValue: 123)!, value: 2) // Vertical
            cg.setDoubleValueField(.init(rawValue: 124)!, value: val)
            cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(phase))
            cg.setIntegerValueField(.init(rawValue: 133)!, value: Int64(mask))
            cg.setIntegerValueField(.init(rawValue: 134)!, value: Int64(mask))
            cg.setIntegerValueField(.init(rawValue: 135)!, value: Int64(flavor))
            if attachHIDAfterFields, let h = hid {
                bridge.slSetIOHIDEvent(cg, h)
            }
            cg.post(tap: tap)
            if let h = hid { bridge.cfRelease(h) }
        }

        post(0.0, phase: kIOHIDEventPhaseBegan)
        usleep(16_666)
        var acc = 0.0
        for _ in 0..<25 {
            acc += stepDelta
            post(cumulative ? acc : stepDelta, phase: kIOHIDEventPhaseChanged)
            usleep(16_666)
        }
        post(0.0, phase: kIOHIDEventPhaseEnded)
        usleep(450_000)

        let after = Set(snapshotAllWindows())
        let added = after.subtracting(before)
        let dockAdded = added.filter { $0.hasPrefix("Dock#") }
        print("[\(label)] addedWindows=\(added.count), dockAdded=\(dockAdded.count)")
        for w in dockAdded.sorted().prefix(4) { print("  + \(w)") }

        if !dockAdded.isEmpty {
            print("  >>> MISSION CONTROL DETECTED! Pressing Escape to restore desktop...")
            sendEscape()
            usleep(500_000)
        }
    }

    testCommit(label: "T1: hidTap,     type=30, HID-after,  +delta, mask=1, flv=2, sid=0",          tap: .cghidEventTap,     cgType: 30, stepDelta:  0.04, cumulative: false, flavor: 2, attachHIDBeforeFields: false, attachHIDAfterFields: true,  mask: 1, useSenderID: 0)
    testCommit(label: "T2: hidTap,     type=30, HID-before, +delta, mask=1, flv=2, sid=0",          tap: .cghidEventTap,     cgType: 30, stepDelta:  0.04, cumulative: false, flavor: 2, attachHIDBeforeFields: true,  attachHIDAfterFields: false, mask: 1, useSenderID: 0)
    testCommit(label: "T3: sessionTap, type=30, HID-after,  +delta, mask=1, flv=2, sid=0",          tap: .cgSessionEventTap, cgType: 30, stepDelta:  0.04, cumulative: false, flavor: 2, attachHIDBeforeFields: false, attachHIDAfterFields: true,  mask: 1, useSenderID: 0)
    testCommit(label: "T4: hidTap,     type=30, HID-after,  +cumul, mask=1, flv=2, sid=0",          tap: .cghidEventTap,     cgType: 30, stepDelta:  0.04, cumulative: true,  flavor: 2, attachHIDBeforeFields: false, attachHIDAfterFields: true,  mask: 1, useSenderID: 0)
    testCommit(label: "T5: hidTap,     type=29, HID-after,  +delta, mask=1, flv=2, sid=0",          tap: .cghidEventTap,     cgType: 29, stepDelta:  0.04, cumulative: false, flavor: 2, attachHIDBeforeFields: false, attachHIDAfterFields: true,  mask: 1, useSenderID: 0)
    testCommit(label: "T6: hidTap,     type=30, HID-after,  +delta, mask=1, flv=3, sid=0x10005f999", tap: .cghidEventTap,     cgType: 30, stepDelta:  0.04, cumulative: false, flavor: 3, attachHIDBeforeFields: false, attachHIDAfterFields: true,  mask: 1, useSenderID: 0x10005f999)
}

func runVerifyRealDockSwipe(bridge: PrivateEventBridge, senderID: UInt64) {
    print("=== M1 Exact Real-Trackpad DockSwipe Test (derived from MacBook capture) ===")

    func sendEscape() {
        if let down = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true),
           let up = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false) {
            down.post(tap: .cghidEventTap)
            usleep(20_000)
            up.post(tap: .cghidEventTap)
        }
    }

    func postRealDockSwipe(tap: CGEventTapLocation, motion: Int, mask: Int, cumProgress: Double, dx: Double, dy: Double, phase: UInt32, velocity: Double?, attachHID: Bool, sid: UInt64) {
        guard let cg = CGEvent(source: nil) else { return }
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

        if attachHID, let hid = bridge.makeDockSwipeHIDEvent(motion: motion, progressDelta: cumProgress, phase: phase, mask: mask, flavor: 3, senderID: sid) {
            bridge.setDouble(hid, kIOHIDEventFieldDockSwipePositionX, dx)
            bridge.setDouble(hid, kIOHIDEventFieldDockSwipePositionY, dy)
            if let v = velocity, let velEv = bridge.createVelocity(kCFAllocatorDefault, mach_absolute_time(), v, v, 0, 0) {
                bridge.appendEvent(hid, velEv, 0)
                bridge.cfRelease(velEv)
            }
            bridge.slSetIOHIDEvent(cg, hid)
            cg.post(tap: tap)
            bridge.cfRelease(hid)
        } else {
            cg.post(tap: tap)
        }
    }

    func runMC(label: String, tap: CGEventTapLocation, attachHID: Bool, sid: UInt64, cancel: Bool) {
        let before = Set(snapshotAllWindows())
        // Began
        postRealDockSwipe(tap: tap, motion: 2, mask: 0, cumProgress: 0.01, dx: 0, dy: -0.01, phase: kIOHIDEventPhaseBegan, velocity: nil, attachHID: attachHID, sid: sid)
        usleep(12_000)
        // Smooth 30-step 1:1 upward swipe (0.01 -> 0.61)
        var prog = 0.01
        let steps = cancel ? 20 : 30
        for _ in 0..<steps {
            let step = 0.02
            prog += step
            postRealDockSwipe(tap: tap, motion: 2, mask: 0, cumProgress: prog, dx: 0, dy: -step, phase: kIOHIDEventPhaseChanged, velocity: nil, attachHID: attachHID, sid: sid)
            usleep(12_000)
        }
        if cancel {
            usleep(300_000)
            let mid = Set(snapshotAllWindows())
            let midDiff = mid.subtracting(before)
            postRealDockSwipe(tap: tap, motion: 2, mask: 0, cumProgress: prog, dx: 0, dy: 0, phase: kIOHIDEventPhaseCancelled, velocity: 0.0, attachHID: attachHID, sid: sid)
            usleep(450_000)
            let after = Set(snapshotAllWindows())
            let afterDiff = after.subtracting(before)
            print("[\(label)] midNew=\(midDiff.count) (dock=\(midDiff.filter{$0.hasPrefix("Dock#")}.count)) | afterCancelNew=\(afterDiff.count) (dock=\(afterDiff.filter{$0.hasPrefix("Dock#")}.count))")
        } else {
            // Ended with positive upward velocity (matching MacBook capture #4: Progress=0.54, Vel=+3.2)
            postRealDockSwipe(tap: tap, motion: 2, mask: 0, cumProgress: prog, dx: 0, dy: -0.04, phase: kIOHIDEventPhaseEnded, velocity: 3.5, attachHID: attachHID, sid: sid)
            usleep(600_000)
            let after = Set(snapshotAllWindows())
            let added = after.subtracting(before)
            let dockAdded = added.filter { $0.hasPrefix("Dock#") }
            print("[\(label)] committed: newWindows=\(added.count), dockAdded=\(dockAdded.count)")
            for w in added.sorted().prefix(8) { print("  + \(w)") }
            if !dockAdded.isEmpty || added.count > 2 {
                print("  >>> MISSION CONTROL TRIGGERED! Restoring desktop with Escape...")
                sendEscape()
                usleep(600_000)
            }
        }
    }

    runMC(label: "R1: Exact MacBook format, hidTap,     HID+Vel, sid=0,          COMMIT", tap: .cghidEventTap,     attachHID: true,  sid: 0,           cancel: false)
    runMC(label: "R2: Exact MacBook format, sessionTap, HID+Vel, sid=0,          COMMIT", tap: .cgSessionEventTap, attachHID: true,  sid: 0,           cancel: false)
    runMC(label: "R3: Exact MacBook format, hidTap,     HID+Vel, sid=0x10005f999 COMMIT", tap: .cghidEventTap,     attachHID: true,  sid: 0x10005f999, cancel: false)
    runMC(label: "R4: Exact MacBook format, hidTap,     NO-HID,  sid=0,          COMMIT", tap: .cghidEventTap,     attachHID: false, sid: 0,           cancel: false)
    runMC(label: "R5: Exact MacBook format, hidTap,     HID+Vel, sid=0,          CANCEL", tap: .cghidEventTap,     attachHID: true,  sid: 0,           cancel: true)
}

@main
struct M1EventInjectPoC {
    static func main() {
        let args = CommandLine.arguments
        let test = args.firstIndex(of: "--test").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? "inspect"
        let legacy = args.contains("--legacy")
        let promptAX = args.contains("--prompt-ax")
        let delay = args.firstIndex(of: "--delay").flatMap { args.indices.contains($0 + 1) ? Double(args[$0 + 1]) : nil } ?? 0.0
        let senderIDStr = args.firstIndex(of: "--sender-id").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        let senderID: UInt64 = senderIDStr.flatMap { UInt64($0.replacingOccurrences(of: "0x", with: ""), radix: 16) } ?? 0x100000001

        let trusted: Bool
        if promptAX {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            trusted = AXIsProcessTrustedWithOptions(opts)
        } else {
            trusted = AXIsProcessTrusted()
        }
        print("AXIsProcessTrusted() = \(trusted)")

        guard let bridge = PrivateEventBridge() else {
            print("Failed to resolve private IOHIDEvent / SkyLight symbols.")
            exit(1)
        }

        if test != "inspect" && !trusted {
            print("ERROR: Accessibility permission is NOT granted for this terminal/host app.")
            print("Run with `--prompt-ax` (or open System Settings -> Privacy & Security -> Accessibility and enable your terminal/T3 Code), then re-run.")
            exit(2)
        }

        if delay > 0 {
            print("Waiting \(delay)s before injecting (focus Safari/Preview/Desktop now)...")
            Thread.sleep(forTimeInterval: delay)
        }

        switch test {
        case "inspect":
            runInspect(bridge: bridge)
        case "self-verify":
            runSelfVerify(bridge: bridge)
        case "verify-appkit":
            runVerifyAppKit(bridge: bridge, senderID: senderID)
        case "verify-dock":
            runVerifyDock(bridge: bridge, senderID: senderID)
        case "verify-mc-commit":
            runVerifyMCCommit(bridge: bridge, senderID: senderID)
        case "verify-real-dock":
            runVerifyRealDockSwipe(bridge: bridge, senderID: senderID)
        case "cursor":
            runCursorTest()
        case "scroll":
            runInertialScrollTest()
        case "pinch":
            runPinchTest(bridge: bridge, cancelMidway: false, senderID: senderID)
        case "pinch-cancel":
            runPinchTest(bridge: bridge, cancelMidway: true, senderID: senderID)
        case "rotate":
            runRotateTest(bridge: bridge, cancelMidway: false, senderID: senderID)
        case "spaces":
            runDockSwipeTest(bridge: bridge, motion: 1, deltaPerStep: 0.03, cancelMidway: false, useHIDAttach: !legacy, senderID: senderID)
        case "spaces-cancel":
            runDockSwipeTest(bridge: bridge, motion: 1, deltaPerStep: 0.02, cancelMidway: true, useHIDAttach: !legacy, senderID: senderID)
        case "mission-control":
            runDockSwipeTest(bridge: bridge, motion: 2, deltaPerStep: 0.03, cancelMidway: false, useHIDAttach: !legacy, senderID: senderID)
        case "mission-control-cancel":
            runDockSwipeTest(bridge: bridge, motion: 2, deltaPerStep: 0.02, cancelMidway: true, useHIDAttach: !legacy, senderID: senderID)
        case "listen":
            runEventListener(seconds: 10.0)
        default:
            print("Usage: m1-event-inject --test <inspect|cursor|scroll|pinch|pinch-cancel|rotate|spaces|spaces-cancel|mission-control|mission-control-cancel|listen> [--legacy] [--delay 2] [--sender-id 0x100000001]")
            exit(1)
        }
    }
}
