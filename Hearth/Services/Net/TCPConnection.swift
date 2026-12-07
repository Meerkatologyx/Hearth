import Foundation
import Network

enum NetError: LocalizedError {
    case timeout
    case closed
    case unreachable
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .timeout: return "The device took too long to answer."
        case .closed: return "The connection was closed."
        case .unreachable: return "The device isn't reachable on your Wi-Fi."
        case .badResponse(let s): return s
        }
    }
}

/// Tiny one-shot flag shared between Network.framework callbacks (all run on one serial queue).
private final class OnceFlag: @unchecked Sendable {
    private var fired = false
    func fire() -> Bool {
        if fired { return false }
        fired = true
        return true
    }
}

/// Minimal async wrapper around a raw TCP NWConnection.
final class TCPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "hearth.tcp")
    private var deadline: DispatchWorkItem?

    init(host: String, port: UInt16) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let params = NWParameters(tls: nil, tcp: tcp)
        params.prohibitedInterfaceTypes = [.cellular]
        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 80,
            using: params
        )
    }

    func open(timeout: TimeInterval) async throws {
        let once = OnceFlag()
        let conn = connection
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.fire() { cont.resume() }
                case .failed(let error):
                    if once.fire() { cont.resume(throwing: error) }
                case .waiting(let error):
                    if once.fire() {
                        conn.cancel()
                        cont.resume(throwing: error)
                    }
                case .cancelled:
                    if once.fire() { cont.resume(throwing: NetError.closed) }
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                if once.fire() {
                    conn.cancel()
                    cont.resume(throwing: NetError.timeout)
                }
            }
        }
    }

    func send(_ data: Data) async throws {
        let conn = connection
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }

    func receive(exactly count: Int) async throws -> Data {
        guard count > 0 else { return Data() }
        let conn = connection
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            conn.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error {
                    cont.resume(throwing: error)
                } else if let data, data.count == count {
                    cont.resume(returning: data)
                } else {
                    cont.resume(throwing: NetError.closed)
                }
            }
        }
    }

    /// Cancels the connection (failing any pending read) if it isn't disarmed in time.
    func armDeadline(_ seconds: TimeInterval) {
        deadline?.cancel()
        let conn = connection
        let item = DispatchWorkItem { conn.cancel() }
        deadline = item
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    func disarm() {
        deadline?.cancel()
        deadline = nil
    }

    func close() {
        disarm()
        connection.cancel()
    }

    /// True if something accepts TCP connections on host:port.
    static func probe(host: String, port: UInt16, timeout: TimeInterval = 0.9) async -> Bool {
        let c = TCPConnection(host: host, port: port)
        defer { c.close() }
        do {
            try await c.open(timeout: timeout)
            return true
        } catch {
            return false
        }
    }
}
