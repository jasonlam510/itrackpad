// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation

/// Wire message discriminator identifying the payload type inside a framed L2CAP message.
public enum ProtocolMessageType: UInt8, Sendable, Equatable, Hashable, CaseIterable {
    case handshake = 0x01
    case touchFrame = 0x02
    case devicePreferences = 0x03
    case orientationFlipRequest = 0x04
    case hapticPulse = 0x05
    case ping = 0x06
    case pong = 0x07
}

/// Capability flags exchanged during the initial BLE L2CAP handshake.
public struct DeviceCapabilities: OptionSet, Sendable, Equatable, Hashable, Codable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// Touch Surface samples at 120 Hz ProMotion cadence.
    public static let proMotion120Hz = DeviceCapabilities(rawValue: 1 << 0)

    /// Device supports Taptic haptic feedback pulses.
    public static let haptics = DeviceCapabilities(rawValue: 1 << 1)

    /// Touch Surface supports icon-only landscape orientation flipping synced with iTrackpad Desktop.
    public static let orientationFlip = DeviceCapabilities(rawValue: 1 << 2)

    /// Touch Surface dims automatically after idle timeout to protect OLED displays.
    public static let idleDimming = DeviceCapabilities(rawValue: 1 << 3)

    /// Transport runs over an encrypted BLE L2CAP channel.
    public static let encryptedL2CAP = DeviceCapabilities(rawValue: 1 << 4)
}

/// Initial session handshake metadata describing protocol version, Touch Surface dimensions, and capabilities.
public struct Handshake: Sendable, Equatable, Hashable {
    public var protocolVersion: UInt8

    /// Physical Touch Surface width in tenths of a millimeter (`0` when unspecified).
    public var surfaceWidthTenthsMM: UInt16

    /// Physical Touch Surface height in tenths of a millimeter (`0` when unspecified).
    public var surfaceHeightTenthsMM: UInt16

    public var capabilities: DeviceCapabilities

    public init(
        protocolVersion: UInt8 = ProtocolConstants.protocolVersion,
        surfaceWidthTenthsMM: UInt16 = 0,
        surfaceHeightTenthsMM: UInt16 = 0,
        capabilities: DeviceCapabilities = []
    ) {
        self.protocolVersion = protocolVersion
        self.surfaceWidthTenthsMM = surfaceWidthTenthsMM
        self.surfaceHeightTenthsMM = surfaceHeightTenthsMM
        self.capabilities = capabilities
    }

    /// Physical Touch Surface width in millimeters, or `nil` when `surfaceWidthTenthsMM == 0`.
    public var surfaceWidthMillimeters: Double? {
        surfaceWidthTenthsMM == 0 ? nil : Double(surfaceWidthTenthsMM) / 10.0
    }

    /// Physical Touch Surface height in millimeters, or `nil` when `surfaceHeightTenthsMM == 0`.
    public var surfaceHeightMillimeters: Double? {
        surfaceHeightTenthsMM == 0 ? nil : Double(surfaceHeightTenthsMM) / 10.0
    }
}

/// Lifecycle phase of an individual finger contact on the Touch Surface.
public enum TouchPhase: UInt8, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case began = 0
    case moved = 1
    case stationary = 2
    case ended = 3
    case cancelled = 4

    /// Whether the finger contact is currently resting on the Touch Surface.
    public var isActive: Bool {
        switch self {
        case .began, .moved, .stationary:
            return true
        case .ended, .cancelled:
            return false
        }
    }

    /// Whether dropping this frame would lose a state transition (touch down, lift, or cancel).
    public var isCritical: Bool {
        switch self {
        case .began, .ended, .cancelled:
            return true
        case .moved, .stationary:
            return false
        }
    }
}

/// Bitfield describing Touch Frame sampling and Touch Surface state flags.
public struct TouchFrameFlags: OptionSet, Sendable, Equatable, Hashable, Codable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    /// Sample came from coalesced high-frequency touch delivery (e.g. 120 Hz ProMotion).
    public static let coalesced = TouchFrameFlags(rawValue: 1 << 0)

    /// Touch Surface is in landscape geometry (`0x02`, matching the Phase 0 PoC flag bit).
    public static let landscape = TouchFrameFlags(rawValue: 1 << 1)

    /// Touch Surface is rotated to 270° landscape when set, or 90° landscape when clear.
    public static let orientation270 = TouchFrameFlags(rawValue: 1 << 2)

    /// Touch Surface is currently dimmed for idle OLED burn-in protection.
    public static let surfaceDimmed = TouchFrameFlags(rawValue: 1 << 3)
}

/// Normalized single-finger contact snapshot inside a ``TouchFrame``.
public struct TouchSample: Sendable, Equatable, Hashable {
    public var id: UInt8
    public var phase: TouchPhase

    /// Normalized horizontal coordinate across `0...65535`.
    public var x: UInt16

    /// Normalized vertical coordinate across `0...65535`.
    public var y: UInt16

    /// Normalized contact major radius across `0...65535`.
    public var majorRadius: UInt16

    public init(
        id: UInt8,
        phase: TouchPhase,
        x: UInt16,
        y: UInt16,
        majorRadius: UInt16 = 0
    ) {
        self.id = id
        self.phase = phase
        self.x = x
        self.y = y
        self.majorRadius = majorRadius
    }

    /// Horizontal position normalized to `0.0...1.0`.
    public var normalizedX: Double {
        Double(x) / Double(UInt16.max)
    }

    /// Vertical position normalized to `0.0...1.0`.
    public var normalizedY: Double {
        Double(y) / Double(UInt16.max)
    }

    /// Contact major radius normalized to `0.0...1.0`.
    public var normalizedMajorRadius: Double {
        Double(majorRadius) / Double(UInt16.max)
    }

    /// Quantizes a unit-range value (`0.0...1.0`) to `UInt16`, returning `0` for `NaN` and clamping out-of-range inputs.
    public static func quantizeUnit(_ value: Double) -> UInt16 {
        quantize(value, max: UInt16.max)
    }
}

/// Single timestamped snapshot of all active and ending finger contacts streamed from iTrackpad to iTrackpad Desktop.
public struct TouchFrame: Sendable, Equatable, Hashable {
    public var sequence: UInt16
    public var timestampMicroseconds: UInt64
    public var flags: TouchFrameFlags
    public var touches: [TouchSample]

    public init(
        sequence: UInt16,
        timestampMicroseconds: UInt64,
        flags: TouchFrameFlags = [.landscape],
        touches: [TouchSample]
    ) {
        self.sequence = sequence
        self.timestampMicroseconds = timestampMicroseconds
        self.flags = flags
        self.touches = touches
    }

    /// Whether any touch in this frame represents a critical phase transition (`began`, `ended`, or `cancelled`).
    public var isCritical: Bool {
        touches.contains { $0.phase.isCritical }
    }
}

/// Three-step Taptic click feedback strength matching macOS Trackpad Settings (`Light`, `Medium`, `Firm`).
public enum ClickStrength: UInt8, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case light = 0
    case medium = 1
    case firm = 2
}

/// Supported landscape orientations for the Touch Surface.
public enum LandscapeOrientation: UInt8, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case landscape90 = 0
    case landscape270 = 1

    /// Returns the opposite landscape orientation.
    public var toggled: LandscapeOrientation {
        switch self {
        case .landscape90:
            return .landscape270
        case .landscape270:
            return .landscape90
        }
    }
}

/// Subset of Trackpad Settings controlling behavior on iTrackpad, synced from iTrackpad Desktop.
public struct DevicePreferences: Sendable, Equatable, Hashable, Codable {
    public var hapticEnabled: Bool
    public var clickStrength: ClickStrength
    public var orientation: LandscapeOrientation
    public var idleDimSeconds: UInt16

    public init(
        hapticEnabled: Bool = true,
        clickStrength: ClickStrength = .medium,
        orientation: LandscapeOrientation = .landscape270,
        idleDimSeconds: UInt16 = ProtocolConstants.defaultIdleDimSeconds
    ) {
        self.hapticEnabled = hapticEnabled
        self.clickStrength = clickStrength
        self.orientation = orientation
        self.idleDimSeconds = idleDimSeconds
    }
}

/// Haptic feedback trigger sent from iTrackpad Desktop to iTrackpad for click or gesture actuation.
public struct HapticPulse: Sendable, Equatable, Hashable, Codable {
    public var strength: ClickStrength

    /// Optional explicit intensity (`0...255`), or `nil` to use the default intensity for `strength`.
    public var intensity: UInt8?

    public init(strength: ClickStrength, intensity: UInt8? = nil) {
        self.strength = strength
        self.intensity = intensity
    }

    /// Explicit intensity normalized to `0.0...1.0`, or `nil` when `intensity == nil`.
    public var normalizedIntensity: Double? {
        intensity.map { Double($0) / Double(UInt8.max) }
    }

    /// Quantizes a unit-range intensity (`0.0...1.0`) to `UInt8`, returning `0` for `NaN` and clamping out-of-range inputs.
    public static func quantizeIntensity(_ value: Double) -> UInt8 {
        quantize(value, max: UInt8.max)
    }
}

/// Strongly-typed message exchanged over the bidirectional BLE L2CAP channel.
public enum ProtocolMessage: Sendable, Equatable, Hashable {
    case handshake(Handshake)
    case touchFrame(TouchFrame)
    case devicePreferences(DevicePreferences)
    case orientationFlipRequest(LandscapeOrientation)
    case hapticPulse(HapticPulse)
    case ping(UInt32)
    case pong(UInt32)

    /// Wire discriminator matching this message case.
    public var messageType: ProtocolMessageType {
        switch self {
        case .handshake:
            return .handshake
        case .touchFrame:
            return .touchFrame
        case .devicePreferences:
            return .devicePreferences
        case .orientationFlipRequest:
            return .orientationFlipRequest
        case .hapticPulse:
            return .hapticPulse
        case .ping:
            return .ping
        case .pong:
            return .pong
        }
    }
}

private func quantize<T: UnsignedInteger & FixedWidthInteger>(_ value: Double, max maxValue: T) -> T {
    guard !value.isNaN else { return 0 }
    let clamped = min(max(value, 0.0), 1.0)
    return T((clamped * Double(maxValue)).rounded())
}
