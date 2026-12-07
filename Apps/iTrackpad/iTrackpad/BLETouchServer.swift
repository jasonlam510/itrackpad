// Copyright (c) 2026 iTrackpad contributors. MIT License.

import CoreBluetooth
import Foundation
import QuartzCore
import UIKit
import iTrackpadProtocol

/// Encrypted BLE L2CAP peripheral streaming Touch Frames and syncing Device Preferences with iTrackpad Desktop.
@MainActor
final class BLETouchServer: NSObject, ObservableObject, CBPeripheralManagerDelegate, StreamDelegate {
    enum ConnectionState: Equatable {
        case starting
        case advertising
        case connected
        case bluetoothOff
        case unauthorized
        case unsupported
        case error
    }

    static let serviceUUID = CBUUID(string: ProtocolConstants.serviceUUIDString)
    static let psmCharacteristicUUID = CBUUID(string: ProtocolConstants.psmCharacteristicUUIDString)

    @Published private(set) var isConnected: Bool = false
    @Published private(set) var connectionState: ConnectionState = .starting
    @Published private(set) var statusText: String = "Starting Bluetooth…"
    @Published private(set) var connectedCentralStatus: String?
    @Published private(set) var txHz: Int = 0
    @Published private(set) var devicePreferences: DevicePreferences = DevicePreferences()
    @Published private(set) var publishedPSM: UInt16?

    var onDevicePreferencesReceived: ((DevicePreferences) -> Void)?
    var onHapticPulseReceived: ((HapticPulse) -> Void)?

    private struct QueuedPacket {
        let data: Data
        let isCritical: Bool
        let isTouchFrame: Bool
    }

    private var peripheralManager: CBPeripheralManager?
    private var activeChannel: CBL2CAPChannel?
    private var outputStream: OutputStream?
    private var inputStream: InputStream?
    private var isPublishingL2CAP: Bool = false

    private var streamDecoder = ProtocolStreamDecoder()
    private var pendingPackets: [QueuedPacket] = []
    private var inFlightData = Data()
    private var inFlightOffset: Int = 0
    private var inFlightTouchFrameCount: Int = 0
    private var readBuffer = [UInt8](repeating: 0, count: 1024)

    private var sequence: UInt16 = 0
    private var sentFramesInWindow: Int = 0
    private var lastHzTick: CFTimeInterval = CACurrentMediaTime()
    private nonisolated(unsafe) var hzDecayTask: Task<Void, Never>?

    override init() {
        super.init()
        // Run CoreBluetooth callbacks on the main queue so stream writes execute with zero thread hops.
        peripheralManager = CBPeripheralManager(delegate: self, queue: .main)
    }

    deinit {
        hzDecayTask?.cancel()
    }

    /// Fast, allocation-free check indicating whether the L2CAP output stream currently has backpressure.
    var hasTransportBackpressure: Bool {
        guard let out = outputStream, out.hasSpaceAvailable else {
            return true
        }
        return !pendingPackets.isEmpty || inFlightOffset < inFlightData.count
    }

    /// Encodes and queues a Touch Frame for low-latency L2CAP transmission.
    func sendTouchFrame(samples: [TouchSample], flags: TouchFrameFlags, timestampSeconds: CFTimeInterval) {
        guard outputStream != nil else { return }

        let cappedSamples: [TouchSample]
        if samples.count > ProtocolConstants.maxTouchesPerFrame {
            cappedSamples = Array(samples.prefix(ProtocolConstants.maxTouchesPerFrame))
        } else {
            cappedSamples = samples
        }

        let timestampMicroseconds = UInt64(max(0.0, timestampSeconds) * 1_000_000.0)
        let frame = TouchFrame(
            sequence: nextSequence(),
            timestampMicroseconds: timestampMicroseconds,
            flags: flags,
            touches: cappedSamples
        )
        enqueue(message: .touchFrame(frame), isCritical: frame.isCritical, isTouchFrame: true)
        flushQueue()
    }

    /// Updates local landscape orientation immediately and notifies iTrackpad Desktop over L2CAP.
    func sendOrientationFlipRequest(_ newOrientation: LandscapeOrientation) {
        if devicePreferences.orientation != newOrientation {
            devicePreferences.orientation = newOrientation
        }
        guard outputStream != nil else { return }
        enqueue(message: .orientationFlipRequest(newOrientation), isCritical: true, isTouchFrame: false)
        flushQueue()
    }

    // MARK: - Outgoing Queue & L2CAP Streaming

    private func nextSequence() -> UInt16 {
        let current = sequence
        sequence &+= 1
        return current
    }

    private func enqueue(message: ProtocolMessage, isCritical: Bool, isTouchFrame: Bool) {
        guard let encoded = try? ProtocolCodec.encode(message) else { return }
        let packet = QueuedPacket(data: encoded, isCritical: isCritical, isTouchFrame: isTouchFrame)

        // Under L2CAP backpressure, replace the latest queued non-critical move after the last critical packet
        // so cursor updates stay current without dropping or reordering critical transitions.
        if !isCritical && isTouchFrame {
            let searchStart = pendingPackets.lastIndex(where: \.isCritical).map { $0 + 1 } ?? pendingPackets.startIndex
            if let existingMoveIndex = pendingPackets[searchStart...].firstIndex(where: { !$0.isCritical && $0.isTouchFrame }) {
                pendingPackets[existingMoveIndex] = packet
                return
            }
        }
        pendingPackets.append(packet)
    }

    private func flushQueue() {
        while let out = outputStream, out.hasSpaceAvailable {
            if inFlightOffset < inFlightData.count {
                let remaining = inFlightData.count - inFlightOffset
                let written = inFlightData.withUnsafeBytes { raw -> Int in
                    guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                    return out.write(base.advanced(by: inFlightOffset), maxLength: remaining)
                }
                if written > 0 {
                    inFlightOffset += written
                    if inFlightOffset >= inFlightData.count {
                        recordFramesSent(inFlightTouchFrameCount)
                        inFlightData.removeAll(keepingCapacity: true)
                        inFlightOffset = 0
                        inFlightTouchFrameCount = 0
                    } else {
                        return
                    }
                } else if written == 0 {
                    return
                } else {
                    closeChannel()
                    return
                }
            }

            guard !pendingPackets.isEmpty else { break }

            var batch = Data()
            var touchFrameCount = 0
            while !pendingPackets.isEmpty {
                let nextSize = pendingPackets[0].data.count
                if !batch.isEmpty && batch.count + nextSize > ProtocolConstants.recommendedL2CAPBatchSize {
                    break
                }
                let packet = pendingPackets.removeFirst()
                batch.append(packet.data)
                if packet.isTouchFrame {
                    touchFrameCount += 1
                }
            }
            guard !batch.isEmpty else { break }

            let written = batch.withUnsafeBytes { raw -> Int in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                return out.write(base, maxLength: batch.count)
            }
            if written == batch.count {
                recordFramesSent(touchFrameCount)
            } else if written > 0 {
                inFlightData = batch
                inFlightOffset = written
                inFlightTouchFrameCount = touchFrameCount
                return
            } else if written == 0 {
                inFlightData = batch
                inFlightOffset = 0
                inFlightTouchFrameCount = touchFrameCount
                return
            } else {
                closeChannel()
                return
            }
        }
    }

    private func recordFramesSent(_ count: Int) {
        guard count > 0 else { return }
        sentFramesInWindow += count
        updateTxHzIfDue()
    }

    private func updateTxHzIfDue() {
        let now = CACurrentMediaTime()
        let elapsed = now - lastHzTick
        guard elapsed >= 0.5 else { return }
        let hz = Int((Double(sentFramesInWindow) / elapsed).rounded())
        sentFramesInWindow = 0
        lastHzTick = now
        if txHz != hz {
            txHz = hz
        }
    }

    private func startHzDecayMonitor() {
        hzDecayTask?.cancel()
        hzDecayTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(500))
                } catch {
                    return
                }
                guard self.isConnected else { return }
                self.updateTxHzIfDue()
            }
        }
    }

    // MARK: - Handshake & Incoming Stream Decoding

    private func makeHandshake() -> Handshake {
        let screen = activeWindowScene?.screen
        var widthTenthsMM: UInt16 = 0
        var heightTenthsMM: UInt16 = 0

        if let screen {
            let nativeBounds = screen.nativeBounds
            let landscapePixelWidth = max(nativeBounds.width, nativeBounds.height)
            let landscapePixelHeight = min(nativeBounds.width, nativeBounds.height)
            let estimatedPPI = screen.nativeScale >= 3.0 ? 460.0 : 326.0
            let tenthsPerInch = 254.0
            widthTenthsMM = UInt16(clamping: Int(((Double(landscapePixelWidth) / estimatedPPI) * tenthsPerInch).rounded()))
            heightTenthsMM = UInt16(clamping: Int(((Double(landscapePixelHeight) / estimatedPPI) * tenthsPerInch).rounded()))
        }

        return Handshake(
            protocolVersion: ProtocolConstants.protocolVersion,
            surfaceWidthTenthsMM: widthTenthsMM,
            surfaceHeightTenthsMM: heightTenthsMM,
            capabilities: [.proMotion120Hz, .haptics, .orientationFlip, .idleDimming, .encryptedL2CAP]
        )
    }

    private var activeWindowScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
    }

    private func readAvailableBytes(from stream: InputStream) {
        while stream.hasBytesAvailable {
            let bytesRead = readBuffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                return stream.read(base, maxLength: raw.count)
            }
            if bytesRead > 0 {
                let chunk = Data(readBuffer[0..<bytesRead])
                let messages = streamDecoder.append(chunk)
                for message in messages {
                    handleIncomingMessage(message)
                }
            } else if bytesRead < 0 {
                closeChannel()
                return
            } else {
                return
            }
        }
    }

    private func handleIncomingMessage(_ message: ProtocolMessage) {
        switch message {
        case .devicePreferences(let preferences):
            devicePreferences = preferences
            onDevicePreferencesReceived?(preferences)

        case .hapticPulse(let pulse):
            onHapticPulseReceived?(pulse)

        case .ping(let token):
            enqueue(message: .pong(token), isCritical: true, isTouchFrame: false)
            flushQueue()

        case .handshake, .touchFrame, .orientationFlipRequest, .pong:
            break
        }
    }

    // MARK: - Channel Lifecycle

    private func startAdvertising(using peripheral: CBPeripheralManager) {
        guard peripheral.state == .poweredOn, publishedPSM != nil else { return }
        peripheral.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [Self.serviceUUID],
            CBAdvertisementDataLocalNameKey: "iTrackpad",
        ])
    }

    private func closeChannel(resetStatus: Bool = true) {
        hzDecayTask?.cancel()
        hzDecayTask = nil

        outputStream?.close()
        inputStream?.close()
        outputStream?.remove(from: .main, forMode: .common)
        inputStream?.remove(from: .main, forMode: .common)
        outputStream = nil
        inputStream = nil
        activeChannel = nil

        streamDecoder.reset()
        pendingPackets.removeAll()
        inFlightData.removeAll(keepingCapacity: true)
        inFlightOffset = 0
        inFlightTouchFrameCount = 0
        sentFramesInWindow = 0
        txHz = 0
        isConnected = false
        connectedCentralStatus = nil

        if resetStatus {
            if publishedPSM != nil {
                if let peripheral = peripheralManager, peripheral.state == .poweredOn {
                    startAdvertising(using: peripheral)
                    connectionState = .advertising
                    statusText = "Waiting for Mac"
                }
            } else if peripheralManager?.state == .poweredOn {
                connectionState = .starting
                statusText = "Publishing L2CAP…"
            }
        }
    }

    // MARK: - CoreBluetooth & Stream Handlers

    private func handleDidUpdateState(_ peripheral: CBPeripheralManager) {
        switch peripheral.state {
        case .poweredOn:
            if publishedPSM == nil && !isPublishingL2CAP {
                isPublishingL2CAP = true
                connectionState = .starting
                statusText = "Publishing L2CAP…"
                peripheral.publishL2CAPChannel(withEncryption: true)
            } else if publishedPSM != nil && !isConnected {
                startAdvertising(using: peripheral)
                connectionState = .advertising
                statusText = "Waiting for Mac"
            }
        case .poweredOff:
            isPublishingL2CAP = false
            publishedPSM = nil
            peripheral.stopAdvertising()
            closeChannel(resetStatus: false)
            connectionState = .bluetoothOff
            statusText = "Bluetooth is Off"
        case .unauthorized:
            isPublishingL2CAP = false
            publishedPSM = nil
            closeChannel(resetStatus: false)
            connectionState = .unauthorized
            statusText = "Bluetooth Unauthorized"
        case .unsupported:
            isPublishingL2CAP = false
            publishedPSM = nil
            closeChannel(resetStatus: false)
            connectionState = .unsupported
            statusText = "Bluetooth Unsupported"
        case .resetting:
            isPublishingL2CAP = false
            publishedPSM = nil
            closeChannel(resetStatus: false)
            connectionState = .starting
            statusText = "Resetting Bluetooth…"
        case .unknown:
            connectionState = .starting
            statusText = "Starting Bluetooth…"
        @unknown default:
            connectionState = .starting
            statusText = "Bluetooth State \(peripheral.state.rawValue)"
        }
    }

    private func handleDidPublishL2CAPChannel(
        _ peripheral: CBPeripheralManager,
        psm: CBL2CAPPSM,
        error: Error?
    ) {
        isPublishingL2CAP = false
        if let error {
            connectionState = .error
            statusText = "L2CAP Error: \(error.localizedDescription)"
            return
        }

        publishedPSM = psm
        let psmData = Data([UInt8(psm & 0xFF), UInt8((psm >> 8) & 0xFF)])
        let characteristic = CBMutableCharacteristic(
            type: Self.psmCharacteristicUUID,
            properties: [.read],
            value: psmData,
            permissions: [.readable]
        )
        let service = CBMutableService(type: Self.serviceUUID, primary: true)
        service.characteristics = [characteristic]
        peripheral.removeAllServices()
        peripheral.add(service)
    }

    private func handleDidAddService(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error {
            connectionState = .error
            statusText = "GATT Error: \(error.localizedDescription)"
            return
        }

        if !isConnected {
            startAdvertising(using: peripheral)
            connectionState = .advertising
            statusText = "Waiting for Mac"
        }
    }

    private func handleDidSubscribe(_ peripheral: CBPeripheralManager, central: CBCentral) {
        peripheral.setDesiredConnectionLatency(.low, for: central)
    }

    private func handleDidOpenChannel(
        _ peripheral: CBPeripheralManager,
        channel: CBL2CAPChannel?,
        error: Error?
    ) {
        if let error {
            connectionState = .error
            statusText = "Channel Error: \(error.localizedDescription)"
            return
        }
        guard let channel else { return }

        closeChannel(resetStatus: false)
        peripheral.stopAdvertising()
        activeChannel = channel

        if let central = channel.peer as? CBCentral {
            peripheral.setDesiredConnectionLatency(.low, for: central)
        }

        outputStream = channel.outputStream
        inputStream = channel.inputStream
        outputStream?.delegate = self
        inputStream?.delegate = self
        outputStream?.schedule(in: .main, forMode: .common)
        inputStream?.schedule(in: .main, forMode: .common)
        outputStream?.open()
        inputStream?.open()

        sequence = 0
        sentFramesInWindow = 0
        lastHzTick = CACurrentMediaTime()
        isConnected = true
        connectionState = .connected
        connectedCentralStatus = "Connected · Encrypted L2CAP"
        statusText = "Connected"

        startHzDecayMonitor()
        enqueue(message: .handshake(makeHandshake()), isCritical: true, isTouchFrame: false)
        flushQueue()
    }

    private func handleStreamEvent(_ stream: Stream, eventCode: Stream.Event) {
        switch eventCode {
        case .hasSpaceAvailable:
            flushQueue()
        case .hasBytesAvailable:
            if let input = stream as? InputStream {
                readAvailableBytes(from: input)
            }
        case .endEncountered, .errorOccurred:
            closeChannel()
        default:
            break
        }
    }

    // MARK: - CBPeripheralManagerDelegate

    nonisolated func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        nonisolated(unsafe) let pm = peripheral
        MainActor.assumeIsolated {
            handleDidUpdateState(pm)
        }
    }

    nonisolated func peripheralManager(
        _ peripheral: CBPeripheralManager,
        didPublishL2CAPChannel PSM: CBL2CAPPSM,
        error: Error?
    ) {
        nonisolated(unsafe) let pm = peripheral
        MainActor.assumeIsolated {
            handleDidPublishL2CAPChannel(pm, psm: PSM, error: error)
        }
    }

    nonisolated func peripheralManager(
        _ peripheral: CBPeripheralManager,
        didAdd service: CBService,
        error: Error?
    ) {
        nonisolated(unsafe) let pm = peripheral
        MainActor.assumeIsolated {
            handleDidAddService(pm, error: error)
        }
    }

    nonisolated func peripheralManager(
        _ peripheral: CBPeripheralManager,
        central: CBCentral,
        didSubscribeTo characteristic: CBCharacteristic
    ) {
        nonisolated(unsafe) let pm = peripheral
        nonisolated(unsafe) let c = central
        MainActor.assumeIsolated {
            handleDidSubscribe(pm, central: c)
        }
    }

    nonisolated func peripheralManager(
        _ peripheral: CBPeripheralManager,
        didOpen channel: CBL2CAPChannel?,
        error: Error?
    ) {
        nonisolated(unsafe) let pm = peripheral
        nonisolated(unsafe) let ch = channel
        MainActor.assumeIsolated {
            handleDidOpenChannel(pm, channel: ch, error: error)
        }
    }

    // MARK: - StreamDelegate

    nonisolated func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        nonisolated(unsafe) let stream = aStream
        let rawEvent = eventCode.rawValue
        MainActor.assumeIsolated {
            handleStreamEvent(stream, eventCode: Stream.Event(rawValue: rawEvent))
        }
    }
}
