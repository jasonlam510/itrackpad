// Copyright (c) 2026 iTrackpad contributors. MIT License.

import AppKit
import SwiftUI
import iTrackpadDesktopUI

/// Configures **iTrackpad Desktop** as a menu bar accessory application without a Dock icon.
@MainActor
final class DesktopAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

/// Entry point for the clean-room MIT **iTrackpad Desktop** macOS menu bar application.
@main
struct iTrackpadDesktopApp: App {
    @NSApplicationDelegateAdaptor(DesktopAppDelegate.self) private var appDelegate
    @State private var controller: DesktopAppController

    init() {
        let desktopController = DesktopAppController(
            closedPollInterval: .seconds(5),
            observeAppTermination: true
        )
        desktopController.start()
        _controller = State(initialValue: desktopController)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(controller: controller)
        } label: {
            Image(systemName: controller.isConnected ? "hand.tap.fill" : "hand.tap")
                .accessibilityLabel(
                    controller.isConnected
                        ? "iTrackpad Desktop (Connected)"
                        : "iTrackpad Desktop (Disconnected)"
                )
        }
        .menuBarExtraStyle(.window)
    }
}
