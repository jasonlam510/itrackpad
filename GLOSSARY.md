# iTrackpad

iTrackpad turns an iPhone into a Bluetooth-only multi-touch trackpad for macOS with native Apple Magic Trackpad feel and settings parity.

## Language

**iTrackpad**:
The iPhone application that turns the phone's screen into a wireless multi-touch **Touch Surface** for a Mac.
_Avoid_: mobile app, iOS client, phone app

**iTrackpad Desktop**:
The macOS menu bar application that pairs with **iTrackpad**, translates **Touch Frames** into macOS pointer and gesture input, and hosts **Trackpad Settings**.
_Avoid_: Mac helper, helper app, host daemon, receiver

**Touch Surface**:
The full-screen landscape trackpad area inside **iTrackpad** that captures multi-finger contacts and delivers haptic feedback.
_Avoid_: canvas, pad view, trackpad view

**Touch Frame**:
A single timestamped snapshot of all active finger contacts on the **Touch Surface**, streamed from **iTrackpad** to **iTrackpad Desktop**.
_Avoid_: touch packet, input report

**Trackpad Settings**:
The Apple-Trackpad-style preference set owned by **iTrackpad Desktop** and presented inside the `Configuration` section of its menu bar popover across three tabs (`Point & Click`, `Scroll & Zoom`, `More Gestures`).
_Avoid_: config, settings window, preferences pane

**Device Preferences**:
The subset of **Trackpad Settings** that control behavior on the iPhone itself (such as haptic feedback, click strength, and landscape orientation), synced from **iTrackpad Desktop** to **iTrackpad**.
_Avoid_: mobile settings, client config

**Paired iPhone**:
An iPhone running **iTrackpad** that the user has explicitly trusted from **iTrackpad Desktop** and that is eligible for automatic reconnection.
_Avoid_: connected phone, peripheral, remote device
