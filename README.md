<img src="assets/icon.png" width="64" height="64" alt="iTrackpad">

# itrackpad

Created in [T3 Code](https://t3.codes).

## Development

### Prerequisites

- **Mac:** macOS 14.0+ with Xcode and the Swift 6 toolchain installed
- **iPhone:** iOS 16.0+ with **Settings → Privacy & Security → Developer Mode** enabled for local device builds

### Make Commands

Run `make` (or `make help`) from the repository root to list all targets:

| Command | Description |
|---|---|
| `make help` | Print available targets and variable overrides |
| `make check` | Run `lint`, `test`, `build-desktop`, and `build-app` |
| `make lint` | Validate both `Info.plist` files and `build-app-bundle.sh` syntax |
| `make test` | Run all Swift test suites (`test-protocol` and `test-desktop`) |
| `make test-protocol` | Run `Packages/iTrackpadProtocol` unit tests (`-warnings-as-errors`) |
| `make test-desktop` | Run `Apps/iTrackpadDesktop` unit tests (`-warnings-as-errors`) |
| `make build-desktop` | Build `Apps/iTrackpadDesktop` targets (`-warnings-as-errors`) |
| `make bundle-desktop` | Build and code-sign `iTrackpad Desktop.app` (`DESKTOP_CONFIG=release\|debug`) |
| `make install-desktop` | Build, replace `/Applications/iTrackpad Desktop.app`, and launch it |
| `make build-app` | Compile the iOS `iTrackpad` target (`generic/platform=iOS`, unsigned) |
| `make devices` | List connected/paired Apple devices via `xcrun devicectl` |
| `make install-app` | Build, install, and launch `iTrackpad` on a connected physical iPhone |
| `make open-xcode` | Open `Apps/iTrackpad/iTrackpad.xcodeproj` in Xcode |
| `make icon` | Regenerate `Apps/iTrackpadDesktop/Resources/AppIcon.icns` and `assets/icon.png` |
| `make clean` | Remove `.build` and iOS temporary build directories |

### Local Install & Run Examples

**Install iTrackpad Desktop on macOS:**

```bash
make install-desktop
# Optional: preserve Accessibility permissions across rebuilds with a persistent signing cert
make install-desktop SIGNING_IDENTITY="Apple Development: Your Name (TEAMID)"
```

**Install and launch iTrackpad on your iPhone:**

```bash
# Auto-selects your connected paired iPhone when only one is attached:
make install-app TEAM_ID=YOUR_TEAM_ID BUNDLE_ID=com.yourname.itrackpad.app

# Or specify a device UDID/name explicitly (discover via `make devices`):
make install-app DEVICE=<udid-or-name> TEAM_ID=YOUR_TEAM_ID BUNDLE_ID=com.yourname.itrackpad.app

# Or open in Xcode and press ⌘R:
make open-xcode
```

**Verify everything before committing:**

```bash
make check
```
