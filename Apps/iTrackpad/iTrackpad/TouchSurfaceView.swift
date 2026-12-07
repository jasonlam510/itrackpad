// Copyright (c) 2026 iTrackpad contributors. MIT License.

import QuartzCore
import SwiftUI
import UIKit
import iTrackpadProtocol

extension LandscapeOrientation {
    /// Corresponding UIKit landscape orientation mask (`90°` = `.landscapeLeft`, `270°` = `.landscapeRight`).
    var interfaceOrientationMask: UIInterfaceOrientationMask {
        switch self {
        case .landscape90:
            return .landscapeLeft
        case .landscape270:
            return .landscapeRight
        }
    }
}

/// Full-screen 120 Hz ProMotion multi-touch capture view with zero CoreGraphics `draw(_:)` overhead.
final class TouchSurfaceUIView: UIView {
    var orientation: LandscapeOrientation = .landscape270
    var isSurfaceDimmed: Bool = false

    var isTransportBackedUp: (() -> Bool)?
    var onTouchFrame: (([TouchSample], TouchFrameFlags, CFTimeInterval) -> Void)?
    var onActiveTouchCountChanged: ((Int) -> Void)?
    var onTouchActivity: (() -> Void)?
    var onSingleTouchBegan: (() -> Void)?
    var onLocalTap: (() -> Void)?

    private var touchSlots: [ObjectIdentifier: UInt8] = [:]
    private var nextSlotID: UInt8 = 1
    private var lastReportedActiveCount: Int = 0

    private var tapCandidateTouch: ObjectIdentifier?
    private var tapBeganLocation: CGPoint = .zero
    private var tapBeganTime: CFTimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isExclusiveTouch = true
        backgroundColor = UIColor(white: 0.06, alpha: 1.0)
        layer.borderColor = UIColor(white: 0.18, alpha: 1.0).cgColor
        layer.borderWidth = 1.5
        layer.cornerRadius = 16
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        onTouchActivity?()

        let totalCount = event?.allTouches?.count ?? touches.count
        if touches.count == 1 && totalCount == 1, let first = touches.first {
            tapCandidateTouch = ObjectIdentifier(first)
            tapBeganLocation = first.location(in: self)
            tapBeganTime = first.timestamp
            onSingleTouchBegan?()
        } else {
            tapCandidateTouch = nil
        }

        emit(event: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        onTouchActivity?()

        if let candidate = tapCandidateTouch {
            let totalCount = event?.allTouches?.count ?? touches.count
            if totalCount > 1 {
                tapCandidateTouch = nil
            } else if let moved = touches.first(where: { ObjectIdentifier($0) == candidate }) {
                let loc = moved.location(in: self)
                let dx = loc.x - tapBeganLocation.x
                let dy = loc.y - tapBeganLocation.y
                if (dx * dx + dy * dy) > (12.0 * 12.0) {
                    tapCandidateTouch = nil
                }
            }
        }

        emit(event: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        onTouchActivity?()

        if let candidate = tapCandidateTouch,
           touches.count == 1,
           (event?.allTouches?.count ?? 1) == 1,
           let ended = touches.first,
           ObjectIdentifier(ended) == candidate {
            let loc = ended.location(in: self)
            let dx = loc.x - tapBeganLocation.x
            let dy = loc.y - tapBeganLocation.y
            let withinDistance = (dx * dx + dy * dy) <= (12.0 * 12.0)
            let withinDuration = (ended.timestamp - tapBeganTime) <= 0.25
            if withinDistance && withinDuration {
                onLocalTap?()
            }
        }
        tapCandidateTouch = nil

        emit(event: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        onTouchActivity?()
        tapCandidateTouch = nil
        emit(event: event)
    }

    // MARK: - Touch Slot Mapping & Coalesced Frame Emission

    private func slotID(for touch: UITouch) -> UInt8 {
        let key = ObjectIdentifier(touch)
        if let existing = touchSlots[key] {
            return existing
        }

        var candidate = nextSlotID
        for _ in 0..<255 {
            if !touchSlots.values.contains(candidate) {
                touchSlots[key] = candidate
                nextSlotID = candidate == UInt8.max ? 1 : candidate + 1
                return candidate
            }
            candidate = candidate == UInt8.max ? 1 : candidate + 1
        }

        touchSlots[key] = candidate
        nextSlotID = candidate == UInt8.max ? 1 : candidate + 1
        return candidate
    }

    private func touchPhase(for phase: UITouch.Phase) -> TouchPhase? {
        switch phase {
        case .began:
            return .began
        case .moved:
            return .moved
        case .stationary:
            return .stationary
        case .ended:
            return .ended
        case .cancelled:
            return .cancelled
        case .regionEntered, .regionMoved, .regionExited:
            return nil
        @unknown default:
            return .stationary
        }
    }

    private func currentFlags(coalesced: Bool) -> TouchFrameFlags {
        var flags: TouchFrameFlags = [.landscape]
        if coalesced {
            flags.insert(.coalesced)
        }
        if orientation == .landscape270 {
            flags.insert(.orientation270)
        }
        if isSurfaceDimmed {
            flags.insert(.surfaceDimmed)
        }
        return flags
    }

    private func makeSample(id: UInt8, phase: TouchPhase, touch: UITouch) -> TouchSample {
        let loc = touch.location(in: self)
        let nx = Double(loc.x / bounds.width)
        let ny = Double(loc.y / bounds.height)
        let radiusNorm = Double(touch.majorRadius / 40.0)
        return TouchSample(
            id: id,
            phase: phase,
            x: TouchSample.quantizeUnit(nx),
            y: TouchSample.quantizeUnit(ny),
            majorRadius: TouchSample.quantizeUnit(radiusNorm)
        )
    }

    private func emit(event: UIEvent?) {
        guard let allTouches = event?.allTouches, bounds.width > 0, bounds.height > 0 else { return }

        // Unpack 120 Hz coalescedTouches(for:) during single-finger moves when the L2CAP stream has headroom.
        if allTouches.count == 1,
           let single = allTouches.first,
           single.phase == .moved,
           let coalesced = event?.coalescedTouches(for: single),
           coalesced.count > 1 {
            let id = slotID(for: single)
            if isTransportBackedUp?() == true {
                let latestTouch = coalesced.last ?? single
                let sample = makeSample(id: id, phase: .moved, touch: latestTouch)
                onTouchFrame?([sample], currentFlags(coalesced: false), latestTouch.timestamp)
            } else {
                let flags = currentFlags(coalesced: true)
                let lastIndex = coalesced.index(before: coalesced.endIndex)
                var index = coalesced.startIndex
                while index < coalesced.endIndex {
                    if index > coalesced.startIndex && index < lastIndex && isTransportBackedUp?() == true {
                        index = lastIndex
                    }
                    let coalescedTouch = coalesced[index]
                    let sample = makeSample(id: id, phase: .moved, touch: coalescedTouch)
                    onTouchFrame?([sample], flags, coalescedTouch.timestamp)
                    index = coalesced.index(after: index)
                }
            }
            reportActiveCount(1)
            return
        }

        var samples: [TouchSample] = []
        samples.reserveCapacity(allTouches.count)
        var activeCount = 0

        for touch in allTouches {
            guard let phase = touchPhase(for: touch.phase) else { continue }
            let id = slotID(for: touch)
            if phase.isActive {
                activeCount += 1
            } else {
                touchSlots.removeValue(forKey: ObjectIdentifier(touch))
            }
            samples.append(makeSample(id: id, phase: phase, touch: touch))
        }

        guard !samples.isEmpty else { return }
        let timestamp = allTouches.first?.timestamp ?? CACurrentMediaTime()
        onTouchFrame?(samples, currentFlags(coalesced: false), timestamp)
        reportActiveCount(activeCount)
    }

    private func reportActiveCount(_ count: Int) {
        guard count != lastReportedActiveCount else { return }
        lastReportedActiveCount = count
        onActiveTouchCountChanged?(count)
    }
}

/// Hosts the full-screen Touch Surface with system-gesture deferral, hidden Home Indicator, and strict landscape lock.
final class TrackpadHostViewController: UIViewController {
    let touchSurfaceView = TouchSurfaceUIView()

    var orientation: LandscapeOrientation = .landscape270 {
        didSet {
            touchSurfaceView.orientation = orientation
            if oldValue != orientation {
                applyOrientation()
            }
        }
    }

    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var prefersStatusBarHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        orientation.interfaceOrientationMask
    }

    override func loadView() {
        touchSurfaceView.orientation = orientation
        view = touchSurfaceView
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        setNeedsStatusBarAppearanceUpdate()
        applyOrientation()
    }

    func applyOrientation() {
        let mask = orientation.interfaceOrientationMask
        AppDelegate.orientationMask = mask
        setNeedsUpdateOfSupportedInterfaceOrientations()
        guard let scene = view.window?.windowScene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}

/// SwiftUI bridge for ``TrackpadHostViewController``.
struct TouchSurfaceView: UIViewControllerRepresentable {
    let orientation: LandscapeOrientation
    let isDimmed: Bool
    let isTransportBackedUp: () -> Bool
    let onTouchFrame: ([TouchSample], TouchFrameFlags, CFTimeInterval) -> Void
    let onActiveTouchCountChanged: (Int) -> Void
    let onTouchActivity: () -> Void
    let onSingleTouchBegan: () -> Void
    let onLocalTap: () -> Void

    func makeUIViewController(context: Context) -> TrackpadHostViewController {
        let controller = TrackpadHostViewController()
        controller.orientation = orientation
        configure(controller.touchSurfaceView)
        return controller
    }

    func updateUIViewController(_ uiViewController: TrackpadHostViewController, context: Context) {
        if uiViewController.orientation != orientation {
            uiViewController.orientation = orientation
        }
        configure(uiViewController.touchSurfaceView)
    }

    private func configure(_ surfaceView: TouchSurfaceUIView) {
        surfaceView.orientation = orientation
        surfaceView.isSurfaceDimmed = isDimmed
        surfaceView.isTransportBackedUp = isTransportBackedUp
        surfaceView.onTouchFrame = onTouchFrame
        surfaceView.onActiveTouchCountChanged = onActiveTouchCountChanged
        surfaceView.onTouchActivity = onTouchActivity
        surfaceView.onSingleTouchBegan = onSingleTouchBegan
        surfaceView.onLocalTap = onLocalTap
    }
}
