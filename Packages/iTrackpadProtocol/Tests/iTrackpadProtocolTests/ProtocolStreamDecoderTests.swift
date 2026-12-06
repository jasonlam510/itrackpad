// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation
import Testing
@testable import iTrackpadProtocol

@Suite("ProtocolStreamDecoder")
struct ProtocolStreamDecoderTests {
    private static func sampleMessages() -> [ProtocolMessage] {
        [
            .handshake(
                Handshake(
                    protocolVersion: ProtocolConstants.protocolVersion,
                    surfaceWidthTenthsMM: 1470,
                    surfaceHeightTenthsMM: 680,
                    capabilities: [.proMotion120Hz, .haptics, .orientationFlip]
                )
            ),
            .touchFrame(
                TouchFrame(
                    sequence: 1,
                    timestampMicroseconds: 8333,
                    flags: [.coalesced, .landscape],
                    touches: [
                        TouchSample(id: 1, phase: .began, x: 10_000, y: 20_000, majorRadius: 5_000)
                    ]
                )
            ),
            .touchFrame(
                TouchFrame(
                    sequence: 2,
                    timestampMicroseconds: 16_666,
                    flags: [.landscape, .orientation270],
                    touches: [
                        TouchSample(id: 1, phase: .moved, x: 12_000, y: 21_500, majorRadius: 5_100),
                        TouchSample(id: 2, phase: .began, x: 35_000, y: 40_000, majorRadius: 4_800),
                    ]
                )
            ),
            .devicePreferences(
                DevicePreferences(
                    hapticEnabled: true,
                    clickStrength: .medium,
                    orientation: .landscape270,
                    idleDimSeconds: 60
                )
            ),
            .orientationFlipRequest(.landscape90),
            .hapticPulse(HapticPulse(strength: .firm, intensity: 210)),
            .ping(0xDEAD_BEEF),
            .pong(0xDEAD_BEEF),
        ]
    }

    private static func encodedStream(for messages: [ProtocolMessage]) throws -> Data {
        var stream = Data()
        for message in messages {
            try ProtocolCodec.encode(message, into: &stream)
        }
        return stream
    }

    @Test("Single-byte streaming decodes every message type cleanly")
    func singleByteStreaming() throws {
        let messages = Self.sampleMessages()
        let wire = try Self.encodedStream(for: messages)

        var decoder = ProtocolStreamDecoder()
        var decoded: [ProtocolMessage] = []
        for byte in wire {
            decoded.append(contentsOf: decoder.append(Data([byte])))
        }

        #expect(decoded == messages)
        #expect(decoder.bufferedByteCount == 0)
        #expect(decoder.statistics.decodedMessageCount == UInt64(messages.count))
        #expect(decoder.statistics.discardedByteCount == 0)
    }

    @Test("Split headers across 1+2 and 2+1 boundaries and partial payloads reassemble")
    func splitHeadersAndTruncatedReset() throws {
        let first = ProtocolMessage.ping(123_456)
        let second = ProtocolMessage.devicePreferences(
            DevicePreferences(hapticEnabled: false, clickStrength: .light, orientation: .landscape90, idleDimSeconds: 45)
        )
        let firstFrame = try ProtocolCodec.encode(first)
        let secondFrame = try ProtocolCodec.encode(second)

        var decoder = ProtocolStreamDecoder()
        // 1-byte header prefix, then remaining 2 header bytes, then payload split in two
        #expect(decoder.append(firstFrame.prefix(1)).isEmpty)
        #expect(decoder.bufferedByteCount == 1)
        #expect(decoder.append(firstFrame.dropFirst(1).prefix(2)).isEmpty)
        #expect(decoder.bufferedByteCount == 3)
        #expect(decoder.append(firstFrame.dropFirst(3).prefix(2)).isEmpty)
        #expect(decoder.bufferedByteCount == 5)
        #expect(decoder.append(firstFrame.dropFirst(5)) == [first])
        #expect(decoder.bufferedByteCount == 0)

        // 2-byte header prefix + remaining 1 header byte + payload
        #expect(decoder.append(secondFrame.prefix(2)).isEmpty)
        #expect(decoder.bufferedByteCount == 2)
        #expect(decoder.append(secondFrame.dropFirst(2).prefix(1)).isEmpty)
        #expect(decoder.bufferedByteCount == 3)
        #expect(decoder.append(secondFrame.dropFirst(3)) == [second])
        #expect(decoder.bufferedByteCount == 0)

        // Truncated frame cleared by reset()
        #expect(decoder.append(firstFrame.prefix(4)).isEmpty)
        #expect(decoder.bufferedByteCount == 4)
        decoder.reset()
        #expect(decoder.bufferedByteCount == 0)
        #expect(decoder.append(firstFrame) == [first])
        decoder.resetStatistics()
        #expect(decoder.statistics == ProtocolStreamDecoder.Statistics())
    }

    @Test("Seeded deterministic pseudo-random chunk boundaries decode 64 mixed frames")
    func deterministicRandomChunkBoundaries() throws {
        var expected: [ProtocolMessage] = []
        for index in 0..<64 {
            switch index % 7 {
            case 0:
                expected.append(
                    .handshake(
                        Handshake(
                            protocolVersion: ProtocolConstants.protocolVersion,
                            surfaceWidthTenthsMM: 1470,
                            surfaceHeightTenthsMM: 680,
                            capabilities: [.proMotion120Hz, .haptics]
                        )
                    )
                )
            case 1, 2:
                let fingerCount = (index % 5) + 1
                let touches = (0..<fingerCount).map { slot in
                    TouchSample(
                        id: UInt8(slot + 1),
                        phase: TouchPhase.allCases[(index + slot) % TouchPhase.allCases.count],
                        x: UInt16((index * 977 + slot * 4099) & 0xFFFF),
                        y: UInt16((index * 541 + slot * 8191) & 0xFFFF),
                        majorRadius: UInt16(2048 + slot * 512)
                    )
                }
                expected.append(
                    .touchFrame(
                        TouchFrame(
                            sequence: UInt16(index),
                            timestampMicroseconds: UInt64(index) * 8333,
                            flags: [.coalesced, .landscape],
                            touches: touches
                        )
                    )
                )
            case 3:
                expected.append(
                    .devicePreferences(
                        DevicePreferences(
                            hapticEnabled: index.isMultiple(of: 2),
                            clickStrength: ClickStrength.allCases[index % 3],
                            orientation: LandscapeOrientation.allCases[index % 2],
                            idleDimSeconds: UInt16(30 + index)
                        )
                    )
                )
            case 4:
                expected.append(.orientationFlipRequest(LandscapeOrientation.allCases[index % 2]))
            case 5:
                expected.append(.hapticPulse(HapticPulse(strength: .medium, intensity: UInt8(index * 3))))
            default:
                expected.append(index.isMultiple(of: 2) ? .ping(UInt32(index)) : .pong(UInt32(index)))
            }
        }

        let wire = try Self.encodedStream(for: expected)
        var state: UInt64 = 0x5EED_CAFE_1234_5678
        var offset = 0
        var decoder = ProtocolStreamDecoder()
        var decoded: [ProtocolMessage] = []

        while offset < wire.count {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let step = Int((state >> 32) % 19) + 1
            let end = min(offset + step, wire.count)
            decoded.append(contentsOf: decoder.append(wire[offset..<end]))
            offset = end
        }

        #expect(decoded == expected)
        #expect(decoder.bufferedByteCount == 0)
        #expect(decoder.statistics.decodedMessageCount == UInt64(expected.count))
    }

    @Test("Multiple coalesced frames and bursts exceeding maxBufferSize decode without overflow")
    func coalescedAndLargeBurstDecoding() throws {
        let single = ProtocolMessage.touchFrame(
            TouchFrame(
                sequence: 9,
                timestampMicroseconds: 99_999,
                touches: [TouchSample(id: 1, phase: .moved, x: 500, y: 600, majorRadius: 700)]
            )
        )
        let burst = Array(repeating: single, count: 40) // 40 * 24 = 960 bytes > maxBufferSize (256)
        let wire = try Self.encodedStream(for: burst)

        var decoder = ProtocolStreamDecoder(maxPayloadSize: 256, maxBufferSize: 256)
        let events = decoder.appendCapturingEvents(wire)
        let decoded = events.compactMap { event -> ProtocolMessage? in
            if case .message(let msg) = event { return msg }
            return nil
        }

        #expect(decoded == burst)
        #expect(decoder.bufferedByteCount == 0)
        #expect(decoder.statistics.bufferOverflowCount == 0)
        #expect(decoder.statistics.decodedMessageCount == 40)
    }

    @Test("Oversized length, zero length, and garbage bytes recover cleanly")
    func invalidLengthAndGarbageRecovery() throws {
        let validA = ProtocolMessage.ping(1)
        let validB = ProtocolMessage.pong(2)

        var stream = Data([0x11, 0x22, 0x33]) // leading garbage
        stream.append(contentsOf: [0xA5, 0x00, 0x00]) // zero-length header
        stream.append(contentsOf: [0xA5, 0xFF, 0xFF]) // oversized header (65535)
        stream.append(contentsOf: [0xA5, 0x01, 0x04]) // maxPayloadSize + 1 (1025)
        try ProtocolCodec.encode(validA, into: &stream)
        stream.append(contentsOf: [0x99, 0x88]) // interleaved garbage
        // False magic byte followed immediately by a valid frame inside its rejected length bytes
        stream.append(0xA5)
        try ProtocolCodec.encode(validB, into: &stream)

        var decoder = ProtocolStreamDecoder()
        let events = decoder.appendCapturingEvents(stream)

        #expect(
            events == [
                .discardedBytes(count: 3),
                .invalidFrameLength(0),
                .discardedBytes(count: 2),
                .invalidFrameLength(0xFFFF),
                .discardedBytes(count: 2),
                .invalidFrameLength(ProtocolConstants.maxPayloadSize + 1),
                .discardedBytes(count: 2),
                .message(validA),
                .discardedBytes(count: 2),
                .invalidFrameLength(Int(UInt16(0xA5) | (UInt16(0x05) << 8))),
                .message(validB),
            ]
        )
        #expect(decoder.statistics.decodedMessageCount == 2)
        #expect(decoder.statistics.invalidFrameLengthCount == 4)
        #expect(decoder.statistics.discardedByteCount == 15)
    }

    @Test("Unknown message types skip exact framed payload even when containing 0xA5 bytes")
    func unknownMessageTypeSkipping() throws {
        let before = ProtocolMessage.ping(10)
        let after = ProtocolMessage.pong(20)

        var stream = try ProtocolCodec.encode(before)
        // Unknown type 0x7E with 6-byte payload containing multiple 0xA5 bytes inside
        let unknownPayload: [UInt8] = [0x7E, 0xA5, 0x01, 0x00, 0xA5, 0xFF]
        stream.append(0xA5)
        stream.append(UInt8(unknownPayload.count))
        stream.append(0x00)
        stream.append(contentsOf: unknownPayload)
        try ProtocolCodec.encode(after, into: &stream)

        var decoder = ProtocolStreamDecoder()
        let events = decoder.appendCapturingEvents(stream)
        #expect(
            events == [
                .message(before),
                .skippedUnknownMessageType(0x7E, payloadLength: unknownPayload.count),
                .message(after),
            ]
        )
        #expect(decoder.statistics.skippedUnknownMessageCount == 1)
        #expect(decoder.statistics.decodedMessageCount == 2)
        #expect(decoder.bufferedByteCount == 0)
    }

    @Test("Malformed payload inside valid frame reports error and recovers for next frame")
    func malformedPayloadRecovery() throws {
        let valid = ProtocolMessage.orientationFlipRequest(.landscape270)
        var stream = Data([0xA5, 0x02, 0x00, 0x04, 0x7F]) // orientationFlipRequest with invalid byte 0x7F
        try ProtocolCodec.encode(valid, into: &stream)

        var decoder = ProtocolStreamDecoder()
        let events = decoder.appendCapturingEvents(stream)
        #expect(
            events == [
                .malformedPayload(.invalidFieldValue(field: "orientation", rawValue: 0x7F)),
                .message(valid),
            ]
        )
        #expect(decoder.statistics.malformedPayloadCount == 1)
        #expect(decoder.statistics.decodedMessageCount == 1)
    }

    @Test("Buffer bounds protection enforces maxBufferSize against oversized frames and garbage floods")
    func bufferBoundsProtection() throws {
        var decoder = ProtocolStreamDecoder(maxPayloadSize: 512, maxBufferSize: 128)
        let valid = ProtocolMessage.ping(42)

        // Frame whose declared payload (200) is <= maxPayloadSize (512) but exceeds maxBufferSize (128)
        var oversizedFrame = Data([0xA5, 200, 0x00])
        oversizedFrame.append(Data(repeating: 0x11, count: 200))
        let events = decoder.appendCapturingEvents(oversizedFrame)
        #expect(events.first == .bufferOverflow(droppedBytes: 1))
        #expect(decoder.statistics.bufferOverflowCount == 1)
        #expect(decoder.bufferedByteCount == 0)

        // 50 KB garbage flood without 0xA5 followed by a valid frame
        var flood = Data(repeating: 0x55, count: 50_000)
        try ProtocolCodec.encode(valid, into: &flood)
        let floodEvents = decoder.appendCapturingEvents(flood)
        let recovered = floodEvents.compactMap { event -> ProtocolMessage? in
            if case .message(let msg) = event { return msg }
            return nil
        }
        #expect(recovered == [valid])
        #expect(decoder.bufferedByteCount <= 128)
        #expect(decoder.bufferedByteCount == 0)
    }

    @Test("Equatable, Hashable, and Sendable conformances hold across public types")
    func valueSemanticsAndSendable() throws {
        let frame = try ProtocolCodec.encode(.ping(1))

        var decoderA = ProtocolStreamDecoder()
        _ = decoderA.append(frame)
        _ = decoderA.append(frame.prefix(2))

        var decoderB = ProtocolStreamDecoder()
        for byte in frame {
            _ = decoderB.append(Data([byte]))
        }
        _ = decoderB.append(frame.prefix(2))

        #expect(decoderA == decoderB)
        #expect(Set([decoderA, decoderB]).count == 1)

        let sendableCheck: any Sendable = (
            ProtocolMessage.ping(1),
            ProtocolStreamEvent.discardedBytes(count: 1),
            ProtocolCodecError.emptyPayload,
            decoderA
        )
        _ = sendableCheck
        #expect(decoderA.append(Data()) == [])
    }
}
