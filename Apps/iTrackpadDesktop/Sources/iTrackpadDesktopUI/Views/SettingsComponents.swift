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
