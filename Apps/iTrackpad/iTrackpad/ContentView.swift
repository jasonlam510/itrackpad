// Copyright (c) 2026 iTrackpad contributors. MIT License.

import SwiftUI
import iTrackpadProtocol

/// Zero-settings Touch Surface root view with compact top telemetry overlay and OLED idle dimming.
struct ContentView: View {
    @StateObject private var server = BLETouchServer()
    @StateObject private var idleDimController = IdleDimController()
    @StateObject private var hapticEngine = HapticEngine()

    @AppStorage("hasSeenOnboarding") private var hasSeenOnboarding: Bool = false
    @State private var isShowingOnboarding: Bool = false
    @State private var activeFingerCount: Int = 0
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .top) {
            TouchSurfaceView(
                orientation: server.devicePreferences.orientation,
                isDimmed: idleDimController.isDimmed,
                isTransportBackedUp: {
                    server.hasTransportBackpressure
                },
                onTouchFrame: { samples, flags, timestamp in
                    server.sendTouchFrame(samples: samples, flags: flags, timestampSeconds: timestamp)
                },
                onActiveTouchCountChanged: { count in
                    if activeFingerCount != count {
                        activeFingerCount = count
                    }
                },
                onTouchActivity: {
                    idleDimController.registerTouchActivity()
                },
                onSingleTouchBegan: {
                    hapticEngine.prepare()
                },
                onLocalTap: {
                    hapticEngine.triggerLocalTap()
                }
            )
            .ignoresSafeArea()

            statusOverlayBar
                .opacity(idleDimController.isDimmed ? 0.0 : 1.0)
                .allowsHitTesting(!idleDimController.isDimmed)

            if idleDimController.isDimmed {
                Color.black
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .defersSystemGestures(on: .all)
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $isShowingOnboarding, onDismiss: {
            hasSeenOnboarding = true
        }) {
            OnboardingSheet {
                hasSeenOnboarding = true
                isShowingOnboarding = false
            }
        }
        .onAppear {
            configureInitialState()
        }
        .onChangeCompat(of: scenePhase) { newPhase in
            idleDimController.setSceneActive(newPhase == .active)
        }
        .onChangeCompat(of: server.isConnected) { connected in
            idleDimController.setConnected(connected)
        }
        .onChangeCompat(of: server.devicePreferences) { preferences in
            applyDevicePreferences(preferences)
        }
    }

    private var statusOverlayBar: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusIndicatorColor)
                .frame(width: 9, height: 9)

            Text(server.connectedCentralStatus ?? server.statusText)
                .font(.caption.monospaced())
                .foregroundStyle(.white)
                .lineLimit(1)

            Spacer(minLength: 8)

            Text("\(server.txHz) Hz | \(activeFingerCount)F")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.cyan)

            Button {
                idleDimController.registerTouchActivity()
                isShowingOnboarding = true
            } label: {
                Image(systemName: "info.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(6)
                    .background(Color.white.opacity(0.14), in: Circle())
            }
            .accessibilityLabel("Setup Guide")

            Button {
                idleDimController.registerTouchActivity()
                let flipped = server.devicePreferences.orientation.toggled
                AppDelegate.orientationMask = flipped.interfaceOrientationMask
                server.sendOrientationFlipRequest(flipped)
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.16), in: Capsule())
            }
            .accessibilityLabel("Flip Landscape Orientation")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial.opacity(0.85), in: Capsule())
        .padding(.top, 8)
        .padding(.horizontal, 20)
    }

    private var statusIndicatorColor: Color {
        switch server.connectionState {
        case .connected:
            return .green
        case .starting, .advertising:
            return .orange
        case .bluetoothOff, .unauthorized, .unsupported, .error:
            return .red
        }
    }

    private func configureInitialState() {
        server.onDevicePreferencesReceived = { preferences in
            applyDevicePreferences(preferences)
        }
        server.onHapticPulseReceived = { pulse in
            hapticEngine.triggerPulse(pulse)
        }

        applyDevicePreferences(server.devicePreferences)
        idleDimController.setSceneActive(scenePhase == .active)
        idleDimController.setConnected(server.isConnected)

        if !hasSeenOnboarding {
            isShowingOnboarding = true
        }
    }

    private func applyDevicePreferences(_ preferences: DevicePreferences) {
        hapticEngine.apply(preferences)
        idleDimController.setIdleDimSeconds(preferences.idleDimSeconds)
        AppDelegate.orientationMask = preferences.orientation.interfaceOrientationMask
    }
}

private extension View {
    @ViewBuilder
    func onChangeCompat<Value: Equatable>(
        of value: Value,
        perform action: @escaping (Value) -> Void
    ) -> some View {
        if #available(iOS 17.0, *) {
            onChange(of: value) { _, newValue in
                action(newValue)
            }
        } else {
            onChange(of: value, perform: action)
        }
    }
}
