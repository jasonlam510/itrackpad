SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

TMPDIR ?= /tmp
DESKTOP_CONFIG ?= release
APP_CONFIG ?= Debug
SIGNING_IDENTITY ?= -
INSTALL_DIR ?= /Applications
DEVICE ?=
TEAM_ID ?=
BUNDLE_ID ?= com.itrackpad.app
IOS_DERIVED_DATA ?= $(TMPDIR)/itrackpad-ios-build

.PHONY: help check lint test test-protocol test-desktop build-desktop bundle-desktop install-desktop build-app devices install-app open-xcode icon clean

help: ## Show available Make targets and overridable variables
	@echo "Available targets:"
	@awk 'BEGIN {FS = ":.*?## "} /^[a-zA-Z0-9_-]+:.*?## / {printf "  %-18s %s\n", $$1, $$2}' $(MAKEFILE_LIST)
	@echo ""
	@echo "Overrides: DESKTOP_CONFIG=$(DESKTOP_CONFIG) APP_CONFIG=$(APP_CONFIG) SIGNING_IDENTITY=$(SIGNING_IDENTITY) DEVICE=<udid|name> TEAM_ID=<team> BUNDLE_ID=$(BUNDLE_ID)"

check: lint test build-desktop build-app ## Run lint, Swift tests, macOS build, and iOS build

lint: ## Validate Info.plist files and desktop bundle shell script syntax
	plutil -lint Apps/iTrackpadDesktop/Resources/Info.plist
	plutil -lint Apps/iTrackpad/iTrackpad/Info.plist
	bash -n Apps/iTrackpadDesktop/Scripts/build-app-bundle.sh

test: test-protocol test-desktop ## Run all Swift test suites

test-protocol: ## Run Packages/iTrackpadProtocol unit tests
	cd Packages/iTrackpadProtocol && TMPDIR="$(TMPDIR)" swift test -Xswiftc -warnings-as-errors

test-desktop: ## Run Apps/iTrackpadDesktop unit tests
	cd Apps/iTrackpadDesktop && TMPDIR="$(TMPDIR)" swift test -Xswiftc -warnings-as-errors

build-desktop: ## Build Apps/iTrackpadDesktop targets (warnings as errors)
	cd Apps/iTrackpadDesktop && TMPDIR="$(TMPDIR)" swift build -Xswiftc -warnings-as-errors

bundle-desktop: ## Build and code-sign iTrackpad Desktop.app bundle (DESKTOP_CONFIG=release|debug)
	TMPDIR="$(TMPDIR)" SIGNING_IDENTITY="$(SIGNING_IDENTITY)" ./Apps/iTrackpadDesktop/Scripts/build-app-bundle.sh "$(DESKTOP_CONFIG)"
	codesign --verify --deep --strict "Apps/iTrackpadDesktop/.build/$(DESKTOP_CONFIG)/iTrackpad Desktop.app"

install-desktop: bundle-desktop ## Build, install to /Applications, and open iTrackpad Desktop
	pkill -x iTrackpadDesktop 2>/dev/null || true
	rm -rf "$(INSTALL_DIR)/iTrackpad Desktop.app"
	cp -R "Apps/iTrackpadDesktop/.build/$(DESKTOP_CONFIG)/iTrackpad Desktop.app" "$(INSTALL_DIR)/"
	open "$(INSTALL_DIR)/iTrackpad Desktop.app"

build-app: ## Compile iOS iTrackpad app without signing checks
	xcodebuild -project Apps/iTrackpad/iTrackpad.xcodeproj -scheme iTrackpad -configuration "$(APP_CONFIG)" -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build

devices: ## List connected/paired Apple devices via CoreDevice
	xcrun devicectl list devices

install-app: ## Build, install, and launch iTrackpad on a connected iPhone (DEVICE=, TEAM_ID=, BUNDLE_ID=)
	@set -euo pipefail; \
	TARGET_DEVICE="$(DEVICE)"; \
	if [[ -z "$$TARGET_DEVICE" ]]; then \
		TARGET_DEVICE="$$(xcrun devicectl list devices --json-output - 2>/dev/null | python3 -c 'import json, sys; data = json.load(sys.stdin); devices = data.get("result", {}).get("devices", []); matches = [hw.get("udid") or d.get("identifier") or "" for d in devices for p in [d.get("properties", {})] for hw in [p.get("hardware") or d.get("hardwareProperties") or {}] for conn in [p.get("connection") or d.get("connectionProperties") or {}] if hw.get("deviceType") == "iPhone" and hw.get("reality") == "physical" and conn.get("pairingState") == "paired"]; matches = [m for m in matches if m]; print(matches[0]) if len(matches) == 1 else sys.exit(1)')" || { \
			echo "Error: Could not auto-select a single paired physical iPhone." >&2; \
			echo "Run 'make devices' and pass DEVICE=<udid-or-name> (e.g. make install-app DEVICE=... TEAM_ID=...)." >&2; \
			exit 1; \
		}; \
	fi; \
	XCODE_ARGS=(-project Apps/iTrackpad/iTrackpad.xcodeproj -scheme iTrackpad -configuration "$(APP_CONFIG)" -destination 'generic/platform=iOS' -derivedDataPath "$(IOS_DERIVED_DATA)" -allowProvisioningUpdates PRODUCT_BUNDLE_IDENTIFIER="$(BUNDLE_ID)"); \
	if [[ -n "$(TEAM_ID)" ]]; then \
		XCODE_ARGS+=(DEVELOPMENT_TEAM="$(TEAM_ID)"); \
	fi; \
	xcodebuild "$${XCODE_ARGS[@]}" build; \
	APP_PATH="$(IOS_DERIVED_DATA)/Build/Products/$(APP_CONFIG)-iphoneos/iTrackpad.app"; \
	xcrun devicectl device install app --device "$$TARGET_DEVICE" "$$APP_PATH"; \
	xcrun devicectl device process launch --device "$$TARGET_DEVICE" "$(BUNDLE_ID)"

open-xcode: ## Open the iOS Xcode project
	open Apps/iTrackpad/iTrackpad.xcodeproj

icon: ## Regenerate AppIcon.icns and README assets/icon.png
	TMPDIR="$(TMPDIR)" swift Apps/iTrackpadDesktop/Scripts/generate-app-icon.swift
	sips -s format png -z 256 256 Apps/iTrackpadDesktop/Resources/AppIcon.icns --out assets/icon.png >/dev/null

clean: ## Remove local SwiftPM and iOS build artifacts
	rm -rf Packages/iTrackpadProtocol/.build Apps/iTrackpadDesktop/.build "$(IOS_DERIVED_DATA)"
