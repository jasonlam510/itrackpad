# iTrackpad — Technical Feasibility Study & Phase 0 PoC Validation Plan

> **Status:** Ready for Phase 0 Real-Device PoC  
> **Date:** 2026-12-05  
> **Target Platform:** iOS (iPhone) → macOS (MacBook / Mac mini, macOS 14+) over **Bluetooth only** (no Wi-Fi / local network)  
> **Distribution & License:** Open-Source (MIT / Apache 2.0, clean-room Swift) + Apple App Store  
> **Local Validation Environment:** macOS 27.2.1 (Build 26B131), Xcode 27.2 (Build 27B52), physical iPhone with Apple Developer signing

---

## 1. Priority Hierarchy & Confirmed Product Decisions

| Priority | Requirement | Detail |
| :--- | :--- | :--- |
| **P0 (Must-Have)** | **Bluetooth-only transport** | Direct Bluetooth connection between iPhone and MacBook / Mac mini. Zero Wi-Fi, local network, or USB cable required. |
| **P0 / P1 (Must-Have)** | **True Apple Magic Trackpad experience (Full Tier-1 Native Fidelity)** | Smooth Apple-grade cursor ballistics, tap/click/Taptic Force-Click feel, 2-finger right-click, 3-finger drag, **smooth inertial 2-finger vertical/horizontal scroll**, **continuous 1:1 pinch-to-zoom**, and **continuous 1:1 rubber-band 3/4-finger Spaces & Mission Control**. |
| **P2 (Nice-to-Have)** | **Zero install on macOS** | Strongly preferred *only if* it achieves P0/P1 Full Tier-1 Native Fidelity. Never compromise multi-touch feel to avoid a tiny macOS companion agent. |

### Locked-In Scope & Engineering Guardrails

- **Target Host:** **macOS-only focus** (MacBook / Mac mini, macOS 14+, validated on macOS 27.2.1).
- **Distribution & License:** **Open-source (MIT or Apache 2.0) + App Store release.** Strictly **clean-room Swift** implementation (zero code copied from AGPL-3.0 or GPL-2.0 repositories).
- **Two-Track Phase 0 PoC:**
  - **Track 1 (P2 Zero-Install Check — Probes A–D):** Empirically test all 4 zero-install BLE HOGP candidates on real iPhone + Mac for complete ground truth.
  - **Track 2 (P0/P1 Guaranteed Path — Probes M1 & M2 + `CBL2CAPChannel`):** Validate ultra-low-latency pure-BLE streaming (`CBL2CAPChannel`) + true 1:1 native macOS multi-touch injection on macOS 27.2.1 (SIP enabled, zero kexts) via both **`IOHIDEvent` + `CGEventSetHIDEvent` (Probe M1)** and **`IOHIDUserDevice` Virtual Magic Trackpad (Probe M2)**.
- **Documentation Sequence:** Execute Phase 0 PoC on real iPhone + Mac → record empirical results below → write full Architecture, Protocol, Gesture/Haptics, and UX design docs based on proven ground truth.

---

## 2. Verified Technical Landscape

All macOS driver-matching facts below were verified directly against the installed system kext/dext `Info.plist` files on macOS 27.2.1 alongside Bluetooth SIG specs, USB-IF HID Usage Tables, and public open-source prior art.

### 2.1 Track 1: Zero-Install iOS BLE HOGP (`CBPeripheralManager`)

Stock iOS provides no public API for Bluetooth Classic (BR/EDR) HID L2CAP profiles (`PSM 17`/`19`), so zero-install BLE HID from iPhone must use **BLE HID over GATT Profile (HOGP, Service `0x1812`)** via `CBPeripheralManager`.

| Constraint | Known Behavior | Must Verify in PoC |
| :--- | :--- | :--- |
| **16-bit SIG UUIDs (`1812`, `180A`, `180F`)** | Rejected by `CBPeripheralManager.add(_:)` with `CBErrorUUIDNotAllowed` (Code 8). | Confirm as control check. |
| **128-bit Canonical Base UUID (`00001812-0000-1000-8000-00805F9B34FB`)** | Maps to `0x1812` per Bluetooth Core Spec; proven in production on stock iOS + App Store (e.g., `BT Remote` / `jqssun/darwin-bt-remote`, `Mobile Mouse Bluetooth`). | Confirm clean-room pairing, bonding, and `IOHIDInterface` binding on macOS 27.2.1. |
| **Report Reference Descriptor (`0x2908`)** | Public `CBDescriptor.h` only documents `0x2901` and `0x2904` for `CBMutableDescriptor`, whereas multi-report HOGP requires `0x2908` (`[ReportID, ReportType]`). | Verify runtime acceptance of `00002908-...` vs. single-report layout on current iOS. |
| **Device Information Service (`0x180A`) & PnP ID (`0x2A50`)** | iOS already hosts a system-level `0x180A` DIS reporting Apple's BT SIG VID (`0x004C`) + the iPhone's own PID. | Test whether app-level `0000180A-...`/`00002A50-...` is accepted or shadowed by iOS's system DIS. |

#### macOS Driver-Matching Rules (Verified on macOS 27.2.1)

| # | macOS Driver / Bundle | `IOProviderClass` | Exact `IOKitPersonalities` Match | Native Multi-Touch (`MTEventSource`)? |
| :--- | :--- | :--- | :--- | :--- |
| **1** | `AppleUserHIDEventDriver` (`com.apple.AppleUserHIDDrivers.dext`) | `IOHIDInterface` | Generic `DeviceUsagePairs`: Mouse (`0x01/0x02`), Pointer (`0x01/0x01`), Keyboard (`0x01/0x06`), Consumer (`0x0C`), **Digitizer (`0x0D` / `13`)** | **Uncertain for `0x0D/0x05`** — parses `IOHIDDigitizerCollection`, but historically does not unlock Apple's full Trackpad gesture engine. **Test in Probe B.** |
| **2** | `BNBTrackpadDevice` (`AppleBluetoothMultitouch.kext`) | `IOBluetoothL2CAPChannel` (`PSM 17`) | Classic BR/EDR, `VID 0x05AC`, `PID 0x030E` (Magic Trackpad 1) | **Impossible** from stock iOS CoreBluetooth. |
| **3** | `AppleMultitouchTrackpadHIDEventDriver` (`AppleTopCaseDriverV2.kext`) | **`IOHIDInterface`** *(transport-agnostic)* | `VID 76 (0x004C)`, `PID 613 (0x0265)` or `804 (0x0324)`, Usage `0x01/0x02`, plus DM (`0xFF00/0x0B`), Actuator (`0xFF00/0x0D`) & feature handshake → raw MT report `0x31`. | **Yes** (`MTEventSource = true`). **Test PnP ID & binding in Probe C** *(high App Store rejection risk if spoofing Apple PID).* |
| **4** | `AppleMultitouchHIDService` — **`MTUserDevice`** (`AppleMultitouchDriver.kext`) | **`IOHIDInterface`** *(transport-agnostic)* | `DeviceUsagePage 65376 (0xFF60)`, `DeviceUsage 7` (**no VID/PID filter in plist**) | **Unknown** (likely undocumented internal format/gate). **Test in Probe D.** |

---

### 2.2 Track 2: P0/P1 Guaranteed Path — Pure-BLE Companion (`CBL2CAPChannel` + Native macOS Multi-Touch)

If zero-install Probes B–D cannot deliver Full Tier-1 Native Fidelity (or are blocked by App Store rules), a **tiny BLE-only macOS menu-bar companion** gives us **full control of both ends over pure Bluetooth**:

1. **Transport — CoreBluetooth `CBL2CAPChannel` (Pure BLE, Zero Wi-Fi, 100% App Store-Safe):**
   - iPhone publishes a BLE L2CAP CoC PSM (`CBPeripheralManager.publishL2CAPChannel(withEncryption: true)`) and advertises a custom 128-bit service UUID (completely App Store-safe, zero reserved UUID risk).
   - Mac companion connects via `CBCentralManager` → `CBPeripheral.openL2CAPChannel(psm)`, yielding a direct binary `InputStream`/`OutputStream` over BLE with **zero GATT ATT overhead**.
   - **120 Hz Smoothness over 15 ms BLE Intervals:** iPhone ProMotion samples touches at up to 120 Hz (~8.3 ms); packing 2 timestamped compact touch frames (~24–40 B each) per 15 ms BLE connection slot allows the Mac to replay/interpolate smoothly at native display refresh rates with a strict drop-stale-frames policy to prevent buffer bloat.

2. **macOS 27.2.1 Native 1:1 Gesture Injection (Two Candidate Mechanisms — Both SIP-Safe, Zero Kexts):**
   - **Mechanism M1 — `IOHIDEvent` + `CGEventSetHIDEvent` (Accessibility Permission Only):**
     - Legacy macOS utilities (`mac-mouse-fix`, `oomol-lab/dockswipe`) synthesized Spaces/Mission Control/Pinch gestures via private `CGEvent` integer fields (`type 29/30`, subtype `kIOHIDEventTypeDockSwipe = 23`, fields `123/124/132`).
     - **Critical macOS 27+ finding:** Direct raw `CGEvent` integer field setters can fail or cause stuck transitions on macOS 27+. The modern macOS 27+ approach constructs native **`IOHIDEvent`** structures (precise pixel scroll with phases/momentum, magnify/pinch, rotate, dock-swipe) and binds them via **`CGEventSetHIDEvent`**, posted to `kCGSessionEventTap`.
     - **Pros:** Needs only standard Accessibility permission (no Apple-granted virtual HID entitlement); trivial distribution via Homebrew Cask / notarized DMG.
     - **Cons:** Gesture recognition runs in our code; must tune inertial curves & rubber-band physics carefully to feel indistinguishable from Apple's built-in stack; does not appear in *System Settings → Trackpad*.
   - **Mechanism M2 — `IOHIDUserDevice` Virtual Magic Trackpad (Apple Native Driver Stack):**
     - Uses IOKit's user-space `IOHIDUserDeviceCreate` (or DriverKit `IOUserHIDDevice`, SIP remains enabled, no kexts) to expose a virtual HID device matching **`AppleMultitouchTrackpadHIDEventDriver`** (`VID 0x004C`/`0x05AC`, `PID 0x0265` or `0x0324`, report `0x31` multi-touch frames — same pattern proven by `Trackpad-Anything` / `Mavergreen/magic-trackpad2` / `Karabiner-DriverKit-VirtualHIDDevice`).
     - **Pros:** **100% authentic Apple Magic Trackpad experience** — macOS's own `AppleMultitouchDriver` computes cursor acceleration, palm rejection, inertial scrolling, pinch-to-zoom, 3-finger drag, rubber-band Spaces/Mission Control, AND shows the iPhone in **System Settings → Trackpad**!
     - **Cons:** Requires `com.apple.developer.hid.virtual.device` (or DriverKit) entitlement for notarized distribution (on local dev builds, can be tested immediately with Developer signing / entitlement).

---

## 3. Phase 0 Real-Device PoC Plan

We will validate **Track 1 (P2 Zero-Install)** and **Track 2 (P0/P1 Native Multi-Touch Injection)** cleanly and empirically on your physical iPhone + this Mac (macOS 27.2.1).

> **Test Hygiene for Track 1:** Between switching Probes A → B → C → D, **Forget / Remove the iPhone in macOS Bluetooth Settings** so macOS performs a clean GATT Service Discovery and Report Map (`0x2A4B`) fetch.

### 3.1 Track 1 Probes — Zero-Install BLE HOGP (P2 Stretch Check)

| Probe | What It Advertises from iPhone | Key Questions Answered Empirically |
| :--- | :--- | :--- |
| **Probe A (Baseline Composite)** | `00001812-...` HID Service with Relative Mouse (16-bit X/Y, Buttons, Wheel, AC Pan `0x0238`) + Keyboard | Does clean-room 128-bit `0x1812` + `0x2908` pair cleanly on macOS 27.2.1? What is the real BLE report rate (Hz) & latency? |
| **Probe B (Standard PTP `0x0D/0x05`)** | `00001812-...` HID Service with USB-IF Digitizer Touch Pad (`0x0D/0x05`, 5 finger contacts, Contact Count Max `0x55`, Input Mode `0x52`) | Does macOS 27.2.1's `AppleUserHIDEventDriver` turn standard BLE PTP into native 2F inertial scroll, continuous pinch, and 1:1 Spaces/Mission Control? |
| **Probe C (MT2 PnP ID Probe)** | `0000180A-...` DIS + `00002A50-...` PnP ID (`0x004C` / `0x0265` & `0x0324`) + Apple usages (`0x01/0x02`, `0xFF00/0x0B`) | Does iOS's built-in system DIS shadow our `2A50`, or does macOS see `PID 613/804` and bind `AppleMultitouchTrackpadHIDEventDriver`? |
| **Probe D (`MTUserDevice` Probe)** | `00001812-...` HID Service with `Usage Page 0xFF60`, `Usage 0x07` | Does `AppleMultitouchHIDService` attach to a BLE `IOHIDInterface`, and what Feature Reports does macOS request? |

### 3.2 Track 2 Probes — P0/P1 BLE Companion + Native Multi-Touch Injection (macOS 27.2.1)

| Probe | What It Tests | Key Questions Answered Empirically |
| :--- | :--- | :--- |
| **Probe M0 (`CBL2CAPChannel` Link)** | iPhone `CBPeripheralManager.publishL2CAPChannel` ↔ Mac `CBCentralManager` + `openL2CAPChannel` streaming live 120 Hz `UITouch` frames | Real round-trip latency, packet cadence (Hz), jitter, reconnect speed, and zero-Wi-Fi reliability. |
| **Probe M1 (`IOHIDEvent` + `CGEventSetHIDEvent`)** | Tiny Mac Swift/Obj-C PoC injecting native `IOHIDEvent` scroll (with phases/momentum), magnify (pinch), and dock-swipe (Spaces/Mission Control) via Accessibility | Does `IOHIDEvent` + `CGEventSetHIDEvent` deliver glitch-free 1:1 rubber-band Spaces, Mission Control, pinch-zoom, and inertial scroll on **macOS 27.2.1**? |
| **Probe M2 (`IOHIDUserDevice` Virtual MT2)** | Tiny Mac PoC creating a virtual `IOHIDUserDevice` (`VID 0x004C`/`0x05AC`, `PID 0x0265`) streaming report `0x31` touch frames | Does `AppleMultitouchTrackpadHIDEventDriver` bind to a userspace `IOHIDUserDevice` on macOS 27.2.1, unlock *System Settings → Trackpad*, and drive 100% native Apple gestures? |

---

### 3.3 macOS Verification Commands & Strict Go/No-Go Criteria

On macOS 27.2.1 during every probe run, we will capture:
```bash
ioreg -r -c IOHIDDevice -l | grep -E "Product|VendorID|ProductID|PrimaryUsage|Transport|IOClass|MTEventSource"
hidutil list
```
Plus a lightweight macOS `NSEvent` / `IOHIDEvent` monitor verifying:
1. Smooth 1-finger cursor tracking & Apple-like acceleration
2. Tap-to-click, Taptic click, 2-finger right-click, and **3-finger drag**
3. **Smooth inertial 2-finger vertical & horizontal scroll** (`hasPreciseScrollingDeltas == true` + native `momentumPhase`)
4. **Continuous 1:1 pinch-to-zoom** (`NSEvent.Type.magnify` in Safari / Preview)
5. **Continuous 1:1 rubber-band 3/4-finger Spaces & Mission Control / App Exposé** (tracking finger position smoothly mid-swipe)
6. Sustained report rate (≥ 50–60 Hz over BLE; smooth 120 Hz interpolated feel on Track 2) without stalls or stuck gesture states.

---

## 4. Architecture Decision Tree

```mermaid
flowchart TD
    Start["Phase 0 PoC on Real iPhone + macOS 27.2.1"] --> Track1["Track 1 (P2 Zero-Install Check)<br/>Probes A, B, C, D"]
    Start --> Track2["Track 2 (P0/P1 Guaranteed Path)<br/>Probe M0 (CBL2CAPChannel) + M1 & M2"]

    Track1 --> CheckZero{"Did Probe B, C, or D PASS<br/>Full Tier-1 Native Fidelity?"}
    CheckZero -->|Yes & App Store Safe| WinZero["BEST CASE: Zero-Install Native BLE<br/>(iOS-only App Store + Open-Source)"]
    CheckZero -->|Yes, but PID spoof / private| HybridZero["Evaluate: Open-Source Zero-Install Mode<br/>+ App Store Companion Mode"]
    CheckZero -->|No (Expected)| CommitCompanion["Commit to P0/P1 Path:<br/>iPhone App (App Store) + Tiny BLE Mac Companion"]

    Track2 --> CheckM2{"Does Probe M2 (IOHIDUserDevice MT2)<br/>work cleanly on macOS 27.2.1?"}
    CheckM2 -->|Yes + Entitlement viable| PickM2["PRIMARY ENGINE: Virtual Magic Trackpad<br/>(100% Native AppleMultitouchDriver + Trackpad Settings)"]
    CheckM2 -->|Entitlement/OS blocker| PickM1["PRIMARY ENGINE: IOHIDEvent + CGEventSetHIDEvent<br/>(Accessibility-only, Zero Entitlements, Zero Kexts)"]

    CommitCompanion --> CheckM2
```

---

## 5. Clean-Room & Licensing Guardrails

To keep **itrackpad** cleanly publishable under **MIT or Apache 2.0** and eligible for the **Apple App Store**:
- **Zero code reuse** from AGPL-3.0 repositories (e.g., `jqssun/darwin-bt-remote`) or GPL-2.0 files (`hid-magicmouse.c`, `mac-mouse-fix`).
- All GATT tables, HID descriptors, L2CAP binary framing, and macOS event injection code will be authored from scratch referencing only Bluetooth SIG specs, USB-IF HID Usage Tables, Apple public SDK docs, and our own empirical measurements.

---

## 6. Phase 0 Empirical Results Log (To Be Filled During PoC Run)

### Track 1 — Zero-Install BLE HOGP (P2 Stretch Check)

| Probe | `CBPeripheralManager` Reg | macOS `ioreg` Driver | VID / PID | Rate (Hz) | 1F Cursor | Inertial 2F Scroll | 1:1 Pinch | 1:1 Rubber-Band Spaces/MC | Trackpad Prefs | Verdict |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **A (Composite)** | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ |
| **B (PTP 0x0D/0x05)** | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ |
| **C (MT2 PnP ID)** | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ |
| **D (MTUserDevice)** | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ |

### Track 2 — Pure-BLE Companion + Native macOS Injection (P0/P1 Path)

| Probe | Transport / API | Permissions / Entitlements | Rate & Latency | Inertial 2F Scroll | 1:1 Pinch & Rotate | 1:1 Rubber-Band Spaces/MC | Trackpad Prefs | Verdict |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **M0 (`CBL2CAPChannel`)** | Pure BLE L2CAP CoC (`poc/m0-ble-ios` + `poc/m0-ble-mac`) | Bluetooth permission only (iOS 100% App Store-safe) | **150–202 Hz** sustained (`gaps=0`, `RSSI=-52`, 15ms BLE CI + 120 Hz coalesced touches + 8.3ms Mac micro-pacer) | **PASS** (live on iPhone 15 Pro → Mac mini) | **PASS** | **PASS** (4F Mission Control/Spaces + 3F drag with per-touch-ID release fix) | No (synced via `defaults` + in-app config) | **FULL PASS** — P0/P1 Bluetooth-only Apple Trackpad fidelity proven end-to-end |
| **M1 (`IOHIDEvent` + `SLEventSetIOHIDEvent`)** | Userspace event injection (`poc/m1-event-inject`) | Accessibility only (`AXIsProcessTrusted = true`) | Verified @ 60–83 Hz locally | **PASS** (59/59 precise, 32 momentum, exact `NSEvent` phases) | **PASS** (`magnify` + cancel phase `16` + `rotate` + `smartMagnify` verified in real `NSView`) | **PASS** (Spaces, Mission Control, Show Desktop `motion=3` + mid-swipe cancel; App Exposé & Notification Center via verified discrete APIs) | No | **FULL PASS on macOS 27.2.1** — All Tier-1 and remaining 6 Apple **Trackpad Settings** gestures proven with Accessibility only (SIP enabled, zero kexts, zero restricted entitlements) |
| **M2 (`CoreHID.HIDVirtualDevice` / `IOHIDUserDevice`)** | Virtual HID (`poc/m2-virtual-hid`) | **`com.apple.developer.hid.virtual.device`** (Apple-restricted, provisioning-profile backed) | Blocked without Apple entitlement | Blocked | Blocked | Blocked | Blocked | **BLOCKED on stock SIP-enabled macOS 27.2.1 without Apple-approved entitlement** |

### Empirical Observations (macOS 27.2.1, Build 26B131, SIP Enabled, Xcode 27.2)

#### Probe M2 (`poc/m2-virtual-hid/main.swift`) — Verified 2026-12-05
1. **SDK Reality:** Both `IOKit/hidsystem/IOHIDUserDevice.h` (`IOHIDUserDeviceCreateWithProperties`) and Swift `CoreHID.HIDVirtualDevice` (macOS 15+) are public in the macOS 27.2 SDK. Header explicitly states: *"In order to create the device, the entitlement `com.apple.developer.hid.virtual.device` is required to validate the source of the device."*
2. **Test 1 — Unentitled binary (`m2-virtual-hid --mode mouse`):**
   - `CoreHID.HIDVirtualDevice(properties:)` returned **`nil`**.
   - Direct `IOHIDUserDeviceCreateWithProperties(...)` returned **`NULL`**.
3. **Test 2 — Ad-hoc signed with `com.apple.developer.hid.virtual.device = true` (`m2-virtual-hid-entitled`):**
   - `codesign` succeeded, embedding `<key>com.apple.developer.hid.virtual.device</key><true/>`.
   - At launch, macOS 27.2.1 AMFI immediately terminated the process with **`SIGKILL` (`EXIT_CODE=137`)** because the restricted entitlement is not backed by an Apple-issued provisioning profile.
4. **Architectural Implication for Open-Source + Distribution:**
   - M2 **cannot** be built/run locally on a stock SIP-enabled Mac by any developer or open-source contributor without either (a) obtaining Apple's special-access entitlement approval (`developer.apple.com/contact/request/system-extension/` — which also restricts third-party builds to the approved team's signed binary), or (b) disabling SIP/AMFI (`amfi_get_out_of_my_way=1`), which violates normal end-user / contributor workflows.
   - Even after Apple entitlement approval, binding `AppleMultitouchTrackpadHIDEventDriver` (`VID 0x004C / PID 0x0265`) remains an unverified hypothesis until an entitled binary can actually activate `HIDVirtualDevice`.

#### Probe M1 (`poc/m1-event-inject/main.swift`) — Verified 2026-12-05 on macOS 27.2.1
1. **Runtime Symbol Verification (`dlsym` on macOS 27.2.1):**
   - **Disproved hypothesis:** `CGEventSetHIDEvent`, `CGEventSetIOHIDEvent`, `CGEventCreateFromIOHIDEvent`, and `SLEventCreateWithIOHIDEvent` do **not** exist at runtime on macOS 27.2.1 (`false`).
   - **Verified working symbols (present in `RTLD_DEFAULT` & `SkyLight`):**
     - Bridge: **`SLEventSetIOHIDEvent`** + **`CGEventCopyIOHIDEvent`**
     - Constructors: `IOHIDEventCreate`, `IOHIDEventCreateScrollEvent`, `IOHIDEventCreateScaleEvent`, `IOHIDEventCreateRotationEvent`, `IOHIDEventCreateDockSwipeEvent`, `IOHIDEventCreateNavigationSwipeEvent`, `IOHIDEventCreateForceEvent`, `IOHIDEventCreateZoomToggleEvent`
     - Mutators: `IOHIDEventSetPhase`, `IOHIDEventSetScrollMomentum`, `IOHIDEventSetFloatValue`, `IOHIDEventSetIntegerValue`, `IOHIDEventSetSenderID`
2. **WindowServer Loopback & Real AppKit `NSView` Verification (`--test self-verify` & `--test verify-appkit`):**
   - Posting to **`.cghidEventTap`** (not `.cgSessionEventTap`) is required so injected events traverse the full WindowServer HID pipeline.
   - **`scrollWheel(with:)` — PASS:** Real `NSView` received **59/59** events with `hasPreciseScrollingDeltas = true`, **32** momentum events, exact Apple phases `[1 (Began), 4 (Changed), 8 (Ended), 0 (Momentum)]`.
   - **`magnify(with:)` (Continuous 1:1 Pinch + Mid-Gesture Cancel) — PASS:** Real `NSView` received **44** native `NSEvent.EventType.magnify` events (`totalMagnification = 1.0000`) with exact phases `[1 (Began), 4 (Changed), 8 (Ended)]` followed by `[1 (Began), 4 (Changed), 16 (Cancelled)]`.
   - **`rotate(with:)` (Continuous 1:1 Rotate) — PASS:** Real `NSView` received **22** native `NSEvent.EventType.rotate` events (`totalDegrees = 40.00`) with exact phases `[1 (Began), 4 (Changed), 8 (Ended)]`.
3. **DockSwipe Verification (`--test verify-real-dock`) — FULL PASS on macOS 27.2.1:**
   - Captured a real 4-finger Mission Control and Spaces swipe from `AppleMultitouchDevice` on **Jason's MBP** (`macOS 26.6.2`), revealing the exact native macOS DockSwipe format:
     - `cgType = 30`, `f110 = 23` (`kIOHIDEventTypeDockSwipe`), `f123 = motion` (`1` horiz / `2` vert), `f165 = motion`
     - `f132 = phase`, `f134 = phase` (phase mirror, not mask), `f136 = 1`, `f138 = 3` (`Flavor = 3`)
     - Cumulative `Progress` (`f124 = -cumProgress`, `IOHIDEvent.Progress = +cumProgress`), per-frame deltas (`f125 = -dx`, `f126 = -dy`, `IOHIDEvent.X = dx`, `IOHIDEvent.Y = dy`)
     - On `Ended (4)`: `f129 = -vel`, `f130 = -vel` + child **`Velocity`** `IOHIDEvent` (`IOHIDEventCreateVelocityEvent` appended via `IOHIDEventAppendEvent`)
     - For horizontal Spaces: `Mask` (`4` left / `8` right) set on `Began (1)` only (`f115`, `f117`, `f164`, `IOHIDEvent.Mask`), `0` on subsequent frames.
     - No companion `type = 29` dummy marker needed; `SenderID = 0` works identically to a real HID SenderID.
   - **Empirical Results on macOS 27.2.1 Mac mini (`--test verify-real-dock`):**
     - **R1 (`.cghidEventTap`, `SLEventSetIOHIDEvent` + child `Velocity`, `sid=0`, COMMIT):** **PASS** — `Dock#65 L=20` Mission Control overlay opened and windows shrank to Mission Control thumbnails (`newWindows=15, dockAdded=1`); cleanly restored with Escape.
     - **R2 (`.cgSessionEventTap`, `SLEventSetIOHIDEvent` + child `Velocity`, `sid=0`, COMMIT):** **PASS** (`newWindows=15, dockAdded=1`).
     - **R3 (`.cghidEventTap`, `SLEventSetIOHIDEvent` + child `Velocity`, `sid=0x10005f999`, COMMIT):** **PASS** (`newWindows=15, dockAdded=1`).
     - **R4 (`.cghidEventTap`, NO `SLEventSetIOHIDEvent` control, COMMIT):** **FAIL (`newWindows=0, dockAdded=0`)** — direct A/B proof that macOS 27.2.1 strictly requires `SLEventSetIOHIDEvent` for DockSwipe!
     - **R5 (`.cghidEventTap`, `SLEventSetIOHIDEvent`, CANCEL mid-swipe):** **PASS** — mid-swipe showed live Mission Control transition (`midNew=12, dock=1`), and sending `kIOHIDEventPhaseCancelled (8)` cleanly rubber-banded back to desktop (`afterCancel dock=0`) with zero stuck state!

#### Remaining 6 Apple Trackpad Settings Gestures (`poc/m1-event-inject/verify_six_gestures.swift`) — Verified 2026-12-06 on macOS 27.2.1
Verified on unlocked Mac mini (`macOS 27.2.1`, Build `26B131`; `CGDisplayIsAsleep == 0`, `CGSSessionScreenIsLocked` absent, `AXIsProcessTrusted == true`) using a floating AppKit `NSWindow` (`GestureProbeView`) + secondary window + `CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)`, with known-good `Magnify` as positive control (**12/12 primary checks PASSED**, `post-run hidSystemState flags = 0x20000000`, `post-run openNC = 0`):

| Control / Gesture | Tested Mechanism | Measured Result | Verdict |
| :--- | :--- | :--- | :--- |
| **Control: Magnify** | `f55=29, f110=8` (`Began -> Changed -> Ended`) + `IOHIDEventCreateScaleEvent` via `SLEventSetIOHIDEvent` | `magnifyCount = 3` in `NSView.magnify(with:)` | **PASS** |
| **1. Smart zoom** (2F double-tap) | `f55=29, f110=22, f132=0` + `IOHIDEventCreateZoomToggleEvent` via `SLEventSetIOHIDEvent` | `[(type: 32, phase: 0)]` in `NSView.smartMagnify(with:)` (A/B NO-HID = `1`; negative raw `f55=32` = `0`) | **PASS (Native HID)** |
| **2. Look up & data detectors** (3F tap) | `Ctrl+Cmd+D` (`vk=2`, `[.maskControl, .maskCommand]`) with `.flagsChanged` clear | `quickLook = [33]` in `NSView.quickLook(with:)`, `keyDownLeak = 0` | **PASS (Discrete Shortcut → Native `quickLook`)** |
| **2a. Look up A/B (Force / Raw)** | `IOHIDEventCreateForceEvent` (`f55=29, f110=32`) & raw `f55=33` | `quickLookCallbacks = 0`, `pressureCallbacks = 2` | **FAIL (Rejected)** |
| **3. Swipe between pages** (3F horizontal) | Single discrete `f55=29, f110=16, f115=4/8, f123=1, f124=1.0, f132=0` + `IOHIDEventCreateNavigationSwipeEvent` | Left (`mask=4`): `1` callback `(dx:1.0, dy:0.0, ph:0)`; Right (`mask=8`): `1` callback `(dx:-1.0, dy:0.0, ph:0)` | **PASS (Native HID, Single-Fire)** |
| **3a. Page swipe A/B pitfalls** | Orphan `phase=4` (`Ended`) / 3-phase `Began->Changed->Ended` | Orphan `Ended`: `0` (dropped); 3-phase: `3` callbacks (multi-fires) | **FAIL (Pitfall)** |
| **4. App Exposé** (3F/4F swipe down) | `CoreDockSendNotification("com.apple.expose.front.awake", nil)` (primary); `Ctrl+Down` (`vk=125`, `[.maskControl, .maskSecondaryFn]`) (fallback) | Primary added `Dock#65(L20)` + 4 `WindowManager` windows, `restored=true`; Fallback added `Dock#65(L20)` + 4 `WindowManager` windows, `restored=true` | **PASS (Discrete CoreDock + Fallback)** |
| **4a. App Exposé A/B (`DockSwipe`)** | Continuous downward `DockSwipe` (`motion=2`, `mask=2`, `cumProgress -0.01 -> -0.57`) with `com.apple.dock showAppExposeGestureEnabled` unset (`nil`) | `added = 0, movedL0 = 0` | **FAIL when Dock pref unset** |
| **5. Show Desktop** (4F spread) | Continuous 1:1 `DockSwipe` (`motion=3, mask=0, flavor=3`) + child `Velocity`; fallbacks `CoreDockSendNotification("com.apple.showdesktop.awake", nil)` & `Fn+F11` (`vk=103, .maskSecondaryFn`) | Mid-cancel: `midMovedL0=11 -> afterCancelMovedL0=0`; Commit + Reverse pinch-in: `committedMovedL0=11 -> afterReverseMovedL0=0`; Both fallbacks: `movedL0=11, restored=true` (bare `F11` = `0`) | **PASS (Continuous 1:1 + Cancel + Fallbacks)** |
| **6. Notification Center** (2F left from right edge) | `Fn+N` (`vk=45`, `flags = .maskSecondaryFn`) with `.flagsChanged` clear | Opened `Notification Center#30(L23 "Notification Center")`, `keyDownLeak = 0`, second `Fn+N` closed cleanly (`afterClose = 0`) | **PASS (Public `CGEvent` Discrete Toggle)** |
| **6a. Notification Center A/B** | `DockSwipe` (`motion=1, mask=8`), `FluidTouchGesture` (`f110=27`), `CoreDockSendNotification` (`notificationcenterui.show` / `dock.notificationcenter`), `IOHIDEventCreateSymbolicHotKeyEvent(163)` | `DockSwipe=0`, `FluidTouch=0`, `CoreDock=0`, `SHK163(enabled=false)=0` (`NotificationCenter.app` uses `MTTGestureBackEnd`; System Events `ControlCenter` menu bar returns `-1719` because macOS 27.2.1 moved menu extras to `MenuBarAgent`) | **FAIL (Rejected)** |

##### Exact Verified Payloads & Implementation Guardrails for `iTrackpad Desktop` v1.0
1. **Smart zoom:** Post `CGEvent` (`f55 = 29`, `f110 = 22`, `f132 = 0`) with `IOHIDEventCreateZoomToggleEvent(kCFAllocatorDefault, mach_absolute_time(), 0)` attached via `SLEventSetIOHIDEvent` to `.cghidEventTap`. Do not set `f55 = 32` directly (dropped).
2. **Look up & data detectors:** Post `Ctrl+Cmd+D` (`vk = 2`, `[.maskControl, .maskCommand]`) followed by `CGEvent(type: .flagsChanged, flags: [])` after `keyUp` (see #6 below; avoid pre-`keyDown` `.flagsChanged`). WindowServer dispatches `NSEvent.EventType.quickLook` (`33`) directly to `NSView.quickLook(with:)` without leaking `keyDown`. Note: `NSEvent.phase` throws `NSInternalInconsistencyException` on type `33`.
3. **Swipe between pages (3F horizontal):** Post a single discrete `CGEvent` (`f55 = 29`, `f110 = 16`, `f115 = mask`, `f123 = 1`, `f124 = 1.0`, **`f132 = 0`**) with `IOHIDEventCreateNavigationSwipeEvent(kCFAllocatorDefault, mach_absolute_time(), UInt32(mask), 1, 1.0, 0)` (HID phase left `0`) via `SLEventSetIOHIDEvent` (`mask = 4` → `deltaX = +1.0` left, `mask = 8` → `deltaX = -1.0` right). Never send `f132 = 4` alone (dropped) or multi-frame `Began -> Changed -> Ended` (fires `swipe(with:)` once per event). The 2F fluid page-swipe option continues to use precise horizontal 2F scroll.
4. **App Exposé:** Call dynamically resolved `CoreDockSendNotification("com.apple.expose.front.awake" as CFString, nil)` (bypasses unset `com.apple.dock showAppExposeGestureEnabled` on Mac mini without mutating user Dock defaults), with `Ctrl+Down` (`vk = 125`, `[.maskControl, .maskSecondaryFn]`) as fallback. Do **not** rely on downward `DockSwipe` (`motion = 2`) when `showAppExposeGestureEnabled` is unset.
5. **Show Desktop:** Use the same MacBook-captured continuous 1:1 `DockSwipe` structure as Spaces/Mission Control with `motion = 3`, `mask = 0`, `flavor = 3`: positive `cumProgress` (`+0.01 -> +0.76`) + `Ended (4, vel = +3.5)` to spread open, `phase = 8 (Cancelled, vel = 0.0)` to rubber-band back on cancel, and negative `cumProgress` (`-0.01 -> -0.76`) + `Ended (4, vel = -3.5)` to pinch back in. Discrete fallbacks: `CoreDockSendNotification("com.apple.showdesktop.awake" as CFString, nil)` and `Fn+F11` (`vk = 103`, `.maskSecondaryFn` — bare `F11` fails).
6. **Notification Center:** Post `Fn+N` (`vk = 45`, `flags = .maskSecondaryFn`) to `.cghidEventTap`. **Critical modifier-latch rule for all synthesized keyboard shortcuts (`Ctrl+Cmd+D`, `Fn+N`, `Ctrl+Down`, `Fn+F11`):** always follow `keyDown`/`keyUp` with `CGEvent(type: .flagsChanged, flags: [])` after `keyUp` so `CGEventSource.flagsState(.hidSystemState)` never latches modifier bits — do **not** emit a pre-`keyDown` `.flagsChanged`, which intermittently auto-dismisses Notification Center on `Fn+N`.

### Next Step
- **All Phase 0 M0/M1 gesture targets (including all 6 remaining Trackpad Settings controls) are PROVEN on macOS 27.2.1.** Proceed to building the production `Packages/iTrackpadProtocol`, `Apps/iTrackpad`, and `Apps/iTrackpadDesktop` modules.
