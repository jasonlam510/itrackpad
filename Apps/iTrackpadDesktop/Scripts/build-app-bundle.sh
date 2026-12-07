#!/usr/bin/env bash
# Copyright (c) 2026 iTrackpad contributors. MIT License.

set -euo pipefail

CONFIGURATION="${1:-release}"
case "$CONFIGURATION" in
    debug|release)
        ;;
    *)
        echo "Usage: $0 [debug|release]" >&2
        exit 1
        ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
INFO_PLIST="$PACKAGE_DIR/Resources/Info.plist"
APP_ICON="$PACKAGE_DIR/Resources/AppIcon.icns"

if [[ ! -f "$INFO_PLIST" ]]; then
    echo "Missing Info.plist at $INFO_PLIST" >&2
    exit 1
fi

if [[ ! -f "$APP_ICON" ]]; then
    echo "Missing AppIcon.icns at $APP_ICON" >&2
    exit 1
fi

cd "$PACKAGE_DIR"
TMPDIR="${TMPDIR:-/tmp}" swift build -c "$CONFIGURATION" --product iTrackpadDesktop -Xswiftc -warnings-as-errors

BIN_DIR="$(TMPDIR="${TMPDIR:-/tmp}" swift build -c "$CONFIGURATION" --show-bin-path)"
EXECUTABLE_PATH="$BIN_DIR/iTrackpadDesktop"

if [[ ! -x "$EXECUTABLE_PATH" ]]; then
    echo "Built executable not found at $EXECUTABLE_PATH" >&2
    exit 1
fi

APP_BUNDLE="$PACKAGE_DIR/.build/$CONFIGURATION/iTrackpad Desktop.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$EXECUTABLE_PATH" "$MACOS_DIR/iTrackpadDesktop"
cp "$INFO_PLIST" "$CONTENTS_DIR/Info.plist"
cp "$APP_ICON" "$RESOURCES_DIR/AppIcon.icns"
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

codesign --force --deep --sign "${SIGNING_IDENTITY:--}" "$APP_BUNDLE"

echo "Built app bundle: $APP_BUNDLE"
