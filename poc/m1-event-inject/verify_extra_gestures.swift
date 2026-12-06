import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import IOKit

// Empirical verification probe for the 6 remaining Trackpad Settings gestures on macOS 27.2.1:
// 1. Smart zoom (2F double-tap -> NSView.smartMagnify)
// 2. Look up & data detectors (3F tap -> NSView.quickLook / Ctrl+Cmd+D)
// 3. Swipe between pages (3F swipe -> NSView.swipe / IOHIDEventCreateNavigationSwipeEvent)
// 4. App Exposé (DockSwipe motion=2 downward)
// 5. Show Desktop (DockSwipe motion=3 pinch/spread)
// 6. Notification Center (DockSwipe edge / NotificationCenter window check)

typealias IOHIDEventRef = UnsafeMutableRawPointer

let kIOHIDEventTypeNavigationSwipe: UInt32 = 16
let kIOHIDEventTypeZoomToggle: UInt32      = 22
let kIOHIDEventTypeDockSwipe: UInt32       = 23
let kIOHIDEventTypeForce: UInt32           = 32

let kIOHIDEventPhaseBegan: UInt32     = 1 << 0
let kIOHIDEventPhaseChanged: UInt32   = 1 << 1
let kIOHIDEventPhaseEnded: UInt32     = 1 << 2
let kIOHIDEventPhaseCancelled: UInt32 = 1 << 3

func hidField(_ type: UInt32, _ index: UInt32) -> UInt32 { (type << 16) | index }

let kIOHIDEventFieldNavSwipeMask: UInt32        = hidField(kIOHIDEventTypeNavigationSwipe, 0)
let kIOHIDEventFieldNavSwipeMotion: UInt32      = hidField(kIOHIDEventTypeNavigationSwipe, 1)
let kIOHIDEventFieldNavSwipeProgress: UInt32    = hidField(kIOHIDEventTypeNavigationSwipe, 2)
let kIOHIDEventFieldNavSwipePositionX: UInt32   = hidField(kIOHIDEventTypeNavigationSwipe, 3)
let kIOHIDEventFieldNavSwipePositionY: UInt32   = hidField(kIOHIDEventTypeNavigationSwipe, 4)
let kIOHIDEventFieldNavSwipeFlavor: UInt32      = hidField(kIOHIDEventTypeNavigationSwipe, 5)

let kIOHIDEventFieldDockSwipeMask: UInt32       = hidField(kIOHIDEventTypeDockSwipe, 0)
let kIOHIDEventFieldDockSwipeMotion: UInt32     = hidField(kIOHIDEventTypeDockSwipe, 1)
let kIOHIDEventFieldDockSwipeProgress: UInt32   = hidField(kIOHIDEventTypeDockSwipe, 2)
let kIOHIDEventFieldDockSwipePositionX: UInt32  = hidField(kIOHIDEventTypeDockSwipe, 3)
let kIOHIDEventFieldDockSwipePositionY: UInt32  = hidField(kIOHIDEventTypeDockSwipe, 4)
let kIOHIDEventFieldDockSwipeFlavor: UInt32     = hidField(kIOHIDEventTypeDockSwipe, 5)

final class Bridge {
    typealias FnCreate = @convention(c) (CFAllocator?, UInt32, UInt64, UInt32) -> IOHIDEventRef?
    typealias FnCreateZoomToggle = @convention(c) (CFAllocator?, UInt64, UInt32) -> IOHIDEventRef?
    typealias FnCreateNavSwipe = @convention(c) (CFAllocator?, UInt64, UInt32, UInt32, Double, UInt32) -> IOHIDEventRef?
    typealias FnCreateVelocity = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> IOHIDEventRef?
    typealias FnAppend = @convention(c) (IOHIDEventRef, IOHIDEventRef, UInt32) -> Void
    typealias FnSetPhase = @convention(c) (IOHIDEventRef, UInt32) -> Void
    typealias FnSetInt = @convention(c) (IOHIDEventRef, UInt32, Int) -> Void
    typealias FnSetDouble = @convention(c) (IOHIDEventRef, UInt32, Double) -> Void
    typealias FnCopyDesc = @convention(c) (IOHIDEventRef) -> Unmanaged<CFString>?
    typealias FnSLEventSetIOHIDEvent = @convention(c) (CGEvent, IOHIDEventRef) -> Void
    typealias FnCFRelease = @convention(c) (UnsafeRawPointer) -> Void

    let create: FnCreate
    let createZoomToggle: FnCreateZoomToggle?
    let createNavSwipe: FnCreateNavSwipe?
    let createVelocity: FnCreateVelocity
    let append: FnAppend
    let setPhase: FnSetPhase
    let setInt: FnSetInt
    let setDouble: FnSetDouble
    let copyDesc: FnCopyDesc
    let slSet: FnSLEventSetIOHIDEvent
    let release: FnCFRelease

    init?() {
        let rtld = UnsafeMutableRawPointer(bitPattern: -2)
        func sym<T>(_ name: String) -> T? {
            guard let p = dlsym(rtld, name) else { return nil }
            return unsafeBitCast(p, to: T.self)
        }
        guard
            let c: FnCreate = sym("IOHIDEventCreate"),
            let v: FnCreateVelocity = sym("IOHIDEventCreateVelocityEvent"),
            let a: FnAppend = sym("IOHIDEventAppendEvent"),
            let sp: FnSetPhase = sym("IOHIDEventSetPhase"),
            let si: FnSetInt = sym("IOHIDEventSetIntegerValue"),
            let sd: FnSetDouble = sym("IOHIDEventSetDoubleValue"),
            let cd: FnCopyDesc = sym("IOHIDEventCopyDescription"),
            let sl: FnSLEventSetIOHIDEvent = sym("SLEventSetIOHIDEvent"),
            let rel: FnCFRelease = sym("CFRelease")
        else { return nil }
        create = c
        createZoomToggle = sym("IOHIDEventCreateZoomToggleEvent")
        createNavSwipe = sym("IOHIDEventCreateNavigationSwipeEvent")
        createVelocity = v
        append = a
        setPhase = sp
        setInt = si
        setDouble = sd
        copyDesc = cd
        slSet = sl
        release = rel

        print("[Symbols] ZoomToggle=\(createZoomToggle != nil), NavSwipe=\(createNavSwipe != nil)")
    }

    func describe(_ ev: IOHIDEventRef) -> String {
        copyDesc(ev)?.takeRetainedValue() as String? ?? "<nil>"
    }

    func postDockSwipe(motion: Int, mask: Int, cumProgress: Double, dx: Double, dy: Double, phase: UInt32, velocity: Double?, flavor: Int = 3, f136: Int64 = 1) {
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
        cg.setIntegerValueField(.init(rawValue: 136)!, value: f136)
        cg.setIntegerValueField(.init(rawValue: 138)!, value: Int64(flavor))
        cg.setIntegerValueField(.init(rawValue: 165)!, value: Int64(motion))

        if let hid = create(kCFAllocatorDefault, kIOHIDEventTypeDockSwipe, mach_absolute_time(), 0) {
            setInt(hid, kIOHIDEventFieldDockSwipeMask, mask)
            setInt(hid, kIOHIDEventFieldDockSwipeMotion, motion)
            setDouble(hid, kIOHIDEventFieldDockSwipeProgress, cumProgress)
            setDouble(hid, kIOHIDEventFieldDockSwipePositionX, dx)
            setDouble(hid, kIOHIDEventFieldDockSwipePositionY, dy)
            setInt(hid, kIOHIDEventFieldDockSwipeFlavor, flavor)
            setPhase(hid, phase)
            if let v = velocity, let velEv = createVelocity(kCFAllocatorDefault, mach_absolute_time(), v, v, 0, 0) {
                append(hid, velEv, 0)
                release(velEv)
            }
            slSet(cg, hid)
            cg.post(tap: .cghidEventTap)
            release(hid)
        }
    }
}

func sendEscape() {
    if let down = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true),
       let up = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false) {
        down.post(tap: .cghidEventTap)
        usleep(20_000)
        up.post(tap: .cghidEventTap)
    }
}

func snapshotWindows() -> [(owner: String, num: Int, layer: Int, rect: CGRect)] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
        return []
    }
    return list.compactMap { info in
        let owner = info[kCGWindowOwnerName as String] as? String ?? "?"
        let layer = info[kCGWindowLayer as String] as? Int ?? 0
        let num = info[kCGWindowNumber as String] as? Int ?? 0
        let b = info[kCGWindowBounds as String] as? [String: Any]
        let rect = CGRect(
            x: b?["X"] as? Double ?? 0,
            y: b?["Y"] as? Double ?? 0,
            width: b?["Width"] as? Double ?? 0,
            height: b?["Height"] as? Double ?? 0
        )
        return (owner, num, layer, rect)
    }
}

// MARK: - Part 1: AppKit Responder Verification (Smart Zoom, Quick Look, 3F Swipe)

final class ProbeView: NSView {
    var smartMagnifyCount = 0
    var quickLookCount = 0
    var swipeEvents: [(dx: CGFloat, dy: CGFloat)] = []
    var keyEvents: [(keyCode: UInt16, flags: UInt)] = []

    override var acceptsFirstResponder: Bool { true }

    override func smartMagnify(with event: NSEvent) {
        smartMagnifyCount += 1
        print("  [AppKit] smartMagnify! type=\(event.type.rawValue) loc=\(event.locationInWindow)")
    }

    override func quickLook(with event: NSEvent) {
        quickLookCount += 1
        print("  [AppKit] quickLook! type=\(event.type.rawValue) loc=\(event.locationInWindow)")
    }

    override func swipe(with event: NSEvent) {
        swipeEvents.append((event.deltaX, event.deltaY))
        print("  [AppKit] swipe! dx=\(event.deltaX) dy=\(event.deltaY)")
    }

    override func keyDown(with event: NSEvent) {
        keyEvents.append((event.keyCode, event.modifierFlags.rawValue))
    }
}

func runAppKitProbe(bridge: Bridge) {
    print("\n=== Part 1: AppKit Responder Probe (Smart Zoom, Quick Look, 3F Page Swipe) ===")
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)

    let win = NSWindow(
        contentRect: NSRect(x: 200, y: 200, width: 420, height: 320),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: false
    )
    let view = ProbeView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
    win.contentView = view
    win.makeKeyAndOrderFront(nil)
    win.makeFirstResponder(view)
    app.activate(ignoringOtherApps: true)

    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
        let frame = DispatchQueue.main.sync { win.frame }
        let mainH = NSScreen.screens.first?.frame.height ?? 1080
        let center = CGPoint(x: frame.midX, y: mainH - frame.midY)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: center, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(120_000)

        // 1. Smart Zoom variants
        print("[Test 1a] Smart Zoom: CGType=32 + IOHIDEventCreateZoomToggleEvent")
        if let cg = CGEvent(source: nil), let hid = bridge.createZoomToggle?(kCFAllocatorDefault, mach_absolute_time(), 0) {
            cg.setIntegerValueField(.init(rawValue: 55)!, value: 32) // NSEventTypeSmartMagnify
            bridge.slSet(cg, hid)
            cg.post(tap: .cghidEventTap)
            bridge.release(hid)
        }
        usleep(150_000)

        print("[Test 1b] Smart Zoom: CGType=29 + f110=22 + IOHIDEventCreateZoomToggleEvent")
        if let cg = CGEvent(source: nil), let hid = bridge.createZoomToggle?(kCFAllocatorDefault, mach_absolute_time(), 0) {
            cg.setIntegerValueField(.init(rawValue: 55)!, value: 29)
            cg.setIntegerValueField(.init(rawValue: 110)!, value: 22)
            bridge.slSet(cg, hid)
            cg.post(tap: .cghidEventTap)
            bridge.release(hid)
        }
        usleep(150_000)

        print("[Test 1c] Smart Zoom: CGType=32 alone (no HID)")
        if let cg = CGEvent(source: nil) {
            cg.setIntegerValueField(.init(rawValue: 55)!, value: 32)
            cg.post(tap: .cghidEventTap)
        }
        usleep(150_000)

        // 2. Quick Look / Look up variants
        print("[Test 2a] Quick Look: CGType=33 (NSEventTypeQuickLook)")
        if let cg = CGEvent(source: nil) {
            cg.setIntegerValueField(.init(rawValue: 55)!, value: 33)
            cg.post(tap: .cghidEventTap)
        }
        usleep(150_000)

        print("[Test 2b] Quick Look: CGType=29 + f110=33")
        if let cg = CGEvent(source: nil) {
            cg.setIntegerValueField(.init(rawValue: 55)!, value: 29)
            cg.setIntegerValueField(.init(rawValue: 110)!, value: 33)
            cg.post(tap: .cghidEventTap)
        }
        usleep(150_000)

        // 3. 3-Finger Navigation Swipe (Swipe between pages)
        print("[Test 3a] Page Swipe: CGType=31 + f110=16 + NavSwipe HID (left/right)")
        func postNavSwipe(mask: Int, dx: Double) {
            guard let cg = CGEvent(source: nil) else { return }
            cg.setIntegerValueField(.init(rawValue: 55)!, value: 31) // NSEventTypeSwipe
            cg.setIntegerValueField(.init(rawValue: 110)!, value: 16)
            cg.setIntegerValueField(.init(rawValue: 115)!, value: Int64(mask))
            cg.setDoubleValueField(.init(rawValue: 125)!, value: dx)
            if let hid = bridge.create(kCFAllocatorDefault, kIOHIDEventTypeNavigationSwipe, mach_absolute_time(), 0) {
                bridge.setInt(hid, kIOHIDEventFieldNavSwipeMask, mask)
                bridge.setInt(hid, kIOHIDEventFieldNavSwipeMotion, 1)
                bridge.setDouble(hid, kIOHIDEventFieldNavSwipeProgress, dx)
                bridge.setPhase(hid, kIOHIDEventPhaseEnded)
                bridge.slSet(cg, hid)
                cg.post(tap: .cghidEventTap)
                bridge.release(hid)
            }
        }
        postNavSwipe(mask: 4, dx: 1.0)
        usleep(150_000)

        print("[Test 3b] Page Swipe: CGType=29 + f110=16 + NavSwipe HID (Began/Changed/Ended)")
        func postNavGesture(phase: UInt32, mask: Int, prog: Double) {
            guard let cg = CGEvent(source: nil) else { return }
            cg.setIntegerValueField(.init(rawValue: 55)!, value: 29)
            cg.setIntegerValueField(.init(rawValue: 110)!, value: 16)
            cg.setIntegerValueField(.init(rawValue: 115)!, value: Int64(mask))
            cg.setIntegerValueField(.init(rawValue: 123)!, value: 1)
            cg.setDoubleValueField(.init(rawValue: 124)!, value: prog)
            cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(phase))
            if let hid = bridge.create(kCFAllocatorDefault, kIOHIDEventTypeNavigationSwipe, mach_absolute_time(), 0) {
                bridge.setInt(hid, kIOHIDEventFieldNavSwipeMask, mask)
                bridge.setInt(hid, kIOHIDEventFieldNavSwipeMotion, 1)
                bridge.setDouble(hid, kIOHIDEventFieldNavSwipeProgress, prog)
                bridge.setPhase(hid, phase)
                bridge.slSet(cg, hid)
                cg.post(tap: .cghidEventTap)
                bridge.release(hid)
            }
        }
        postNavGesture(phase: kIOHIDEventPhaseBegan, mask: 4, prog: 0.0)
        usleep(16_000)
        postNavGesture(phase: kIOHIDEventPhaseChanged, mask: 4, prog: 0.5)
        usleep(16_000)
        postNavGesture(phase: kIOHIDEventPhaseEnded, mask: 4, prog: 1.0)
        usleep(200_000)

        print("[Test 3c] Page Swipe: NSEventTypeSwipe (31) with deltaX=1.0 directly")
        if let cg = CGEvent(source: nil) {
            cg.setIntegerValueField(.init(rawValue: 55)!, value: 31)
            cg.setIntegerValueField(.init(rawValue: 115)!, value: 4)
            cg.setDoubleValueField(.init(rawValue: 119)!, value: 1.0)
            cg.post(tap: .cghidEventTap)
        }
        usleep(250_000)

        DispatchQueue.main.async {
            print("\n=== Part 1 Summary ===")
            print("smartMagnifyCount = \(view.smartMagnifyCount)")
            print("quickLookCount    = \(view.quickLookCount)")
            print("swipeEvents       = \(view.swipeEvents)")
            win.close()
            app.stop(nil)
            // Post dummy event to exit app.run() immediately
            let dummy = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!
            app.postEvent(dummy, atStart: true)
        }
    }

    app.run()
}

// MARK: - Part 2: Real Dock / WindowServer Verification (App Exposé, Show Desktop, Notification Center)

func runSystemGesturesProbe(bridge: Bridge) {
    print("\n=== Part 2: System Gestures Probe (App Exposé, Show Desktop, Notification Center) ===")

    func diffSummary(before: [(owner: String, num: Int, layer: Int, rect: CGRect)], after: [(owner: String, num: Int, layer: Int, rect: CGRect)]) -> (addedDock: Int, addedNC: Int, movedWindows: Int, detail: String) {
        let bIDs = Set(before.map { $0.num })
        let added = after.filter { !bIDs.contains($0.num) }
        let addedDock = added.filter { $0.owner == "Dock" }.count
        let addedNC = added.filter { $0.owner.contains("Notification") || $0.owner.contains("ControlCenter") }.count
        var moved = 0
        let bMap = Dictionary(uniqueKeysWithValues: before.map { ($0.num, $0.rect) })
        for w in after {
            if let old = bMap[w.num], w.layer == 0 {
                if abs(old.origin.x - w.rect.origin.x) > 40 || abs(old.origin.y - w.rect.origin.y) > 40 {
                    moved += 1
                }
            }
        }
        let sample = added.prefix(5).map { "\($0.owner)#\($0.num)(L\($0.layer))" }.joined(separator: ", ")
        return (addedDock, addedNC, moved, sample)
    }

    // 4. App Exposé: DockSwipe motion=2 downward (negative progress, positive dy, negative velocity)
    do {
        print("\n[Test 4] App Exposé (DockSwipe motion=2 downward: progress 0 -> -0.60, vel=-3.5)")
        let before = snapshotWindows()
        bridge.postDockSwipe(motion: 2, mask: 0, cumProgress: -0.01, dx: 0, dy: 0.01, phase: kIOHIDEventPhaseBegan, velocity: nil)
        usleep(12_000)
        var prog = -0.01
        for _ in 0..<28 {
            prog -= 0.02
            bridge.postDockSwipe(motion: 2, mask: 0, cumProgress: prog, dx: 0, dy: 0.02, phase: kIOHIDEventPhaseChanged, velocity: nil)
            usleep(12_000)
        }
        bridge.postDockSwipe(motion: 2, mask: 0, cumProgress: prog, dx: 0, dy: 0.04, phase: kIOHIDEventPhaseEnded, velocity: -3.5)
        usleep(600_000)
        let after = snapshotWindows()
        let d = diffSummary(before: before, after: after)
        print("  Result: addedDock=\(d.addedDock), movedWindows=\(d.movedWindows), added=[\(d.detail)]")
        if d.addedDock > 0 || d.movedWindows > 0 {
            print("  >>> APP EXPOSE TRIGGERED! Restoring with Escape...")
            sendEscape()
            usleep(600_000)
        }
    }

    // 5a. Show Desktop: DockSwipe motion=3 (pinch/spread positive progress)
    for (label, sign) in [("5a: motion=3, progress +0.01->+0.80, vel=+3.5", 1.0), ("5b: motion=3, progress -0.01->-0.80, vel=-3.5", -1.0)] {
        print("\n[Test \(label)]")
        let before = snapshotWindows()
        bridge.postDockSwipe(motion: 3, mask: 0, cumProgress: 0.01 * sign, dx: 0, dy: 0, phase: kIOHIDEventPhaseBegan, velocity: nil)
        usleep(12_000)
        var prog = 0.01 * sign
        for _ in 0..<30 {
            prog += 0.025 * sign
            bridge.postDockSwipe(motion: 3, mask: 0, cumProgress: prog, dx: 0, dy: 0, phase: kIOHIDEventPhaseChanged, velocity: nil)
            usleep(12_000)
        }
        bridge.postDockSwipe(motion: 3, mask: 0, cumProgress: prog, dx: 0, dy: 0, phase: kIOHIDEventPhaseEnded, velocity: 3.5 * sign)
        usleep(600_000)
        let after = snapshotWindows()
        let d = diffSummary(before: before, after: after)
        print("  Result: addedDock=\(d.addedDock), movedWindows=\(d.movedWindows), added=[\(d.detail)]")
        if d.addedDock > 0 || d.movedWindows > 0 {
            print("  >>> SHOW DESKTOP TRIGGERED! Restoring with reverse / Escape...")
            sendEscape()
            usleep(600_000)
        }
    }

    // 6. Notification Center: Check right-edge DockSwipe / FluidTouch / symbolic hotkey
    print("\n[Test 6a] Notification Center (DockSwipe motion=1, flavor=1/2/3, mask=8)")
    for flavor in [1, 2, 4] {
        let before = snapshotWindows()
        bridge.postDockSwipe(motion: 1, mask: 8, cumProgress: -0.01, dx: -0.01, dy: 0, phase: kIOHIDEventPhaseBegan, velocity: nil, flavor: flavor)
        usleep(12_000)
        var prog = -0.01
        for _ in 0..<25 {
            prog -= 0.025
            bridge.postDockSwipe(motion: 1, mask: 8, cumProgress: prog, dx: -0.025, dy: 0, phase: kIOHIDEventPhaseChanged, velocity: nil, flavor: flavor)
            usleep(12_000)
        }
        bridge.postDockSwipe(motion: 1, mask: 8, cumProgress: prog, dx: -0.04, dy: 0, phase: kIOHIDEventPhaseEnded, velocity: -3.5, flavor: flavor)
        usleep(500_000)
        let after = snapshotWindows()
        let d = diffSummary(before: before, after: after)
        print("  flavor=\(flavor): addedDock=\(d.addedDock), addedNC=\(d.addedNC), added=[\(d.detail)]")
        if d.addedNC > 0 {
            sendEscape()
            usleep(500_000)
        }
    }
}

@main
struct VerifyExtraGestures {
    static func main() {
        print("AXIsProcessTrusted() = \(AXIsProcessTrusted())")
        guard AXIsProcessTrusted() else {
            print("ERROR: Accessibility permission required.")
            exit(1)
        }
        guard let bridge = Bridge() else {
            print("ERROR: Failed to load private symbols.")
            exit(1)
        }
        runAppKitProbe(bridge: bridge)
        runSystemGesturesProbe(bridge: bridge)
        print("\nAll extra gesture probes finished.")
    }
}
