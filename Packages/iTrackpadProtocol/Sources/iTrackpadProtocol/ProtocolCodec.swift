// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation

/// Errors thrown while validating, encoding, or decoding wire messages and L2CAP frames.
public enum ProtocolCodecError: Error, Sendable, Equatable, Hashable {
    case emptyPayload
    case unknownMessageType(UInt8)
    case invalidPayloadLength(messageType: ProtocolMessageType, expected: Int, actual: Int)
    case invalidFieldValue(field: String, rawValue: UInt64)
    case tooManyTouches(count: Int, maximum: Int)
    case payloadTooLarge(length: Int, maximum: Int)
    case invalidFrameHeader
    case invalidFrameLength(declared: Int, actual: Int)
}

/// Pure-Swift explicit little-endian binary codec for ``ProtocolMessage``.
public enum ProtocolCodec {
    private static let handshakePayloadSize = 10
    private static let devicePreferencesPayloadSize = 6
    private static let orientationFlipPayloadSize = 2
    private static let hapticPulsePayloadSize = 4
    private static let heartbeatPayloadSize = 5

    /// Encodes a message into a length-prefixed L2CAP frame (`[magic 0xA5][length UInt16 LE][payload]`).
    public static func encode(_ message: ProtocolMessage) throws -> Data {
        var buffer = Data()
        try encode(message, into: &buffer)
        return buffer
    }

    /// Appends a length-prefixed L2CAP frame for `message` directly into `buffer`.
    public static func encode(_ message: ProtocolMessage, into buffer: inout Data) throws {
        let payloadLength = try validatedPayloadByteCount(for: message)
        buffer.reserveCapacity(buffer.count + ProtocolConstants.frameHeaderSize + payloadLength)
        buffer.append(ProtocolConstants.frameMagic)
        appendUInt16LE(UInt16(payloadLength), to: &buffer)
        appendPayloadBytes(for: message, into: &buffer)
    }

    /// Encodes only the message payload without the L2CAP framing header.
    public static func encodePayload(_ message: ProtocolMessage) throws -> Data {
        let payloadLength = try validatedPayloadByteCount(for: message)
        var buffer = Data(capacity: payloadLength)
        appendPayloadBytes(for: message, into: &buffer)
        return buffer
    }

    /// Decodes a complete length-prefixed L2CAP frame (`[magic 0xA5][length UInt16 LE][payload]`).
    public static func decodeFrame(_ frame: Data) throws -> ProtocolMessage {
        guard frame.count >= ProtocolConstants.frameHeaderSize else {
            throw ProtocolCodecError.invalidFrameHeader
        }
        let base = frame.startIndex
        guard frame[base] == ProtocolConstants.frameMagic else {
            throw ProtocolCodecError.invalidFrameHeader
        }
        let declaredLength = Int(readUInt16LE(frame, offset: 1))
        guard declaredLength > 0, declaredLength <= ProtocolConstants.maxPayloadSize else {
            throw ProtocolCodecError.invalidFrameLength(
                declared: declaredLength,
                actual: frame.count - ProtocolConstants.frameHeaderSize
            )
        }
        let actualPayloadLength = frame.count - ProtocolConstants.frameHeaderSize
        guard actualPayloadLength == declaredLength else {
            throw ProtocolCodecError.invalidFrameLength(
                declared: declaredLength,
                actual: actualPayloadLength
            )
        }
        let payloadStart = base + ProtocolConstants.frameHeaderSize
        return try decodePayloadBytes(frame[payloadStart..<(payloadStart + declaredLength)])
    }

    /// Decodes a raw message payload (starting with ``ProtocolMessageType`` byte).
    public static func decodePayload(_ payload: Data) throws -> ProtocolMessage {
        try decodePayloadBytes(payload)
    }

    /// Zero-copy decoder accepting any byte slice (`Data`, `Data.SubSequence`, `[UInt8]`, `ArraySlice<UInt8>`).
    internal static func decodePayloadBytes<C: RandomAccessCollection>(
        _ payload: C
    ) throws -> ProtocolMessage where C.Element == UInt8, C.Index == Int {
        guard !payload.isEmpty else {
            throw ProtocolCodecError.emptyPayload
        }
        let base = payload.startIndex
        let rawType = payload[base]
        guard let messageType = ProtocolMessageType(rawValue: rawType) else {
            throw ProtocolCodecError.unknownMessageType(rawType)
        }

        switch messageType {
        case .handshake:
            try requireExactLength(payload.count, expected: handshakePayloadSize, type: .handshake)
            let version = payload[base + 1]
            let widthTenths = readUInt16LE(payload, offset: 2)
            let heightTenths = readUInt16LE(payload, offset: 4)
            let capabilitiesRaw = readUInt32LE(payload, offset: 6)
            return .handshake(
                Handshake(
                    protocolVersion: version,
                    surfaceWidthTenthsMM: widthTenths,
                    surfaceHeightTenthsMM: heightTenths,
                    capabilities: DeviceCapabilities(rawValue: capabilitiesRaw)
                )
            )

        case .touchFrame:
            guard payload.count >= ProtocolConstants.touchFrameHeaderPayloadSize else {
                throw ProtocolCodecError.invalidPayloadLength(
                    messageType: .touchFrame,
                    expected: ProtocolConstants.touchFrameHeaderPayloadSize,
                    actual: payload.count
                )
            }
            let sequence = readUInt16LE(payload, offset: 1)
            let timestampMicroseconds = readUInt64LE(payload, offset: 3)
            let flags = TouchFrameFlags(rawValue: payload[base + 11])
            let touchCount = Int(payload[base + 12])
            guard touchCount <= ProtocolConstants.maxTouchesPerFrame else {
                throw ProtocolCodecError.tooManyTouches(
                    count: touchCount,
                    maximum: ProtocolConstants.maxTouchesPerFrame
                )
            }
            let expectedLength = ProtocolConstants.touchFrameHeaderPayloadSize
                + touchCount * ProtocolConstants.touchSampleByteSize
            try requireExactLength(payload.count, expected: expectedLength, type: .touchFrame)

            var touches: [TouchSample] = []
            touches.reserveCapacity(touchCount)
            for index in 0..<touchCount {
                let offset = ProtocolConstants.touchFrameHeaderPayloadSize
                    + index * ProtocolConstants.touchSampleByteSize
                let id = payload[base + offset]
                let rawPhase = payload[base + offset + 1]
                guard let phase = TouchPhase(rawValue: rawPhase) else {
                    throw ProtocolCodecError.invalidFieldValue(
                        field: "touchPhase",
                        rawValue: UInt64(rawPhase)
                    )
                }
                let x = readUInt16LE(payload, offset: offset + 2)
                let y = readUInt16LE(payload, offset: offset + 4)
                let majorRadius = readUInt16LE(payload, offset: offset + 6)
                touches.append(
                    TouchSample(
                        id: id,
                        phase: phase,
                        x: x,
                        y: y,
                        majorRadius: majorRadius
                    )
                )
            }
            return .touchFrame(
                TouchFrame(
                    sequence: sequence,
                    timestampMicroseconds: timestampMicroseconds,
                    flags: flags,
                    touches: touches
                )
            )

        case .devicePreferences:
            try requireExactLength(payload.count, expected: devicePreferencesPayloadSize, type: .devicePreferences)
            let hapticEnabled = try decodeBool(payload[base + 1], field: "hapticEnabled")
            let clickStrength = try decodeClickStrength(payload[base + 2])
            let orientation = try decodeOrientation(payload[base + 3])
            let idleDimSeconds = readUInt16LE(payload, offset: 4)
            return .devicePreferences(
                DevicePreferences(
                    hapticEnabled: hapticEnabled,
                    clickStrength: clickStrength,
                    orientation: orientation,
                    idleDimSeconds: idleDimSeconds
                )
            )

        case .orientationFlipRequest:
            try requireExactLength(
                payload.count,
                expected: orientationFlipPayloadSize,
                type: .orientationFlipRequest
            )
            let orientation = try decodeOrientation(payload[base + 1])
            return .orientationFlipRequest(orientation)

        case .hapticPulse:
            try requireExactLength(payload.count, expected: hapticPulsePayloadSize, type: .hapticPulse)
            let strength = try decodeClickStrength(payload[base + 1])
            let hasIntensity = try decodeBool(payload[base + 2], field: "hasIntensity")
            let intensity = hasIntensity ? payload[base + 3] : nil
            return .hapticPulse(HapticPulse(strength: strength, intensity: intensity))

        case .ping:
            try requireExactLength(payload.count, expected: heartbeatPayloadSize, type: .ping)
            return .ping(readUInt32LE(payload, offset: 1))

        case .pong:
            try requireExactLength(payload.count, expected: heartbeatPayloadSize, type: .pong)
            return .pong(readUInt32LE(payload, offset: 1))
        }
    }

    // MARK: - Payload Size & Encoding Helpers

    private static func validatedPayloadByteCount(for message: ProtocolMessage) throws -> Int {
        let count: Int
        switch message {
        case .handshake:
            count = handshakePayloadSize
        case .touchFrame(let frame):
            let touchCount = frame.touches.count
            guard touchCount <= ProtocolConstants.maxTouchesPerFrame else {
                throw ProtocolCodecError.tooManyTouches(
                    count: touchCount,
                    maximum: ProtocolConstants.maxTouchesPerFrame
                )
            }
            count = ProtocolConstants.touchFrameHeaderPayloadSize
                + touchCount * ProtocolConstants.touchSampleByteSize
        case .devicePreferences:
            count = devicePreferencesPayloadSize
        case .orientationFlipRequest:
            count = orientationFlipPayloadSize
        case .hapticPulse:
            count = hapticPulsePayloadSize
        case .ping, .pong:
            count = heartbeatPayloadSize
        }

        guard count <= ProtocolConstants.maxPayloadSize else {
            throw ProtocolCodecError.payloadTooLarge(
                length: count,
                maximum: ProtocolConstants.maxPayloadSize
            )
        }
        return count
    }

    private static func appendPayloadBytes(for message: ProtocolMessage, into buffer: inout Data) {
        buffer.append(message.messageType.rawValue)

        switch message {
        case .handshake(let handshake):
            buffer.append(handshake.protocolVersion)
            appendUInt16LE(handshake.surfaceWidthTenthsMM, to: &buffer)
            appendUInt16LE(handshake.surfaceHeightTenthsMM, to: &buffer)
            appendUInt32LE(handshake.capabilities.rawValue, to: &buffer)

        case .touchFrame(let frame):
            appendUInt16LE(frame.sequence, to: &buffer)
            appendUInt64LE(frame.timestampMicroseconds, to: &buffer)
            buffer.append(frame.flags.rawValue)
            buffer.append(UInt8(frame.touches.count))
            for touch in frame.touches {
                buffer.append(touch.id)
                buffer.append(touch.phase.rawValue)
                appendUInt16LE(touch.x, to: &buffer)
                appendUInt16LE(touch.y, to: &buffer)
                appendUInt16LE(touch.majorRadius, to: &buffer)
            }

        case .devicePreferences(let preferences):
            buffer.append(preferences.hapticEnabled ? 1 : 0)
            buffer.append(preferences.clickStrength.rawValue)
            buffer.append(preferences.orientation.rawValue)
            appendUInt16LE(preferences.idleDimSeconds, to: &buffer)

        case .orientationFlipRequest(let orientation):
            buffer.append(orientation.rawValue)

        case .hapticPulse(let pulse):
            buffer.append(pulse.strength.rawValue)
            if let intensity = pulse.intensity {
                buffer.append(1)
                buffer.append(intensity)
            } else {
                buffer.append(0)
                buffer.append(0)
            }

        case .ping(let token), .pong(let token):
            appendUInt32LE(token, to: &buffer)
        }
    }

    // MARK: - Field & Length Validation Helpers

    private static func requireExactLength(
        _ actual: Int,
        expected: Int,
        type: ProtocolMessageType
    ) throws {
        guard actual == expected else {
            throw ProtocolCodecError.invalidPayloadLength(
                messageType: type,
                expected: expected,
                actual: actual
            )
        }
    }

    private static func decodeBool(_ byte: UInt8, field: String) throws -> Bool {
        switch byte {
        case 0:
            return false
        case 1:
            return true
        default:
            throw ProtocolCodecError.invalidFieldValue(field: field, rawValue: UInt64(byte))
        }
    }

    private static func decodeClickStrength(_ byte: UInt8) throws -> ClickStrength {
        guard let value = ClickStrength(rawValue: byte) else {
            throw ProtocolCodecError.invalidFieldValue(field: "clickStrength", rawValue: UInt64(byte))
        }
        return value
    }

    private static func decodeOrientation(_ byte: UInt8) throws -> LandscapeOrientation {
        guard let value = LandscapeOrientation(rawValue: byte) else {
            throw ProtocolCodecError.invalidFieldValue(field: "orientation", rawValue: UInt64(byte))
        }
        return value
    }

    // MARK: - Explicit Little-Endian Integer Helpers

    private static func appendUInt16LE(_ value: UInt16, to buffer: inout Data) {
        buffer.append(UInt8(truncatingIfNeeded: value))
        buffer.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    private static func appendUInt32LE(_ value: UInt32, to buffer: inout Data) {
        for shift in stride(from: 0, to: 32, by: 8) {
            buffer.append(UInt8(truncatingIfNeeded: value >> shift))
        }
    }

    private static func appendUInt64LE(_ value: UInt64, to buffer: inout Data) {
        for shift in stride(from: 0, to: 64, by: 8) {
            buffer.append(UInt8(truncatingIfNeeded: value >> shift))
        }
    }

    private static func readUInt16LE<C: RandomAccessCollection>(
        _ bytes: C,
        offset: Int
    ) -> UInt16 where C.Element == UInt8, C.Index == Int {
        let index = bytes.startIndex + offset
        return UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
    }

    private static func readUInt32LE<C: RandomAccessCollection>(
        _ bytes: C,
        offset: Int
    ) -> UInt32 where C.Element == UInt8, C.Index == Int {
        let index = bytes.startIndex + offset
        return UInt32(bytes[index])
            | (UInt32(bytes[index + 1]) << 8)
            | (UInt32(bytes[index + 2]) << 16)
            | (UInt32(bytes[index + 3]) << 24)
    }

    private static func readUInt64LE<C: RandomAccessCollection>(
        _ bytes: C,
        offset: Int
    ) -> UInt64 where C.Element == UInt8, C.Index == Int {
        let index = bytes.startIndex + offset
        var value: UInt64 = 0
        for byteOffset in 0..<8 {
            value |= UInt64(bytes[index + byteOffset]) << (byteOffset * 8)
        }
        return value
    }
}
