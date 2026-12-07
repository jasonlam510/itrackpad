// Copyright (c) 2026 iTrackpad contributors. MIT License.

import SwiftUI

/// **About** pane presenting version details, MIT license/GitHub link, Launch at Login, and Auto-Update controls.
public struct AboutView: View {
    public let launchAtLogin: LaunchAtLoginController
    @Bindable public var updateManager: UpdateManager

    /// Creates the About pane bound to `launchAtLogin` and `updateManager`.
    public init(launchAtLogin: LaunchAtLoginController, updateManager: UpdateManager) {
        self.launchAtLogin = launchAtLogin
        self.updateManager = updateManager
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                appIdentityCard
                startupAndUpdatesCard
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
    }

    private var appIdentityCard: some View {
        SettingsGroupCard {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "hand.tap.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(
                        LinearGradient(
                            colors: [
                                Color(red: 0.04, green: 0.52, blue: 1.00),
                                Color(red: 0.00, green: 0.39, blue: 0.90),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.20), lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text("iTrackpad Desktop")
                        .font(.title3.weight(.semibold))

                    Text("Version \(updateManager.currentVersion)")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        Text("MIT License")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Text("•")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Link(destination: UpdateManager.defaultRepositoryURL) {
                            Label("github.com/jasonlam510/itrackpad", systemImage: "arrow.up.right.square")
                                .font(.caption)
                        }
                    }
                }

                Spacer(minLength: 8)
            }
            .padding(14)
        }
    }

    private var startupAndUpdatesCard: some View {
        SettingsGroupCard {
            launchAtLoginRow

            SettingsRowDivider()

            SettingsToggleRow(
                "Automatically check for updates",
                subtitle: "Periodically query GitHub Releases for new iTrackpad Desktop versions.",
                isOn: $updateManager.automaticallyChecksForUpdates
            )

            SettingsRowDivider()

            updateCheckRow
        }
    }

    private var launchAtLoginRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Launch at Login")
                        .font(.body)
                        .foregroundStyle(launchAtLogin.isAvailable ? .primary : .secondary)

                    if let description = launchAtLogin.statusDescription {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(launchAtLogin.lastErrorMessage != nil ? .orange : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 10)

                if launchAtLogin.requiresApproval {
                    Button("Open Login Items") {
                        launchAtLogin.openLoginItemsSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Toggle(
                    "",
                    isOn: Binding(
                        get: { launchAtLogin.isEnabled },
                        set: { enabled in
                            _ = launchAtLogin.setEnabled(enabled)
                        }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!launchAtLogin.isAvailable)
                .accessibilityLabel("Launch at Login")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var updateCheckRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Software Update")
                    .font(.body)

                updateStatusLabel
            }

            Spacer(minLength: 10)

            if case .updateAvailable(_, let releaseURL) = updateManager.status {
                Link("Download", destination: releaseURL)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }

            if updateManager.isChecking {
                ProgressView()
                    .controlSize(.small)
                    .padding(.horizontal, 10)
            } else {
                Button("Check for Updates…") {
                    Task {
                        await updateManager.checkForUpdates()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var updateStatusLabel: some View {
        switch updateManager.status {
        case .idle:
            if let lastCheckedAt = updateManager.lastCheckedAt {
                Text("Last checked \(lastCheckedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Check GitHub Releases for new versions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .checking:
            Text("Checking GitHub Releases…")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .upToDate:
            Label("iTrackpad Desktop \(updateManager.currentVersion) is up to date.", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .updateAvailable(let version, _):
            Text("Version \(version) is available.")
                .font(.caption)
                .foregroundStyle(Color.accentColor)
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
