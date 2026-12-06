// Copyright (c) 2026 iTrackpad contributors. MIT License.

/// BLE and wire framing constants shared between iTrackpad and iTrackpad Desktop.
public enum ProtocolConstants {
    /// Custom 128-bit Bluetooth LE GATT service UUID advertised by iTrackpad.
    public static let serviceUUIDString = "7E2A0001-8C4B-4F3A-9D1E-6A5B4C3D2E1F"

    /// Read-only GATT characteristic UUID exposing the published BLE L2CAP PSM (UInt16 LE).
    public static let psmCharacteristicUUIDString = "7E2A0002-8C4B-4F3A-9D1E-6A5B4C3D2E1F"

    /// Current binary wire protocol version negotiated during handshake.
    public static let protocolVersion: UInt8 = 1

    /// Leading synchronization byte for every length-prefixed L2CAP frame.
    public static let frameMagic: UInt8 = 0xA5

    /// Byte width of the little-endian payload length prefix in each frame header.
    public static let frameLengthFieldSize: Int = 2

    /// Total header size in bytes: `1` magic byte + `2` little-endian payload length bytes.
    public static let frameHeaderSize: Int = 3

    /// Maximum supported payload length in bytes for a single L2CAP frame.
    public static let maxPayloadSize: Int = 1024

    /// Default ring/accumulation cap in bytes for ``ProtocolStreamDecoder``.
    public static let defaultMaxBufferSize: Int = 8192

    /// Maximum number of touch samples encoded inside a single ``TouchFrame``.
    public static let maxTouchesPerFrame: Int = 16

    /// Payload bytes preceding the touch sample array in a ``TouchFrame`` payload.
    /// Layout: `1` message type + `2` sequence + `8` timestampMicroseconds + `1` flags + `1` touchCount.
    public static let touchFrameHeaderPayloadSize: Int = 13

    /// Encoded wire size in bytes of each ``TouchSample``.
    /// Layout: `1` id + `1` phase + `2` x + `2` y + `2` majorRadius.
    public static let touchSampleByteSize: Int = 8

    /// Default inactivity dimming timeout in seconds for the Touch Surface.
    public static let defaultIdleDimSeconds: UInt16 = 60

    /// Recommended L2CAP write batch size in bytes when coalescing Touch Frames.
    public static let recommendedL2CAPBatchSize: Int = 240
}
