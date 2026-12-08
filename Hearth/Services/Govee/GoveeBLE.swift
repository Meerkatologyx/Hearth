import Foundation
import CoreBluetooth

struct FoundGovee: Hashable {
    let id: UUID
    let name: String
    let rssi: Int

    /// "Govee_H6097_6568" → "H6097"
    var model: String? {
        name.split(separator: "_").first { $0.count >= 5 && $0.first == "H" }.map(String.init)
    }
}

/// Govee lights over Bluetooth LE: the same protocol the TV launcher uses with the H6097 backlight
/// (tested there). 20-byte packets written to …2b11, last byte an XOR checksum:
/// `33 01 01` on, `33 01 00` off, `aa 01` asks for the power state (answered on notify …2b10).
///
/// The light takes one connection at a time and reconnecting right after a disconnect can be slow,
/// so the connection stays open for 30 s after each use, shared by the whole app.
final class GoveeBLE: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    static let shared = GoveeBLE()

    private static let service = CBUUID(string: "00010203-0405-0607-0809-0a0b0c0d1910")
    private static let writeUUID = CBUUID(string: "00010203-0405-0607-0809-0a0b0c0d2b11")
    private static let notifyUUID = CBUUID(string: "00010203-0405-0607-0809-0a0b0c0d2b10")
    private static let namePrefixes = ["govee_", "ihoment_", "gbk_", "minger_"]
    private static let keepOpen: TimeInterval = 30

    // Only touched on the main queue (CoreBluetooth delivers there).
    private var central: CBCentralManager?
    private var powerWaiters: [CheckedContinuation<CBManagerState, Never>] = []
    private var found: [UUID: FoundGovee] = [:]
    private var known: [UUID: CBPeripheral] = [:]

    private var session: Session?
    private var busy = false
    private var queue: [CheckedContinuation<Void, Never>] = []
    private var closeWork: DispatchWorkItem?

    private final class Session {
        let peripheral: CBPeripheral
        var write: CBCharacteristic?
        var ready: CheckedContinuation<Void, Error>?
        var answer: CheckedContinuation<Bool?, Never>?
        var alive = true
        init(_ p: CBPeripheral) { peripheral = p }
    }

    // MARK: Power

    @MainActor
    private func poweredOn() async throws {
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
        guard let central else { throw BLEError.off }
        var state = central.state
        if state == .unknown || state == .resetting {
            state = await withCheckedContinuation { cont in powerWaiters.append(cont) }
        }
        switch state {
        case .poweredOn: return
        case .unauthorized: throw BLEError.unauthorized
        default: throw BLEError.off
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state != .unknown && central.state != .resetting else { return }
        let waiters = powerWaiters
        powerWaiters = []
        for w in waiters { w.resume(returning: central.state) }
        if central.state != .poweredOn { dropSession() }
    }

    // MARK: Scan

    @MainActor
    func scan(seconds: Double = 6) async throws -> [FoundGovee] {
        try await poweredOn()
        guard let central else { return [] }
        found = [:]
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        try? await Task.sleep(for: .seconds(seconds))
        central.stopScan()
        return found.values.sorted { $0.rssi > $1.rssi }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let lower = name.lowercased()
        guard Self.namePrefixes.contains(where: { lower.hasPrefix($0) }) else { return }
        known[peripheral.identifier] = peripheral
        found[peripheral.identifier] = FoundGovee(id: peripheral.identifier, name: name, rssi: RSSI.intValue)
    }

    // MARK: Commands

    /// Sends on/off (or nothing, to just read) and returns the light's power state.
    @MainActor
    func run(_ id: UUID, power: Bool?) async throws -> Bool {
        try await poweredOn()
        await lock()
        defer { unlock() }
        closeWork?.cancel()
        defer { scheduleClose() }

        if let s = session, s.alive, s.peripheral.identifier == id {
            if let state = await exchange(s, power: power) { return state }
            dropSession() // Kept connection went stale (light restarted, out of range): start over once.
        }
        let s = try await open(id)
        if let state = await exchange(s, power: power) { return state }
        dropSession()
        throw BLEError.failed("The backlight didn't answer. If the Govee Home app is open on your phone, close it (the light only takes one connection) and try again.")
    }

    @MainActor
    private func open(_ id: UUID) async throws -> Session {
        dropSession()
        guard let central else { throw BLEError.off }
        var p = known[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first
        if p == nil {
            _ = try await scan(seconds: 5)
            p = known[id]
        }
        guard let peripheral = p else {
            throw BLEError.failed("The backlight is out of Bluetooth range, or another device (the TV or the Govee app) is connected to it.")
        }
        known[id] = peripheral
        let s = Session(peripheral)
        session = s
        peripheral.delegate = self
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                s.ready = cont
                central.connect(peripheral, options: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
                    self?.failReady(s, BLEError.failed("Couldn't connect to the backlight. Close the Govee Home app if it's open, then try again."))
                }
            }
        } catch {
            dropSession()
            throw error
        }
        return s
    }

    /// Writes the command (if any) then asks for the state. nil = no answer within 5 s.
    @MainActor
    private func exchange(_ s: Session, power: Bool?) async -> Bool? {
        guard let ch = s.write else { return nil }
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool?, Never>) in
            s.answer = cont
            if let power {
                write(s, ch, [0x33, 0x01, power ? 0x01 : 0x00])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.write(s, ch, [0xAA, 0x01])
                }
            } else {
                write(s, ch, [0xAA, 0x01])
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                if let pending = s.answer {
                    s.answer = nil
                    // The command went out but the state reply didn't come back: trust the command.
                    pending.resume(returning: power)
                }
            }
        }
    }

    private func write(_ s: Session, _ ch: CBCharacteristic, _ head: [UInt8]) {
        guard s.alive else { return }
        var packet = [UInt8](repeating: 0, count: 20)
        for (i, b) in head.enumerated() { packet[i] = b }
        packet[19] = packet[0..<19].reduce(0, ^)
        let type: CBCharacteristicWriteType = ch.properties.contains(.write) ? .withResponse : .withoutResponse
        s.peripheral.writeValue(Data(packet), for: ch, type: type)
    }

    // MARK: Lock / keep-alive

    @MainActor
    private func lock() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in queue.append(cont) }
    }

    @MainActor
    private func unlock() {
        if queue.isEmpty { busy = false } else { queue.removeFirst().resume() }
    }

    @MainActor
    private func scheduleClose() {
        closeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.dropSession() }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.keepOpen, execute: work)
    }

    private func dropSession() {
        guard let s = session else { return }
        session = nil
        s.alive = false
        central?.cancelPeripheralConnection(s.peripheral)
        failReady(s, BLEError.failed("The backlight disconnected."))
        if let a = s.answer {
            s.answer = nil
            a.resume(returning: nil)
        }
    }

    private func failReady(_ s: Session, _ error: Error) {
        guard let r = s.ready else { return }
        s.ready = nil
        r.resume(throwing: error)
    }

    // MARK: CoreBluetooth callbacks

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard let s = session, s.peripheral === peripheral else { return }
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard let s = session, s.peripheral === peripheral else { return }
        failReady(s, BLEError.failed(error?.localizedDescription ?? "Couldn't connect to the backlight."))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard let s = session, s.peripheral === peripheral else { return }
        dropSession()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = session, s.peripheral === peripheral else { return }
        guard let svc = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            failReady(s, BLEError.failed("That Govee light doesn't use the Bluetooth control Hearth knows."))
            return
        }
        peripheral.discoverCharacteristics([Self.writeUUID, Self.notifyUUID], for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let s = session, s.peripheral === peripheral else { return }
        let chars = service.characteristics ?? []
        s.write = chars.first { $0.uuid == Self.writeUUID }
        guard s.write != nil else {
            failReady(s, BLEError.failed("The backlight's control channel is missing."))
            return
        }
        if let notify = chars.first(where: { $0.uuid == Self.notifyUUID }) {
            peripheral.setNotifyValue(true, for: notify)
        } else {
            s.ready?.resume()
            s.ready = nil
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard let s = session, s.peripheral === peripheral, let r = s.ready else { return }
        s.ready = nil
        r.resume()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let s = session, s.peripheral === peripheral, let v = characteristic.value, v.count >= 3 else { return }
        let b = [UInt8](v)
        if b[0] == 0xAA, b[1] == 0x01, let a = s.answer {
            s.answer = nil
            a.resume(returning: b[2] == 1)
        }
    }
}
