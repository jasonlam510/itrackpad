// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import Observation
import ServiceManagement

/// Registration state of **iTrackpad Desktop** as a macOS Login Item (`SMAppService`).
public enum LaunchAtLoginStatus: String, Sendable, Equatable, Hashable, CaseIterable {
    case enabled
    case notRegistered
    case requiresApproval
    case notFound

    /// Maps `SMAppService.Status` into ``LaunchAtLoginStatus``.
    public init(serviceStatus: SMAppService.Status) {
        switch serviceStatus {
        case .enabled:
            self = .enabled
        case .notRegistered:
            self = .notRegistered
        case .requiresApproval:
            self = .requiresApproval
        case .notFound:
            self = .notFound
        @unknown default:
            self = .notFound
        }
    }
}

/// Errors thrown when interacting with macOS Login Item registration.
public enum LaunchAtLoginError: LocalizedError, Sendable, Equatable {
    case requiresAppBundle

    public var errorDescription: String? {
        switch self {
        case .requiresAppBundle:
            return "Launch at Login requires running iTrackpad Desktop from an installed .app bundle."
        }
    }
}

/// Injectable Login Item registration backend for testable Launch at Login control.
public protocol LaunchAtLoginService: Sendable {
    var status: LaunchAtLoginStatus { get }
    func register() throws
    func unregister() throws
}

/// Live `SMAppService.mainApp` backend that guards safely when run outside a `.app` bundle.
public struct SystemLaunchAtLoginService: LaunchAtLoginService {
    private let isPackagedAppBundle: @Sendable () -> Bool

    /// Creates a production Login Item service backed by `SMAppService.mainApp` when bundled as a `.app`.
    public init(
        isPackagedAppBundle: @escaping @Sendable () -> Bool = {
            Bundle.main.bundleURL.pathExtension.lowercased() == "app"
                && Bundle.main.bundleIdentifier != nil
        }
    ) {
        self.isPackagedAppBundle = isPackagedAppBundle
    }

    public var status: LaunchAtLoginStatus {
        guard isPackagedAppBundle() else {
            return .notFound
        }
        return LaunchAtLoginStatus(serviceStatus: SMAppService.mainApp.status)
    }

    public func register() throws {
        guard isPackagedAppBundle() else {
            throw LaunchAtLoginError.requiresAppBundle
        }
        try SMAppService.mainApp.register()
    }

    public func unregister() throws {
        guard isPackagedAppBundle() else {
            throw LaunchAtLoginError.requiresAppBundle
        }
        try SMAppService.mainApp.unregister()
    }
}

/// Observable controller backing the `Launch at Login` toggle in **About**.
@MainActor
@Observable
public final class LaunchAtLoginController {
    /// Current Login Item registration state.
    public private(set) var status: LaunchAtLoginStatus

    /// Most recent error message from `register()` or `unregister()`, if any.
    public private(set) var lastErrorMessage: String?

    /// Whether Launch at Login is actively enabled (`status == .enabled`).
    public var isEnabled: Bool {
        status == .enabled
    }

    /// Whether macOS requires user approval in System Settings -> Login Items.
    public var requiresApproval: Bool {
        status == .requiresApproval
    }

    /// Whether the current binary supports Login Item registration (`status != .notFound`).
    public var isAvailable: Bool {
        status != .notFound
    }

    /// Contextual helper or error text displayed under the `Launch at Login` control.
    public var statusDescription: String? {
        if let lastErrorMessage {
            return lastErrorMessage
        }
        switch status {
        case .requiresApproval:
            return "Requires approval in System Settings → General → Login Items."
        case .notFound:
            return "Run from iTrackpad Desktop.app to enable Launch at Login."
        case .enabled, .notRegistered:
            return nil
        }
    }

    @ObservationIgnored private let service: any LaunchAtLoginService
    @ObservationIgnored private let openLoginItemsHandler: @MainActor () -> Void

    /// Creates a Launch at Login controller using `SystemLaunchAtLoginService` by default.
    public init(
        service: any LaunchAtLoginService = SystemLaunchAtLoginService(),
        openLoginItemsHandler: @escaping @MainActor () -> Void = {
            SMAppService.openSystemSettingsLoginItems()
        }
    ) {
        self.service = service
        self.openLoginItemsHandler = openLoginItemsHandler
        self.status = service.status
    }

    /// Re-reads the current Login Item registration state from macOS.
    public func refresh() {
        status = service.status
        if status == .enabled {
            lastErrorMessage = nil
        }
    }

    /// Registers or unregisters **iTrackpad Desktop** as a Login Item and returns whether the call succeeded.
    @discardableResult
    public func setEnabled(_ enabled: Bool) -> Bool {
        lastErrorMessage = nil
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
            status = service.status
            return true
        } catch {
            status = service.status
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    /// Opens macOS System Settings -> General -> Login Items.
    public func openLoginItemsSettings() {
        openLoginItemsHandler()
    }
}
