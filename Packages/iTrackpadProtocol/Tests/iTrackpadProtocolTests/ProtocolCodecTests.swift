// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import Testing
@testable import iTrackpadProtocol

@Suite("ProtocolCodec & Types")
struct ProtocolCodecTests {
    @Test("BLE UUID and framing constants match specification")
    func constantsAreValidAndConsistent() {
        #expect(ProtocolConstants.serviceUUIDString == "7E2A0001-8C4B-4F3A-9D1E-6A5B4C3D2E1F")
        #expect(ProtocolConstants.psmCharacteristicUUIDString == "7E2A0002-8C4B-4F3A-9D1E-6A5B4C3D2E1F")
        #expect(UUID(uuidString: ProtocolConstants.serviceUUIDString) != nil)
        #expect(UUID(uuidString: ProtocolConstants.psmCharacteristicUUIDString) != nil)
        #expect(ProtocolConstants.protocolVersion == 1)
        #expect(ProtocolConstants.frameMagic == 0xA5)
        #expect(ProtocolConstants.frameLengthFieldSize == 2)
        #expect(ProtocolConstants.frameHeaderSize == 3)
        #expect(ProtocolConstants.maxPayloadSize == 1024)
        #expect(ProtocolConstants.defaultMaxBufferSize == 8192)
        #expect(ProtocolConstants.maxTouchesPerFrame == 16)
        #expect(ProtocolConstants.touchFrameHeaderPayloadSize == 13)
        #expect(ProtocolConstants.touchSampleByteSize == 8)
        #expect(ProtocolConstants.defaultIdleDimSeconds == 60)
        #expect(ProtocolConstants.recommendedL2CAPBatchSize == 240)
    }

    @Test("Round-trip every ProtocolMessage variant and boundary value")
    func roundTripAllMessageVariants() throws {
        let messages: [ProtocolMessage] = [
            .handshake(
                Handshake(
                    protocolVersion: ProtocolConstants.protocolVersion,
                    surfaceWidthTenthsMM: 1470,
                    surfaceHeightTenthsMM: 680,
                    capabilities: [.proMotion120Hz, .haptics, .orientationFlip, .idleDimming, .encryptedL2CAP]
                )
            ),
            .handshake(
                Handshake(
                    protocolVersion: UInt8.max,
                    surfaceWidthTenthsMM: 0,
                    surfaceHeightTenthsMM: UInt16.max,
                    capabilities: DeviceCapabilities(rawValue: UInt32.max)
                )
            ),
            .touchFrame(
                TouchFrame(
                    sequence: 0,
                    timestampMicroseconds: 0,
                    flags: [],
                    touches: []
                )
            ),
            .touchFrame(
                TouchFrame(
                    sequence: UInt16.max,
                    timestampMicroseconds: UInt64.max,
                    flags: [.coalesced, .landscape, .orientation270, .surfaceDimmed],
                    touches: [
                        TouchSample(id: 0, phase: .began, x: 0, y: 0, majorRadius: 0),
                        TouchSample(id: 255, phase: .cancelled, x: UInt16.max, y: UInt16.max, majorRadius: UInt16.max),
                    ]
                )
            ),
            .devicePreferences(
                DevicePreferences(
                    hapticEnabled: true,
                    clickStrength: .firm,
                    orientation: .landscape90,
                    idleDimSeconds: 0
                )
            ),
            .devicePreferences(
                DevicePreferences(
                    hapticEnabled: false,
                    clickStrength: .light,
                    orientation: .landscape270,
                    idleDimSeconds: UInt16.max
                )
            ),
            .orientationFlipRequest(.landscape90),
            .orientationFlipRequest(.landscape270),
            .hapticPulse(HapticPulse(strength: .light, intensity: nil)),
            .hapticPulse(HapticPulse(strength: .medium, intensity: 0)),
            .hapticPulse(HapticPulse(strength: .firm, intensity: UInt8.max)),
            .ping(0),
            .ping(0x1234_5678),
            .ping(UInt32.max),
            .pong(0),
            .pong(0xCAFE_BABE),
            .pong(UInt32.max),
        ]

        for message in messages {
            let frame = try ProtocolCodec.encode(message)
            let decodedFrame = try ProtocolCodec.decodeFrame(frame)
            #expect(decodedFrame == message)

            let payload = try ProtocolCodec.encodePayload(message)
            let decodedPayload = try ProtocolCodec.decodePayload(payload)
            #expect(decodedPayload == message)
            #expect(frame.count == ProtocolConstants.frameHeaderSize + payload.count)
        }
    }

    @Test("Round-trip all TouchPhase, ClickStrength, LandscapeOrientation, and 0...10 + 16 touch counts")
    func roundTripEnumsAndTouchCounts() throws {
        for phase in TouchPhase.allCases {
            let sample = TouchSample(id: phase.rawValue &+ 1, phase: phase, x: 32768, y: 16384, majorRadius: 4096)
            let frame = TouchFrame(sequence: UInt16(phase.rawValue), timestampMicroseconds: 42_000, touches: [sample])
            let decoded = try ProtocolCodec.decodeFrame(ProtocolCodec.encode(.touchFrame(frame)))
            #expect(decoded == .touchFrame(frame))
        }

        for strength in ClickStrength.allCases {
            for orientation in LandscapeOrientation.allCases {
                let prefs = DevicePreferences(
                    hapticEnabled: strength != .medium,
                    clickStrength: strength,
                    orientation: orientation,
                    idleDimSeconds: 60
                )
                let decodedPrefs = try ProtocolCodec.decodeFrame(ProtocolCodec.encode(.devicePreferences(prefs)))
                #expect(decodedPrefs == .devicePreferences(prefs))

                let decodedFlip = try ProtocolCodec.decodeFrame(
                    ProtocolCodec.encode(.orientationFlipRequest(orientation))
                )
                #expect(decodedFlip == .orientationFlipRequest(orientation))

                let pulse = HapticPulse(strength: strength, intensity: 128)
                let decodedPulse = try ProtocolCodec.decodeFrame(ProtocolCodec.encode(.hapticPulse(pulse)))
                #expect(decodedPulse == .hapticPulse(pulse))
            }
        }

        for count in Array(0...10) + [ProtocolConstants.maxTouchesPerFrame] {
            let samples = (0..<count).map { index in
                TouchSample(
                    id: UInt8(index + 1),
                    phase: TouchPhase.allCases[index % TouchPhase.allCases.count],
                    x: UInt16(index * 4000),
                    y: UInt16(65535 - index * 3500),
                    majorRadius: UInt16(1000 + index * 250)
                )
            }
            let frame = TouchFrame(
                sequence: UInt16(count),
                timestampMicroseconds: 1_000_000 + UInt64(count) * 8333,
                flags: [.coalesced, .landscape],
                touches: samples
            )
            let encoded = try ProtocolCodec.encode(.touchFrame(frame))
            #expect(encoded.count == 3 + 13 + count * 8)
            #expect(try ProtocolCodec.decodeFrame(encoded) == .touchFrame(frame))
        }
    }

    @Test("1-finger TouchFrame wire size is compact (<= 24 bytes including framing)")
    func oneFingerTouchFrameByteSize() throws {
        let zeroFinger = TouchFrame(sequence: 1, timestampMicroseconds: 1000, touches: [])
        #expect(try ProtocolCodec.encode(.touchFrame(zeroFinger)).count == 16)

        let oneFinger = TouchFrame(
            sequence: 1,
            timestampMicroseconds: 8333,
            flags: [.coalesced, .landscape],
            touches: [TouchSample(id: 1, phase: .moved, x: 32768, y: 32768, majorRadius: 16384)]
        )
        let oneFingerBytes = try ProtocolCodec.encode(.touchFrame(oneFinger))
        #expect(oneFingerBytes.count == 24)
        #expect(oneFingerBytes.count <= 24)

        let twoFinger = TouchFrame(
            sequence: 2,
            timestampMicroseconds: 16666,
            touches: [
                TouchSample(id: 1, phase: .moved, x: 100, y: 200, majorRadius: 300),
                TouchSample(id: 2, phase: .moved, x: 400, y: 500, majorRadius: 600),
            ]
        )
        #expect(try ProtocolCodec.encode(.touchFrame(twoFinger)).count == 32)
    }

    @Test("Wire layout uses explicit little-endian byte order")
    func wireEndiannessLayout() throws {
        let sample = TouchSample(id: 0x09, phase: .stationary, x: 0x1234, y: 0xABCD, majorRadius: 0x5678)
        let frame = TouchFrame(
            sequence: 0x0102,
            timestampMicroseconds: 0x0807_0605_0403_0201,
            flags: [.coalesced, .landscape],
            touches: [sample]
        )
        let bytes = Array(try ProtocolCodec.encode(.touchFrame(frame)))
        let expected: [UInt8] = [
            0xA5,                   // magic
            0x15, 0x00,             // payload length = 21 LE
            0x02,                   // message type = touchFrame
            0x02, 0x01,             // sequence LE
            0x01, 0x02, 0x03, 0x04, // timestampMicroseconds low LE
            0x05, 0x06, 0x07, 0x08, // timestampMicroseconds high LE
            0x03,                   // flags = coalesced (0x01) | landscape (0x02)
            0x01,                   // touchCount = 1
            0x09,                   // id
            0x02,                   // phase = stationary
            0x34, 0x12,             // x LE
            0xCD, 0xAB,             // y LE
            0x78, 0x56,             // majorRadius LE
        ]
        #expect(bytes == expected)

        let pingBytes = Array(try ProtocolCodec.encode(.ping(0x1122_3344)))
        #expect(pingBytes == [0xA5, 0x05, 0x00, 0x06, 0x44, 0x33, 0x22, 0x11])

        let handshakeBytes = Array(
            try ProtocolCodec.encode(
                .handshake(
                    Handshake(
                        protocolVersion: 1,
                        surfaceWidthTenthsMM: 0x05BE,
                        surfaceHeightTenthsMM: 0x02A8,
                        capabilities: DeviceCapabilities(rawValue: 0x0000_001F)
                    )
                )
            )
        )
        #expect(handshakeBytes == [0xA5, 0x0A, 0x00, 0x01, 0x01, 0xBE, 0x05, 0xA8, 0x02, 0x1F, 0x00, 0x00, 0x00])
    }

    @Test("Decodes Data slices with non-zero startIndex and appends frames into existing buffer")
    func nonZeroStartIndexSlicesAndBufferAppend() throws {
        let first = ProtocolMessage.ping(77)
        let second = ProtocolMessage.orientationFlipRequest(.landscape90)
        var batch = Data([0xDE, 0xAD, 0xBE, 0xEF])
        let firstOffset = batch.count
        try ProtocolCodec.encode(first, into: &batch)
        let secondOffset = batch.count
        try ProtocolCodec.encode(second, into: &batch)

        let firstFrameSlice = batch[firstOffset..<secondOffset]
        #expect(firstFrameSlice.startIndex > 0)
        #expect(try ProtocolCodec.decodeFrame(firstFrameSlice) == first)

        let secondPayloadSlice = batch[(secondOffset + ProtocolConstants.frameHeaderSize)..<batch.count]
        #expect(secondPayloadSlice.startIndex > 0)
        #expect(try ProtocolCodec.decodePayload(secondPayloadSlice) == second)
    }

    @Test("Codable persistence and domain helper behaviors")
    func codableAndDomainHelpers() throws {
        let prefs = DevicePreferences(
            hapticEnabled: false,
            clickStrength: .firm,
            orientation: .landscape90,
            idleDimSeconds: 90
        )
        let encodedPrefs = try JSONEncoder().encode(prefs)
        let decodedPrefs = try JSONDecoder().decode(DevicePreferences.self, from: encodedPrefs)
        #expect(decodedPrefs == prefs)

        let pulse = HapticPulse(strength: .medium, intensity: HapticPulse.quantizeIntensity(0.5))
        let encodedPulse = try JSONEncoder().encode(pulse)
        #expect(try JSONDecoder().decode(HapticPulse.self, from: encodedPulse) == pulse)

        let caps: DeviceCapabilities = [.proMotion120Hz, .encryptedL2CAP]
        #expect(try JSONDecoder().decode(DeviceCapabilities.self, from: JSONEncoder().encode(caps)) == caps)

        let flags: TouchFrameFlags = [.coalesced, .surfaceDimmed]
        #expect(try JSONDecoder().decode(TouchFrameFlags.self, from: JSONEncoder().encode(flags)) == flags)

        #expect(TouchSample.quantizeUnit(-0.5) == 0)
        #expect(TouchSample.quantizeUnit(1.5) == UInt16.max)
        #expect(TouchSample.quantizeUnit(.nan) == 0)
        #expect(TouchSample.quantizeUnit(0.0) == 0)
        #expect(TouchSample.quantizeUnit(1.0) == UInt16.max)

        #expect(HapticPulse.quantizeIntensity(-1.0) == 0)
        #expect(HapticPulse.quantizeIntensity(2.0) == UInt8.max)
        #expect(HapticPulse.quantizeIntensity(.nan) == 0)
        #expect(HapticPulse(strength: .light, intensity: nil).normalizedIntensity == nil)
        #expect(HapticPulse(strength: .light, intensity: 255).normalizedIntensity == 1.0)

        let sample = TouchSample(id: 1, phase: .moved, x: UInt16.max, y: 0, majorRadius: UInt16.max)
        #expect(sample.normalizedX == 1.0)
        #expect(sample.normalizedY == 0.0)
        #expect(sample.normalizedMajorRadius == 1.0)

        #expect(TouchPhase.began.isActive && TouchPhase.began.isCritical)
        #expect(TouchPhase.moved.isActive && !TouchPhase.moved.isCritical)
        #expect(TouchPhase.stationary.isActive && !TouchPhase.stationary.isCritical)
        #expect(!TouchPhase.ended.isActive && TouchPhase.ended.isCritical)
        #expect(!TouchPhase.cancelled.isActive && TouchPhase.cancelled.isCritical)

        let movedOnlyFrame = TouchFrame(sequence: 1, timestampMicroseconds: 1, touches: [sample])
        #expect(!movedOnlyFrame.isCritical)
        let beganFrame = TouchFrame(
            sequence: 2,
            timestampMicroseconds: 2,
            touches: [TouchSample(id: 1, phase: .began, x: 0, y: 0)]
        )
        #expect(beganFrame.isCritical)

        #expect(LandscapeOrientation.landscape90.toggled == .landscape270)
        #expect(LandscapeOrientation.landscape270.toggled == .landscape90)

        let unspecifiedHandshake = Handshake()
        #expect(unspecifiedHandshake.surfaceWidthMillimeters == nil)
        #expect(unspecifiedHandshake.surfaceHeightMillimeters == nil)

        let sizedHandshake = Handshake(surfaceWidthTenthsMM: 1475, surfaceHeightTenthsMM: 682)
        #expect(sizedHandshake.surfaceWidthMillimeters == 147.5)
        #expect(sizedHandshake.surfaceHeightMillimeters == 68.2)
    }

    @Test("Negative validation rejects malformed payloads and invalid frame envelopes")
    func validationErrors() throws {
        #expect(throws: ProtocolCodecError.emptyPayload) {
            try ProtocolCodec.decodePayload(Data())
        }

        #expect(throws: ProtocolCodecError.unknownMessageType(0xFE)) {
            try ProtocolCodec.decodePayload(Data([0xFE, 0x01, 0x02]))
        }

        #expect(throws: ProtocolCodecError.invalidPayloadLength(messageType: .handshake, expected: 10, actual: 9)) {
            try ProtocolCodec.decodePayload(Data([0x01, 1, 0, 0, 0, 0, 0, 0, 0]))
        }

        #expect(throws: ProtocolCodecError.invalidPayloadLength(messageType: .ping, expected: 5, actual: 6)) {
            try ProtocolCodec.decodePayload(Data([0x06, 0, 0, 0, 0, 0]))
        }

        #expect(
            throws: ProtocolCodecError.invalidPayloadLength(
                messageType: .touchFrame,
                expected: 13,
                actual: 12
            )
        ) {
            try ProtocolCodec.decodePayload(Data(repeating: 0x02, count: 12))
        }

        #expect(throws: ProtocolCodecError.invalidFieldValue(field: "hapticEnabled", rawValue: 2)) {
            try ProtocolCodec.decodePayload(Data([0x03, 0x02, 0x01, 0x01, 0x3C, 0x00]))
        }

        #expect(throws: ProtocolCodecError.invalidFieldValue(field: "clickStrength", rawValue: 9)) {
            try ProtocolCodec.decodePayload(Data([0x03, 0x01, 0x09, 0x01, 0x3C, 0x00]))
        }

        #expect(throws: ProtocolCodecError.invalidFieldValue(field: "orientation", rawValue: 4)) {
            try ProtocolCodec.decodePayload(Data([0x04, 0x04]))
        }

        #expect(throws: ProtocolCodecError.invalidFieldValue(field: "hasIntensity", rawValue: 3)) {
            try ProtocolCodec.decodePayload(Data([0x05, 0x01, 0x03, 0x80]))
        }

        var invalidTouchPhasePayload = try ProtocolCodec.encodePayload(
            .touchFrame(
                TouchFrame(
                    sequence: 1,
                    timestampMicroseconds: 10,
                    touches: [TouchSample(id: 1, phase: .began, x: 0, y: 0)]
                )
            )
        )
        invalidTouchPhasePayload[14] = 99
        #expect(throws: ProtocolCodecError.invalidFieldValue(field: "touchPhase", rawValue: 99)) {
            try ProtocolCodec.decodePayload(invalidTouchPhasePayload)
        }

        let tooManySamples = (0..<(ProtocolConstants.maxTouchesPerFrame + 1)).map {
            TouchSample(id: UInt8($0), phase: .moved, x: 0, y: 0)
        }
        #expect(
            throws: ProtocolCodecError.tooManyTouches(
                count: ProtocolConstants.maxTouchesPerFrame + 1,
                maximum: ProtocolConstants.maxTouchesPerFrame
            )
        ) {
            try ProtocolCodec.encode(
                .touchFrame(TouchFrame(sequence: 1, timestampMicroseconds: 1, touches: tooManySamples))
            )
        }

        var tooManyTouchPayload = try ProtocolCodec.encodePayload(
            .touchFrame(TouchFrame(sequence: 1, timestampMicroseconds: 1, touches: []))
        )
        tooManyTouchPayload[12] = UInt8(ProtocolConstants.maxTouchesPerFrame + 1)
        #expect(
            throws: ProtocolCodecError.tooManyTouches(
                count: ProtocolConstants.maxTouchesPerFrame + 1,
                maximum: ProtocolConstants.maxTouchesPerFrame
            )
        ) {
            try ProtocolCodec.decodePayload(tooManyTouchPayload)
        }

        #expect(throws: ProtocolCodecError.invalidFrameHeader) {
            try ProtocolCodec.decodeFrame(Data([0xA5, 0x01]))
        }
        #expect(throws: ProtocolCodecError.invalidFrameHeader) {
            try ProtocolCodec.decodeFrame(Data([0x00, 0x05, 0x00, 0x06, 0, 0, 0, 0]))
        }
        #expect(throws: ProtocolCodecError.invalidFrameLength(declared: 0, actual: 1)) {
            try ProtocolCodec.decodeFrame(Data([0xA5, 0x00, 0x00, 0x01]))
        }
        #expect(throws: ProtocolCodecError.invalidFrameLength(declared: 5, actual: 4)) {
            try ProtocolCodec.decodeFrame(Data([0xA5, 0x05, 0x00, 0x06, 0, 0, 0]))
        }
        #expect(throws: ProtocolCodecError.invalidFrameLength(declared: 2048, actual: 2)) {
            try ProtocolCodec.decodeFrame(Data([0xA5, 0x00, 0x08, 0x06, 0x00]))
        }
    }
}
