// Copyright (c) 2026 iTrackpad contributors. MIT License.

import SwiftUI
import UIKit
import iTrackpadProtocol

/// Enforces the active 90° or 270° landscape orientation lock at the UIApplication window level.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationMask: UIInterfaceOrientationMask = LandscapeOrientation.landscape270.interfaceOrientationMask

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.orientationMask
    }
}

/// Entry point for the clean-room MIT iTrackpad iOS App Store application.
@main
struct iTrackpadApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
