import CoreBluetooth
import Foundation
import QuartzCore

// High-rate Pure-BLE CBL2CAPChannel peripheral server for Probe M0.
// Requests CBPeripheralManagerConnectionLatency.low (15ms CI) and writes directly on
// RunLoop.main with zero queue hops + coalesced 120 Hz multi-touch samples.

struct TouchSample {
    let id: UInt8
    let phase: UInt8     // 0=began, 1=moved, 2=stationary, 3=ended, 4=cancelled
    let xNorm: UInt16    // 0...65535
    let yNorm: UInt16    // 0...65535
    let force: UInt16    // 0...65535
}

final class BLETouchServer: NSObject, ObservableObject, CBPeripheralManagerDelegate, StreamDelegate {
    static let serviceUUID = CBUUID(string: "7E2A0001-8C4B-4F3A-9D1E-6A5B4C3D2E1F")
    static let psmCharUUID = CBUUID(string: "7E2A0002-8C4B-4F3A-9D1E-6A5B4C3D2E1F")

    @Published var statusText: String = "Starting BLE..."
    @Published var isConnected: Bool = false
    @Published var txHz: Int = 0
    @Published var psmValue: UInt16 = 0

    private var peripheralManager: CBPeripheralManager!
    private var activeChannel: CBL2CAPChannel?
    private var outputStream: OutputStream?
    private var inputStream: InputStream?

    private var pendingPackets: [(data: Data, isCritical: Bool)] = []
    private var seq: UInt16 = 0
    private var sentInWindow: Int = 0
    private var lastHzTick: CFTimeInterval = CACurrentMediaTime()

    override init() {
        super.init()
        // Run CoreBluetooth callbacks on main queue so OutputStream writes happen with ZERO thread hops
        peripheralManager = CBPeripheralManager(delegate: self, queue: .main)
    }

    func sendFrame(touches: [TouchSample], flags: UInt8, timestampSec: CFTimeInterval? = nil) {
        guard outputStream != nil else { return }
        let count = min(touches.count, 5)
        let isCritical = touches.contains { $0.phase == 0 || $0.phase == 3 || $0.phase == 4 }

        let tSec = timestampSec ?? CACurrentMediaTime()
        let nowMs = UInt32((tSec * 1000.0).truncatingRemainder(dividingBy: Double(UInt32.max)))
        let payloadLen = 9 + count * 9
        var buf = Data(capacity: 1 + payloadLen)
        buf.append(UInt8(payloadLen))
        buf.append(0xA5)
        let s = seq
        seq &+= 1
        buf.append(UInt8(s & 0xFF))
        buf.append(UInt8((s >> 8) & 0xFF))
        buf.append(UInt8(nowMs & 0xFF))
        buf.append(UInt8((nowMs >> 8) & 0xFF))
        buf.append(UInt8((nowMs >> 16) & 0xFF))
        buf.append(UInt8((nowMs >> 24) & 0xFF))
        buf.append(flags)
        buf.append(UInt8(count))

        for i in 0..<count {
            let t = touches[i]
            buf.append(t.id)
            buf.append(t.phase)
            buf.append(UInt8(t.xNorm & 0xFF))
            buf.append(UInt8((t.xNorm >> 8) & 0xFF))
            buf.append(UInt8(t.yNorm & 0xFF))
            buf.append(UInt8((t.yNorm >> 8) & 0xFF))
            buf.append(UInt8(t.force & 0xFF))
            buf.append(UInt8((t.force >> 8) & 0xFF))
            buf.append(0)
        }

        // Allow up to 4 frames queued (covers 2-3 coalesced 120Hz frames per 15ms BLE interval),
        // dropping oldest non-critical moved frame if congested.
        if !isCritical && pendingPackets.count >= 4 {
            if let dropIdx = pendingPackets.firstIndex(where: { !$0.isCritical }) {
                pendingPackets.remove(at: dropIdx)
            }
        }
        pendingPackets.append((buf, isCritical))
        flushQueue()
    }

    private func flushQueue() {
        guard let out = outputStream, out.hasSpaceAvailable, !pendingPackets.isEmpty else { return }
        // Coalesce pending frames into ONE single write() syscall to minimize L2CAP framing overhead
        var batch = Data()
        var batchCount = 0
        while !pendingPackets.isEmpty && batch.count + pendingPackets[0].data.count <= 240 {
            batch.append(pendingPackets.removeFirst().data)
            batchCount += 1
        }
        guard !batch.isEmpty else { return }

        let written = batch.withUnsafeBytes { raw -> Int in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return out.write(base, maxLength: batch.count)
        }
        if written > 0 {
            sentInWindow += batchCount
            let now = CACurrentMediaTime()
            if now - lastHzTick >= 0.5 {
                let hz = Int((Double(sentInWindow) / (now - lastHzTick)).rounded())
                sentInWindow = 0
                lastHzTick = now
                if txHz != hz { txHz = hz }
            }
        }
    }

    // MARK: - CBPeripheralManagerDelegate

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        switch peripheral.state {
        case .poweredOn:
            statusText = "Publishing L2CAP..."
            peripheral.publishL2CAPChannel(withEncryption: false)
        case .poweredOff:
            statusText = "Bluetooth is OFF"
        case .unauthorized:
            statusText = "Bluetooth unauthorized"
        default:
            statusText = "BLE state: \(peripheral.state.rawValue)"
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didPublishL2CAPChannel PSM: CBL2CAPPSM, error: Error?) {
        if let error {
            statusText = "L2CAP publish err: \(error.localizedDescription)"
            return
        }
        let psmData = Data([UInt8(PSM & 0xFF), UInt8((PSM >> 8) & 0xFF)])
        let char = CBMutableCharacteristic(
            type: Self.psmCharUUID,
            properties: [.read],
            value: psmData,
            permissions: [.readable]
        )
        let service = CBMutableService(type: Self.serviceUUID, primary: true)
        service.characteristics = [char]
        peripheral.removeAllServices()
        peripheral.add(service)
        psmValue = PSM
        statusText = "Advertising BLE (PSM \(PSM))"
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error {
            statusText = "Add service err: \(error.localizedDescription)"
            return
        }
        peripheral.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [Self.serviceUUID],
            CBAdvertisementDataLocalNameKey: "iTrackpad-M0"
        ])
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didOpen channel: CBL2CAPChannel?, error: Error?) {
        if let error {
            statusText = "Channel err: \(error.localizedDescription)"
            return
        }
        guard let channel else { return }
        closeChannel()
        activeChannel = channel

        // CRITICAL: Request lowest BLE connection interval (15ms = 66.7 Hz radio slots)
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
        isConnected = true
        statusText = "Connected (Low-Latency L2CAP)"
    }

    private func closeChannel() {
        outputStream?.close()
        inputStream?.close()
        outputStream?.remove(from: .main, forMode: .common)
        inputStream?.remove(from: .main, forMode: .common)
        outputStream = nil
        inputStream = nil
        activeChannel = nil
        pendingPackets.removeAll()
        isConnected = false
        txHz = 0
        statusText = "Advertising BLE (PSM \(psmValue))"
    }

    // MARK: - StreamDelegate

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        switch eventCode {
        case .hasSpaceAvailable:
            flushQueue()
        case .hasBytesAvailable:
            if let inp = aStream as? InputStream {
                var tmp = [UInt8](repeating: 0, count: 64)
                _ = inp.read(&tmp, maxLength: tmp.count)
            }
        case .endEncountered, .errorOccurred:
            closeChannel()
        default:
            break
        }
    }
}
