// Copyright (c) 2026 iTrackpad contributors. MIT License.

import SwiftUI
import iTrackpadDesktopBluetooth

/// Apple System Settings-style split-view popover hosted inside the **iTrackpad Desktop** menu bar extra.
public struct MenuBarPopoverView: View {
    public let controller: DesktopAppController

    /// Creates the split-view popover bound to `controller`.
    public init(controller: DesktopAppController) {
        self.controller = controller
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            contentPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 640, height: 460)
        .onAppear {
            controller.handlePopoverOpened()
        }
        .onDisappear {
            controller.handlePopoverClosed()
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: controller.isConnected ? "hand.tap.fill" : "hand.tap")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(controller.isConnected ? Color.accentColor : Color.secondary)
                    .frame(width: 22, height: 22)
                    .background(
                        Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )

                Text("iTrackpad Desktop")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.top, 14)
            .padding(.bottom, 4)

            VStack(alignment: .leading, spacing: 3) {
                ForEach(SidebarSection.allCases) { section in
                    sidebarButton(for: section)
                }
            }
            .padding(.horizontal, 8)

            Spacer(minLength: 8)

            Divider()
                .padding(.horizontal, 8)

            Button {
                controller.quit()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "power")
                        .font(.caption.weight(.medium))
                        .frame(width: 16)
                    Text("Quit iTrackpad Desktop")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("⌘Q")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q", modifiers: .command)
            .padding(.horizontal, 8)
            .padding(.bottom, 10)
        }
        .frame(width: 170)
        .frame(maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }

    private func sidebarButton(for section: SidebarSection) -> some View {
        let isSelected = controller.navigationModel.selectedSection == section

        return Button {
            controller.navigationModel.selectedSection = section
        } label: {
            HStack(spacing: 8) {
                Image(systemName: section.systemImage)
                    .font(.subheadline)
                    .frame(width: 18)

                Text(section.title)
                    .font(.subheadline.weight(isSelected ? .medium : .regular))
                    .lineLimit(1)

                Spacer(minLength: 4)

                if section == .pairedDevices {
                    pairedDevicesBadge(isSelected: isSelected)
                }
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                isSelected ? Color.accentColor : Color.clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func pairedDevicesBadge(isSelected: Bool) -> some View {
        if controller.isConnected {
            Circle()
                .fill(isSelected ? Color.white : Color.green)
                .frame(width: 7, height: 7)
                .accessibilityLabel("Connected")
        } else if !controller.permissionsMonitor.status.allReady {
            Circle()
                .fill(isSelected ? Color.white : Color.orange)
                .frame(width: 7, height: 7)
                .accessibilityLabel("Permissions Required")
        }
    }

    @ViewBuilder
    private var contentPane: some View {
        switch controller.navigationModel.selectedSection {
        case .configuration:
            ConfigurationView(settingsStore: controller.settingsStore)
        case .pairedDevices:
            PairedDevicesView(controller: controller)
        case .about:
            AboutView(
                launchAtLogin: controller.launchAtLogin,
                updateManager: controller.updateManager
            )
        }
    }
}
