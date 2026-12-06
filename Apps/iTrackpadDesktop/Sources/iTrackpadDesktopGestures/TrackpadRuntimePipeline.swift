// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Dispatch
import Foundation
import iTrackpadDesktopBluetooth
import iTrackpadProtocol

/// Off-MainActor serial execution path running ``GestureEngine`` and momentum ticks in strict FIFO order.
private final class PipelineHotPath: @unchecked Sendable {
    private let queue = DispatchQueue(
        label: "com.itrackpad.desktop.gestures.hotpath",
        qos: .userInteractive
    )
    private let synthesizer: any ActionSynthesizing
    private let sendHapticPulse: @Sendable (HapticPulse) -> Bool
    private let momentumInterval: TimeInterval

    private var engine: GestureEngine
    private var isRunning: Bool = false
    private var momentumTimer: DispatchSourceTimer?
    private var lastMomentumTickNanos: UInt64?

    init(
        settings: TrackpadSettings,
        synthesizer: any ActionSynthesizing,
        sendHapticPulse: @escaping @Sendable (HapticPulse) -> Bool,
        momentumInterval: TimeInterval
    ) {
        self.engine = GestureEngine(settings: settings)
        self.synthesizer = synthesizer
        self.sendHapticPulse = sendHapticPulse
        self.momentumInterval = max(0.002, momentumInterval)
    }

    func start(settings: TrackpadSettings, handshake: Handshake?) {
        queue.sync {
            engine.settings = settings
            if let handshake {
                engine.updateSurfaceSize(from: handshake)
            }
            isRunning = true
        }
    }

    func stopAndReset() {
        queue.sync {
            isRunning = false
            stopMomentumTimerOnQueue()
            let cleanup = engine.reset()
            dispatchActionsOnQueue(cleanup)
            synthesizer.reset()
        }
    }

    func shutdown() {
        queue.sync {
            isRunning = false
            stopMomentumTimerOnQueue()
        }
    }

    func resetGestureState() {
        queue.sync {
            stopMomentumTimerOnQueue()
            let cleanup = engine.reset()
            dispatchActionsOnQueue(cleanup)
            synthesizer.reset()
        }
    }

    func updateSettings(_ settings: TrackpadSettings) {
        queue.sync {
            engine.settings = settings
        }
    }

    func updateSurfaceSize(from handshake: Handshake) {
        queue.sync {
            engine.updateSurfaceSize(from: handshake)
        }
    }

    func processTouchFrame(_ frame: TouchFrame) {
        queue.sync {
            guard isRunning else { return }
            let actions = engine.process(frame)
            dispatchActionsOnQueue(actions)
            syncMomentumTimerOnQueue()
        }
    }

    func advanceMomentumForTesting(dt: Double) {
        queue.sync {
            guard isRunning else { return }
            let actions = engine.advanceMomentum(dt: dt)
            dispatchActionsOnQueue(actions)
            if !engine.isMomentumActive {
                stopMomentumTimerOnQueue()
            }
        }
    }

    private func dispatchActionsOnQueue(_ actions: [SynthesizedAction]) {
        for action in actions {
            if case .hapticPulse(let pulse) = action {
                _ = sendHapticPulse(pulse)
            }
            synthesizer.perform(action)
        }
    }

    private func syncMomentumTimerOnQueue() {
        guard engine.isMomentumActive else {
            stopMomentumTimerOnQueue()
            return
        }
        guard momentumTimer == nil else {
            return
        }

        let intervalNanoseconds = max(1_000_000, Int((momentumInterval * 1_000_000_000.0).rounded()))
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + .nanoseconds(intervalNanoseconds),
            repeating: .nanoseconds(intervalNanoseconds),
            leeway: .microseconds(1_000)
        )
        lastMomentumTickNanos = DispatchTime.now().uptimeNanoseconds
        timer.setEventHandler { [weak self] in
            self?.handleMomentumTickOnQueue()
        }
        momentumTimer = timer
        timer.resume()
    }

    private func handleMomentumTickOnQueue() {
        guard isRunning, engine.isMomentumActive else {
            stopMomentumTimerOnQueue()
            return
        }
        let nowNanos = DispatchTime.now().uptimeNanoseconds
        let previousNanos = lastMomentumTickNanos ?? nowNanos
        lastMomentumTickNanos = nowNanos
        let elapsed = Double(nowNanos &- previousNanos) / 1_000_000_000.0
        let dt = elapsed > 0 ? elapsed : momentumInterval
        let actions = engine.advanceMomentum(dt: dt)
        dispatchActionsOnQueue(actions)
        if !engine.isMomentumActive {
            stopMomentumTimerOnQueue()
        }
    }

    private func stopMomentumTimerOnQueue() {
        momentumTimer?.cancel()
        momentumTimer = nil
        lastMomentumTickNanos = nil
    }
}

/// Connects ``BluetoothConnectionCoordinator``, ``TrackpadSettingsStore``, ``GestureEngine``, and ``ActionSynthesizing``.
@MainActor
public final class TrackpadRuntimePipeline {
    /// Active Bluetooth L2CAP coordinator streaming Touch Frames and Device Preferences.
    public let coordinator: BluetoothConnectionCoordinator

    /// Backing store for **Trackpad Settings**.
    public let settingsStore: TrackpadSettingsStore

    /// Target event sink executing synthesized actions (defaults to ``MacOSEventSynthesizer``).
    public let synthesizer: any ActionSynthesizing

    /// Whether the pipeline is currently wired and translating incoming **Touch Frames**.
    public private(set) var isRunning: Bool = false

    private let hotPath: PipelineHotPath

    private var previousOnTouchFrame: (@Sendable (TouchFrame) -> Void)?
    private var previousOnHandshake: (@MainActor (UUID, Handshake) -> Void)?
    private var previousOnConnectionStateChange: (@MainActor (ConnectionState) -> Void)?
    private var previousOnSettingsChanged: (@MainActor (TrackpadSettings) -> Void)?

    /// Creates a runtime pipeline wiring BLE touch reception to macOS gesture synthesis.
    public init(
        coordinator: BluetoothConnectionCoordinator,
        settingsStore: TrackpadSettingsStore,
        synthesizer: any ActionSynthesizing = MacOSEventSynthesizer(),
        momentumInterval: TimeInterval = 1.0 / 60.0
    ) {
        self.coordinator = coordinator
        self.settingsStore = settingsStore
        self.synthesizer = synthesizer
        self.hotPath = PipelineHotPath(
            settings: settingsStore.settings,
            synthesizer: synthesizer,
            sendHapticPulse: { [weak coordinator] pulse in
                coordinator?.sendHapticPulse(pulse) ?? false
            },
            momentumInterval: momentumInterval
        )
    }

    deinit {
        hotPath.shutdown()
    }

    /// Starts processing Touch Frames on a background serial queue and synchronizes **Device Preferences**.
    public func start() {
        guard !isRunning else { return }
        isRunning = true

        previousOnTouchFrame = coordinator.onTouchFrame
        previousOnHandshake = coordinator.onHandshake
        previousOnConnectionStateChange = coordinator.onConnectionStateChange
        previousOnSettingsChanged = settingsStore.onSettingsChanged

        hotPath.start(settings: settingsStore.settings, handshake: coordinator.lastHandshake)
        syncDevicePreferences(for: settingsStore.settings)

        let path = hotPath
        coordinator.onTouchFrame = { frame in
            path.processTouchFrame(frame)
        }

        coordinator.onHandshake = { [weak self] deviceID, handshake in
            guard let self else { return }
            self.hotPath.updateSurfaceSize(from: handshake)
            self.previousOnHandshake?(deviceID, handshake)
        }

        coordinator.onConnectionStateChange = { [weak self] newState in
            guard let self else { return }
            self.handleConnectionStateChange(newState)
            self.previousOnConnectionStateChange?(newState)
        }

        settingsStore.onSettingsChanged = { [weak self] newSettings in
            guard let self else { return }
            self.hotPath.updateSettings(newSettings)
            self.syncDevicePreferences(for: newSettings)
            self.previousOnSettingsChanged?(newSettings)
        }
    }

    /// Stops Touch Frame processing, cancels active momentum/gestures cleanly, and restores prior hooks.
    public func stop() {
        guard isRunning else { return }
        isRunning = false

        coordinator.onTouchFrame = previousOnTouchFrame
        coordinator.onHandshake = previousOnHandshake
        coordinator.onConnectionStateChange = previousOnConnectionStateChange
        settingsStore.onSettingsChanged = previousOnSettingsChanged

        previousOnTouchFrame = nil
        previousOnHandshake = nil
        previousOnConnectionStateChange = nil
        previousOnSettingsChanged = nil

        hotPath.stopAndReset()
    }

    internal func advanceMomentumForTesting(dt: Double) {
        hotPath.advanceMomentumForTesting(dt: dt)
    }

    private func handleConnectionStateChange(_ newState: ConnectionState) {
        if newState.isConnected {
            syncDevicePreferences(for: settingsStore.settings)
            if let handshake = coordinator.lastHandshake {
                hotPath.updateSurfaceSize(from: handshake)
            }
        } else {
            hotPath.resetGestureState()
        }
    }

    private func syncDevicePreferences(for settings: TrackpadSettings) {
        let orientation = coordinator.connectedDevice?.orientation ?? coordinator.devicePreferences.orientation
        let idleDimSeconds = coordinator.devicePreferences.idleDimSeconds
        let desired = settings.devicePreferences(
            orientation: orientation,
            idleDimSeconds: idleDimSeconds
        )
        if coordinator.devicePreferences != desired {
            coordinator.updateDevicePreferences(desired)
        }
    }
}
