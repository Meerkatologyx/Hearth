import Foundation
import Network

enum GoveeError: LocalizedError {
    case notConfigured
    case api(Int, String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Add your Govee API key in Settings."
        case .api(let code, let msg):
            if code == 401 { return "Govee rejected your API key. Check Settings → Govee." }
            if code == 429 { return "Govee says too many requests — try again in a minute." }
            return "Govee error \(code): \(msg)"
        }
    }
}

struct GoveeDevice: Hashable {
    let sku: String
    let device: String
    let name: String
    let type: String
}

/// Govee Developer API (cloud). Key comes from the Govee app: Profile → ⚙︎ → Apply for API Key.
struct GoveeAPI: Sendable {
    let key: String
    private static let base = "https://openapi.api.govee.com/router/api/v1"

    private func call(_ path: String, method: String = "GET", payload: [String: Any]? = nil) async throws -> [String: Any] {
        guard let url = URL(string: Self.base + path) else { throw NetError.unreachable }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 12
        req.setValue(key, forHTTPHeaderField: "Govee-API-Key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let payload {
            req.httpBody = try JSONSerialization.data(withJSONObject: ["requestId": UUID().uuidString, "payload": payload])
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let code = obj["code"] as? Int ?? status
        guard status == 200, code == 200 else {
            throw GoveeError.api(code == 200 ? status : code, obj["message"] as? String ?? obj["msg"] as? String ?? "Request failed")
        }
        return obj
    }

    func devices() async throws -> [GoveeDevice] {
        let obj = try await call("/user/devices")
        let list = obj["data"] as? [[String: Any]] ?? []
        return list.compactMap { d in
            guard let sku = d["sku"] as? String, let device = d["device"] as? String else { return nil }
            return GoveeDevice(sku: sku, device: device, name: d["deviceName"] as? String ?? sku, type: d["type"] as? String ?? "")
        }
    }

    func state(sku: String, device: String) async throws -> DeviceState {
        let obj = try await call("/device/state", method: "POST", payload: ["sku": sku, "device": device])
        let caps = (obj["payload"] as? [String: Any])?["capabilities"] as? [[String: Any]] ?? []
        var s = DeviceState()
        for cap in caps {
            let instance = cap["instance"] as? String ?? ""
            let value = (cap["state"] as? [String: Any])?["value"]
            switch instance {
            case "powerSwitch": s.isOn = (value as? Int ?? 0) == 1
            case "brightness": s.brightness = value as? Int
            case "online": if let online = value as? Bool, !online { s.reachable = false }
            default: break
            }
        }
        return s
    }

    private func control(sku: String, device: String, type: String, instance: String, value: Any) async throws {
        _ = try await call("/device/control", method: "POST", payload: [
            "sku": sku,
            "device": device,
            "capability": ["type": type, "instance": instance, "value": value],
        ])
    }

    func setPower(sku: String, device: String, on: Bool) async throws {
        try await control(sku: sku, device: device, type: "devices.capabilities.on_off", instance: "powerSwitch", value: on ? 1 : 0)
    }

    func setBrightness(sku: String, device: String, _ value: Int) async throws {
        try await control(sku: sku, device: device, type: "devices.capabilities.range", instance: "brightness", value: min(100, max(1, value)))
    }

    func setColor(sku: String, device: String, rgb: Int) async throws {
        try await control(sku: sku, device: device, type: "devices.capabilities.color_setting", instance: "colorRgb", value: rgb)
    }

    static func kind(sku: String, name: String) -> DeviceKind {
        let n = name.lowercased()
        let tvSkus = ["H6097", "H6099", "H6199", "H6198", "H605", "H6168", "H6169", "H6046", "H6047", "H6098"]
        if n.contains("backlight") || n.contains("tv") || tvSkus.contains(where: { sku.uppercased().hasPrefix($0) }) {
            return .backlight
        }
        return .light
    }
}

/// Govee LAN API: JSON over UDP port 4003. Turn on "LAN Control" for the device in the Govee app.
enum GoveeLAN {
    static func send(_ ip: String, _ msg: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: ["msg": msg])
        let conn = NWConnection(host: NWEndpoint.Host(ip), port: 4003, using: .udp)
        defer { conn.cancel() }
        conn.start(queue: .global(qos: .userInitiated))
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }

    static func setPower(_ ip: String, on: Bool) async throws {
        try await send(ip, ["cmd": "turn", "data": ["value": on ? 1 : 0]])
    }

    static func setBrightness(_ ip: String, _ value: Int) async throws {
        try await send(ip, ["cmd": "brightness", "data": ["value": min(100, max(1, value))]])
    }

    static func setColor(_ ip: String, rgb: Int) async throws {
        let color: [String: Any] = ["r": (rgb >> 16) & 0xFF, "g": (rgb >> 8) & 0xFF, "b": rgb & 0xFF]
        try await send(ip, ["cmd": "colorwc", "data": ["color": color, "colorTemInKelvin": 0]])
    }
}
