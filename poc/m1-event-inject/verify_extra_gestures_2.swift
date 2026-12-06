import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import IOKit

typealias IOHIDEventRef = UnsafeMutableRawPointer

let kIOHIDEventTypeZoom: UInt32            = 8
let kIOHIDEventTypeNavigationSwipe: UInt32 = 16
let kIOHIDEventTypeZoomToggle: UInt32      = 22
let kIOHIDEventTypeDockSwipe: UInt32       = 23
let kIOHIDEventTypeFluidTouch: UInt32      = 27
let kIOHIDEventTypeGesture: UInt32         = 29

let kIOHIDEventPhaseBegan: UInt32     = 1 << 0
let kIOHIDEventPhaseChanged: UInt32   = 1 << 1
let kIOHIDEventPhaseEnded: UInt32     = 1 << 2
let kIOHIDEventPhaseCancelled: UInt32 = 1 << 3

func hidField(_ type: UInt32, _ index: UInt32) -> UInt32 { (type << 16) | index }

final class Bridge {
    typealias FnCreate = @convention(c) (CFAllocator?, UInt32, UInt64, UInt32) -> IOHIDEventRef?
    typealias FnCreateScale = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> IOHIDEventRef?
    typealias FnCreateZoomToggle = @convention(c) (CFAllocator?, UInt64, UInt32) -> IOHIDEventRef?
    typealias FnCreateNavSwipe = @convention(c) (CFAllocator?, UInt64, UInt32, UInt32, Double, UInt32) -> IOHIDEventRef?
    typealias FnCreateVelocity = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> IOHIDEventRef?
    typealias FnAppend = @convention(c) (IOHIDEventRef, IOHIDEventRef, UInt32) -> Void
    typealias FnSetPhase = @convention(c) (IOHIDEventRef, UInt32) -> Void
    typealias FnSetInt = @convention(c) (IOHIDEventRef, UInt32, Int) -> Void
    typealias FnSetDouble = @convention(c) (IOHIDEventRef, UInt32, Double) -> Void
    typealias FnSLEventSetIOHIDEvent = @convention(c) (CGEvent, IOHIDEventRef) -> Void
    typealias FnCFRelease = @convention(c) (UnsafeRawPointer) -> Void
    typealias FnCoreDockSendNotification = @convention(c) (CFString, UnsafeMutableRawPointer?) -> Void

    let create: FnCreate
    let createScale: FnCreateScale
    let createZoomToggle: FnCreateZoomToggle?
    let createNavSwipe: FnCreateNavSwipe?
    let createVelocity: FnCreateVelocity
    let append: FnAppend
    let setPhase: FnSetPhase
    let setInt: FnSetInt
    let setDouble: FnSetDouble
    let slSet: FnSLEventSetIOHIDEvent
    let release: FnCFRelease
    let coreDockNotify: FnCoreDockSendNotification?

    init?() {
        let rtld = UnsafeMutableRawPointer(bitPattern: -2)
        func sym<T>(_ name: String) -> T? {
            guard let p = dlsym(rtld, name) else { return nil }
            return unsafeBitCast(p, to: T.self)
        }
        guard
            let c: FnCreate = sym("IOHIDEventCreate"),
            let cs: FnCreateScale = sym("IOHIDEventCreateScaleEvent"),
            let v: FnCreateVelocity = sym("IOHIDEventCreateVelocityEvent"),
            let a: FnAppend = sym("IOHIDEventAppendEvent"),
            let sp: FnSetPhase = sym("IOHIDEventSetPhase"),
            let si: FnSetInt = sym("IOHIDEventSetIntegerValue"),
            let sd: FnSetDouble = sym("IOHIDEventSetDoubleValue"),
            let sl: FnSLEventSetIOHIDEvent = sym("SLEventSetIOHIDEvent"),
            let rel: FnCFRelease = sym("CFRelease")
        else { return nil }
        create = c
        createScale = cs
        createZoomToggle = sym("IOHIDEventCreateZoomToggleEvent")
        createNavSwipe = sym("IOHIDEventCreateNavigationSwipeEvent")
        createVelocity = v
        append = a
        setPhase = sp
        setInt = si
        setDouble = sd
        slSet = sl
        release = rel
        coreDockNotify = sym("CoreDockSendNotification")
        print("[Symbols] CoreDockSendNotification=\(coreDockNotify != nil)")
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

final class ProbeView: NSView {
    var magnifyCount = 0
    var smartMagnifyCount = 0
    var quickLookCount = 0
    var swipeCount = 0
    override var acceptsFirstResponder: Bool { true }
    override func magnify(with event: NSEvent) { magnifyCount += 1 }
    override func smartMagnify(with event: NSEvent) {
        smartMagnifyCount += 1
        print("  >>> [NSView] smartMagnify! type=\(event.type.rawValue)")
    }
    override func quickLook(with event: NSEvent) {
        quickLookCount += 1
        print("  >>> [NSView] quickLook! type=\(event.type.rawValue)")
    }
    override func swipe(with event: NSEvent) {
        swipeCount += 1
        print("  >>> [NSView] swipe! dx=\(event.deltaX) dy=\(event.deltaY)")
    }
}

@main
struct VerifyExtra2 {
    static func main() {
        guard let bridge = Bridge() else { exit(1) }

        // PART 1: AppKit with local event monitor + known-good control (Magnify)
        print("\n=== Part 1: AppKit Local Event Monitor + Gesture Discovery ===")
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let screenFrame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let winRect = NSRect(x: screenFrame.midX - 210, y: screenFrame.midY - 160, width: 420, height: 320)
        let win = NSWindow(
            contentRect: winRect,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "iTrackpad Extra Gesture Verifier"
        win.level = .floating
        let view = ProbeView(frame: NSRect(origin: .zero, size: winRect.size))
        win.contentView = view
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(view)
        app.activate(ignoringOtherApps: true)

        var seenTypes: [UInt] = []
        let mon = NSEvent.addLocalMonitorForEvents(matching: .any) { ev in
            if ev.type != .mouseMoved && ev.type != .appKitDefined && ev.type != .systemDefined {
                seenTypes.append(ev.type.rawValue)
                print("  [LocalMonitor] NSEvent type=\(ev.type.rawValue) sub=\(ev.subtype.rawValue) phase=\(ev.phase.rawValue) dx=\(ev.deltaX) dy=\(ev.deltaY)")
            }
            return ev
        }

        DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) {
            let frame = DispatchQueue.main.sync { win.frame }
            let mainH = NSScreen.screens.first?.frame.height ?? 1080
            let center = CGPoint(x: frame.midX, y: mainH - frame.midY)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: center, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(120_000)

            // Control: known-good Magnify (CGType=29, f110=8)
            print("[Control] Posting known-good Magnify (CGType=29, f110=8)...")
            if let cg = CGEvent(source: nil),
               let hid = bridge.createScale(kCFAllocatorDefault, mach_absolute_time(), 0.05, 0, 0, 0) {
                bridge.setPhase(hid, kIOHIDEventPhaseBegan)
                cg.setIntegerValueField(.init(rawValue: 55)!, value: 29)
                cg.setIntegerValueField(.init(rawValue: 110)!, value: 8)
                cg.setDoubleValueField(.init(rawValue: 113)!, value: 0.05)
                cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(kIOHIDEventPhaseBegan))
                bridge.slSet(cg, hid)
                cg.post(tap: .cghidEventTap)
                bridge.release(hid)
            }
            usleep(120_000)

            // Smart zoom sweep: CGType=29 with f110=22 (with phase=0,1,4) and CGType=29 with f110=17
            for (label, cgType, f110, phase) in [
                ("SZ1: type=29, f110=22, phase=0, ZoomToggleHID", 29, 22, UInt32(0)),
                ("SZ2: type=29, f110=22, phase=4, ZoomToggleHID", 29, 22, kIOHIDEventPhaseEnded),
                ("SZ3: type=29, f110=17, phase=0, ZoomToggleHID", 29, 17, UInt32(0)),
                ("SZ4: type=32, f110=22, phase=0, ZoomToggleHID", 32, 22, UInt32(0)),
                ("SZ5: type=29, f110=22, NO-HID",                29, 22, UInt32(0)),
            ] {
                print("[\(label)]")
                if let cg = CGEvent(source: nil) {
                    cg.location = center
                    cg.setIntegerValueField(.init(rawValue: 55)!, value: Int64(cgType))
                    cg.setIntegerValueField(.init(rawValue: 110)!, value: Int64(f110))
                    cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(phase))
                    if !label.contains("NO-HID"), let hid = bridge.createZoomToggle?(kCFAllocatorDefault, mach_absolute_time(), 0) {
                        if phase != 0 { bridge.setPhase(hid, phase) }
                        bridge.slSet(cg, hid)
                        cg.post(tap: .cghidEventTap)
                        bridge.release(hid)
                    } else {
                        cg.post(tap: .cghidEventTap)
                    }
                }
                usleep(120_000)
            }

            // QuickLook: CGType=29 f110=33 / 21 / 32, and CGType=33 with location
            for (label, cgType, f110) in [
                ("QL1: type=33 with loc", 33, 0),
                ("QL2: type=29, f110=21", 29, 21),
                ("QL3: type=29, f110=32", 29, 32),
            ] {
                print("[\(label)]")
                if let cg = CGEvent(source: nil) {
                    cg.location = center
                    cg.setIntegerValueField(.init(rawValue: 55)!, value: Int64(cgType))
                    if f110 != 0 { cg.setIntegerValueField(.init(rawValue: 110)!, value: Int64(f110)) }
                    cg.post(tap: .cghidEventTap)
                }
                usleep(120_000)
            }

            // Swipe (3F page swipe): try CGType=29 f110=16, f110=1 (NSEventTypeSwipe=31) with location & CGEvent fields
            for (label, cgType, f110, mask) in [
                ("SW1: type=29, f110=16, mask=4, NavSwipeHID(createNavSwipe)", 29, 16, 4),
                ("SW2: type=31, f110=16, mask=4, NavSwipeHID(createNavSwipe)", 31, 16, 4),
                ("SW3: type=29, f110=4,  mask=4, NO-HID",                      29, 4,  4),
            ] {
                print("[\(label)]")
                if let cg = CGEvent(source: nil) {
                    cg.location = center
                    cg.setIntegerValueField(.init(rawValue: 55)!, value: Int64(cgType))
                    cg.setIntegerValueField(.init(rawValue: 110)!, value: Int64(f110))
                    cg.setIntegerValueField(.init(rawValue: 115)!, value: Int64(mask))
                    cg.setIntegerValueField(.init(rawValue: 123)!, value: 1)
                    cg.setIntegerValueField(.init(rawValue: 132)!, value: Int64(kIOHIDEventPhaseEnded))
                    if label.contains("createNavSwipe"), let hid = bridge.createNavSwipe?(kCFAllocatorDefault, mach_absolute_time(), UInt32(mask), 1, 1.0, 0) {
                        bridge.setPhase(hid, kIOHIDEventPhaseEnded)
                        bridge.slSet(cg, hid)
                        cg.post(tap: .cghidEventTap)
                        bridge.release(hid)
                    } else {
                        cg.post(tap: .cghidEventTap)
                    }
                }
                usleep(120_000)
            }

            // Ctrl+Cmd+D test (Look Up system shortcut)
            print("[LU1: Ctrl+Cmd+D keyboard event]")
            if let down = CGEvent(keyboardEventSource: nil, virtualKey: 2, keyDown: true),
               let up = CGEvent(keyboardEventSource: nil, virtualKey: 2, keyDown: false) {
                down.flags = [.maskControl, .maskCommand]
                up.flags = [.maskControl, .maskCommand]
                down.post(tap: .cghidEventTap)
                usleep(20_000)
                up.post(tap: .cghidEventTap)
            }
            usleep(200_000)

            DispatchQueue.main.async {
                if let m = mon { NSEvent.removeMonitor(m) }
                print("\n=== Part 1 Results ===")
                print("Control magnifyCount = \(view.magnifyCount)")
                print("smartMagnifyCount    = \(view.smartMagnifyCount)")
                print("quickLookCount       = \(view.quickLookCount)")
                print("swipeCount           = \(view.swipeCount)")
                print("seenTypes            = \(seenTypes)")

                // PART 2: CoreDockSendNotification tests (while ProbeView window is STILL OPEN on screen!)
                print("\n=== Part 2: CoreDockSendNotification (App Exposé, Show Desktop, Notification Center) ===")
                DispatchQueue.global().async {
                    func testCoreDock(_ name: String) {
                        let before = snapshotWindows()
                        let beforeIDs = Set(before.map { $0.num })
                        let bMap = Dictionary(uniqueKeysWithValues: before.map { ($0.num, $0.rect) })
                        print("[CoreDock] Sending '\(name)'...")
                        bridge.coreDockNotify?(name as CFString, nil)
                        usleep(700_000)
                        let after = snapshotWindows()
                        let added = after.filter { !beforeIDs.contains($0.num) }
                        var moved = 0
                        for w in after where w.layer == 0 {
                            if let old = bMap[w.num], abs(old.origin.x - w.rect.origin.x) > 40 || abs(old.origin.y - w.rect.origin.y) > 40 {
                                moved += 1
                            }
                        }
                        let addedDesc = added.prefix(6).map { "\($0.owner)#\($0.num)(L\($0.layer))" }.joined(separator: ", ")
                        print("  addedCount=\(added.count), movedL0=\(moved), added=[\(addedDesc)]")
                        if added.count > 0 || moved > 0 {
                            print("  >>> TRIGGERED! Toggling back / pressing Escape...")
                            bridge.coreDockNotify?(name as CFString, nil)
                            usleep(400_000)
                            sendEscape()
                            usleep(500_000)
                        }
                    }

                    testCoreDock("com.apple.expose.awake")
                    testCoreDock("com.apple.expose.front.awake")
                    testCoreDock("com.apple.showdesktop.awake")
                    testCoreDock("com.apple.notificationcenterui.show")

                    DispatchQueue.main.async {
                        win.close()
                        app.stop(nil)
                        let dummy = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!
                        app.postEvent(dummy, atStart: true)
                    }
                }
            }
        }
        app.run()
    }
}
