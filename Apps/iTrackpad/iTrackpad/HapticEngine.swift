// Copyright (c) 2026 iTrackpad contributors. MIT License.

import UIKit
import iTrackpadProtocol

/// Drives Taptic click feedback on iTrackpad using preferences synced from iTrackpad Desktop.
@MainActor
final class HapticEngine: ObservableObject {
    private let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private let mediumGenerator = UIImpactFeedbackGenerator(style: .medium)
    private let heavyGenerator = UIImpactFeedbackGenerator(style: .heavy)

    private(set) var isEnabled: Bool = true
    private(set) var clickStrength: ClickStrength = .medium

    init() {
        prepare()
    }

    /// Applies updated Device Preferences pushed from iTrackpad Desktop.
    func apply(_ preferences: DevicePreferences) {
        isEnabled = preferences.hapticEnabled
        clickStrength = preferences.clickStrength
        prepare()
    }

    /// Pre-warms the Taptic generator for the active click strength to minimize latency.
    func prepare() {
        guard isEnabled else { return }
        generator(for: clickStrength).prepare()
    }

    /// Triggers local tap-to-click actuation using the current Device Preferences.
    func triggerLocalTap() {
        guard isEnabled else { return }
        let activeGenerator = generator(for: clickStrength)
        activeGenerator.impactOccurred(intensity: defaultIntensity(for: clickStrength))
        activeGenerator.prepare()
    }

    /// Triggers a Mac-driven haptic pulse requested by iTrackpad Desktop.
    func triggerPulse(_ pulse: HapticPulse) {
        guard isEnabled else { return }
        let targetGenerator = generator(for: pulse.strength)
        let rawIntensity = pulse.normalizedIntensity ?? Double(defaultIntensity(for: pulse.strength))
        let clampedIntensity = CGFloat(min(max(rawIntensity, 0.0), 1.0))
        targetGenerator.impactOccurred(intensity: clampedIntensity)
        targetGenerator.prepare()
    }

    private func generator(for strength: ClickStrength) -> UIImpactFeedbackGenerator {
        switch strength {
        case .light:
            return lightGenerator
        case .medium:
            return mediumGenerator
        case .firm:
            return heavyGenerator
        }
    }

    private func defaultIntensity(for strength: ClickStrength) -> CGFloat {
        switch strength {
        case .light:
            return 0.55
        case .medium:
            return 0.75
        case .firm:
            return 1.0
        }
    }
}
