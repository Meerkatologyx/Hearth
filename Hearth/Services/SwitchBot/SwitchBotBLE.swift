import Foundation
import CoreBluetooth

enum BLEError: LocalizedError {
    case off
    case unauthorized
    case notFound
    case timeout
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .off: return "Bluetooth is off."
        case .unauthorized: return "Allow Bluetooth for Hearth in Settings → Privacy → Bluetooth."
        case .notFound: return "The Bot is out of Bluetooth range."
        case .timeout: return "The Bot didn't respond. Move closer and try again."
        case .failed(let s): return s
        }
    }
}

struct FoundBot: Hashable {
    let id: UUID
    let rssi: Int
    let battery: Int?
}

/// Talks to SwitchBot Bots directly over Bluetooth LE (no hub needed).
/// Bot commands: 0x57 0x01 0x00 = press, 0x57 0x01 0x01 = on, 0x57 0x01 0x02 = off.
final class SwitchBotBLE: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    static let shared = SwitchBotBLE()

    static let serviceUUID = CBUUID(string: "cba20d00-224d-11e6-9fb8-0002a5d5c51b")
    static let writeUUID = CBUUID(string: "cba20002-224d-11e6-9fb8-0002a5d5c51b")
    private static let serviceDataUUIDs = [CBUUID(string: "0D00"), CBUUID(string: "FD3D")]

    enum Command {
        case press, on, off
        var bytes: Data {
            switch self {
            case .press: return Data([0x57, 0x01, 0x00])
            case .on: return Data([0x57, 0x01, 0x01])
            case .off: return Data([0x57, 0x01, 0x02])
            }
        }
    }

    // Everything below is only touched on the main queue (CoreBluetooth delivers there).
    private var central: CBCentralManager?
    private var powerWaiters: [CheckedContinuation<CBManagerState, Never>] = []
    private var found: [UUID: FoundBot] = [:]
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var job: Job?

    private final class Job {
        let peripheral: CBPeripheral
        let payload: Data
        let continuation: CheckedContinuation<Void, Error>
        var done = false
        init(peripheral: CBPeripheral, payload: Data, continuation: CheckedContinuation<Void, Error>) {
            self.peripheral = peripheral
            self.payload = payload
            self.continuation = continuation
        }
    }

    // MARK: Power

    @MainActor
    private func poweredOn() async throws {
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
        }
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
    }

    // MARK: Scan

    @MainActor
    func scanForBots(seconds: Double = 6) async throws -> [FoundBot] {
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
        guard let info = Self.botInfo(advertisementData) else { return }
        peripherals[peripheral.identifier] = peripheral
        found[peripheral.identifier] = FoundBot(id: peripheral.identifier, rssi: RSSI.intValue, battery: info.battery)
    }

    /// Bots advertise service data whose first byte (minus the encryption bit) is 'H' (0x48).
    private static func botInfo(_ adv: [String: Any]) -> (isBot: Bool, battery: Int?)? {
        if let serviceData = adv[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            for key in serviceDataUUIDs {
                if let data = serviceData[key], let first = data.first, first & 0x7F == 0x48 {
                    let bytes = [UInt8](data)
                    let battery = bytes.count > 2 ? Int(bytes[2] & 0x7F) : nil
                    return (true, battery)
                }
            }
        }
        return nil
    }

    // MARK: Commands

    @MainActor
    func send(_ command: Command, to id: UUID) async throws {
        try await poweredOn()
        guard let central else { throw BLEError.off }
        guard job == nil else { throw BLEError.failed("The Bot is busy, try again.") }

        var peripheral = peripherals[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first
        if peripheral == nil {
            // Not cached: listen briefly for it.
            _ = try await scanForBots(seconds: 3)
            peripheral = peripherals[id]
        }
        guard let target = peripheral else { throw BLEError.notFound }
        peripherals[id] = target

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let job = Job(peripheral: target, payload: command.bytes, continuation: cont)
            self.job = job
            target.delegate = self
            central.connect(target, options: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
                self?.finish(job, BLEError.timeout)
            }
        }
    }

    private func finish(_ job: Job, _ error: Error?) {
        guard !job.done else { return }
        job.done = true
        if self.job === job { self.job = nil }
        central?.cancelPeripheralConnection(job.peripheral)
        if let error { job.continuation.resume(throwing: error) } else { job.continuation.resume() }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard let job, job.peripheral === peripheral else { return }
        finish(job, BLEError.failed(error?.localizedDescription ?? "Couldn't connect to the Bot."))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard let job, job.peripheral === peripheral else { return }
        finish(job, BLEError.failed("The Bot disconnected."))
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let job, job.peripheral === peripheral else { return }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            finish(job, BLEError.failed("That device isn't a SwitchBot Bot."))
            return
        }
        peripheral.discoverCharacteristics([Self.writeUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let job, job.peripheral === peripheral else { return }
        guard let ch = service.characteristics?.first(where: { $0.uuid == Self.writeUUID }) else {
            finish(job, BLEError.failed("The Bot's control channel is missing."))
            return
        }
        let type: CBCharacteristicWriteType = ch.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(job.payload, for: ch, type: type)
        if type == .withoutResponse {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.finish(job, nil) }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let job, job.peripheral === peripheral else { return }
        if let error {
            finish(job, BLEError.failed("Bot rejected the command (\(error.localizedDescription)). If it has a password set, remove it in the SwitchBot app."))
        } else {
            finish(job, nil)
        }
    }
}
