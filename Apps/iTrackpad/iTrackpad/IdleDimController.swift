// Copyright (c) 2026 iTrackpad contributors. MIT License.

import QuartzCore
import UIKit
import iTrackpadProtocol

/// Manages awake locking, OLED burn-in idle dimming, and brightness restoration on the Touch Surface.
@MainActor
final class IdleDimController: ObservableObject {
    @Published private(set) var isDimmed: Bool = false

    private var isConnected: Bool = false
    private var isSceneActive: Bool = true
    private var idleDimSeconds: UInt16 = ProtocolConstants.defaultIdleDimSeconds
    private var lastActivityTime: CFTimeInterval = CACurrentMediaTime()
    private var savedBrightness: CGFloat?
    private nonisolated(unsafe) var dimTimerTask: Task<Void, Never>?

    deinit {
        dimTimerTask?.cancel()
    }

    /// Updates BLE connection state, keeping the screen awake while connected and restoring auto-lock otherwise.
    func setConnected(_ connected: Bool) {
        guard isConnected != connected else { return }
        isConnected = connected
        if connected {
            lastActivityTime = CACurrentMediaTime()
            updateIdleTimerAndSchedule()
        } else {
            cancelDimTimer()
            restoreBrightnessIfNeeded()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    /// Updates foreground scene activity so brightness and auto-lock always restore on backgrounding.
    func setSceneActive(_ active: Bool) {
        guard isSceneActive != active else { return }
        isSceneActive = active
        if active {
            lastActivityTime = CACurrentMediaTime()
            updateIdleTimerAndSchedule()
        } else {
            cancelDimTimer()
            restoreBrightnessIfNeeded()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    /// Applies the inactivity dimming timeout from Device Preferences (`0` disables dimming).
    func setIdleDimSeconds(_ seconds: UInt16) {
        guard idleDimSeconds != seconds else { return }
        idleDimSeconds = seconds
        if seconds == 0 {
            cancelDimTimer()
            restoreBrightnessIfNeeded()
        } else if isConnected && isSceneActive && !isDimmed {
            armDimTimer()
        }
    }

    /// Zero-allocation touch wake and activity timestamp update for the 120 Hz touch hot path.
    func registerTouchActivity() {
        lastActivityTime = CACurrentMediaTime()
        if isDimmed {
            restoreBrightnessIfNeeded()
            if isConnected && isSceneActive && idleDimSeconds > 0 {
                armDimTimer()
            }
        }
    }

    private func updateIdleTimerAndSchedule() {
        let keepAwake = isConnected && isSceneActive
        UIApplication.shared.isIdleTimerDisabled = keepAwake
        if keepAwake && idleDimSeconds > 0 {
            if !isDimmed {
                armDimTimer()
            }
        } else {
            cancelDimTimer()
            restoreBrightnessIfNeeded()
        }
    }

    private func armDimTimer() {
        cancelDimTimer()
        guard isConnected && isSceneActive && idleDimSeconds > 0 && !isDimmed else { return }

        dimTimerTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                guard self.isConnected && self.isSceneActive && self.idleDimSeconds > 0 && !self.isDimmed else {
                    return
                }
                let timeout = Double(self.idleDimSeconds)
                let elapsed = CACurrentMediaTime() - self.lastActivityTime
                let remaining = timeout - elapsed
                if remaining <= 0.05 {
                    self.enterDimState()
                    return
                }
                do {
                    try await Task.sleep(for: .seconds(remaining))
                } catch {
                    return
                }
            }
        }
    }

    private func cancelDimTimer() {
        dimTimerTask?.cancel()
        dimTimerTask = nil
    }

    private func enterDimState() {
        guard isConnected && isSceneActive && idleDimSeconds > 0 && !isDimmed else { return }
        if savedBrightness == nil, let screen = activeScreen {
            savedBrightness = screen.brightness
            screen.brightness = 0.01
        }
        isDimmed = true
    }

    private func restoreBrightnessIfNeeded() {
        if let priorBrightness = savedBrightness, let screen = activeScreen {
            screen.brightness = priorBrightness
        }
        savedBrightness = nil
        if isDimmed {
            isDimmed = false
        }
    }

    private var activeScreen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) {
            return activeScene.screen
        }
        return scenes.first?.screen
    }
}
