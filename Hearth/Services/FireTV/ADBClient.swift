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

/// A Fire TV error with a message meant for people (shown in toasts).
struct ADBFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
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
    private let onLog: @Sendable (String) -> Void

    private(set) var status: ADBStatus = .disconnected {
        didSet { if status != oldValue { onStatus(status) } }
    }

    /// One line in the Remote tab's "Connection details".
    private func note(_ line: String) { onLog(line) }

    private struct Message {
        let command: UInt32
        let arg0: UInt32
        let arg1: UInt32
        let payload: Data
    }

    /// False for helper connections: never send the key / show an Allow prompt from them.
    private let allowPrompt: Bool
    private var streamLocal: UInt32 = 0
    private var streamRemote: UInt32 = 0

    init(host: String, port: UInt16 = 5555, allowPrompt: Bool = true,
         onStatus: @escaping @Sendable (ADBStatus) -> Void,
         onLog: @escaping @Sendable (String) -> Void = { _ in }) {
        self.host = host
        self.port = port
        self.allowPrompt = allowPrompt
        self.onStatus = onStatus
        self.onLog = onLog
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
        do {
            try await connectLocked()
        } catch {
            throw friendly(error)
        }
    }

    /// The status pill's reason if there is one, else a readable version of the error.
    private func friendly(_ error: Error) -> Error {
        if error is ADBFailure { return error }
        if case .failed(let reason) = status {
            if reason.hasPrefix("Not approved") {
                return ADBFailure(message: "The TV hasn't allowed Hearth yet. Open the Remote tab and follow the steps there.")
            }
            return ADBFailure(message: reason)
        }
        return ADBFailure(message: Self.describe(error))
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
            if case .failed = status { throw friendly(error) }
            if case .awaitingApproval = status { throw friendly(error) }
            // The socket was probably stale (TV slept, Wi-Fi blip, Hearth was in the background). Reconnect once.
            note("Connection went stale (\(error.shortNetworkDescription)), reconnecting")
            status = .disconnected
            do {
                try await connectLocked()
                return try await runLocked(destination, timeout: timeout)
            } catch {
                conn?.close()
                conn = nil
                if case .connected = status { status = .failed(Self.describe(error)) }
                throw friendly(error)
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
            note("Opening \(host):\(port)…")
            try await c.open(timeout: 5)
            note("Connected. Saying hello (CNXN)")
            c.armDeadline(10)
            try await write(c, ADB.CNXN, ADB.version, ADB.maxData, Data("host::\0".utf8))
            var sentSignature = false
            while true {
                let m = try await read(c)
                if m.command == ADB.CNXN {
                    c.disarm()
                    conn = c
                    note("TV accepted this iPhone. Ready")
                    status = .connected
                    return
                }
                if m.command == ADB.AUTH && m.arg0 == ADB.authToken {
                    let key = try ADBKey.shared()
                    if !sentSignature {
                        sentSignature = true
                        note("TV asked who this is. Signing with Hearth's key")
                        try await write(c, ADB.AUTH, ADB.authSignature, 0, try ADBKey.sign(m.payload, key: key))
                    } else if !allowPrompt {
                        throw ADBFailure(message: "TV hasn't allowed this iPhone yet")
                    } else {
                        // TV doesn't know this phone yet: send our public key and wait for the user to tap Allow.
                        let blob = try ADBKey.publicKeyBlob(key)
                        note("TV doesn't know this iPhone yet. Sent the key (\(blob.count) bytes). The TV should show “Allow USB debugging?” now")
                        try await write(c, ADB.AUTH, ADB.authPublicKey, 0, blob)
                        status = .awaitingApproval
                        c.armDeadline(90)
                    }
                } else {
                    note("TV sent an unexpected message (\(String(format: "%08X", m.command)))")
                }
            }
        } catch {
            c.close()
            if case .awaitingApproval = status {
                note("No answer to the Allow prompt (\(error.shortNetworkDescription))")
                status = .failed("Not approved on the TV")
            } else {
                note("Failed: \(Self.describe(error)) (\(error.shortNetworkDescription))")
                status = .failed(Self.describe(error))
            }
            throw error
        }
    }

    // MARK: Long-lived stream (the key helper)

    /// Opens a stream that stays open (e.g. a shell running the key helper) and waits until its
    /// output contains `marker`. A client used for this does nothing else.
    func startStream(_ destination: String, marker: String, timeout: TimeInterval) async throws {
        await acquire()
        defer { release() }
        streamLocal = 0
        streamRemote = 0
        try await connectLocked()
        guard let c = conn else { throw NetError.closed }
        let local = nextLocalId
        nextLocalId &+= 1
        c.armDeadline(timeout)
        defer { c.disarm() }
        try await write(c, ADB.OPEN, local, 0, Data((destination + "\0").utf8))
        var text = ""
        while true {
            let m = try await read(c)
            guard m.arg1 == local else { continue }
            switch m.command {
            case ADB.OKAY:
                streamRemote = m.arg0
            case ADB.WRTE:
                streamRemote = m.arg0
                text += String(decoding: m.payload, as: UTF8.self)
                try await write(c, ADB.OKAY, local, m.arg0)
                if text.contains(marker) {
                    streamLocal = local
                    return
                }
            case ADB.CLSE:
                throw ADBFailure(message: "The key helper stopped: \(text.suffix(200))")
            default:
                break
            }
        }
    }

    /// Writes one line to the open stream and waits for the write to be taken and for `marker` in the reply.
    @discardableResult
    func streamSend(_ line: String, marker: String, timeout: TimeInterval) async throws -> String {
        await acquire()
        defer { release() }
        guard let c = conn, streamLocal != 0, streamRemote != 0 else { throw NetError.closed }
        c.armDeadline(timeout)
        defer { c.disarm() }
        do {
            try await write(c, ADB.WRTE, streamLocal, streamRemote, Data((line + "\n").utf8))
            var acked = false
            // Bytes, decoded at the end, so a character split across two packets stays whole.
            var bytes = Data()
            let markerBytes = Data(marker.utf8)
            // Done once the marker's whole line is in (long replies like artwork span many packets).
            func finished() -> Bool {
                guard let r = bytes.range(of: markerBytes) else { return false }
                return bytes[r.upperBound...].contains(0x0A)
            }
            while !(acked && finished()) {
                let m = try await read(c)
                guard m.arg1 == streamLocal else { continue }
                switch m.command {
                case ADB.OKAY:
                    acked = true
                case ADB.WRTE:
                    bytes.append(m.payload)
                    try await write(c, ADB.OKAY, streamLocal, m.arg0)
                case ADB.CLSE:
                    throw NetError.closed
                default:
                    break
                }
            }
            return String(decoding: bytes, as: UTF8.self)
        } catch {
            streamLocal = 0
            conn?.close()
            conn = nil
            status = .disconnected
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
                case .ECONNABORTED, .ECANCELED: return "Connection dropped (TV asleep, or Hearth was in the background)"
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
        let c = ADBClient(host: ip, onStatus: { status in
            Task { @MainActor in HomeStore.shared.tvStatus[ip] = status }
        }, onLog: { line in
            let stamp = Date().formatted(date: .omitted, time: .standard)
            Task { @MainActor in
                var log = HomeStore.shared.tvLog[ip] ?? []
                log.append("\(stamp)  \(line)")
                HomeStore.shared.tvLog[ip] = Array(log.suffix(40))
            }
        })
        clients[ip] = c
        return c
    }
}
