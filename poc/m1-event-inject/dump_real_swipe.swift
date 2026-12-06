import CoreGraphics
import Foundation

// Standalone 10-second read-only dumper for a real Apple Trackpad Mission Control / Spaces swipe.
// Run on a MacBook with Accessibility permission:
//   swift dump_real_swipe.swift
// Then perform ONE 3-finger swipe up (Mission Control) and ONE 3-finger horizontal swipe (Spaces).

typealias IOHIDEventRef = UnsafeMutableRawPointer
typealias FnCopyHID = @convention(c) (CGEvent) -> IOHIDEventRef?
typealias FnCopyDesc = @convention(c) (IOHIDEventRef) -> Unmanaged<CFString>?
typealias FnCFRelease = @convention(c) (UnsafeRawPointer) -> Void

let rtld = UnsafeMutableRawPointer(bitPattern: -2)
let copyHID = unsafeBitCast(dlsym(rtld, "CGEventCopyIOHIDEvent")!, to: FnCopyHID.self)
let copyDesc = unsafeBitCast(dlsym(rtld, "IOHIDEventCopyDescription")!, to: FnCopyDesc.self)
let cfRelease = unsafeBitCast(dlsym(rtld, "CFRelease")!, to: FnCFRelease.self)

print("macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
print("Listening for 10s — do ONE 3-finger Mission Control swipe and ONE 3-finger Spaces swipe...")
fflush(stdout)

final class State { var printed = 0 }
let state = State()

let cb: CGEventTapCallBack = { _, type, cgEvent, userInfo in
    let raw = type.rawValue
    guard raw == 29 || raw == 30 else { return Unmanaged.passUnretained(cgEvent) }
    let st = Unmanaged<State>.fromOpaque(userInfo!).takeUnretainedValue()
    st.printed += 1
    // Print first 8 events and any Began/Ended/Cancelled events so output stays compact
    let phase = cgEvent.getIntegerValueField(.init(rawValue: 132)!)
    if st.printed > 12 && phase == 2 { return Unmanaged.passUnretained(cgEvent) }

    let f55  = cgEvent.getIntegerValueField(.init(rawValue: 55)!)
    let f110 = cgEvent.getIntegerValueField(.init(rawValue: 110)!)
    let f119 = cgEvent.getDoubleValueField(.init(rawValue: 119)!)
    let f123 = cgEvent.getIntegerValueField(.init(rawValue: 123)!)
    let f124 = cgEvent.getDoubleValueField(.init(rawValue: 124)!)
    let f129 = cgEvent.getDoubleValueField(.init(rawValue: 129)!)
    let f130 = cgEvent.getDoubleValueField(.init(rawValue: 130)!)
    let f133 = cgEvent.getIntegerValueField(.init(rawValue: 133)!)
    let f134 = cgEvent.getIntegerValueField(.init(rawValue: 134)!)
    let f135 = cgEvent.getIntegerValueField(.init(rawValue: 135)!)
    let flags = cgEvent.flags.rawValue

    print(String(format: "\n[#%d] cgType=%u f55=%lld f110=%lld f123=%lld f124=%.4f f119=%.4f f129=%.4f f130=%.4f f132=%lld f133=%lld f134=%lld f135=%lld flags=0x%llx",
                 st.printed, raw, f55, f110, f123, f124, f119, f129, f130, phase, f133, f134, f135, flags))
    if let hid = copyHID(cgEvent) {
        if let d = copyDesc(hid)?.takeRetainedValue() as String? {
            print(d)
        }
        cfRelease(hid)
    } else {
        print("  (no IOHIDEvent attached)")
    }
    fflush(stdout)
    return Unmanaged.passUnretained(cgEvent)
}

guard let tap = CGEvent.tapCreate(
    tap: .cghidEventTap,
    place: .headInsertEventTap,
    options: .listenOnly,
    eventsOfInterest: ~CGEventMask(0),
    callback: cb,
    userInfo: Unmanaged.passUnretained(state).toOpaque()
) else {
    print("ERROR: CGEvent.tapCreate failed — grant Accessibility/Input Monitoring to Terminal and re-run.")
    exit(1)
}

let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
CGEvent.tapEnable(tap: tap, enable: true)

DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
    print("\n=== Done (captured \(state.printed) gesture events) ===")
    exit(0)
}
CFRunLoopRun()
