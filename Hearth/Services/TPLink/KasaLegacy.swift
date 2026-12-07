import Foundation

/// Older Kasa firmware: JSON over TCP port 9999, "encrypted" with an XOR autokey cipher.
enum KasaLegacy {
    static func encrypt(_ data: Data) -> Data {
        var key: UInt8 = 171
        var out = Data(capacity: data.count)
        for byte in data {
            let c = byte ^ key
            key = c
            out.append(c)
        }
        return out
    }

    static func decrypt(_ data: Data) -> Data {
        var key: UInt8 = 171
        var out = Data(capacity: data.count)
        for c in data {
            out.append(c ^ key)
            key = c
        }
        return out
    }

    static func request(_ host: String, _ json: [String: Any], timeout: TimeInterval = 4) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: json)
        let conn = TCPConnection(host: host, port: 9999)
        defer { conn.close() }
        try await conn.open(timeout: 2.5)
        conn.armDeadline(timeout)
        try await conn.send(Data.u32BE(UInt32(body.count)) + encrypt(body))
        let header = [UInt8](try await conn.receive(exactly: 4))
        let length = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard length > 0, length < 2_000_000 else { throw NetError.badResponse("Unexpected reply from Kasa device.") }
        let payload = try await conn.receive(exactly: Int(length))
        guard let dict = try JSONSerialization.jsonObject(with: decrypt(payload)) as? [String: Any] else {
            throw NetError.badResponse("Unexpected reply from Kasa device.")
        }
        return dict
    }
}
