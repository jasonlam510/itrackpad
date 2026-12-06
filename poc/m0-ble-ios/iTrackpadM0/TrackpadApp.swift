import SwiftUI
import UIKit

// Raw 120 Hz ProMotion multi-touch surface with:
// - event.coalescedTouches(for:) for full 120 Hz touch resolution
// - Zero CoreGraphics draw(_:) overhead in the hot touch path
// - preferredScreenEdgesDeferringSystemGestures = .all (stops Home Indicator stealing 4F swipes)
// - Built-in Horizontal (Landscape) mode via UIWindowScene.requestGeometryUpdate (works even with iOS Rotation Lock ON)

final class TrackpadTouchView: UIView {
    var onFrame: (([TouchSample], UInt8, CFTimeInterval) -> Void)?
    var onActiveCountChanged: ((Int) -> Void)?

    private var touchSlots: [ObjectIdentifier: UInt8] = [:]
    private var nextSlotID: UInt8 = 1
    private var lastReportedCount: Int = 0
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isExclusiveTouch = true
        backgroundColor = UIColor(white: 0.07, alpha: 1.0)
        layer.borderColor = UIColor(white: 0.22, alpha: 1.0).cgColor
        layer.borderWidth = 1.5
        layer.cornerRadius = 16
        haptic.prepare()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func slotID(for touch: UITouch) -> UInt8 {
        let key = ObjectIdentifier(touch)
        if let existing = touchSlots[key] { return existing }
        let id = nextSlotID
        nextSlotID = nextSlotID == 255 ? 1 : nextSlotID + 1
        touchSlots[key] = id
        return id
    }

    private func phaseByte(for phase: UITouch.Phase) -> UInt8 {
        switch phase {
        case .began:      return 0
        case .moved:      return 1
        case .stationary: return 2
        case .ended:      return 3
        case .cancelled:  return 4
        default:          return 2
        }
    }

    private func emit(changedTouches: Set<UITouch>, event: UIEvent?) {
        guard let allTouches = event?.allTouches, bounds.width > 0, bounds.height > 0 else { return }
        let isLandscape: UInt8 = bounds.width > bounds.height ? 0x02 : 0x00

        // For single-finger smooth moves, unpack 120 Hz coalescedTouches(for:) for maximum smoothness!
        if allTouches.count == 1, let single = allTouches.first, single.phase == .moved,
           let coalesced = event?.coalescedTouches(for: single), coalesced.count > 1 {
            let id = slotID(for: single)
            for ct in coalesced {
                let loc = ct.location(in: self)
                let nx = min(max(loc.x / bounds.width, 0.0), 1.0)
                let ny = min(max(loc.y / bounds.height, 0.0), 1.0)
                let radiusNorm = min(max(ct.majorRadius / 40.0, 0.0), 1.0)
                let sample = TouchSample(
                    id: id,
                    phase: 1,
                    xNorm: UInt16((nx * 65535.0).rounded()),
                    yNorm: UInt16((ny * 65535.0).rounded()),
                    force: UInt16((radiusNorm * 65535.0).rounded())
                )
                onFrame?([sample], isLandscape, ct.timestamp)
            }
            return
        }

        var samples: [TouchSample] = []
        samples.reserveCapacity(allTouches.count)
        var activeCount = 0

        for touch in allTouches {
            let id = slotID(for: touch)
            let loc = touch.location(in: self)
            let nx = min(max(loc.x / bounds.width, 0.0), 1.0)
            let ny = min(max(loc.y / bounds.height, 0.0), 1.0)
            let pb = phaseByte(for: touch.phase)
            if pb <= 2 {
                activeCount += 1
            } else {
                touchSlots.removeValue(forKey: ObjectIdentifier(touch))
            }
            let radiusNorm = min(max(touch.majorRadius / 40.0, 0.0), 1.0)
            samples.append(TouchSample(
                id: id,
                phase: pb,
                xNorm: UInt16((nx * 65535.0).rounded()),
                yNorm: UInt16((ny * 65535.0).rounded()),
                force: UInt16((radiusNorm * 65535.0).rounded())
            ))
        }

        let ts = allTouches.first?.timestamp ?? CACurrentMediaTime()
        onFrame?(samples, isLandscape, ts)
        if activeCount != lastReportedCount {
            lastReportedCount = activeCount
            onActiveCountChanged?(activeCount)
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if touches.count == 1 && (event?.allTouches?.count ?? 0) == 1 { haptic.prepare() }
        emit(changedTouches: touches, event: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        emit(changedTouches: touches, event: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if touches.count == 1 && (event?.allTouches?.count ?? 0) == 1,
           let t = touches.first, t.tapCount >= 1 {
            haptic.impactOccurred(intensity: 0.55)
        }
        emit(changedTouches: touches, event: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        emit(changedTouches: touches, event: event)
    }
}

final class TrackpadHostViewController: UIViewController {
    let touchView = TrackpadTouchView()
    var isLandscapeLeft: Bool = false {
        didSet { applyOrientation() }
    }

    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var prefersStatusBarHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        isLandscapeLeft ? .landscapeLeft : .landscapeRight
    }

    override func loadView() {
        view = touchView
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        applyOrientation()
    }

    func applyOrientation() {
        setNeedsUpdateOfSupportedInterfaceOrientations()
        guard let scene = view.window?.windowScene else { return }
        let mask: UIInterfaceOrientationMask = isLandscapeLeft ? .landscapeLeft : .landscapeRight
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationMask: UIInterfaceOrientationMask = .landscapeRight

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientationMask
    }
}

struct TrackpadSurfaceView: UIViewControllerRepresentable {
    let server: BLETouchServer
    @Binding var fingerCount: Int
    @Binding var isLandscapeLeft: Bool

    func makeUIViewController(context: Context) -> TrackpadHostViewController {
        let vc = TrackpadHostViewController()
        vc.isLandscapeLeft = isLandscapeLeft
        vc.touchView.onFrame = { samples, flags, ts in
            server.sendFrame(touches: samples, flags: flags, timestampSec: ts)
        }
        vc.touchView.onActiveCountChanged = { count in
            if fingerCount != count { fingerCount = count }
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: TrackpadHostViewController, context: Context) {
        if uiViewController.isLandscapeLeft != isLandscapeLeft {
            AppDelegate.orientationMask = isLandscapeLeft ? .landscapeLeft : .landscapeRight
            uiViewController.isLandscapeLeft = isLandscapeLeft
        }
    }
}

struct ContentView: View {
    @StateObject private var server = BLETouchServer()
    @State private var fingerCount: Int = 0
    @State private var isLandscapeLeft: Bool = false // false = 270° (.landscapeRight), true = 90° (.landscapeLeft)

    var body: some View {
        ZStack(alignment: .top) {
            TrackpadSurfaceView(server: server, fingerCount: $fingerCount, isLandscapeLeft: $isLandscapeLeft)
                .ignoresSafeArea()

            HStack(spacing: 10) {
                Circle()
                    .fill(server.isConnected ? Color.green : Color.orange)
                    .frame(width: 9, height: 9)
                Text(server.statusText)
                    .font(.caption.monospaced())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer()
                Text("\(server.txHz) Hz | \(fingerCount)F")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.cyan)
                Button {
                    isLandscapeLeft.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                        Text(isLandscapeLeft ? "90°" : "270°")
                    }
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.16), in: Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial.opacity(0.85), in: Capsule())
            .padding(.top, 8)
            .padding(.horizontal, 20)
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .defersSystemGestures(on: .all)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            AppDelegate.orientationMask = isLandscapeLeft ? .landscapeLeft : .landscapeRight
        }
    }
}

@main
struct iTrackpadM0App: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
