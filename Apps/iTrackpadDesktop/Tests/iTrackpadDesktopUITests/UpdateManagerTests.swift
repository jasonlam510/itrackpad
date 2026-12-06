// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import os
import Testing
@testable import iTrackpadDesktopUI

private enum MockUpdateError: LocalizedError, Sendable {
    case offline(String)

    var errorDescription: String? {
        switch self {
        case .offline(let reason):
            return reason
        }
    }
}

private final class MockReleaseVersionFetcher: ReleaseVersionFetcher, @unchecked Sendable {
    private struct State: Sendable {
        var result: Result<ReleaseInfo, any Error>
        var fetchCount = 0
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(result: Result<ReleaseInfo, any Error>) {
        self.lock = OSAllocatedUnfairLock(initialState: State(result: result))
    }

    var fetchCount: Int {
        lock.withLock { $0.fetchCount }
    }

    func setResult(_ result: Result<ReleaseInfo, any Error>) {
        lock.withLock { $0.result = result }
    }

    func fetchLatestRelease() async throws -> ReleaseInfo {
        let outcome = lock.withLock { state -> Result<ReleaseInfo, any Error> in
            state.fetchCount += 1
            return state.result
        }
        return try outcome.get()
    }
}

@Suite("UpdateManager")
@MainActor
struct UpdateManagerTests {
    private func makeDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "com.itrackpad.desktop.tests.update.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    @Test("Auto-Update preference defaults to true and persists across reloads")
    func autoUpdatePreferencePersistence() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fetcher = MockReleaseVersionFetcher(
            result: .success(ReleaseInfo(tagName: "v1.0.0", releaseURL: UpdateManager.defaultReleasesPageURL))
        )

        let manager = UpdateManager(userDefaults: defaults, fetcher: fetcher)
        #expect(manager.automaticallyChecksForUpdates == true)

        manager.automaticallyChecksForUpdates = false

        let reloaded = UpdateManager(userDefaults: defaults, fetcher: fetcher)
        #expect(reloaded.automaticallyChecksForUpdates == false)
    }

    @Test("SemanticVersion parses tags and compares releases, pre-releases, and build metadata accurately")
    func semanticVersionComparison() {
        #expect(SemanticVersion("1.0.0") == SemanticVersion("v1.0.0"))
        #expect(SemanticVersion("1.0.0") == SemanticVersion("V1.0"))
        #expect(SemanticVersion("1.0.0")! < SemanticVersion("1.1.0")!)
        #expect(SemanticVersion("1.0.0")! < SemanticVersion("v1.0.1")!)
        #expect(SemanticVersion("1.2.0")! > SemanticVersion("1.1.9")!)
        #expect(SemanticVersion("1.0.0-beta.1")! < SemanticVersion("1.0.0")!)
        #expect(SemanticVersion("1.0.0-beta.2")! < SemanticVersion("1.0.0-beta.10")!)
        #expect(SemanticVersion("1.0.0-1")! < SemanticVersion("1.0.0-alpha")!)
        #expect(SemanticVersion("1.0.0+build.1") == SemanticVersion("1.0.0+build.99"))
        #expect(SemanticVersion("v2.3.4")?.normalizedString == "2.3.4")
        #expect(SemanticVersion("invalid") == nil)
        #expect(SemanticVersion("1.2.3.4") == nil)
        #expect(SemanticVersion("v") == nil)
    }

    @Test("checkForUpdates reports updateAvailable, upToDate, invalid versions, and network errors")
    func checkForUpdatesOutcomes() async {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let releaseURL = URL(string: "https://github.com/jasonlam510/itrackpad/releases/tag/v1.1.0")!
        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        let fetcher = MockReleaseVersionFetcher(
            result: .success(ReleaseInfo(tagName: "v1.1.0", releaseURL: releaseURL))
        )

        let manager = UpdateManager(
            currentVersion: "1.0.0",
            userDefaults: defaults,
            fetcher: fetcher,
            now: { fixedNow }
        )

        await manager.checkForUpdates()
        #expect(manager.status == .updateAvailable(version: "1.1.0", url: releaseURL))
        #expect(manager.lastCheckedAt == fixedNow)

        fetcher.setResult(.success(ReleaseInfo(tagName: "v1.0.0", releaseURL: releaseURL)))
        await manager.checkForUpdates()
        #expect(manager.status == .upToDate)

        fetcher.setResult(.success(ReleaseInfo(tagName: "not-a-semver", releaseURL: releaseURL)))
        await manager.checkForUpdates()
        if case .failed(let message) = manager.status {
            #expect(message.contains("not-a-semver"))
        } else {
            Issue.record("Expected .failed status for invalid remote version")
        }

        fetcher.setResult(.failure(MockUpdateError.offline("Network connection lost")))
        await manager.checkForUpdates()
        #expect(manager.status == .failed("Network connection lost"))
    }

    @Test("checkForUpdatesIfAutomatic respects toggle state and minimum check interval")
    func automaticUpdateCheckGating() async {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let currentTime = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_750_000_000))
        let fetcher = MockReleaseVersionFetcher(
            result: .success(ReleaseInfo(tagName: "v1.0.0", releaseURL: UpdateManager.defaultReleasesPageURL))
        )
        let manager = UpdateManager(
            currentVersion: "1.0.0",
            userDefaults: defaults,
            fetcher: fetcher,
            now: { currentTime.withLock { $0 } }
        )

        manager.automaticallyChecksForUpdates = false
        await manager.checkForUpdatesIfAutomatic()
        #expect(fetcher.fetchCount == 0)

        manager.automaticallyChecksForUpdates = true
        await manager.checkForUpdatesIfAutomatic(minimumInterval: 3600)
        #expect(fetcher.fetchCount == 1)

        // Within minimumInterval -> skipped
        currentTime.withLock { $0 = $0.addingTimeInterval(1800) }
        await manager.checkForUpdatesIfAutomatic(minimumInterval: 3600)
        #expect(fetcher.fetchCount == 1)

        // Past minimumInterval -> checked again
        currentTime.withLock { $0 = $0.addingTimeInterval(2000) }
        await manager.checkForUpdatesIfAutomatic(minimumInterval: 3600)
        #expect(fetcher.fetchCount == 2)
    }

    @Test("checkForUpdates treats CancellationError and NSURLErrorCancelled as idle")
    func checkForUpdatesCancellationSetsIdle() async {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fetcher = MockReleaseVersionFetcher(result: .failure(CancellationError()))
        let manager = UpdateManager(
            currentVersion: "1.0.0",
            userDefaults: defaults,
            fetcher: fetcher
        )

        await manager.checkForUpdates()
        #expect(manager.status == .idle)
        #expect(manager.lastCheckedAt == nil)

        fetcher.setResult(
            .failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        )
        await manager.checkForUpdates()
        #expect(manager.status == .idle)
        #expect(manager.lastCheckedAt == nil)
    }

    @Test("QRCodeGenerator returns a valid image for a URL and nil for empty string")
    func qrCodeGeneratorValidAndEmptyInput() {
        let qrImage = QRCodeGenerator.makeImage(
            for: UpdateManager.defaultReleasesPageURL.absoluteString,
            scale: 6
        )
        #expect(qrImage != nil)
        #expect((qrImage?.size.width ?? 0) > 0)
        #expect((qrImage?.size.height ?? 0) > 0)
        #expect(QRCodeGenerator.makeImage(for: "") == nil)
    }
}
