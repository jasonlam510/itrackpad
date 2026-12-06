// Copyright (c) 2026 iTrackpad contributors. MIT License.

import SwiftUI
import iTrackpadDesktopBluetooth
import iTrackpadProtocol

/// Apple System Settings -> Bluetooth-style **Paired Devices** view with a full-pane permission gate.
public struct PairedDevicesView: View {
    @MainActor
    private static let releasesQRImage = QRCodeGenerator.makeImage(
        for: UpdateManager.defaultReleasesPageURL.absoluteString,
        scale: 6
    )

    public let controller: DesktopAppController

    /// Creates the Paired Devices pane bound to `controller`.
    public init(controller: DesktopAppController) {
        self.controller = controller
    }

    public var body: some View {
        let status = controller.permissionsMonitor.status
        if controller.navigationModel.shouldShowPermissionGate(for: .pairedDevices, status: status) {
            permissionGate(for: status)
        } else {
            bluetoothDevicesContent
        }
    }

    // MARK: - Full-Pane Permission Gate

    private func permissionGate(for status: PermissionStatus) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 10) {
                    Image(systemName: "hand.raised.circle.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(Color.orange)

                    Text("Permissions Required")
                        .font(.title3.weight(.semibold))

                    Text("iTrackpad Desktop needs macOS Accessibility and Bluetooth access to pair with your iPhone and translate Touch Frames into macOS gestures.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 8)

                SettingsGroupCard {
                    if !status.accessibilityGranted {
                        accessibilityGateRow
                    }

                    if !status.accessibilityGranted && !status.bluetoothReady {
                        SettingsRowDivider()
                    }

                    if !status.bluetoothReady {
                        bluetoothGateRow(for: status.bluetoothState)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var accessibilityGateRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "figure.wave.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.orange)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Accessibility")
                        .font(.headline)
                    Text("Required to move the pointer and synthesize multi-touch trackpad gestures.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Button("Grant Accessibility Permission") {
                    _ = controller.requestAccessibilityPermission()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Open Accessibility Settings") {
                    _ = controller.openAccessibilitySettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(14)
    }

    private func bluetoothGateRow(for state: BluetoothAuthorizationState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "antenna.radiowaves.left.and.right.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.blue)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Bluetooth")
                        .font(.headline)
                    Text(bluetoothGateDescription(for: state))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                if state == .notDetermined {
                    Button("Allow Bluetooth") {
                        controller.requestBluetoothAccess()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Button("Open Bluetooth Settings") {
                    _ = controller.openBluetoothSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(14)
    }

    private func bluetoothGateDescription(for state: BluetoothAuthorizationState) -> String {
        switch state {
        case .authorized:
            return "Bluetooth is authorized and ready."
        case .notDetermined:
            return "Required to discover and pair with iTrackpad over encrypted Bluetooth LE."
        case .denied:
            return "Bluetooth permission was denied. Enable iTrackpad Desktop in Privacy & Security → Bluetooth."
        case .restricted:
            return "Bluetooth access is restricted on this Mac."
        case .poweredOff:
            return "Turn on Bluetooth in System Settings or Control Center to connect."
        case .unsupported:
            return "Bluetooth Low Energy is unavailable on this Mac."
        }
    }

    // MARK: - Apple Bluetooth Layout

    private var bluetoothDevicesContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                bluetoothHeaderCard

                if !controller.bluetoothCoordinator.pairedDevices.isEmpty {
                    myDevicesSection
                } else {
                    firstRunInstallHelperCard
                }

                nearbyDevicesSection
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
    }

    private var bluetoothHeaderCard: some View {
        let coordinator = controller.bluetoothCoordinator

        return SettingsGroupCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(
                            Color.accentColor,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Bluetooth")
                            .font(.headline)

                        Text(headerStatusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    if coordinator.connectionState.isConnected {
                        Text("\(coordinator.rxHz) Hz")
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                if let errorMessage = coordinator.lastErrorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    private var headerStatusText: String {
        let coordinator = controller.bluetoothCoordinator
        switch coordinator.connectionState {
        case .connected(let id):
            let name = coordinator.connectedDevice?.name
                ?? coordinator.pairedDeviceStore.device(id: id)?.name
                ?? "iPhone"
            return "Connected to \(name)"
        case .connecting(let id):
            let name = coordinator.pairedDeviceStore.device(id: id)?.name
                ?? coordinator.nearbyDevices.first(where: { $0.id == id })?.name
                ?? "iPhone"
            return "Connecting to \(name)…"
        case .scanning:
            return "Scanning for iTrackpad…"
        case .disconnected:
            return "Bluetooth ready"
        }
    }

    private var myDevicesSection: some View {
        let devices = controller.bluetoothCoordinator.pairedDevices

        return VStack(alignment: .leading, spacing: 6) {
            SettingsSectionTitle(title: "My Devices")

            SettingsGroupCard {
                ForEach(Array(devices.enumerated()), id: \.element.id) { index, device in
                    if index > 0 {
                        SettingsRowDivider()
                    }
                    PairedDeviceRow(
                        device: device,
                        connectionState: controller.bluetoothCoordinator.connectionState,
                        onConnect: { controller.connect(deviceID: device.id) },
                        onDisconnect: { controller.disconnect() },
                        onFlipOrientation: { controller.flipOrientation(for: device.id) },
                        onForget: { controller.forgetDevice(id: device.id) }
                    )
                }
            }
        }
    }

    private var firstRunInstallHelperCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsSectionTitle(title: "Install iTrackpad on iPhone")

            SettingsGroupCard {
                HStack(alignment: .center, spacing: 14) {
                    if let qrImage = Self.releasesQRImage {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 78, height: 78)
                            .padding(6)
                            .background(
                                Color.white,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("No Paired iPhone yet")
                            .font(.subheadline.weight(.semibold))

                        Text("Scan to open the iTrackpad download page, launch iTrackpad on your iPhone in landscape, and click Connect below.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Link(destination: UpdateManager.defaultReleasesPageURL) {
                            Label("Open iTrackpad Releases", systemImage: "arrow.up.right.square")
                                .font(.caption.weight(.medium))
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    private var nearbyDevicesSection: some View {
        let nearby = controller.bluetoothCoordinator.nearbyDevices
        let connectionState = controller.bluetoothCoordinator.connectionState

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SettingsSectionTitle(title: "Nearby Devices")
                if connectionState == .scanning {
                    ProgressView()
                        .controlSize(.mini)
                }
            }

            SettingsGroupCard {
                if nearby.isEmpty {
                    Text("Open iTrackpad on an iPhone nearby to pair over encrypted Bluetooth.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                } else {
                    ForEach(Array(nearby.enumerated()), id: \.element.id) { index, device in
                        if index > 0 {
                            SettingsRowDivider()
                        }
                        NearbyDeviceRow(
                            device: device,
                            isConnecting: connectionState == .connecting(device.id),
                            onConnect: { controller.connect(deviceID: device.id) }
                        )
                    }
                }
            }
        }
    }
}

private struct PairedDeviceRow: View {
    let device: PairedDevice
    let connectionState: ConnectionState
    let onConnect: () -> Void
    let onDisconnect: () -> Void
    let onFlipOrientation: () -> Void
    let onForget: () -> Void

    @State private var isShowingInfoPopover = false

    private var isConnected: Bool {
        connectionState == .connected(device.id)
    }

    private var isConnecting: Bool {
        connectionState == .connecting(device.id)
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "iphone")
                .font(.title3)
                .foregroundStyle(isConnected ? Color.green : Color.secondary)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.body)

                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(isConnected ? Color.green : Color.secondary)
            }

            Spacer(minLength: 8)

            if isConnected {
                Button("Disconnect") {
                    onDisconnect()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else if isConnecting {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Button("Cancel") {
                        onDisconnect()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else {
                Button("Connect") {
                    onConnect()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button {
                isShowingInfoPopover = true
            } label: {
                Image(systemName: "info.circle")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Device options for \(device.name)")
            .popover(isPresented: $isShowingInfoPopover, arrowEdge: .trailing) {
                PairedDeviceInfoPopover(
                    device: device,
                    onFlipOrientation: onFlipOrientation,
                    onForget: {
                        isShowingInfoPopover = false
                        onForget()
                    }
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var statusText: String {
        if isConnected {
            return "Connected"
        } else if isConnecting {
            return "Connecting…"
        } else {
            return "Not Connected"
        }
    }
}

private struct PairedDeviceInfoPopover: View {
    let device: PairedDevice
    let onFlipOrientation: () -> Void
    let onForget: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.headline)
                Text("Paired iPhone")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Touch Surface Orientation")
                        .font(.subheadline.weight(.medium))
                    Text(orientationDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Button {
                    onFlipOrientation()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Flip Landscape Orientation")
                .accessibilityLabel("Flip Landscape Orientation")
            }

            Divider()

            Button("Forget This Device", role: .destructive) {
                onForget()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(14)
        .frame(width: 264)
    }

    private var orientationDescription: String {
        switch device.orientation {
        case .landscape90:
            return "Landscape Left"
        case .landscape270:
            return "Landscape Right"
        }
    }
}

private struct NearbyDeviceRow: View {
    let device: DiscoveredDevice
    let isConnecting: Bool
    let onConnect: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "iphone")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 24)

            Text(device.name)
                .font(.body)

            Spacer(minLength: 8)

            SignalStrengthBarsView(rssi: device.rssi)

            if isConnecting {
                ProgressView()
                    .controlSize(.small)
                    .padding(.horizontal, 12)
            } else {
                Button("Connect") {
                    onConnect()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
