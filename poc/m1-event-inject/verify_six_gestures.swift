// Copyright (c) 2026 iTrackpad Contributors. Licensed under the MIT License.
//
// Clean-room empirical verification suite for the remaining 6 Apple Trackpad Settings gestures
// on macOS 27.2.1:
//   1. Smart zoom (2F double-tap -> NSView.smartMagnify(with:))
//   2. Look up & data detectors (3F tap -> Ctrl+Cmd+D -> NSView.quickLook(with:))
//   3. Swipe between pages (3F horizontal -> IOHIDEventCreateNavigationSwipeEvent -> NSView.swipe(with:))
//   4. App Exposé (CoreDockSendNotification("com.apple.expose.front.awake", nil) + Ctrl+Down fallback)
//   5. Show Desktop (Continuous 1:1 DockSwipe motion=3 + cancel + reverse pinch-in + fallbacks)
//   6. Notification Center (Fn+N discrete toggle + negative A/B checks)
//
// Compile & run:
//   TMPDIR=/tmp swiftc -parse-as-library -module-cache-path /tmp/swift-mod-cache \
//     poc/m1-event-inject/verify_six_gestures.swift -o /tmp/verify-six-gestures && \
//     /tmp/verify-six-gestures && rm -f /tmp/verify-six-gestures

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

typealias IOHIDEventRef = UnsafeMutableRawPointer

let kIOHIDEventTypeZoom: UInt32              = 8
let kIOHIDEventTypeNavigationSwipe: UInt32   = 16
let kIOHIDEventTypeZoomToggle: UInt32        = 22
let kIOHIDEventTypeDockSwipe: UInt32         = 23
let kIOHIDEventTypeFluidTouchGesture: UInt32 = 27
let kIOHIDEventTypeForce: UInt32             = 32

let kIOHIDEventPhaseBegan: UInt32     = 1 << 0
let kIOHIDEventPhaseChanged: UInt32   = 1 << 1
let kIOHIDEventPhaseEnded: UInt32     = 1 << 2
let kIOHIDEventPhaseCancelled: UInt32 = 1 << 3

func hidField(_ eventType: UInt32, _ index: UInt32) -> UInt32 {
    (eventType << 16) | index
}

/// Dynamically resolved private IOHIDEvent, SkyLight, and CoreDock entry points.
final class EventBridge {
    typealias FnCreate = @convention(c) (CFAllocator?, UInt32, UInt64, UInt32) -> IOHIDEventRef?
    typealias FnCreateScale = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> IOHIDEventRef?
    typealias FnCreateZoomToggle = @convention(c) (CFAllocator?, UInt64, UInt32) -> IOHIDEventRef?
    typealias FnCreateNavSwipe = @convention(c) (CFAllocator?, UInt64, UInt32, UInt32, Double, UInt32) -> IOHIDEventRef?
    typealias FnCreateFluidTouch = @convention(c) (CFAllocator?, UInt64, UInt32, UInt32, Double, UInt32) -> IOHIDEventRef?
    typealias FnCreateForce = @convention(c) (CFAllocator?, UInt64, UInt32, Double, UInt32, Double, UInt32) -> IOHIDEventRef?
    typealias FnCreateSymbolicHotKey = @convention(c) (CFAllocator?, UInt64, UInt32, UInt8, UInt32) -> IOHIDEventRef?
    typealias FnCreateVelocity = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> IOHIDEventRef?
    typealias FnAppend = @convention(c) (IOHIDEventRef, IOHIDEventRef, UInt32) -> Void
    typealias FnSetPhase = @convention(c) (IOHIDEventRef, UInt32) -> Void
    typealias FnSetInt = @convention(c) (IOHIDEventRef, UInt32, Int) -> Void
    typealias FnSetDouble = @convention(c) (IOHIDEventRef, UInt32, Double) -> Void
    typealias FnSLEventSetIOHIDEvent = @convention(c) (CGEvent, IOHIDEventRef) -> Void
    typealias FnCFRelease = @convention(c) (UnsafeRawPointer) -> Void
    typealias FnCoreDockSendNotification = @convention(c) (CFString, UnsafeMutableRawPointer?) -> Void
    typealias FnCGSIsSymbolicHotKeyEnabled = @convention(c) (Int32) -> Bool

    let create: FnCreate
    let createScale: FnCreateScale
    let createZoomToggle: FnCreateZoomToggle
    let createNavSwipe: FnCreateNavSwipe
    let createFluidTouch: FnCreateFluidTouch
    let createForce: FnCreateForce
    let createSymbolicHotKey: FnCreateSymbolicHotKey
    let createVelocity: FnCreateVelocity
    let append: FnAppend
    let setPhase: FnSetPhase
    let setInt: FnSetInt
    let setDouble: FnSetDouble
    let slSetIOHIDEvent: FnSLEventSetIOHIDEvent
    let release: FnCFRelease
    let coreDockSendNotification: FnCoreDockSendNotification
    let isSymbolicHotKeyEnabled: FnCGSIsSymbolicHotKeyEnabled

    init?() {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        func resolve<T>(_ name: String) -> T? {
            guard let ptr = dlsym(rtldDefault, name) else {
                print("[Bridge] Missing symbol: \(name)")
                return nil
            }
            return unsafeBitCast(ptr, to: T.self)
        }

        guard
            let c: FnCreate = resolve("IOHIDEventCreate"),
            let cs: FnCreateScale = resolve("IOHIDEventCreateScaleEvent"),
            let czt: FnCreateZoomToggle = resolve("IOHIDEventCreateZoomToggleEvent"),
            let cns: FnCreateNavSwipe = resolve("IOHIDEventCreateNavigationSwipeEvent"),
            let cft: FnCreateFluidTouch = resolve("IOHIDEventCreateFluidTouchGestureEvent"),
            let cf: FnCreateForce = resolve("IOHIDEventCreateForceEvent"),
            let cshk: FnCreateSymbolicHotKey = resolve("IOHIDEventCreateSymbolicHotKeyEvent"),
            let cv: FnCreateVelocity = resolve("IOHIDEventCreateVelocityEvent"),
            let ap: FnAppend = resolve("IOHIDEventAppendEvent"),
            let sp: FnSetPhase = resolve("IOHIDEventSetPhase"),
            let si: FnSetInt = resolve("IOHIDEventSetIntegerValue"),
            let sd: FnSetDouble = resolve("IOHIDEventSetDoubleValue"),
            let sl: FnSLEventSetIOHIDEvent = resolve("SLEventSetIOHIDEvent"),
            let rel: FnCFRelease = resolve("CFRelease"),
            let cdn: FnCoreDockSendNotification = resolve("CoreDockSendNotification"),
            let shkEn: FnCGSIsSymbolicHotKeyEnabled = resolve("CGSIsSymbolicHotKeyEnabled")
        else { return nil }

        create = c
        createScale = cs
        createZoomToggle = czt
        createNavSwipe = cns
        createFluidTouch = cft
        createForce = cf
        createSymbolicHotKey = cshk
        createVelocity = cv
        append = ap
        setPhase = sp
        setInt = si
        setDouble = sd
        slSetIOHIDEvent = sl
        release = rel
        coreDockSendNotification = cdn
        isSymbolicHotKeyEnabled = shkEn
    }

    func postGestureEvent(
        cgType: Int64 = 29,
        hidType: Int64,
        phase: UInt32? = nil,
        mask: Int64? = nil,
        scaleDelta: Double? = nil,
        motion: Int64? = nil,
        progress: Double? = nil,
        location: CGPoint? = nil,
        hidEvent: IOHIDEventRef?
    ) {
        defer {
            if let hid = hidEvent { release(hid) }
        }
        guard let cg = CGEvent(source: nil) else { return }
        if let loc = location { cg.location = loc }
        cg.setIntegerValueField(.init(rawValue: 55)!, value: cgType)
        if hidType != 0 {
            cg.setIntegerValueField(.init(rawValue: 110)!, value: hidType)
        }
        if let s = scaleDelta {
            cg.setDoubleValueField(.init(rawValue: 113)!, value: s)
        }
        if let m = mask {
            cg.setIntegerValueField(.init(rawValue: 115)!, value: m)
        }
        if let mot = motion {
            cg.setIntegerValueField(.init(rawValue: 123)!, value: mot)
        }
        if let p = progress {
            cg.setDoubleValueField(.init(rawValue: 124)!, value: p)
        }
        if let ph = phase {
            cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(ph))
        }
        if let hid = hidEvent {
            slSetIOHIDEvent(cg, hid)
        }
        cg.post(tap: .cghidEventTap)
    }

    func postDockSwipe(
        motion: Int,
        mask: Int,
        cumProgress: Double,
        dx: Double,
        dy: Double,
        phase: UInt32,
        velocity: Double?,
        flavor: Int = 3
    ) {
        guard let cg = CGEvent(source: nil) else { return }
        cg.setIntegerValueField(.init(rawValue: 55)!, value: 30)
        cg.setIntegerValueField(.init(rawValue: 110)!, value: Int64(kIOHIDEventTypeDockSwipe))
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
        cg.setIntegerValueField(.init(rawValue: 138)!, value: Int64(flavor))
        cg.setIntegerValueField(.init(rawValue: 165)!, value: Int64(motion))

        if let hid = create(kCFAllocatorDefault, kIOHIDEventTypeDockSwipe, mach_absolute_time(), 0) {
            setInt(hid, hidField(kIOHIDEventTypeDockSwipe, 0), mask)
            setInt(hid, hidField(kIOHIDEventTypeDockSwipe, 1), motion)
            setDouble(hid, hidField(kIOHIDEventTypeDockSwipe, 2), cumProgress)
            setDouble(hid, hidField(kIOHIDEventTypeDockSwipe, 3), dx)
            setDouble(hid, hidField(kIOHIDEventTypeDockSwipe, 4), dy)
            setInt(hid, hidField(kIOHIDEventTypeDockSwipe, 5), flavor)
            setPhase(hid, phase)
            if let v = velocity, let velEv = createVelocity(kCFAllocatorDefault, mach_absolute_time(), v, v, 0, 0) {
                append(hid, velEv, 0)
                release(velEv)
            }
            slSetIOHIDEvent(cg, hid)
            cg.post(tap: .cghidEventTap)
            release(hid)
        }
    }

    func rampDockSwipe(
        motion: Int,
        beganMask: Int = 0,
        start: Double,
        delta: Double,
        steps: Int,
        dyStep: Double = 0,
        endPhase: UInt32,
        endVelocity: Double?,
        midAction: (() -> Void)? = nil
    ) {
        postDockSwipe(
            motion: motion,
            mask: beganMask,
            cumProgress: start,
            dx: 0,
            dy: dyStep == 0 ? 0 : (dyStep > 0 ? 0.01 : -0.01),
            phase: kIOHIDEventPhaseBegan,
            velocity: nil
        )
        usleep(12_000)

        var progress = start
        for _ in 0..<steps {
            progress += delta
            postDockSwipe(
                motion: motion,
                mask: 0,
                cumProgress: progress,
                dx: 0,
                dy: dyStep,
                phase: kIOHIDEventPhaseChanged,
                velocity: nil
            )
            usleep(12_000)
        }
        midAction?()
        postDockSwipe(
            motion: motion,
            mask: 0,
            cumProgress: progress,
            dx: 0,
            dy: dyStep == 0 ? 0 : (dyStep > 0 ? 0.04 : -0.04),
            phase: endPhase,
            velocity: endVelocity
        )
    }
}

func postKey(_ virtualKey: CGKeyCode, flags: CGEventFlags = []) {
    if let down = CGEvent(keyboardEventSource: nil, virtualKey: virtualKey, keyDown: true),
       let up = CGEvent(keyboardEventSource: nil, virtualKey: virtualKey, keyDown: false) {
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        usleep(20_000)
        up.post(tap: .cghidEventTap)
    }
    if !flags.isEmpty, let fcUp = CGEvent(source: nil) {
        usleep(60_000)
        fcUp.type = .flagsChanged
        fcUp.flags = []
        fcUp.post(tap: .cghidEventTap)
    }
}

struct WindowSnapshotEntry {
    let owner: String
    let num: Int
    let layer: Int
    let name: String
    let rect: CGRect
}

func snapshotWindows() -> [WindowSnapshotEntry] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
        return []
    }
    return list.map { info in
        let owner = info[kCGWindowOwnerName as String] as? String ?? "?"
        let layer = info[kCGWindowLayer as String] as? Int ?? 0
        let num = info[kCGWindowNumber as String] as? Int ?? 0
        let name = info[kCGWindowName as String] as? String ?? ""
        let b = info[kCGWindowBounds as String] as? [String: Any]
        let rect = CGRect(
            x: b?["X"] as? Double ?? 0,
            y: b?["Y"] as? Double ?? 0,
            width: b?["Width"] as? Double ?? 0,
            height: b?["Height"] as? Double ?? 0
        )
        return WindowSnapshotEntry(owner: owner, num: num, layer: layer, name: name, rect: rect)
    }
}

func countMovedL0Windows(baseline: [WindowSnapshotEntry], current: [WindowSnapshotEntry], threshold: CGFloat = 40) -> Int {
    let baseMap = Dictionary(baseline.map { ($0.num, $0.rect) }, uniquingKeysWith: { first, _ in first })
    return current.filter { win in
        guard win.layer == 0, let old = baseMap[win.num] else { return false }
        return abs(old.origin.x - win.rect.origin.x) > threshold || abs(old.origin.y - win.rect.origin.y) > threshold
    }.count
}

func openNotificationCenterWindows() -> [WindowSnapshotEntry] {
    snapshotWindows().filter { $0.owner.contains("Notification") && $0.layer >= 0 }
}

final class GestureProbeView: NSView {
    struct SwipeRecord {
        let dx: CGFloat
        let dy: CGFloat
        let phase: UInt
    }

    var magnifyCount = 0
    var smartMagnifyEvents: [(type: UInt, phase: UInt)] = []
    var quickLookEvents: [UInt] = []
    var pressureChangeCount = 0
    var swipeEvents: [SwipeRecord] = []
    var keyDownCount = 0

    override var acceptsFirstResponder: Bool { true }

    override func magnify(with event: NSEvent) {
        magnifyCount += 1
    }

    override func smartMagnify(with event: NSEvent) {
        smartMagnifyEvents.append((event.type.rawValue, event.phase.rawValue))
    }

    override func quickLook(with event: NSEvent) {
        // Note: NSEvent.phase throws NSInternalInconsistencyException on .quickLook (type 33).
        quickLookEvents.append(event.type.rawValue)
    }

    override func pressureChange(with event: NSEvent) {
        pressureChangeCount += 1
    }

    override func swipe(with event: NSEvent) {
        swipeEvents.append(SwipeRecord(dx: event.deltaX, dy: event.deltaY, phase: event.phase.rawValue))
    }

    override func keyDown(with event: NSEvent) {
        keyDownCount += 1
    }
}

struct CheckResult {
    let label: String
    let passed: Bool
    let isPrimary: Bool
    let detail: String
}

final class CheckRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [CheckResult] = []

    func record(_ label: String, passed: Bool, isPrimary: Bool = true, detail: String) {
        lock.lock()
        items.append(CheckResult(label: label, passed: passed, isPrimary: isPrimary, detail: detail))
        lock.unlock()
        let status = isPrimary ? (passed ? "PASS" : "FAIL") : "INFO"
        print("[\(status)] \(label): \(detail)")
    }

    func snapshot() -> [CheckResult] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

@main
struct VerifySixGestures {
    static func main() {
        let asleep = CGDisplayIsAsleep(CGMainDisplayID())
        let lockedVal = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int
        let axTrusted = AXIsProcessTrusted()
        print("Environment check: asleep=\(asleep), locked=\(lockedVal.map(String.init) ?? "absent(unlocked)"), AXIsProcessTrusted=\(axTrusted)")

        guard asleep == 0, lockedVal != 1 else {
            print("ERROR: Console display is asleep or screen is locked.")
            exit(1)
        }
        guard axTrusted else {
            print("ERROR: Accessibility permission (AXIsProcessTrusted) is required.")
            exit(2)
        }
        guard let bridge = EventBridge() else {
            print("ERROR: Failed to resolve private IOHIDEvent / SkyLight / CoreDock symbols.")
            exit(3)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)

        let screenFrame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let win1 = NSWindow(
            contentRect: NSRect(x: screenFrame.midX - 210, y: screenFrame.midY - 160, width: 420, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win1.title = "iTrackpad Six-Gesture Verifier (Main)"
        win1.level = .floating
        let view = GestureProbeView(frame: NSRect(origin: .zero, size: win1.frame.size))
        win1.contentView = view
        win1.makeKeyAndOrderFront(nil)
        win1.makeFirstResponder(view)

        // Second visible window so App Exposé has multiple frontmost app windows.
        let win2 = NSWindow(
            contentRect: NSRect(x: screenFrame.midX - 90, y: screenFrame.midY - 90, width: 280, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win2.title = "iTrackpad Six-Gesture Verifier (Secondary)"
        win2.orderFront(nil)
        app.activate(ignoringOtherApps: true)

        let recorder = CheckRecorder()

        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
            let (frame, isActive, isKey) = DispatchQueue.main.sync {
                if !app.isActive || !win1.isKeyWindow {
                    app.activate(ignoringOtherApps: true)
                    win1.makeKeyAndOrderFront(nil)
                    win1.makeFirstResponder(view)
                }
                return (win1.frame, app.isActive, win1.isKeyWindow)
            }
            print("Probe focus: isActive=\(isActive), isKeyWindow=\(isKey)")
            let primaryH = NSScreen.screens.first?.frame.height ?? screenFrame.height
            let centerCG = CGPoint(x: frame.midX, y: primaryH - frame.midY)

            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: centerCG, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(120_000)

            // -----------------------------------------------------------------
            // PART 1: Floating AppKit Responder Verification
            // -----------------------------------------------------------------
            print("\n=== Part 1: Floating AppKit Responder Checks ===")

            // Control: Magnify (complete Began -> Changed -> Ended lifecycle so WindowServer stays clean)
            for (phase, delta): (UInt32, Double) in [
                (kIOHIDEventPhaseBegan, 0.0),
                (kIOHIDEventPhaseChanged, 0.05),
                (kIOHIDEventPhaseEnded, 0.0),
            ] {
                let scaleHID = bridge.createScale(kCFAllocatorDefault, mach_absolute_time(), delta, 0, 0, 0)
                if let sh = scaleHID { bridge.setPhase(sh, phase) }
                bridge.postGestureEvent(
                    cgType: 29,
                    hidType: Int64(kIOHIDEventTypeZoom),
                    phase: phase,
                    scaleDelta: delta,
                    location: centerCG,
                    hidEvent: scaleHID
                )
                usleep(16_000)
            }
            usleep(150_000)
            let magnifyAfter = DispatchQueue.main.sync { view.magnifyCount }
            recorder.record("Control: Magnify (f55=29, f110=8 + ScaleHID)", passed: magnifyAfter >= 3, isPrimary: true, detail: "magnifyCount=\(magnifyAfter)")

            // 1. Smart zoom
            let szBefore = DispatchQueue.main.sync { view.smartMagnifyEvents.count }
            let ztHID = bridge.createZoomToggle(kCFAllocatorDefault, mach_absolute_time(), 0)
            bridge.postGestureEvent(cgType: 29, hidType: Int64(kIOHIDEventTypeZoomToggle), phase: 0, location: centerCG, hidEvent: ztHID)
            usleep(150_000)
            let szPrimaryEvents = DispatchQueue.main.sync { Array(view.smartMagnifyEvents[szBefore...]) }
            let szPrimaryOK = szPrimaryEvents.count == 1 && szPrimaryEvents[0].type == 32 && szPrimaryEvents[0].phase == 0
            recorder.record("1. Smart zoom Primary (f55=29, f110=22, f132=0 + ZoomToggleHID)", passed: szPrimaryOK, detail: "callbacks=\(szPrimaryEvents)")

            let szNoHidBefore = DispatchQueue.main.sync { view.smartMagnifyEvents.count }
            bridge.postGestureEvent(cgType: 29, hidType: Int64(kIOHIDEventTypeZoomToggle), phase: 0, location: centerCG, hidEvent: nil)
            usleep(150_000)
            let szNoHidCount = DispatchQueue.main.sync { view.smartMagnifyEvents.count - szNoHidBefore }
            recorder.record("1a. Smart zoom A/B (f55=29, f110=22, NO-HID)", passed: true, isPrimary: false, detail: "callbacks=\(szNoHidCount)")

            let szRaw32Before = DispatchQueue.main.sync { view.smartMagnifyEvents.count }
            bridge.postGestureEvent(cgType: 32, hidType: 0, phase: 0, location: centerCG, hidEvent: nil)
            usleep(150_000)
            let szRaw32Count = DispatchQueue.main.sync { view.smartMagnifyEvents.count - szRaw32Before }
            recorder.record("1b. Smart zoom Negative (raw f55=32)", passed: true, isPrimary: false, detail: "callbacks=\(szRaw32Count) (expected 0)")

            // 2. Look up & data detectors
            let qlBefore = DispatchQueue.main.sync { (view.quickLookEvents.count, view.keyDownCount) }
            postKey(2, flags: [.maskControl, .maskCommand]) // Ctrl+Cmd+D
            usleep(220_000)
            let qlAfter = DispatchQueue.main.sync { (Array(view.quickLookEvents[qlBefore.0...]), view.keyDownCount - qlBefore.1) }
            let qlPrimaryOK = qlAfter.0.count == 1 && qlAfter.0[0] == 33 && qlAfter.1 == 0
            recorder.record("2. Look up Primary (Ctrl+Cmd+D -> NSView.quickLook)", passed: qlPrimaryOK, detail: "quickLook=\(qlAfter.0), keyDownLeak=\(qlAfter.1)")

            let qlNegBefore = DispatchQueue.main.sync { (view.quickLookEvents.count, view.pressureChangeCount) }
            for (stage, progress): (UInt32, Double) in [(1, 0.5), (2, 1.0), (0, 0.0)] {
                let fHID = bridge.createForce(kCFAllocatorDefault, mach_absolute_time(), 2, progress, stage, 1.0, 0)
                bridge.postGestureEvent(cgType: 29, hidType: Int64(kIOHIDEventTypeForce), phase: stage == 0 ? 4 : 2, location: centerCG, hidEvent: fHID)
                usleep(20_000)
            }
            bridge.postGestureEvent(cgType: 33, hidType: 0, phase: 0, location: centerCG, hidEvent: nil)
            usleep(150_000)
            let qlNegAfter = DispatchQueue.main.sync { (view.quickLookEvents.count - qlNegBefore.0, view.pressureChangeCount - qlNegBefore.1) }
            recorder.record("2a. Look up Negative (ForceEvent + raw f55=33)", passed: true, isPrimary: false, detail: "quickLookCallbacks=\(qlNegAfter.0), pressureCallbacks=\(qlNegAfter.1)")

            // 3. Swipe between pages (3F horizontal)
            let swLeftBefore = DispatchQueue.main.sync { view.swipeEvents.count }
            let navLeftHID = bridge.createNavSwipe(kCFAllocatorDefault, mach_absolute_time(), 4, 1, 1.0, 0)
            bridge.postGestureEvent(cgType: 29, hidType: Int64(kIOHIDEventTypeNavigationSwipe), phase: 0, mask: 4, motion: 1, progress: 1.0, location: centerCG, hidEvent: navLeftHID)
            usleep(150_000)
            let swLeftEvents = DispatchQueue.main.sync { Array(view.swipeEvents[swLeftBefore...]) }
            let swLeftOK = swLeftEvents.count == 1 && swLeftEvents[0].dx == 1.0 && swLeftEvents[0].dy == 0.0
            recorder.record("3a. Page swipe Left (mask=4, f132=0 + NavSwipeHID)", passed: swLeftOK, detail: "callbacks=\(swLeftEvents.map { "(dx:\($0.dx), dy:\($0.dy), ph:\($0.phase))" })")

            let swRightBefore = DispatchQueue.main.sync { view.swipeEvents.count }
            let navRightHID = bridge.createNavSwipe(kCFAllocatorDefault, mach_absolute_time(), 8, 1, 1.0, 0)
            bridge.postGestureEvent(cgType: 29, hidType: Int64(kIOHIDEventTypeNavigationSwipe), phase: 0, mask: 8, motion: 1, progress: 1.0, location: centerCG, hidEvent: navRightHID)
            usleep(150_000)
            let swRightEvents = DispatchQueue.main.sync { Array(view.swipeEvents[swRightBefore...]) }
            let swRightOK = swRightEvents.count == 1 && swRightEvents[0].dx == -1.0 && swRightEvents[0].dy == 0.0
            recorder.record("3b. Page swipe Right (mask=8, f132=0 + NavSwipeHID)", passed: swRightOK, detail: "callbacks=\(swRightEvents.map { "(dx:\($0.dx), dy:\($0.dy), ph:\($0.phase))" })")

            let swOrphanBefore = DispatchQueue.main.sync { view.swipeEvents.count }
            let navOrphanHID = bridge.createNavSwipe(kCFAllocatorDefault, mach_absolute_time(), 8, 1, 1.0, 0)
            if let oh = navOrphanHID { bridge.setPhase(oh, kIOHIDEventPhaseEnded) }
            bridge.postGestureEvent(cgType: 29, hidType: Int64(kIOHIDEventTypeNavigationSwipe), phase: kIOHIDEventPhaseEnded, mask: 8, motion: 1, progress: 1.0, location: centerCG, hidEvent: navOrphanHID)
            usleep(150_000)
            let swOrphanCount = DispatchQueue.main.sync { view.swipeEvents.count - swOrphanBefore }
            recorder.record("3c. Page swipe Pitfall (orphan phase=4 Ended)", passed: true, isPrimary: false, detail: "callbacks=\(swOrphanCount) (dropped by WindowServer)")

            let swTripleBefore = DispatchQueue.main.sync { view.swipeEvents.count }
            for (ph, prog) in [(kIOHIDEventPhaseBegan, 0.0), (kIOHIDEventPhaseChanged, 0.5), (kIOHIDEventPhaseEnded, 1.0)] {
                let h = bridge.createNavSwipe(kCFAllocatorDefault, mach_absolute_time(), 4, 1, prog, 0)
                if let hh = h { bridge.setPhase(hh, ph) }
                bridge.postGestureEvent(cgType: 29, hidType: Int64(kIOHIDEventTypeNavigationSwipe), phase: ph, mask: 4, motion: 1, progress: prog, location: centerCG, hidEvent: h)
                usleep(16_000)
            }
            usleep(150_000)
            let swTripleCount = DispatchQueue.main.sync { view.swipeEvents.count - swTripleBefore }
            recorder.record("3d. Page swipe Pitfall (3-phase Began/Changed/Ended)", passed: true, isPrimary: false, detail: "callbacks=\(swTripleCount) (multi-fires once per event)")

            // 6a. Notification Center Fn+N while ProbeView is key & focused
            let ncBaseline = openNotificationCenterWindows()
            let keyBeforeNC = DispatchQueue.main.sync { view.keyDownCount }
            postKey(45, flags: .maskSecondaryFn) // Fn+N open
            usleep(700_000)
            let ncAfterOpen = openNotificationCenterWindows()
            let keyLeakNC = DispatchQueue.main.sync { view.keyDownCount - keyBeforeNC }
            let ncOpenedOK = ncBaseline.isEmpty && !ncAfterOpen.isEmpty && keyLeakNC == 0
            postKey(45, flags: .maskSecondaryFn) // Fn+N close
            usleep(700_000)
            let ncAfterClose = openNotificationCenterWindows()
            let ncClosedOK = ncAfterClose.isEmpty
            if !ncClosedOK {
                postKey(53)
                usleep(400_000)
            }
            recorder.record(
                "6. Notification Center Primary (Fn+N: vk=45, .maskSecondaryFn)",
                passed: ncOpenedOK && ncClosedOK,
                detail: "before=\(ncBaseline.count), open=\(ncAfterOpen.map { "\($0.owner)#\($0.num)(L\($0.layer) \($0.name))" }), keyDownLeak=\(keyLeakNC), afterClose=\(ncAfterClose.count)"
            )

            // -----------------------------------------------------------------
            // PART 2: System Gestures (App Exposé, Show Desktop, NC Negative A/B)
            // -----------------------------------------------------------------
            print("\n=== Part 2: System Gesture Checks (App Exposé, Show Desktop, NC A/B) ===")
            let dockDefaults = UserDefaults(suiteName: "com.apple.dock")
            let appExposePref = dockDefaults?.object(forKey: "showAppExposeGestureEnabled")
            let showDesktopPref = dockDefaults?.object(forKey: "showDesktopGestureEnabled")
            print("Dock defaults: showAppExposeGestureEnabled=\(String(describing: appExposePref)), showDesktopGestureEnabled=\(String(describing: showDesktopPref))")

            // Restore probe app focus after Part 1 Notification Center toggle so our 2-window app is frontmost.
            DispatchQueue.main.sync {
                app.activate(ignoringOtherApps: true)
                win1.makeKeyAndOrderFront(nil)
            }
            usleep(200_000)

            // 4. App Exposé
            let aeBase = snapshotWindows()
            let aeBaseIDs = Set(aeBase.map { $0.num })
            bridge.rampDockSwipe(motion: 2, beganMask: 2, start: -0.01, delta: -0.02, steps: 28, dyStep: 0.02, endPhase: kIOHIDEventPhaseEnded, endVelocity: -3.5)
            usleep(500_000)
            let aeDockSwipeAfter = snapshotWindows()
            let aeDockSwipeAdded = aeDockSwipeAfter.filter { !aeBaseIDs.contains($0.num) && ($0.owner == "Dock" || ($0.owner == "WindowManager" && $0.layer >= 14)) }
            let aeDockSwipeMoved = countMovedL0Windows(baseline: aeBase, current: aeDockSwipeAfter)
            if !aeDockSwipeAdded.isEmpty || aeDockSwipeMoved > 0 {
                postKey(53)
                usleep(500_000)
            }
            recorder.record("4a. App Expose A/B (DockSwipe motion=2 downward, pref=\(String(describing: appExposePref)))", passed: true, isPrimary: false, detail: "added=\(aeDockSwipeAdded.count), movedL0=\(aeDockSwipeMoved)")

            let aeCoreBase = snapshotWindows()
            let aeCoreBaseIDs = Set(aeCoreBase.map { $0.num })
            bridge.coreDockSendNotification("com.apple.expose.front.awake" as CFString, nil)
            usleep(700_000)
            let aeCoreAfter = snapshotWindows()
            let aeCoreAdded = aeCoreAfter.filter { !aeCoreBaseIDs.contains($0.num) }
            let aeCoreOK = aeCoreAdded.contains { $0.owner == "Dock" || ($0.owner == "WindowManager" && $0.layer >= 14) }
            // Restore via second CoreDockSendNotification and measure before any Escape safeguard
            bridge.coreDockSendNotification("com.apple.expose.front.awake" as CFString, nil)
            usleep(900_000)
            let aeCoreRestored = snapshotWindows().filter {
                !aeCoreBaseIDs.contains($0.num) && ($0.owner == "Dock" || ($0.owner == "WindowManager" && $0.layer >= 14))
            }.isEmpty
            if !aeCoreRestored {
                postKey(53)
                usleep(500_000)
            }
            recorder.record(
                "4. App Expose Primary (CoreDockSendNotification com.apple.expose.front.awake)",
                passed: aeCoreOK && aeCoreRestored,
                detail: "added=\(aeCoreAdded.prefix(5).map { "\($0.owner)#\($0.num)(L\($0.layer))" }), restored=\(aeCoreRestored)"
            )

            let aeKeyBase = snapshotWindows()
            let aeKeyBaseIDs = Set(aeKeyBase.map { $0.num })
            postKey(125, flags: [.maskControl, .maskSecondaryFn]) // Ctrl+Down
            usleep(700_000)
            let aeKeyAfter = snapshotWindows()
            let aeKeyAdded = aeKeyAfter.filter { !aeKeyBaseIDs.contains($0.num) }
            let aeKeyOK = aeKeyAdded.contains { $0.owner == "Dock" || ($0.owner == "WindowManager" && $0.layer >= 14) }
            postKey(53)
            usleep(600_000)
            let aeKeyRestored = snapshotWindows().filter { !aeKeyBaseIDs.contains($0.num) && ($0.owner == "Dock" || ($0.owner == "WindowManager" && $0.layer >= 14)) }.isEmpty
            recorder.record(
                "4b. App Expose Fallback (Ctrl+Down: vk=125, [.maskControl, .maskSecondaryFn])",
                passed: aeKeyOK && aeKeyRestored,
                detail: "added=\(aeKeyAdded.prefix(5).map { "\($0.owner)#\($0.num)(L\($0.layer))" }), restored=\(aeKeyRestored)"
            )

            // 5. Show Desktop (Continuous 1:1 DockSwipe motion=3: cancel + commit + reverse pinch-in + fallbacks)
            let sdBase = snapshotWindows()
            var sdMidMoved = 0
            bridge.rampDockSwipe(
                motion: 3,
                start: 0.01,
                delta: 0.025,
                steps: 20,
                endPhase: kIOHIDEventPhaseCancelled,
                endVelocity: 0.0
            ) {
                usleep(200_000)
                sdMidMoved = countMovedL0Windows(baseline: sdBase, current: snapshotWindows(), threshold: 20)
            }
            usleep(500_000)
            let sdAfterCancelMoved = countMovedL0Windows(baseline: sdBase, current: snapshotWindows(), threshold: 20)
            let sdCancelOK = sdMidMoved > 0 && sdAfterCancelMoved == 0
            recorder.record("5a. Show Desktop 1:1 Cancel (DockSwipe motion=3 -> Cancelled)", passed: sdCancelOK, detail: "midMovedL0=\(sdMidMoved), afterCancelMovedL0=\(sdAfterCancelMoved)")

            bridge.rampDockSwipe(motion: 3, start: 0.01, delta: 0.025, steps: 30, endPhase: kIOHIDEventPhaseEnded, endVelocity: 3.5)
            usleep(650_000)
            let sdCommitMoved = countMovedL0Windows(baseline: sdBase, current: snapshotWindows())
            bridge.rampDockSwipe(motion: 3, start: -0.01, delta: -0.025, steps: 30, endPhase: kIOHIDEventPhaseEnded, endVelocity: -3.5)
            usleep(650_000)
            let sdRevMoved = countMovedL0Windows(baseline: sdBase, current: snapshotWindows())
            if sdRevMoved > 0 {
                postKey(53)
                usleep(500_000)
            }
            recorder.record("5. Show Desktop Primary (DockSwipe motion=3 Commit + Reverse Pinch-In)", passed: sdCommitMoved > 0 && sdRevMoved == 0, detail: "committedMovedL0=\(sdCommitMoved), afterReverseMovedL0=\(sdRevMoved)")

            bridge.coreDockSendNotification("com.apple.showdesktop.awake" as CFString, nil)
            usleep(650_000)
            let sdCoreMoved = countMovedL0Windows(baseline: sdBase, current: snapshotWindows())
            bridge.coreDockSendNotification("com.apple.showdesktop.awake" as CFString, nil)
            usleep(650_000)
            let sdCoreRestored = countMovedL0Windows(baseline: sdBase, current: snapshotWindows()) == 0
            recorder.record("5b. Show Desktop Fallback 1 (CoreDockSendNotification com.apple.showdesktop.awake)", passed: sdCoreMoved > 0 && sdCoreRestored, detail: "movedL0=\(sdCoreMoved), restored=\(sdCoreRestored)")

            postKey(103, flags: .maskSecondaryFn) // Fn+F11
            usleep(650_000)
            let sdFn11Moved = countMovedL0Windows(baseline: sdBase, current: snapshotWindows())
            postKey(103, flags: .maskSecondaryFn)
            usleep(650_000)
            let sdFn11Restored = countMovedL0Windows(baseline: sdBase, current: snapshotWindows()) == 0
            recorder.record("5c. Show Desktop Fallback 2 (Fn+F11: vk=103, .maskSecondaryFn)", passed: sdFn11Moved > 0 && sdFn11Restored, detail: "movedL0=\(sdFn11Moved), restored=\(sdFn11Restored)")

            postKey(103, flags: []) // Bare F11 negative control
            usleep(450_000)
            let sdBareF11Moved = countMovedL0Windows(baseline: sdBase, current: snapshotWindows())
            if sdBareF11Moved > 0 { postKey(103, flags: []); usleep(450_000) }
            recorder.record("5d. Show Desktop Pitfall (bare F11 without .maskSecondaryFn)", passed: true, isPrimary: false, detail: "movedL0=\(sdBareF11Moved) (expected 0)")

            // 6b. Notification Center Negative A/B Checks
            bridge.rampDockSwipe(motion: 1, beganMask: 8, start: -0.01, delta: -0.025, steps: 24, endPhase: kIOHIDEventPhaseEnded, endVelocity: -3.5)
            usleep(350_000)
            let ncDockSwipe = openNotificationCenterWindows().count
            if ncDockSwipe > 0 { postKey(53); usleep(400_000) }

            for (ph, pr) in [(kIOHIDEventPhaseBegan, 0.0), (kIOHIDEventPhaseChanged, 0.5), (kIOHIDEventPhaseEnded, 1.0)] {
                let fh = bridge.createFluidTouch(kCFAllocatorDefault, mach_absolute_time(), 1, 1, pr, 0)
                if let f = fh { bridge.setPhase(f, ph) }
                bridge.postGestureEvent(cgType: 30, hidType: Int64(kIOHIDEventTypeFluidTouchGesture), phase: ph, motion: 1, progress: pr, hidEvent: fh)
                usleep(12_000)
            }
            usleep(350_000)
            let ncFluidTouch = openNotificationCenterWindows().count
            if ncFluidTouch > 0 { postKey(53); usleep(400_000) }

            bridge.coreDockSendNotification("com.apple.notificationcenterui.show" as CFString, nil)
            bridge.coreDockSendNotification("com.apple.dock.notificationcenter" as CFString, nil)
            usleep(400_000)
            let ncCoreDock = openNotificationCenterWindows().count

            let shk163Enabled = bridge.isSymbolicHotKeyEnabled(163)
            let shk163HID = bridge.createSymbolicHotKey(kCFAllocatorDefault, mach_absolute_time(), 163, 1, 0)
            bridge.postGestureEvent(cgType: 14, hidType: 26, hidEvent: shk163HID)
            usleep(400_000)
            let ncSHK163 = openNotificationCenterWindows().count
            if ncSHK163 > 0 { postKey(53); usleep(400_000) }

            recorder.record(
                "6a. Notification Center Negative A/B (DockSwipe / FluidTouch / CoreDock / SHK163)",
                passed: true,
                isPrimary: false,
                detail: "DockSwipe=\(ncDockSwipe), FluidTouch=\(ncFluidTouch), CoreDock=\(ncCoreDock), SHK163(enabled=\(shk163Enabled))=\(ncSHK163)"
            )

            DispatchQueue.main.async {
                win2.close()
                win1.close()

                let results = recorder.snapshot()
                print("\n=== Summary ===")
                let primaryFailures = results.filter { $0.isPrimary && !$0.passed }
                print("Primary checks: \(results.filter(\.isPrimary).count - primaryFailures.count)/\(results.filter(\.isPrimary).count) PASSED")
                app.stop(nil)
                let dummy = NSEvent.otherEvent(
                    with: .applicationDefined,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    subtype: 0,
                    data1: 0,
                    data2: 0
                )!
                app.postEvent(dummy, atStart: true)
                if !primaryFailures.isEmpty {
                    exit(4)
                }
            }
        }

        app.run()
    }
}
