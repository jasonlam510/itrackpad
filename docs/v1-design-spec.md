# iTrackpad v1.0 Product & Architecture Specification

> Canonical domain terms are defined in [GLOSSARY.md](../GLOSSARY.md).
> Architectural trade-offs are recorded in [docs/adr/](./adr/).

## 1. Overview & Distribution

- **iTrackpad** (iOS App Store): Clean-room Swift iPhone application providing a full-screen 120 Hz landscape **Touch Surface** over pure Bluetooth LE L2CAP. Uses public iOS APIs only. Zero settings screen on iOS.
- **iTrackpad Desktop** (macOS menu bar app): Clean-room Swift macOS 14+ menu bar application distributed as a Developer ID-signed, Apple-notarized `.dmg` (GitHub Releases + Homebrew Cask) with in-app auto-update support.
- **License**: MIT (clean-room Swift across all modules).
- **Transport**: Bluetooth LE L2CAP only (`CBL2CAPChannel`, encrypted); zero Wi-Fi/LAN dependency.

## 2. Repository Layout

```text
/
├── GLOSSARY.md
├── docs/
│   ├── adr/
│   │   ├── 0001-bluetooth-companion-over-virtual-hid.md
│   │   └── 0002-desktop-owns-trackpad-settings.md
│   ├── feasibility-and-poc-plan.md
│   └── v1-design-spec.md
├── Packages/
│   └── iTrackpadProtocol/      # Shared pure-Swift Touch Frame & Device Preferences binary codec
├── Apps/
│   ├── iTrackpad/              # iOS App Store app
│   └── iTrackpadDesktop/       # macOS menu bar app
└── poc/                        # Phase 0 validation probes (retained until replaced)
```

## 3. iTrackpad Desktop Menu Bar Popover UX

Clicking the macOS menu bar icon opens an Apple System Settings-style split-view popover: a left navigation sidebar and a right content pane.

### Left Sidebar

- **Configuration**
- **Paired Devices**
- **About**
- **Quit** action accessible from the popover chrome.

When no **Paired iPhone** exists yet (or when Accessibility/Bluetooth permission is missing), the popover opens directly to **Paired Devices**; otherwise it opens to **Configuration**.

### Section 1: `Configuration` (Trackpad Settings)

Mirrors macOS System Settings → Trackpad with three segmented tabs, stored in **iTrackpad Desktop**'s own `UserDefaults` (seeded once on first launch from any existing macOS Trackpad defaults):

1. **Point & Click**
   - `Tracking speed` — 10-tick slider (`Slow` — `Fast`).
   - `Click` — 3-tick slider (`Light` — `Medium` — `Firm`), mapped to iPhone Taptic click intensity (**Device Preferences**).
   - `Haptic feedback` — toggle (replaces `Force Click and haptic feedback` since modern iPhones have no Force Touch pressure sensor).
   - `Look up & data detectors` — toggle (`Tap with three fingers`).
   - `Secondary click` — dropdown (`Click or Tap with Two Fingers`, `Click in Bottom Right Corner`, `Click in Bottom Left Corner`, `Off`).
   - `Tap to click` — always enabled (`Tap with one finger`, locked ON with a note explaining that the iPhone **Touch Surface** has no physical click switch).
   - `Three-finger drag` — toggle. When enabled, 3-finger swipe gestures in `More Gestures` automatically shift to 4-finger (with 3-finger options disabled, matching macOS Accessibility behavior). When disabled, macOS-style 1-finger double-tap-and-drag remains available so dragging always works.
2. **Scroll & Zoom**
   - `Natural scrolling` — toggle (`Content tracks finger movement`).
   - `Scroll speed` — slider.
   - `Zoom in or out` — toggle (`Pinch with two fingers`).
   - `Smart zoom` — toggle (`Double-tap with two fingers`).
   - `Rotate` — toggle (`Rotate with two fingers`).
3. **More Gestures** *(all 6 controls empirically verified PASS on macOS 27.2.1; see Section 6 for continuous 1:1 vs discrete mechanisms)*
   - `Swipe between pages` — dropdown (`Scroll Left or Right with Two Fingers`, `Swipe with Three Fingers`, `Swipe with Two or Three Fingers`, `Off`).
   - `Swipe between full-screen applications` — dropdown (`Swipe Left or Right with Three Fingers`, `Swipe Left or Right with Four Fingers`, `Off`).
   - `Notification Center` — toggle (`Swipe left from the right edge with two fingers`).
   - `Mission Control` — dropdown (`Swipe Up with Three Fingers`, `Swipe Up with Four Fingers`, `Off`).
   - `App Exposé` — dropdown (`Swipe Down with Three Fingers`, `Swipe Down with Four Fingers`, `Off`).
   - `Show Desktop` — toggle (`Spread with thumb and three fingers`).

### Section 2: `Paired Devices`

- **Permission Gate (Full-Pane)**: If macOS Accessibility or Bluetooth permission is missing or blocked, the **Paired Devices** pane displays *only* a clean full-pane permission warning explaining what is required and a primary button to trigger the permission prompt / open System Settings. Once granted, the normal Bluetooth-style view appears automatically. (`Configuration` and `About` remain accessible via the sidebar.)
- **Apple Bluetooth Page Layout**: Mirrors macOS System Settings → Bluetooth:
  - **My Devices**: Lists each **Paired iPhone** with live status (`Connected` / `Not Connected`), a `Connect` / `Disconnect` button (supporting clean multi-Mac handoff), and an info (`i`) action to flip landscape orientation (synced with iPhone) or `Forget This Device`.
  - **Nearby Devices**: Live BLE scan of nearby iPhones advertising **iTrackpad** with a `Connect` button. Selecting a device initiates native macOS/iOS encrypted BLE pairing confirmation (no custom PIN UI).
  - **First-Run Helper**: When no **Paired iPhone** exists, includes an install link / QR code for **iTrackpad** on the iOS App Store.
- **Reconnection Policy**: On launch or wake, **iTrackpad Desktop** auto-reconnects only to the last-connected **Paired iPhone**, never automatically attaching to unpaired nearby devices.

### Section 3: `About`

- App name, version, and MIT license / GitHub repository link.
- `Launch at Login` toggle (`SMAppService`).
- **Auto-Update** toggle (`Automatically check for updates` / Sparkle or GitHub Releases) + manual `Check for Updates...` button.

## 4. iTrackpad (iOS) UX

- **Zero Settings Screen**: All **Trackpad Settings** live on **iTrackpad Desktop**.
- **Landscape-Only Touch Surface**: Strictly 90° / 270° landscape (`preferredScreenEdgesDeferringSystemGestures = .all`, `.defersSystemGestures(on: .all)`, `.persistentSystemOverlays(.hidden)`), 120 Hz ProMotion `coalescedTouches(for:)`.
- **Top Overlay Bar**: Retains the compact status capsule (connection indicator dot, status text, `Hz | NF` telemetry, info icon to reopen onboarding, and an **icon-only** flip button—no `90°`/`270°` text—bidirectionally synced with **iTrackpad Desktop**).
- **Onboarding Dialog**: Dismissible first-launch dialog instructing the user to install **iTrackpad Desktop** on their Mac and pair via **Paired Devices**, with Copy Link / Share actions for the Mac download URL.
- **Power & OLED Burn-In Protection**: While connected, keeps the device awake (`isIdleTimerDisabled = true`), dims the screen after 60 seconds of no touches, and wakes instantly on the next touch. When disconnected, restores normal iOS auto-lock.

## 5. Bidirectional BLE L2CAP Protocol (`Packages/iTrackpadProtocol`)

- **iPhone → Mac**: High-frequency binary **Touch Frames** (120–200 Hz, low BLE connection latency) + user-initiated orientation flip notifications.
- **Mac → iPhone**: **Device Preferences** sync messages (`hapticEnabled`, `hapticStrength`, `orientation`) pushed on connect and on every setting change, plus optional haptic feedback trigger packets.

## 6. Gesture Verification Status (macOS 27.2.1)

All Tier-1 gestures and all 6 remaining **Trackpad Settings** controls are empirically verified **PASS** on unlocked macOS 27.2.1 (`Build 26B131`) via [poc/m1-event-inject/main.swift](../poc/m1-event-inject/main.swift) and [poc/m1-event-inject/verify_six_gestures.swift](../poc/m1-event-inject/verify_six_gestures.swift) (**12/12 primary checks PASSED**, clean `hidSystemState` flags `0x20000000`, zero desktop state left behind). **Every Trackpad Settings control ships in iTrackpad Desktop v1.0.**

- **Verified Tier-1 Gestures (Phase 0 M0/M1 PASS)**:
  - 1F cursor (120 Hz micro-paced), 1F tap-to-click, 1F drag
  - 2F secondary click
  - 2F pixel-precise inertial natural/standard scroll (also triggers native Safari/Chrome 2F horizontal page swipe)
  - 2F continuous 1:1 pinch-to-zoom + mid-gesture cancel (`magnify(with:)`)
  - 2F continuous 1:1 rotate (`rotate(with:)`)
  - 3F drag (per-touch-ID matched delta, zero jump on release)
  - 4F continuous 1:1 Mission Control & Spaces + mid-gesture cancel (`DockSwipe` `motion=1|2` + `SLEventSetIOHIDEvent`)

- **Verified Remaining 6 Trackpad Settings Controls (Mac mini macOS 27.2.1 — 2026-12-06)**:

| Control | v1.0 Ship? | Verified Primary Mechanism & Payload | Verification Result & Notes |
| :--- | :--- | :--- | :--- |
| **Smart zoom** (2F double-tap) | **Yes (PASS)** | `CGEvent` (`f55=29, f110=22, f132=0`) + `IOHIDEventCreateZoomToggleEvent` via `SLEventSetIOHIDEvent` to `.cghidEventTap` | Fires `NSView.smartMagnify(with:)` (`type=32, phase=0`). Raw `f55=32` fails (`0`). |
| **Look up & data detectors** (3F tap) | **Yes (PASS)** | Discrete `Ctrl+Cmd+D` (`vk=2`, `[.maskControl, .maskCommand]`) followed by `CGEvent(type: .flagsChanged, flags: [])` after `keyUp` (avoid pre-`keyDown` `.flagsChanged`) to `.cghidEventTap` | Fires `NSView.quickLook(with:)` (`type=33`) with `keyDownLeak=0`. `IOHIDEventCreateForceEvent` (`pressureCallbacks=2`, `quickLook=0`) and raw `f55=33` fail. |
| **Swipe between pages** (3F horizontal) | **Yes (PASS)** | Single discrete `CGEvent` (`f55=29, f110=16, f115=mask, f123=1, f124=1.0, f132=0`) + `IOHIDEventCreateNavigationSwipeEvent(mask, 1, 1.0, 0)` via `SLEventSetIOHIDEvent` (`mask=4` → `dx=+1.0`, `mask=8` → `dx=-1.0`) | Fires `NSView.swipe(with:)` once per gesture. Orphan `phase=4` is dropped (`0`); 3-phase `Began/Changed/Ended` multi-fires (`3`). 2F option uses 2F precise horizontal scroll. |
| **App Exposé** (3F/4F swipe down) | **Yes (PASS)** | Discrete `CoreDockSendNotification("com.apple.expose.front.awake", nil)` (fallback: `Ctrl+Down`, `vk=125`, `[.maskControl, .maskSecondaryFn]`) | Opens `Dock#65(L20)` + `WindowManager` Exposé windows (`restored=true`). Downward `DockSwipe` (`motion=2`) fails (`0`) when `com.apple.dock showAppExposeGestureEnabled` is unset (Mac mini default). |
| **Show Desktop** (4F spread) | **Yes (PASS)** | Continuous 1:1 `DockSwipe` (`motion=3, mask=0, flavor=3`, `SLEventSetIOHIDEvent` + child `Velocity`) with mid-gesture cancel (`phase=8`) and reverse pinch-in (negative progress, `vel=-3.5`). Fallbacks: `CoreDockSendNotification("com.apple.showdesktop.awake", nil)` & `Fn+F11` (`vk=103, .maskSecondaryFn`) | `midMovedL0=11 -> afterCancelMovedL0=0`; `committedMovedL0=11 -> afterReverseMovedL0=0`. Works even when `showDesktopGestureEnabled` is unset. Bare `F11` without `.maskSecondaryFn` fails (`0`). |
| **Notification Center** (2F left from right edge) | **Yes (PASS)** | Discrete `Fn+N` (`vk=45, flags = .maskSecondaryFn`) followed by `CGEvent(type: .flagsChanged, flags: [])` after `keyUp` (avoid pre-`keyDown` `.flagsChanged`) to `.cghidEventTap` | Opens/closes `Notification Center#30(L23 "Notification Center")` with `keyDownLeak=0`. `DockSwipe`, `FluidTouchGesture`, `CoreDockSendNotification`, and `SymbolicHotKey 163` (`enabled=false`) all fail (`0`) because `NotificationCenter.app` uses `MTTGestureBackEnd`. |

> **Implementation Guardrail for Synthesized Shortcuts:** Whenever **iTrackpad Desktop** synthesizes a modifier shortcut (`Ctrl+Cmd+D`, `Fn+N`, `Ctrl+Down`, `Fn+F11`), it must emit `CGEvent(type: .flagsChanged, flags: [])` after `keyUp` so `hidSystemState` never retains stuck modifier flags — do **not** emit a pre-`keyDown` `.flagsChanged`, which intermittently auto-dismisses Notification Center on `Fn+N`.
