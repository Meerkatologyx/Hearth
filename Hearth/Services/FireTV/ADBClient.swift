import Foundation
import Network

enum ADBStatus: Equatable, Sendable {
    case disconnected
    case connecting
    case awaitingApproval
    case connected
    case failed(String)

    var label: String {
        switch self {
        case .disconnected: return "Not connected"
        case .connecting: return "Connecting…"
        case .awaitingApproval: return "Tap Allow on your TV"
        case .connected: return "Connected"
        case .failed(let reason): return reason
        }
    }

    var isConnected: Bool { self == .connected }
}

private enum ADB {
    static let CNXN: UInt32 = 0x4E58_4E43
    static let AUTH: UInt32 = 0x4854_5541
    static let OPEN: UInt32 = 0x4E45_504F
    static let OKAY: UInt32 = 0x5941_4B4F
    static let CLSE: UInt32 = 0x4553_4C43
    static let WRTE: UInt32 = 0x4554_5257
    static let version: UInt32 = 0x0100_0001
    static let maxData: UInt32 = 256 * 1024
    static let authToken: UInt32 = 1
    static let authSignature: UInt32 = 2
    static let authPublicKey: UInt32 = 3
}

/// A small ADB-over-Wi-Fi client (the same protocol `adb connect` uses), enough to
/// run shell commands, send key presses, launch apps and grab screenshots on Fire TV.
actor ADBClient {
    let host: String
    let port: UInt16

    private var conn: TCPConnection?
    private var nextLocalId: UInt32 = 1
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let onStatus: @Sendable (ADBStatus) -> Void

    private(set) var status: ADBStatus = .disconnected {
        didSet { if status != oldValue { onStatus(status) } }
    }

    private struct Message {
        let command: UInt32
        let arg0: UInt32
        let arg1: UInt32
        let payload: Data
    }

    init(host: String, port: UInt16 = 5555, onStatus: @escaping @Sendable (ADBStatus) -> Void) {
        self.host = host
        self.port = port
        self.onStatus = onStatus
    }

    // MARK: Serialisation (one stream at a time)

    private func acquire() async {
        if !locked {
            locked = true
            return
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            waiters.append(cont)
        }
    }

    private func release() {
        if waiters.isEmpty {
            locked = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    // MARK: Public API

    func connect() async throws {
        await acquire()
        defer { release() }
        try await connectLocked()
    }

    func disconnect() {
        conn?.close()
        conn = nil
        status = .disconnected
    }

    func shell(_ command: String, timeout: TimeInterval = 12) async throws -> String {
        let data = try await run("shell:" + command, timeout: timeout)
        return String(decoding: data, as: UTF8.self)
    }

    func exec(_ command: String, timeout: TimeInterval = 25) async throws -> Data {
        try await run("exec:" + command, timeout: timeout)
    }

    func reboot() async {
        _ = try? await run("reboot:", timeout: 4)
        disconnect()
    }

    // MARK: Internals

    private func run(_ destination: String, timeout: TimeInterval) async throws -> Data {
        await acquire()
        defer { release() }
        do {
            try await connectLocked()
            return try await runLocked(destination, timeout: timeout)
        } catch {
            conn?.close()
            conn = nil
            if case .failed = status { throw error }
            if case .awaitingApproval = status { throw error }
            // The socket was probably stale (TV slept, Wi-Fi blip). Reconnect once.
            status = .disconnected
            do {
                try await connectLocked()
                return try await runLocked(destination, timeout: timeout)
            } catch {
                conn?.close()
                conn = nil
                if case .connected = status { status = .failed(Self.describe(error)) }
                throw error
            }
        }
    }

    private func connectLocked() async throws {
        if conn != nil, status == .connected { return }
        conn?.close()
        conn = nil
        status = .connecting
        let c = TCPConnection(host: host, port: port)
        do {
            try await c.open(timeout: 5)
            c.armDeadline(10)
            try await write(c, ADB.CNXN, ADB.version, ADB.maxData, Data("host::\0".utf8))
            var sentSignature = false
            while true {
                let m = try await read(c)
                if m.command == ADB.CNXN {
                    c.disarm()
                    conn = c
                    status = .connected
                    return
                }
                if m.command == ADB.AUTH && m.arg0 == ADB.authToken {
                    let key = try ADBKey.shared()
                    if !sentSignature {
                        sentSignature = true
                        try await write(c, ADB.AUTH, ADB.authSignature, 0, try ADBKey.sign(m.payload, key: key))
                    } else {
                        // TV doesn't know this phone yet: send our public key and wait for the user to tap Allow.
                        try await write(c, ADB.AUTH, ADB.authPublicKey, 0, try ADBKey.publicKeyBlob(key))
                        status = .awaitingApproval
                        c.armDeadline(60)
                    }
                }
            }
        } catch {
            c.close()
            if case .awaitingApproval = status {
                status = .failed("Not approved on the TV")
            } else {
                status = .failed(Self.describe(error))
            }
            throw error
        }
    }

    private func runLocked(_ destination: String, timeout: TimeInterval) async throws -> Data {
        guard let c = conn else { throw NetError.closed }
        let local = nextLocalId
        nextLocalId &+= 1
        c.armDeadline(timeout)
        defer { c.disarm() }
        try await write(c, ADB.OPEN, local, 0, Data((destination + "\0").utf8))
        var remote: UInt32 = 0
        var output = Data()
        while true {
            let m = try await read(c)
            guard m.arg1 == local else { continue }
            switch m.command {
            case ADB.OKAY:
                remote = m.arg0
            case ADB.WRTE:
                remote = m.arg0
                output.append(m.payload)
                try await write(c, ADB.OKAY, local, m.arg0)
            case ADB.CLSE:
                if remote != 0 { try? await write(c, ADB.CLSE, local, remote) }
                return output
            default:
                break
            }
        }
    }

    private func read(_ c: TCPConnection) async throws -> Message {
        let h = [UInt8](try await c.receive(exactly: 24))
        func u32(_ o: Int) -> UInt32 {
            let a = UInt32(h[o])
            let b = UInt32(h[o + 1]) << 8
            let cc = UInt32(h[o + 2]) << 16
            let d = UInt32(h[o + 3]) << 24
            return a | b | cc | d
        }
        let length = Int(u32(12))
        var payload = Data()
        if length > 0 {
            payload = try await c.receive(exactly: length)
        }
        return Message(command: u32(0), arg0: u32(4), arg1: u32(8), payload: payload)
    }

    private func write(_ c: TCPConnection, _ command: UInt32, _ arg0: UInt32, _ arg1: UInt32, _ payload: Data = Data()) async throws {
        var packet = Data(capacity: 24 + payload.count)
        let checksum = payload.reduce(UInt32(0)) { $0 &+ UInt32($1) }
        for v in [command, arg0, arg1, UInt32(payload.count), checksum, command ^ 0xFFFF_FFFF] {
            packet.append(Data.u32LE(v))
        }
        packet.append(payload)
        try await c.send(packet)
    }

    private static func describe(_ error: Error) -> String {
        if error.isLocalNetworkDenied { return "Turn on Local Network for Hearth in iOS Settings" }
        if let net = error as? NetError {
            switch net {
            case .timeout: return "TV didn't answer (asleep or wrong IP?)"
            case .unreachable: return "TV not found on Wi-Fi"
            default: return "Connection lost"
            }
        }
        if let nw = error as? NWError {
            if case .posix(let code) = nw {
                switch code {
                case .ECONNREFUSED: return "ADB debugging is off on the TV"
                case .ECONNRESET: return "TV closed the connection"
                case .ETIMEDOUT: return "TV didn't answer (asleep or wrong IP?)"
                case .EHOSTUNREACH, .EHOSTDOWN: return "Nothing at this IP"
                case .ENETUNREACH, .ENETDOWN: return "iPhone isn't on Wi-Fi"
                default: break
                }
            }
            return "TV not reachable (\(error.shortNetworkDescription))"
        }
        if error is ADBKeyError { return error.localizedDescription }
        return "TV not reachable (\(error.localizedDescription))"
    }
}

/// One ADB connection per TV, shared app-wide.
actor FireTVHub {
    static let shared = FireTVHub()
    private var clients: [String: ADBClient] = [:]

    func client(_ ip: String) -> ADBClient {
        if let c = clients[ip] { return c }
        let c = ADBClient(host: ip) { status in
            Task { @MainActor in HomeStore.shared.tvStatus[ip] = status }
        }
        clients[ip] = c
        return c
    }
}
