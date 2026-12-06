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
   - `Look up & data detectors` — toggle (`Tap with three fingers`) *(gated on macOS verification)*.
   - `Secondary click` — dropdown (`Click or Tap with Two Fingers`, `Click in Bottom Right Corner`, `Click in Bottom Left Corner`, `Off`).
   - `Tap to click` — always enabled (`Tap with one finger`, locked ON with a note explaining that the iPhone **Touch Surface** has no physical click switch).
   - `Three-finger drag` — toggle. When enabled, 3-finger swipe gestures in `More Gestures` automatically shift to 4-finger (with 3-finger options disabled, matching macOS Accessibility behavior). When disabled, macOS-style 1-finger double-tap-and-drag remains available so dragging always works.
2. **Scroll & Zoom**
   - `Natural scrolling` — toggle (`Content tracks finger movement`).
   - `Scroll speed` — slider.
   - `Zoom in or out` — toggle (`Pinch with two fingers`).
   - `Smart zoom` — toggle (`Double-tap with two fingers`) *(gated on macOS verification)*.
   - `Rotate` — toggle (`Rotate with two fingers`).
3. **More Gestures** *(every visible control is gated on empirical verification on macOS 27.2.1)*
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

- **Verified (Phase 0 M0/M1 PASS)**:
  - 1F cursor (120 Hz micro-paced), 1F tap-to-click, 1F drag
  - 2F secondary click
  - 2F pixel-precise inertial natural/standard scroll (also triggers native Safari/Chrome 2F horizontal page swipe)
  - 2F continuous 1:1 pinch-to-zoom + mid-gesture cancel
  - 2F continuous 1:1 rotate
  - 3F drag (per-touch-ID matched delta, zero jump on release)
  - 4F continuous 1:1 Mission Control & Spaces + mid-gesture cancel
- **Pending Empirical Verification on Unlocked Mac mini** (`poc/m1-event-inject/verify-extra-2` compiled and ready):
  - `Smart zoom`, `Look up & data detectors`, `Swipe between pages` (3F option), `Notification Center`, `App Exposé`, `Show Desktop`.
