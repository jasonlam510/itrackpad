// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import Observation

/// Parsed Semantic Version (`MAJOR.MINOR[.PATCH][-PRERELEASE][+BUILD]`) supporting GitHub release tag comparison.
public struct SemanticVersion: Sendable, Equatable, Hashable, Comparable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [String]

    /// Parses a version string with an optional leading `v`/`V` prefix and optional build/prerelease metadata.
    public init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed.first == "v" || trimmed.first == "V" {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else {
            return nil
        }

        let buildSplit = trimmed.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
        let withoutBuild = String(buildSplit[0])
        if buildSplit.count == 2 && buildSplit[1].isEmpty {
            return nil
        }

        let prereleaseSplit = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let corePart = String(prereleaseSplit[0])
        var parsedPrerelease: [String] = []
        if prereleaseSplit.count == 2 {
            let prereleaseRaw = String(prereleaseSplit[1])
            guard !prereleaseRaw.isEmpty else {
                return nil
            }
            let identifiers = prereleaseRaw.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard identifiers.allSatisfy({ !$0.isEmpty }) else {
                return nil
            }
            parsedPrerelease = identifiers
        }

        let coreParts = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard coreParts.count == 2 || coreParts.count == 3 else {
            return nil
        }

        var numericCore: [Int] = []
        numericCore.reserveCapacity(3)
        for part in coreParts {
            guard !part.isEmpty,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(part)
            else {
                return nil
            }
            numericCore.append(value)
        }

        self.major = numericCore[0]
        self.minor = numericCore[1]
        self.patch = coreParts.count == 3 ? numericCore[2] : 0
        self.prerelease = parsedPrerelease
    }

    /// Canonical version string without leading `v` or build metadata.
    public var normalizedString: String {
        let base = "\(major).\(minor).\(patch)"
        if prerelease.isEmpty {
            return base
        }
        return "\(base)-\(prerelease.joined(separator: "."))"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major {
            return lhs.major < rhs.major
        }
        if lhs.minor != rhs.minor {
            return lhs.minor < rhs.minor
        }
        if lhs.patch != rhs.patch {
            return lhs.patch < rhs.patch
        }

        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty {
            return false
        }
        if lhs.prerelease.isEmpty {
            return false
        }
        if rhs.prerelease.isEmpty {
            return true
        }

        for (leftID, rightID) in zip(lhs.prerelease, rhs.prerelease) {
            if leftID == rightID {
                continue
            }
            return comparePrereleaseIdentifier(leftID, rightID)
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    private static func comparePrereleaseIdentifier(_ lhs: String, _ rhs: String) -> Bool {
        let lhsNumeric = isNumericIdentifier(lhs)
        let rhsNumeric = isNumericIdentifier(rhs)

        switch (lhsNumeric, rhsNumeric) {
        case (true, true):
            let lhsTrimmed = trimLeadingZeros(lhs)
            let rhsTrimmed = trimLeadingZeros(rhs)
            if lhsTrimmed.count != rhsTrimmed.count {
                return lhsTrimmed.count < rhsTrimmed.count
            }
            return lhsTrimmed < rhsTrimmed
        case (true, false):
            return true
        case (false, true):
            return false
        case (false, false):
            return lhs < rhs
        }
    }

    private static func isNumericIdentifier(_ identifier: String) -> Bool {
        !identifier.isEmpty && identifier.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func trimLeadingZeros(_ digits: String) -> String {
        let stripped = digits.drop(while: { $0 == "0" })
        return stripped.isEmpty ? "0" : String(stripped)
    }
}

/// Metadata for the latest published release returned by a ``ReleaseVersionFetcher``.
public struct ReleaseInfo: Sendable, Equatable, Hashable {
    public let tagName: String
    public let releaseURL: URL
    public let releaseNotes: String?

    /// Creates a release metadata snapshot.
    public init(tagName: String, releaseURL: URL, releaseNotes: String? = nil) {
        self.tagName = tagName
        self.releaseURL = releaseURL
        self.releaseNotes = releaseNotes
    }
}

/// Errors reported while querying GitHub Releases for **iTrackpad Desktop** updates.
public enum UpdateCheckError: LocalizedError, Sendable, Equatable {
    case invalidHTTPResponse
    case httpStatus(Int)
    case noPublishedReleases
    case invalidReleaseURL
    case invalidVersion(String)

    public var errorDescription: String? {
        switch self {
        case .invalidHTTPResponse:
            return "Received an invalid response from the update server."
        case .httpStatus(let code):
            return "Update server returned HTTP \(code)."
        case .noPublishedReleases:
            return "No published releases are available yet."
        case .invalidReleaseURL:
            return "The release download URL returned by GitHub was invalid."
        case .invalidVersion(let version):
            return "Could not parse version string \"\(version)\"."
        }
    }
}

/// Mockable fetcher retrieving the latest published release metadata.
public protocol ReleaseVersionFetcher: Sendable {
    func fetchLatestRelease() async throws -> ReleaseInfo
}

/// Production GitHub Releases REST API client querying `/repos/jasonlam510/itrackpad/releases/latest`.
public struct GitHubReleaseVersionFetcher: ReleaseVersionFetcher {
    private struct GitHubReleasePayload: Decodable {
        let tagName: String
        let htmlURL: String
        let body: String?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case body
        }
    }

    private let endpoint: URL
    private let session: URLSession
    private let userAgent: String

    /// Creates a GitHub Releases API fetcher.
    public init(
        endpoint: URL = UpdateManager.defaultReleasesAPIURL,
        session: URLSession = .shared,
        userAgent: String = "iTrackpadDesktop"
    ) {
        self.endpoint = endpoint
        self.session = session
        self.userAgent = userAgent
    }

    public func fetchLatestRelease() async throws -> ReleaseInfo {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw UpdateCheckError.invalidHTTPResponse
        }
        if httpResponse.statusCode == 404 {
            throw UpdateCheckError.noPublishedReleases
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw UpdateCheckError.httpStatus(httpResponse.statusCode)
        }

        let payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        guard let releaseURL = URL(string: payload.htmlURL),
              let scheme = releaseURL.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else {
            throw UpdateCheckError.invalidReleaseURL
        }

        return ReleaseInfo(
            tagName: payload.tagName,
            releaseURL: releaseURL,
            releaseNotes: payload.body
        )
    }
}

/// Current state of an in-app update check in **About**.
public enum UpdateStatus: Sendable, Equatable {
    case idle
    case checking
    case upToDate
    case updateAvailable(version: String, url: URL)
    case failed(String)
}

/// Manages Auto-Update preferences and GitHub Releases version checks for **iTrackpad Desktop**.
@MainActor
@Observable
public final class UpdateManager {
    /// Default `UserDefaults` key persisting the `Automatically check for updates` preference.
    nonisolated public static let defaultAutomaticallyChecksKey = "com.itrackpad.desktop.automaticallyChecksForUpdates"

    /// GitHub Releases REST API endpoint for the latest **iTrackpad Desktop** release.
    nonisolated public static let defaultReleasesAPIURL = URL(
        string: "https://api.github.com/repos/jasonlam510/itrackpad/releases/latest"
    )!

    /// Public GitHub Releases page shared with **iTrackpad** onboarding and first-run install helper.
    nonisolated public static let defaultReleasesPageURL = URL(
        string: "https://github.com/jasonlam510/itrackpad/releases"
    )!

    /// Public GitHub source repository URL displayed in **About**.
    nonisolated public static let defaultRepositoryURL = URL(
        string: "https://github.com/jasonlam510/itrackpad"
    )!

    /// Running **iTrackpad Desktop** marketing version string.
    public let currentVersion: String

    /// Whether **iTrackpad Desktop** automatically checks GitHub Releases on startup.
    public var automaticallyChecksForUpdates: Bool {
        didSet {
            guard automaticallyChecksForUpdates != oldValue else { return }
            userDefaults.set(automaticallyChecksForUpdates, forKey: autoCheckKey)
        }
    }

    /// Current update-check progress or result.
    public private(set) var status: UpdateStatus = .idle

    /// Timestamp of the most recent completed release fetch, if any.
    public private(set) var lastCheckedAt: Date?

    /// Whether a release check is currently in flight.
    public var isChecking: Bool {
        status == .checking
    }

    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let autoCheckKey: String
    @ObservationIgnored private let fetcher: any ReleaseVersionFetcher
    @ObservationIgnored private let now: @Sendable () -> Date

    /// Creates an update manager with injectable `UserDefaults`, release fetcher, and clock.
    public init(
        currentVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0",
        userDefaults: UserDefaults = .standard,
        autoCheckKey: String = UpdateManager.defaultAutomaticallyChecksKey,
        fetcher: any ReleaseVersionFetcher = GitHubReleaseVersionFetcher(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.currentVersion = currentVersion
        self.userDefaults = userDefaults
        self.autoCheckKey = autoCheckKey
        self.fetcher = fetcher
        self.now = now

        if userDefaults.object(forKey: autoCheckKey) != nil {
            self.automaticallyChecksForUpdates = userDefaults.bool(forKey: autoCheckKey)
        } else {
            self.automaticallyChecksForUpdates = true
        }
    }

    /// Fetches the latest release metadata and compares its semantic version against ``currentVersion``.
    public func checkForUpdates() async {
        guard status != .checking else { return }
        status = .checking

        do {
            let release = try await fetcher.fetchLatestRelease()
            lastCheckedAt = now()

            guard let current = SemanticVersion(currentVersion) else {
                status = .failed(UpdateCheckError.invalidVersion(currentVersion).localizedDescription)
                return
            }
            guard let latest = SemanticVersion(release.tagName) else {
                status = .failed(UpdateCheckError.invalidVersion(release.tagName).localizedDescription)
                return
            }

            if latest > current {
                status = .updateAvailable(version: latest.normalizedString, url: release.releaseURL)
            } else {
                status = .upToDate
            }
        } catch is CancellationError {
            status = .idle
        } catch {
            let nsError = error as NSError
            if Task.isCancelled || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) {
                status = .idle
            } else {
                status = .failed(error.localizedDescription)
            }
        }
    }

    /// Performs an update check only when ``automaticallyChecksForUpdates`` is enabled and the check interval has elapsed.
    public func checkForUpdatesIfAutomatic(minimumInterval: TimeInterval = 86_400) async {
        guard automaticallyChecksForUpdates else { return }
        if let lastCheckedAt, now().timeIntervalSince(lastCheckedAt) < minimumInterval {
            return
        }
        await checkForUpdates()
    }
}
