// Copyright (c) 2026 iTrackpad contributors. MIT License.

import Foundation

/// Event produced while incrementally reassembling an incoming BLE L2CAP byte stream.
public enum ProtocolStreamEvent: Sendable, Equatable, Hashable {
    case message(ProtocolMessage)
    case skippedUnknownMessageType(UInt8, payloadLength: Int)
    case discardedBytes(count: Int)
    case invalidFrameLength(Int)
    case malformedPayload(ProtocolCodecError)
    case bufferOverflow(droppedBytes: Int)
}

/// Stateful incremental reassembler for length-prefixed L2CAP frames delivered in arbitrary chunks.
public struct ProtocolStreamDecoder: Sendable, Equatable, Hashable {
    /// Cumulative counters tracking decoded frames and stream recovery behavior.
    public struct Statistics: Sendable, Equatable, Hashable {
        public var decodedMessageCount: UInt64 = 0
        public var skippedUnknownMessageCount: UInt64 = 0
        public var invalidFrameLengthCount: UInt64 = 0
        public var malformedPayloadCount: UInt64 = 0
        public var discardedByteCount: UInt64 = 0
        public var bufferOverflowCount: UInt64 = 0

        public init(
            decodedMessageCount: UInt64 = 0,
            skippedUnknownMessageCount: UInt64 = 0,
            invalidFrameLengthCount: UInt64 = 0,
            malformedPayloadCount: UInt64 = 0,
            discardedByteCount: UInt64 = 0,
            bufferOverflowCount: UInt64 = 0
        ) {
            self.decodedMessageCount = decodedMessageCount
            self.skippedUnknownMessageCount = skippedUnknownMessageCount
            self.invalidFrameLengthCount = invalidFrameLengthCount
            self.malformedPayloadCount = malformedPayloadCount
            self.discardedByteCount = discardedByteCount
            self.bufferOverflowCount = bufferOverflowCount
        }
    }

    public let maxPayloadSize: Int
    public let maxBufferSize: Int
    public private(set) var statistics: Statistics

    // Contiguous byte storage with an explicit read cursor avoids Data.removeFirst() slice retention.
    private var storage: [UInt8] = []
    private var readIndex: Int = 0

    /// Number of unconsumed partial frame bytes currently buffered.
    public var bufferedByteCount: Int {
        storage.count - readIndex
    }

    public init(
        maxPayloadSize: Int = ProtocolConstants.maxPayloadSize,
        maxBufferSize: Int = ProtocolConstants.defaultMaxBufferSize
    ) {
        self.maxPayloadSize = max(1, min(maxPayloadSize, Int(UInt16.max)))
        self.maxBufferSize = max(ProtocolConstants.frameHeaderSize, maxBufferSize)
        self.statistics = Statistics()
    }

    public static func == (lhs: ProtocolStreamDecoder, rhs: ProtocolStreamDecoder) -> Bool {
        lhs.maxPayloadSize == rhs.maxPayloadSize
            && lhs.maxBufferSize == rhs.maxBufferSize
            && lhs.statistics == rhs.statistics
            && lhs.storage[lhs.readIndex...] == rhs.storage[rhs.readIndex...]
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(maxPayloadSize)
        hasher.combine(maxBufferSize)
        hasher.combine(statistics)
        hasher.combine(bufferedByteCount)
        for byte in storage[readIndex...] {
            hasher.combine(byte)
        }
    }

    /// Discards any buffered partial frame bytes without resetting cumulative ``statistics``.
    public mutating func reset(keepingCapacity: Bool = true) {
        storage.removeAll(keepingCapacity: keepingCapacity)
        readIndex = 0
    }

    /// Resets all cumulative stream diagnostics back to zero.
    public mutating func resetStatistics() {
        statistics = Statistics()
    }

    /// Appends an incoming L2CAP stream chunk and returns all valid messages decoded from it.
    public mutating func append(_ chunk: Data) -> [ProtocolMessage] {
        var messages: [ProtocolMessage] = []
        for event in appendCapturingEvents(chunk) {
            if case .message(let message) = event {
                messages.append(message)
            }
        }
        return messages
    }

    /// Appends an incoming L2CAP stream chunk and returns every decoded message and recovery event.
    public mutating func appendCapturingEvents(_ chunk: Data) -> [ProtocolStreamEvent] {
        guard !chunk.isEmpty else { return [] }

        var events: [ProtocolStreamEvent] = []
        var chunkOffset = 0

        while chunkOffset < chunk.count {
            let remainingIncoming = chunk.count - chunkOffset
            compactIfNeeded(forIncomingByteCount: remainingIncoming)

            var available = maxBufferSize - bufferedByteCount
            if available <= 0 {
                // Defensive guard: parseAvailable normally ensures at least one unparsed byte remains
                // only for an incomplete header/frame smaller than maxBufferSize.
                let dropped = bufferedByteCount
                storage.removeAll(keepingCapacity: true)
                readIndex = 0
                statistics.bufferOverflowCount += 1
                statistics.discardedByteCount += UInt64(dropped)
                events.append(.bufferOverflow(droppedBytes: dropped))
                available = maxBufferSize
            }

            let take = min(available, remainingIncoming)
            let sliceStart = chunk.startIndex + chunkOffset
            storage.append(contentsOf: chunk[sliceStart..<(sliceStart + take)])
            chunkOffset += take

            parseAvailable(into: &events)
        }

        return events
    }

    // MARK: - Private Frame Reassembly

    private mutating func compactIfNeeded(forIncomingByteCount incomingCount: Int) {
        if readIndex == storage.count {
            storage.removeAll(keepingCapacity: true)
            readIndex = 0
        } else if readIndex > 0 && (storage.count + incomingCount > maxBufferSize || readIndex >= 4096) {
            storage.removeFirst(readIndex)
            readIndex = 0
        }
    }

    private mutating func parseAvailable(into events: inout [ProtocolStreamEvent]) {
        while readIndex < storage.count {
            if storage[readIndex] != ProtocolConstants.frameMagic {
                let nextMagic = storage[readIndex...].firstIndex(of: ProtocolConstants.frameMagic) ?? storage.count
                let discarded = nextMagic - readIndex
                readIndex = nextMagic
                statistics.discardedByteCount += UInt64(discarded)
                events.append(.discardedBytes(count: discarded))
                continue
            }

            let availableBytes = storage.count - readIndex
            guard availableBytes >= ProtocolConstants.frameHeaderSize else {
                break
            }

            let payloadLength = Int(
                UInt16(storage[readIndex + 1]) | (UInt16(storage[readIndex + 2]) << 8)
            )
            guard payloadLength > 0, payloadLength <= maxPayloadSize else {
                // Advance past only the leading 0xA5 so any valid header starting inside the rejected
                // length bytes can still resynchronize cleanly.
                readIndex += 1
                statistics.invalidFrameLengthCount += 1
                statistics.discardedByteCount += 1
                events.append(.invalidFrameLength(payloadLength))
                continue
            }

            let totalFrameSize = ProtocolConstants.frameHeaderSize + payloadLength
            guard totalFrameSize <= maxBufferSize else {
                readIndex += 1
                statistics.bufferOverflowCount += 1
                statistics.discardedByteCount += 1
                events.append(.bufferOverflow(droppedBytes: 1))
                continue
            }

            guard availableBytes >= totalFrameSize else {
                break
            }

            let payloadStart = readIndex + ProtocolConstants.frameHeaderSize
            let payloadEnd = readIndex + totalFrameSize
            readIndex = payloadEnd

            do {
                let message = try ProtocolCodec.decodePayloadBytes(storage[payloadStart..<payloadEnd])
                statistics.decodedMessageCount += 1
                events.append(.message(message))
            } catch ProtocolCodecError.unknownMessageType(let rawType) {
                statistics.skippedUnknownMessageCount += 1
                events.append(.skippedUnknownMessageType(rawType, payloadLength: payloadLength))
            } catch let error as ProtocolCodecError {
                statistics.malformedPayloadCount += 1
                events.append(.malformedPayload(error))
            } catch {
                // Unreachable because decodePayloadBytes only throws ProtocolCodecError.
                statistics.malformedPayloadCount += 1
                events.append(.malformedPayload(.emptyPayload))
            }
        }

        if readIndex == storage.count {
            storage.removeAll(keepingCapacity: true)
            readIndex = 0
        }
    }
}
