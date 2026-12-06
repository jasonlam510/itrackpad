import CoreHID
import Foundation
import IOKit
import IOKit.hid

// Clean-room minimal Phase 0 PoC (Probe M2) for macOS virtual HID trackpad validation.
// Empirically tests CoreHID.HIDVirtualDevice + IOHIDUserDeviceCreateWithProperties,
// entitlement enforcement, driver binding, and synthetic multi-touch frame dispatch.

enum ProbeMode: String {
    case mouse   // Control: minimal relative mouse (0x01 / 0x02)
    case ptp     // Standard USB-IF Digitizer Touch Pad (0x0D / 0x05)
    case mt2     // Apple Magic Trackpad 2 profile (VID 0x004C, PID 0x0265, report 0x31)
    case mtuser  // AppleMultitouchDriver MTUserDevice profile (0xFF60 / 0x07)
}

enum Descriptors {
    // Minimal 3-button relative mouse + vertical scroll (Report ID 1)
    static let mouse = Data([
        0x05, 0x01,       // Usage Page (Generic Desktop)
        0x09, 0x02,       // Usage (Mouse)
        0xA1, 0x01,       // Collection (Application)
        0x85, 0x01,       //   Report ID (1)
        0x09, 0x01,       //   Usage (Pointer)
        0xA1, 0x00,       //   Collection (Physical)
        0x05, 0x09,       //     Usage Page (Button)
        0x19, 0x01,       //     Usage Minimum (1)
        0x29, 0x03,       //     Usage Maximum (3)
        0x15, 0x00,       //     Logical Minimum (0)
        0x25, 0x01,       //     Logical Maximum (1)
        0x95, 0x03,       //     Report Count (3)
        0x75, 0x01,       //     Report Size (1)
        0x81, 0x02,       //     Input (Data,Var,Abs)
        0x95, 0x01,       //     Report Count (1)
        0x75, 0x05,       //     Report Size (5)
        0x81, 0x03,       //     Input (Const,Var,Abs)
        0x05, 0x01,       //     Usage Page (Generic Desktop)
        0x09, 0x30,       //     Usage (X)
        0x09, 0x31,       //     Usage (Y)
        0x09, 0x38,       //     Usage (Wheel)
        0x15, 0x81,       //     Logical Minimum (-127)
        0x25, 0x7F,       //     Logical Maximum (127)
        0x75, 0x08,       //     Report Size (8)
        0x95, 0x03,       //     Report Count (3)
        0x81, 0x06,       //     Input (Data,Var,Rel)
        0xC0,             //   End Collection
        0xC0              // End Collection
    ])

    // Standard USB-IF HID Digitizer Touch Pad (0x0D / 0x05), 2-finger minimal PTP for PoC
    static let ptp = Data([
        0x05, 0x0D,       // Usage Page (Digitizers)
        0x09, 0x05,       // Usage (Touch Pad)
        0xA1, 0x01,       // Collection (Application)
        0x85, 0x01,       //   Report ID (1) - Touch contacts
        // Finger 1
        0x05, 0x0D, 0x09, 0x22, 0xA1, 0x02, // Usage (Finger), Logical Collection
        0x09, 0x47, 0x09, 0x42,             // Confidence, Tip Switch
        0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x02, 0x81, 0x02,
        0x75, 0x06, 0x95, 0x01, 0x81, 0x03, // Padding (6 bits)
        0x09, 0x51, 0x75, 0x08, 0x95, 0x01, 0x15, 0x00, 0x25, 0x0F, 0x81, 0x02, // Contact ID
        0x05, 0x01, 0x09, 0x30,             // Generic Desktop X
        0x15, 0x00, 0x26, 0xFF, 0x0F, 0x35, 0x00, 0x46, 0xE8, 0x03, 0x55, 0x0E, 0x65, 0x11,
        0x75, 0x10, 0x95, 0x01, 0x81, 0x02,
        0x09, 0x31,                         // Generic Desktop Y
        0x26, 0xFF, 0x0F, 0x46, 0x8A, 0x02,
        0x81, 0x02,
        0xC0,
        // Finger 2
        0x05, 0x0D, 0x09, 0x22, 0xA1, 0x02,
        0x09, 0x47, 0x09, 0x42,
        0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x02, 0x81, 0x02,
        0x75, 0x06, 0x95, 0x01, 0x81, 0x03,
        0x09, 0x51, 0x75, 0x08, 0x95, 0x01, 0x15, 0x00, 0x25, 0x0F, 0x81, 0x02,
        0x05, 0x01, 0x09, 0x30,
        0x15, 0x00, 0x26, 0xFF, 0x0F, 0x35, 0x00, 0x46, 0xE8, 0x03, 0x55, 0x0E, 0x65, 0x11,
        0x75, 0x10, 0x95, 0x01, 0x81, 0x02,
        0x09, 0x31,
        0x26, 0xFF, 0x0F, 0x46, 0x8A, 0x02,
        0x81, 0x02,
        0xC0,
        // Scan time, Contact count, Button
        0x05, 0x0D, 0x55, 0x0C, 0x66, 0x01, 0x10,
        0x09, 0x56, 0x15, 0x00, 0x27, 0xFF, 0xFF, 0x00, 0x00, 0x75, 0x10, 0x95, 0x01, 0x81, 0x02,
        0x09, 0x54, 0x25, 0x05, 0x75, 0x08, 0x95, 0x01, 0x81, 0x02,
        0x05, 0x09, 0x09, 0x01, 0x25, 0x01, 0x75, 0x01, 0x95, 0x01, 0x81, 0x02,
        0x75, 0x07, 0x95, 0x01, 0x81, 0x03,
        // Feature Report 2: Contact Count Max
        0x85, 0x02, 0x05, 0x0D, 0x09, 0x55, 0x15, 0x00, 0x25, 0x05, 0x75, 0x08, 0x95, 0x01, 0xB1, 0x02,
        // Feature Report 3: Input Mode (Touchpad = 3)
        0x85, 0x03, 0x09, 0x52, 0x15, 0x00, 0x25, 0x0A, 0x75, 0x08, 0x95, 0x01, 0xB1, 0x02,
        0xC0
    ])

    // Magic Trackpad 2 matching probe (Generic Desktop Mouse + Vendor 0xFF00 Report 0x31)
    static let mt2 = Data([
        0x05, 0x01,       // Usage Page (Generic Desktop)
        0x09, 0x02,       // Usage (Mouse)
        0xA1, 0x01,       // Collection (Application)
        0x85, 0x02,       //   Report ID (2) - Mouse fallback
        0x09, 0x01,       //   Usage (Pointer)
        0xA1, 0x00,       //   Collection (Physical)
        0x05, 0x09, 0x19, 0x01, 0x29, 0x03, 0x15, 0x00, 0x25, 0x01,
        0x95, 0x03, 0x75, 0x01, 0x81, 0x02,
        0x95, 0x01, 0x75, 0x05, 0x81, 0x03,
        0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x15, 0x81, 0x25, 0x7F,
        0x75, 0x08, 0x95, 0x02, 0x81, 0x06,
        0xC0,
        // Vendor multi-touch input report 0x31 (variable payload up to 4 + 5*9 = 49 bytes)
        0x06, 0x00, 0xFF, // Usage Page (Vendor Defined 0xFF00)
        0x09, 0x0C,       // Usage (0x0C)
        0x85, 0x31,       // Report ID (0x31)
        0x15, 0x00, 0x26, 0xFF, 0x00,
        0x75, 0x08, 0x95, 0x30, // 48 bytes payload
        0x81, 0x02,       // Input
        // Feature report 0xF1 (mode enable)
        0x09, 0x0B,
        0x85, 0xF1,
        0x75, 0x08, 0x95, 0x02,
        0xB1, 0x02,       // Feature
        0xC0
    ])

    // MTUserDevice personality probe (Usage Page 0xFF60 / 65376, Usage 0x07)
    static let mtuser = Data([
        0x06, 0x60, 0xFF, // Usage Page (0xFF60)
        0x09, 0x07,       // Usage (0x07)
        0xA1, 0x01,       // Collection (Application)
        0x85, 0x01,       //   Report ID (1)
        0x09, 0x01,
        0x15, 0x00, 0x26, 0xFF, 0x00,
        0x75, 0x08, 0x95, 0x40,
        0x81, 0x02,
        0x09, 0x02,
        0x85, 0x02,
        0x75, 0x08, 0x95, 0x40,
        0xB1, 0x02,
        0xC0
    ])
}

final class ProbeDelegate: HIDVirtualDeviceDelegate {
    func hidVirtualDevice(
        _ device: HIDVirtualDevice,
        receivedSetReportRequestOfType type: HIDReportType,
        id: HIDReportID?,
        data: Data
    ) async throws {
        let hex = data.map { String(format: "%02X", $0) }.joined(separator: " ")
        print("[M2 Delegate] SET_REPORT type=\(type) id=\(String(describing: id)) len=\(data.count) bytes=[\(hex)]")
    }

    func hidVirtualDevice(
        _ device: HIDVirtualDevice,
        receivedGetReportRequestOfType type: HIDReportType,
        id: HIDReportID?,
        maxSize: Int
    ) async throws -> Data {
        print("[M2 Delegate] GET_REPORT type=\(type) id=\(String(describing: id)) maxSize=\(maxSize)")
        // Return Contact Count Max = 5 for PTP Feature Report 2, Touchpad Mode = 3 for Report 3
        if id?.rawValue == 2 { return Data([0x02, 0x05]) }
        if id?.rawValue == 3 { return Data([0x03, 0x03]) }
        return Data(repeating: 0, count: min(maxSize, 8))
    }
}

func probeIOKitDirect(descriptor: Data, vendorID: UInt32, productID: UInt32, productName: String) {
    let props: [String: Any] = [
        kIOHIDReportDescriptorKey as String: descriptor,
        kIOHIDVendorIDKey as String: vendorID,
        kIOHIDProductIDKey as String: productID,
        kIOHIDProductKey as String: productName,
        kIOHIDTransportKey as String: "Bluetooth"
    ]
    let dev = IOHIDUserDeviceCreateWithProperties(
        kCFAllocatorDefault,
        props as CFDictionary,
        IOHIDUserDeviceOptions.createOnActivate.rawValue
    )
    if let dev {
        print("[IOKit Direct] IOHIDUserDeviceCreateWithProperties SUCCEEDED: \(dev)")
        let queue = DispatchQueue(label: "m2.iokit")
        IOHIDUserDeviceSetDispatchQueue(dev, queue)
        let sem = DispatchSemaphore(value: 0)
        IOHIDUserDeviceSetCancelHandler(dev) { sem.signal() }
        IOHIDUserDeviceActivate(dev)
        print("[IOKit Direct] Activated; waiting 2s for kernel matching...")
        Thread.sleep(forTimeInterval: 2.0)
        IOHIDUserDeviceCancel(dev)
        sem.wait()
    } else {
        print("[IOKit Direct] IOHIDUserDeviceCreateWithProperties returned NULL (likely missing/rejected com.apple.developer.hid.virtual.device entitlement)")
    }
}

@main
struct M2VirtualHIDPoC {
    static func main() async {
        let args = CommandLine.arguments
        let modeArg = args.firstIndex(of: "--mode").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? "mouse"
        let durationArg = args.firstIndex(of: "--seconds").flatMap { args.indices.contains($0 + 1) ? Double(args[$0 + 1]) : nil } ?? 10.0

        guard let mode = ProbeMode(rawValue: modeArg) else {
            print("Usage: m2-virtual-hid --mode <mouse|ptp|mt2|mtuser> [--seconds 10]")
            exit(1)
        }

        let (descriptor, vid, pid, name): (Data, UInt32, UInt32, String) = switch mode {
        case .mouse:  (Descriptors.mouse,  0x1209, 0x0001, "iTrackpad PoC Mouse")
        case .ptp:    (Descriptors.ptp,    0x1209, 0x0002, "iTrackpad PoC PTP")
        case .mt2:    (Descriptors.mt2,    0x004C, 0x0265, "Magic Trackpad")
        case .mtuser: (Descriptors.mtuser, 0x1209, 0x0003, "iTrackpad PoC MTUser")
        }

        print("=== Probe M2: mode=\(mode.rawValue) VID=0x\(String(format: "%04X", vid)) PID=0x\(String(format: "%04X", pid)) descLen=\(descriptor.count) ===")

        let properties = HIDVirtualDevice.Properties(
            descriptor: descriptor,
            vendorID: vid,
            productID: pid,
            transport: .bluetooth,
            product: name,
            manufacturer: mode == .mt2 ? "Apple Inc." : "iTrackpadPoC"
        )

        guard let device = HIDVirtualDevice(properties: properties) else {
            print("[CoreHID] HIDVirtualDevice(properties:) returned NIL!")
            print("[CoreHID] Running direct IOHIDUserDeviceCreateWithProperties diagnostic...")
            probeIOKitDirect(descriptor: descriptor, vendorID: vid, productID: pid, productName: name)
            exit(2)
        }

        print("[CoreHID] HIDVirtualDevice CREATED! deviceReference=\(device.deviceReference)")
        let delegate = ProbeDelegate()
        await device.activate(delegate: delegate)
        print("[CoreHID] Device ACTIVATED. Holding for \(durationArg)s (run `hidutil list` / `ioreg` now)...")

        if mode == .mouse {
            // Send tiny 5-step cursor nudge to verify live HID dispatch
            for _ in 0..<5 {
                let report = Data([0x01, 0x00, 0x08, 0x00, 0x00])
                do {
                    try await device.dispatchInputReport(data: report, timestamp: .now)
                } catch {
                    print("[CoreHID] dispatchInputReport error: \(error)")
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }

        try? await Task.sleep(for: .seconds(durationArg))
        print("[CoreHID] Done.")
    }
}
