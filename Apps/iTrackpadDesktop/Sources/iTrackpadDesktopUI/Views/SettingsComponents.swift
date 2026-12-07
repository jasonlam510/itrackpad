// Copyright (c) 2026 iTrackpad contributors. MIT License.

import SwiftUI

/// Rounded grouped settings card matching macOS System Settings visual grouping.
struct SettingsGroupCard<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.65),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

/// Hairline inset divider separating rows inside a ``SettingsGroupCard``.
struct SettingsRowDivider: View {
    var body: some View {
        Divider()
            .padding(.leading, 14)
    }
}

/// Section heading displayed above a grouped card.
struct SettingsSectionTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
    }
}

/// Switch-styled preference row with optional explanatory subtitle.
struct SettingsToggleRow: View {
    let title: String
    let subtitle: String?
    @Binding var isOn: Bool
    var isDisabled: Bool = false

    init(
        _ title: String,
        subtitle: String? = nil,
        isOn: Binding<Bool>,
        isDisabled: Bool = false
    ) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
        self.isDisabled = isDisabled
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(isDisabled ? .secondary : .primary)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 10)

            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(isDisabled)
                .accessibilityLabel(title)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// Discrete-tick slider row matching macOS System Settings -> Trackpad sliders.
struct SettingsLabeledSliderRow: View {
    let title: String
    let subtitle: String?
    @Binding var value: Double
    let range: ClosedRange<Double>
    let tickLabels: [String]

    init(
        _ title: String,
        subtitle: String? = nil,
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        tickLabels: [String]
    ) {
        self.title = title
        self.subtitle = subtitle
        self._value = value
        self.range = range
        self.tickLabels = tickLabels
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            VStack(spacing: 3) {
                Slider(value: $value, in: range, step: 1)
                    .controlSize(.small)
                    .frame(width: 184)
                    .accessibilityLabel(title)

                HStack(spacing: 0) {
                    ForEach(Array(tickLabels.enumerated()), id: \.offset) { index, label in
                        if index > 0 {
                            Spacer(minLength: 4)
                        }
                        Text(label)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 184)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// Three-bar Bluetooth RSSI signal indicator rendered for nearby **iTrackpad** devices.
struct SignalStrengthBarsView: View {
    let rssi: Int

    private var activeBars: Int {
        if rssi >= -55 {
            return 3
        } else if rssi >= -75 {
            return 2
        } else {
            return 1
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...3, id: \.self) { bar in
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Color.primary.opacity(bar <= activeBars ? 0.78 : 0.20))
                    .frame(width: 3, height: CGFloat(bar * 3 + 2))
            }
        }
        .help("Signal strength: \(rssi) dBm")
        .accessibilityLabel("Signal strength \(activeBars) of 3 bars")
    }
}

/// Clean-room vector representation of the classic Bluetooth bind-rune.
struct BluetoothRuneShape: Shape {
    func path(in rect: CGRect) -> Path {
        guard rect.size.width.isFinite,
              rect.size.height.isFinite,
              rect.size.width > 0,
              rect.size.height > 0
        else {
            return Path()
        }

        let height = min(rect.height, rect.width / 0.50)
        let halfH = height / 2
        let rightDX = halfH * 0.54
        let leftDX = halfH * 0.46
        let spineX = rect.midX - (rightDX - leftDX) / 2
        let midY = rect.midY
        // Keep both diagonal crossings collinear through (spineX, midY) without a kink.
        let leftDY = halfH * 0.50 * (leftDX / rightDX)

        var path = Path()
        path.move(to: CGPoint(x: spineX - leftDX, y: midY - leftDY))
        path.addLine(to: CGPoint(x: spineX + rightDX, y: midY + halfH * 0.50))
        path.addLine(to: CGPoint(x: spineX, y: midY + halfH))
        path.addLine(to: CGPoint(x: spineX, y: midY - halfH))
        path.addLine(to: CGPoint(x: spineX + rightDX, y: midY - halfH * 0.50))
        path.addLine(to: CGPoint(x: spineX - leftDX, y: midY + leftDY))
        return path
    }
}

/// Opaque blue rounded-square badge matching Apple System Settings icon tiles.
struct SystemSettingsIconBadge<Content: View>: View {
    let size: CGFloat
    private let content: Content

    init(size: CGFloat = 34, @ViewBuilder content: () -> Content) {
        self.size = size
        self.content = content()
    }

    var body: some View {
        content
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background {
                ZStack {
                    Color.blue
                    LinearGradient(
                        colors: [Color.white.opacity(0.16), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: size * (8.0 / 34.0), style: .continuous))
            }
    }
}

/// Apple System Settings-style blue Accessibility badge icon.
struct AccessibilitySettingsIcon: View {
    var size: CGFloat = 30

    var body: some View {
        SystemSettingsIconBadge(size: size) {
            Image(systemName: "accessibility")
                .font(.system(size: size * 0.62, weight: .medium))
        }
        .accessibilityHidden(true)
    }
}

/// Apple System Settings-style blue Bluetooth badge icon.
struct BluetoothSettingsIcon: View {
    var size: CGFloat = 34

    var body: some View {
        SystemSettingsIconBadge(size: size) {
            BluetoothRuneShape()
                .stroke(
                    Color.white,
                    style: StrokeStyle(
                        lineWidth: max(1.4, size * 0.060),
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
                .frame(width: size * 0.62, height: size * 0.62)
        }
        .accessibilityHidden(true)
    }
}
