# Dedicated Bluetooth Companion Over Standard BLE HID or Virtual HID

We connect **iTrackpad** to **iTrackpad Desktop** over a dedicated Bluetooth LE L2CAP data channel and synthesize macOS pointer and multi-touch gestures through Accessibility APIs (`CGEvent` / `IOHIDEvent` via `SLEventSetIOHIDEvent`), rather than emulating a zero-install Bluetooth HID device or creating a macOS virtual HID device.

## Considered Options

- **Standard BLE HID (`0x1812` HOGP) with zero Mac install**: Rejected for v1 because iOS cannot advertise an Apple Magic Trackpad multi-touch HID descriptor; standard mouse HID descriptors cannot drive native macOS inertial pixel scrolling, continuous pinch-to-zoom, rotation, or rubber-band Mission Control/Spaces gestures.
- **macOS `CoreHID.HIDVirtualDevice` / `IOHIDUserDevice`**: Empirically tested on SIP-enabled macOS 27.2.1 and blocked without Apple's restricted `com.apple.developer.hid.virtual.device` entitlement (unentitled calls fail; ad-hoc signing is killed by AMFI).

## Consequences

- **iTrackpad Desktop** must be distributed outside the Mac App Store (Developer ID-signed and notarized `.dmg` / Homebrew Cask) because Accessibility event posting is incompatible with Mac App Store sandboxing.
- **iTrackpad** stays 100% public-API compliant for iOS App Store distribution.
- Both apps share a clean-room binary **Touch Frame** and **Device Preferences** protocol over encrypted Bluetooth LE L2CAP with zero Wi-Fi/LAN dependency.
