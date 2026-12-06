# iTrackpad Desktop Owns All Trackpad Settings

All **Trackpad Settings** live exclusively in **iTrackpad Desktop**'s menu bar popover (modeled on macOS System Settings → Trackpad) and are stored locally on the Mac, while **iTrackpad** exposes no settings screen—only syncing iPhone-side **Device Preferences** (haptics, click strength, landscape orientation) over the Bluetooth channel.

## Considered Options

- **Settings screen inside iTrackpad (iOS)**: Rejected because duplicating Apple's three-tab Trackpad Settings onto a cramped landscape touch surface adds clutter, risks accidental touches during trackpad use, and breaks the mental model of a hardware Magic Trackpad configured from the Mac.
- **Reading/writing macOS System Settings directly**: Rejected as the live store because Macs without an attached Apple Trackpad (such as a Mac mini) leave native trackpad preference keys unset and hide the Trackpad pane; instead, **iTrackpad Desktop** seeds its own store once from any existing macOS defaults on first launch.

## Consequences

- **iTrackpad** remains a minimal full-screen **Touch Surface** with only its status overlay bar (including an icon-only orientation flip synced with the Mac) and a first-launch onboarding dialog.
- The Bluetooth L2CAP channel must be bidirectional so **iTrackpad Desktop** can push **Device Preferences** on connect and on every change, and reflect orientation flips triggered from the phone's overlay icon.
