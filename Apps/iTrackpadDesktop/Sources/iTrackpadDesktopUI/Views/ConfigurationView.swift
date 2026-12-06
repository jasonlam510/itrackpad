// Copyright (c) 2026 iTrackpad contributors. MIT License.

import SwiftUI
import iTrackpadDesktopGestures
import iTrackpadProtocol

/// Three-tab **Trackpad Settings** editor mirroring macOS System Settings -> Trackpad.
public enum ConfigurationTab: String, CaseIterable, Identifiable, Sendable {
    case pointAndClick
    case scrollAndZoom
    case moreGestures

    public var id: String {
        rawValue
    }

    public var title: String {
        switch self {
        case .pointAndClick:
            return "Point & Click"
        case .scrollAndZoom:
            return "Scroll & Zoom"
        case .moreGestures:
            return "More Gestures"
        }
    }
}

/// Configuration pane editing **Trackpad Settings** across `Point & Click`, `Scroll & Zoom`, and `More Gestures`.
public struct ConfigurationView: View {
    @Bindable public var settingsStore: TrackpadSettingsStore
    @State private var selectedTab: ConfigurationTab = .pointAndClick

    /// Creates a Trackpad Settings configuration view bound to `settingsStore`.
    public init(settingsStore: TrackpadSettingsStore) {
        self.settingsStore = settingsStore
    }

    public var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $selectedTab) {
                ForEach(ConfigurationTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch selectedTab {
                    case .pointAndClick:
                        pointAndClickTab
                    case .scrollAndZoom:
                        scrollAndZoomTab
                    case .moreGestures:
                        moreGesturesTab
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
        }
    }

    // MARK: - Point & Click

    private var pointAndClickTab: some View {
        SettingsGroupCard {
            SettingsLabeledSliderRow(
                "Tracking speed",
                value: trackingSpeedBinding,
                in: Double(TrackpadSettings.trackingSpeedRange.lowerBound)...Double(TrackpadSettings.trackingSpeedRange.upperBound),
                tickLabels: ["Slow", "Fast"]
            )

            SettingsRowDivider()

            SettingsLabeledSliderRow(
                "Click",
                value: clickStrengthBinding,
                in: 0...2,
                tickLabels: ["Light", "Medium", "Firm"]
            )

            SettingsRowDivider()

            SettingsToggleRow(
                "Haptic feedback",
                subtitle: "Taptic feedback on iPhone Touch Surface.",
                isOn: settingBinding(\.hapticFeedbackEnabled)
            )

            SettingsRowDivider()

            SettingsToggleRow(
                "Look up & data detectors",
                subtitle: "Tap with three fingers",
                isOn: settingBinding(\.lookUpWithThreeFingerTap)
            )

            SettingsRowDivider()

            pickerRow(
                title: "Secondary click",
                subtitle: nil,
                selection: settingBinding(\.secondaryClickMode)
            ) {
                ForEach(SecondaryClickMode.allCases, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            SettingsRowDivider()

            SettingsToggleRow(
                "Tap to click",
                subtitle: "Tap with one finger — Always on for iPhone Touch Surface",
                isOn: .constant(true),
                isDisabled: true
            )

            SettingsRowDivider()

            SettingsToggleRow(
                "Three-finger drag",
                subtitle: "Drag items with three fingers. Shifts 3-finger swipes to four fingers; 1-finger double-tap-and-drag stays available when off.",
                isOn: settingBinding(\.threeFingerDragEnabled)
            )
        }
    }

    // MARK: - Scroll & Zoom

    private var scrollAndZoomTab: some View {
        SettingsGroupCard {
            SettingsToggleRow(
                "Natural scrolling",
                subtitle: "Content tracks finger movement",
                isOn: settingBinding(\.naturalScrolling)
            )

            SettingsRowDivider()

            SettingsLabeledSliderRow(
                "Scroll speed",
                value: scrollSpeedBinding,
                in: Double(TrackpadSettings.scrollSpeedRange.lowerBound)...Double(TrackpadSettings.scrollSpeedRange.upperBound),
                tickLabels: ["Slow", "Fast"]
            )

            SettingsRowDivider()

            SettingsToggleRow(
                "Zoom in or out",
                subtitle: "Pinch with two fingers",
                isOn: settingBinding(\.pinchToZoomEnabled)
            )

            SettingsRowDivider()

            SettingsToggleRow(
                "Smart zoom",
                subtitle: "Double-tap with two fingers",
                isOn: settingBinding(\.smartZoomEnabled)
            )

            SettingsRowDivider()

            SettingsToggleRow(
                "Rotate",
                subtitle: "Rotate with two fingers",
                isOn: settingBinding(\.rotateEnabled)
            )
        }
    }

    // MARK: - More Gestures

    private var moreGesturesTab: some View {
        let dragEnabled = settingsStore.settings.isThreeFingerOptionDisabled

        return SettingsGroupCard {
            pickerRow(
                title: "Swipe between pages",
                subtitle: swipePagesOverrideSubtitle(dragEnabled: dragEnabled),
                selection: effectiveSwipeBetweenPagesBinding
            ) {
                ForEach(SwipeBetweenPagesMode.allCases, id: \.self) { mode in
                    let optionDisabled = dragEnabled && (mode == .threeFingerSwipe || mode == .twoOrThreeFinger)
                    Text(mode.displayName)
                        .tag(mode)
                        .disabled(optionDisabled)
                }
            }

            SettingsRowDivider()

            pickerRow(
                title: "Swipe between full-screen applications",
                subtitle: multiFingerOverrideSubtitle(
                    rawMode: settingsStore.settings.swipeBetweenFullScreenApps,
                    dragEnabled: dragEnabled
                ),
                selection: effectiveSpacesBinding
            ) {
                ForEach(MultiFingerSwipeMode.allCases, id: \.self) { mode in
                    Text(spacesLabel(for: mode))
                        .tag(mode)
                        .disabled(dragEnabled && mode == .threeFingers)
                }
            }

            SettingsRowDivider()

            SettingsToggleRow(
                "Notification Center",
                subtitle: "Swipe left from the right edge with two fingers",
                isOn: settingBinding(\.notificationCenterEnabled)
            )

            SettingsRowDivider()

            pickerRow(
                title: "Mission Control",
                subtitle: multiFingerOverrideSubtitle(
                    rawMode: settingsStore.settings.missionControl,
                    dragEnabled: dragEnabled
                ),
                selection: effectiveMissionControlBinding
            ) {
                ForEach(MultiFingerSwipeMode.allCases, id: \.self) { mode in
                    Text(missionControlLabel(for: mode))
                        .tag(mode)
                        .disabled(dragEnabled && mode == .threeFingers)
                }
            }

            SettingsRowDivider()

            pickerRow(
                title: "App Exposé",
                subtitle: multiFingerOverrideSubtitle(
                    rawMode: settingsStore.settings.appExpose,
                    dragEnabled: dragEnabled
                ),
                selection: effectiveAppExposeBinding
            ) {
                ForEach(MultiFingerSwipeMode.allCases, id: \.self) { mode in
                    Text(appExposeLabel(for: mode))
                        .tag(mode)
                        .disabled(dragEnabled && mode == .threeFingers)
                }
            }

            SettingsRowDivider()

            SettingsToggleRow(
                "Show Desktop",
                subtitle: "Spread with thumb and three fingers",
                isOn: settingBinding(\.showDesktopEnabled)
            )
        }
    }

    // MARK: - Helpers & Bindings

    private func pickerRow<SelectionValue: Hashable, Options: View>(
        title: String,
        subtitle: String?,
        selection: Binding<SelectionValue>,
        @ViewBuilder options: () -> Options
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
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

            Picker("", selection: selection) {
                options()
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(maxWidth: 230, alignment: .trailing)
            .accessibilityLabel(title)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func settingBinding<Value>(_ keyPath: WritableKeyPath<TrackpadSettings, Value>) -> Binding<Value> {
        Binding(
            get: { settingsStore.settings[keyPath: keyPath] },
            set: { newValue in
                settingsStore.update { $0[keyPath: keyPath] = newValue }
            }
        )
    }

    private var trackingSpeedBinding: Binding<Double> {
        Binding(
            get: { Double(settingsStore.settings.trackingSpeed) },
            set: { newValue in
                settingsStore.update { $0.trackingSpeed = Int(newValue.rounded()) }
            }
        )
    }

    private var scrollSpeedBinding: Binding<Double> {
        Binding(
            get: { Double(settingsStore.settings.scrollSpeed) },
            set: { newValue in
                settingsStore.update { $0.scrollSpeed = Int(newValue.rounded()) }
            }
        )
    }

    private var clickStrengthBinding: Binding<Double> {
        Binding(
            get: { Double(settingsStore.settings.clickStrength.rawValue) },
            set: { newValue in
                let raw = UInt8(min(max(Int(newValue.rounded()), 0), 2))
                if let strength = ClickStrength(rawValue: raw) {
                    settingsStore.update { $0.clickStrength = strength }
                }
            }
        )
    }

    private var effectiveSwipeBetweenPagesBinding: Binding<SwipeBetweenPagesMode> {
        Binding(
            get: { settingsStore.settings.effectiveSwipeBetweenPages },
            set: { newValue in
                if settingsStore.settings.isThreeFingerOptionDisabled
                    && (newValue == .threeFingerSwipe || newValue == .twoOrThreeFinger)
                {
                    return
                }
                settingsStore.update { $0.swipeBetweenPages = newValue }
            }
        )
    }

    private var effectiveSpacesBinding: Binding<MultiFingerSwipeMode> {
        effectiveMultiFingerBinding(
            effective: \.effectiveSwipeBetweenFullScreenApps,
            raw: \.swipeBetweenFullScreenApps
        )
    }

    private var effectiveMissionControlBinding: Binding<MultiFingerSwipeMode> {
        effectiveMultiFingerBinding(
            effective: \.effectiveMissionControl,
            raw: \.missionControl
        )
    }

    private var effectiveAppExposeBinding: Binding<MultiFingerSwipeMode> {
        effectiveMultiFingerBinding(
            effective: \.effectiveAppExpose,
            raw: \.appExpose
        )
    }

    private func effectiveMultiFingerBinding(
        effective: KeyPath<TrackpadSettings, MultiFingerSwipeMode>,
        raw: WritableKeyPath<TrackpadSettings, MultiFingerSwipeMode>
    ) -> Binding<MultiFingerSwipeMode> {
        Binding(
            get: { settingsStore.settings[keyPath: effective] },
            set: { newValue in
                if settingsStore.settings.isThreeFingerOptionDisabled && newValue == .threeFingers {
                    return
                }
                settingsStore.update { $0[keyPath: raw] = newValue }
            }
        )
    }

    private func swipePagesOverrideSubtitle(dragEnabled: Bool) -> String? {
        guard dragEnabled else { return nil }
        switch settingsStore.settings.swipeBetweenPages {
        case .threeFingerSwipe, .twoOrThreeFinger:
            return "Three-finger swipe overridden while Three-finger drag is on."
        case .twoFingerScroll, .off:
            return "Three-finger options are disabled while Three-finger drag is on."
        }
    }

    private func multiFingerOverrideSubtitle(rawMode: MultiFingerSwipeMode, dragEnabled: Bool) -> String? {
        guard dragEnabled else { return nil }
        if rawMode == .threeFingers {
            return "Shifted to four fingers while Three-finger drag is on."
        }
        return "Three-finger option is disabled while Three-finger drag is on."
    }

    private func spacesLabel(for mode: MultiFingerSwipeMode) -> String {
        switch mode {
        case .threeFingers:
            return "Swipe Left or Right with Three Fingers"
        case .fourFingers:
            return "Swipe Left or Right with Four Fingers"
        case .off:
            return "Off"
        }
    }

    private func missionControlLabel(for mode: MultiFingerSwipeMode) -> String {
        switch mode {
        case .threeFingers:
            return "Swipe Up with Three Fingers"
        case .fourFingers:
            return "Swipe Up with Four Fingers"
        case .off:
            return "Off"
        }
    }

    private func appExposeLabel(for mode: MultiFingerSwipeMode) -> String {
        switch mode {
        case .threeFingers:
            return "Swipe Down with Three Fingers"
        case .fourFingers:
            return "Swipe Down with Four Fingers"
        case .off:
            return "Off"
        }
    }
}
