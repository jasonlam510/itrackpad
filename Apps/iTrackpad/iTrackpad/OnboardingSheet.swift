// Copyright (c) 2026 iTrackpad contributors. MIT License.

import SwiftUI
import UIKit

/// Dismissible first-launch guide instructing the user to install and pair iTrackpad Desktop.
struct OnboardingSheet: View {
    static let desktopDownloadURLString = "https://github.com/jasonlam510/itrackpad/releases"
    static let desktopDownloadURL = URL(string: desktopDownloadURLString)!

    let onDismiss: () -> Void

    @State private var didCopyLink: Bool = false
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Turn your iPhone into a 120 Hz Bluetooth multi-touch Touch Surface for your Mac.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 10) {
                        stepRow(
                            number: 1,
                            title: "Install iTrackpad Desktop on your Mac",
                            detail: "Download the latest release from GitHub on the Mac you want to control."
                        )
                        stepRow(
                            number: 2,
                            title: "Open Paired Devices",
                            detail: "Click the iTrackpad Desktop menu bar icon and open the Paired Devices pane."
                        )
                        stepRow(
                            number: 3,
                            title: "Pair over Bluetooth & Configure",
                            detail: "Select this iPhone under Nearby Devices and approve pairing. All Trackpad Settings live on your Mac."
                        )
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("iTrackpad Desktop Download")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        Text(Self.desktopDownloadURLString)
                            .font(.caption.monospaced())
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)

                        HStack(spacing: 10) {
                            Button {
                                UIPasteboard.general.string = Self.desktopDownloadURLString
                                didCopyLink = true
                                copyResetTask?.cancel()
                                copyResetTask = Task { @MainActor in
                                    try? await Task.sleep(for: .seconds(2))
                                    if !Task.isCancelled {
                                        didCopyLink = false
                                    }
                                }
                            } label: {
                                Label(didCopyLink ? "Copied" : "Copy Link", systemImage: didCopyLink ? "checkmark" : "doc.on.doc")
                                    .font(.subheadline.weight(.medium))
                            }
                            .buttonStyle(.bordered)

                            ShareLink(item: Self.desktopDownloadURL) {
                                Label("Share", systemImage: "square.and.arrow.up")
                                    .font(.subheadline.weight(.medium))
                            }
                            .buttonStyle(.bordered)

                            Spacer()

                            Button("Done") {
                                onDismiss()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(12)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .navigationTitle("Connect iTrackpad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        onDismiss()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
    }

    private func stepRow(number: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.caption.bold().monospacedDigit())
                .foregroundStyle(.black)
                .frame(width: 22, height: 22)
                .background(Color.white, in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
