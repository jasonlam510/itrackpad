// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import os
import ServiceManagement
import Testing
@testable import iTrackpadDesktopUI

private enum MockLaunchError: LocalizedError, Sendable {
    case permissionDenied(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied(let detail):
            return detail
        }
    }
}

private final class MockLaunchAtLoginService: LaunchAtLoginService, @unchecked Sendable {
    private struct State: Sendable {
        var status: LaunchAtLoginStatus
        var nextRegisterStatus: LaunchAtLoginStatus?
        var registerError: (any Error)?
        var unregisterError: (any Error)?
        var registerCount = 0
        var unregisterCount = 0
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(initialStatus: LaunchAtLoginStatus = .notRegistered) {
        self.lock = OSAllocatedUnfairLock(initialState: State(status: initialStatus))
    }

    var status: LaunchAtLoginStatus {
        lock.withLock { $0.status }
    }

    var registerCount: Int {
        lock.withLock { $0.registerCount }
    }

    var unregisterCount: Int {
        lock.withLock { $0.unregisterCount }
    }

    func setStatus(_ newStatus: LaunchAtLoginStatus) {
        lock.withLock { $0.status = newStatus }
    }

    func setNextRegisterStatus(_ newStatus: LaunchAtLoginStatus?) {
        lock.withLock { $0.nextRegisterStatus = newStatus }
    }

    func setRegisterError(_ error: (any Error)?) {
        lock.withLock { $0.registerError = error }
    }

    func setUnregisterError(_ error: (any Error)?) {
        lock.withLock { $0.unregisterError = error }
    }

    func register() throws {
        try lock.withLock { state in
            state.registerCount += 1
            if let error = state.registerError {
                throw error
            }
            state.status = state.nextRegisterStatus ?? .enabled
        }
    }

    func unregister() throws {
        try lock.withLock { state in
            state.unregisterCount += 1
            if let error = state.unregisterError {
                throw error
            }
            state.status = .notRegistered
        }
    }
}

@Suite("LaunchAtLoginController")
@MainActor
struct LaunchAtLoginControllerTests {
    @Test("Toggles Launch at Login enable/disable state via LaunchAtLoginService")
    func toggleEnableAndDisable() {
        let service = MockLaunchAtLoginService(initialStatus: .notRegistered)
        let controller = LaunchAtLoginController(service: service, openLoginItemsHandler: {})

        #expect(controller.status == .notRegistered)
        #expect(controller.isEnabled == false)
        #expect(controller.isAvailable == true)
        #expect(controller.statusDescription == nil)

        let enabledResult = controller.setEnabled(true)
        #expect(enabledResult == true)
        #expect(service.registerCount == 1)
        #expect(controller.status == .enabled)
        #expect(controller.isEnabled == true)
        #expect(controller.lastErrorMessage == nil)

        let disabledResult = controller.setEnabled(false)
        #expect(disabledResult == true)
        #expect(service.unregisterCount == 1)
        #expect(controller.status == .notRegistered)
        #expect(controller.isEnabled == false)
    }

    @Test("Handles requiresApproval state and Login Items settings action")
    func requiresApprovalFlow() {
        let service = MockLaunchAtLoginService(initialStatus: .notRegistered)
        service.setNextRegisterStatus(.requiresApproval)
        var openedSettingsCount = 0

        let controller = LaunchAtLoginController(
            service: service,
            openLoginItemsHandler: { openedSettingsCount += 1 }
        )

        #expect(controller.setEnabled(true) == true)
        #expect(controller.status == .requiresApproval)
        #expect(controller.isEnabled == false)
        #expect(controller.requiresApproval == true)
        #expect(controller.statusDescription?.contains("Login Items") == true)

        controller.openLoginItemsSettings()
        #expect(openedSettingsCount == 1)

        service.setStatus(.enabled)
        controller.refresh()
        #expect(controller.isEnabled == true)
        #expect(controller.requiresApproval == false)
        #expect(controller.statusDescription == nil)
    }

    @Test("Propagates errors cleanly and handles unbundled CLI execution safely")
    func errorPropagationAndUnbundledCLI() throws {
        let service = MockLaunchAtLoginService(initialStatus: .notRegistered)
        service.setRegisterError(MockLaunchError.permissionDenied("Operation not permitted"))
        let controller = LaunchAtLoginController(service: service, openLoginItemsHandler: {})

        #expect(controller.setEnabled(true) == false)
        #expect(controller.isEnabled == false)
        #expect(controller.lastErrorMessage == "Operation not permitted")
        #expect(controller.statusDescription == "Operation not permitted")

        let cliService = SystemLaunchAtLoginService(isPackagedAppBundle: { false })
        #expect(cliService.status == .notFound)

        let cliController = LaunchAtLoginController(service: cliService, openLoginItemsHandler: {})
        #expect(cliController.isAvailable == false)
        #expect(cliController.statusDescription?.contains(".app") == true)
        #expect(cliController.setEnabled(true) == false)
        #expect(cliController.lastErrorMessage == LaunchAtLoginError.requiresAppBundle.errorDescription)

        #expect(LaunchAtLoginStatus(serviceStatus: .enabled) == .enabled)
        #expect(LaunchAtLoginStatus(serviceStatus: .notRegistered) == .notRegistered)
        #expect(LaunchAtLoginStatus(serviceStatus: .requiresApproval) == .requiresApproval)
        #expect(LaunchAtLoginStatus(serviceStatus: .notFound) == .notFound)
    }
}
