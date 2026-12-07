import Foundation
import CryptoKit

enum SwitchBotError: LocalizedError {
    case notConfigured
    case api(Int, String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Add your SwitchBot token and secret in Settings."
        case .api(let code, let msg):
            if code == 190 { return "SwitchBot couldn't run that command (\(msg))." }
            if code == 401 { return "SwitchBot rejected your token. Check Settings → SwitchBot." }
            return "SwitchBot error \(code): \(msg)"
        }
    }
}

struct SBDevice: Hashable {
    var id: String
    var name: String
    var type: String
    var infrared: Bool
}

struct SBScene: Identifiable, Hashable {
    var id: String
    var name: String
}

/// SwitchBot Open API v1.1 (cloud). Token + secret come from the SwitchBot app's Developer Options.
struct SwitchBotAPI: Sendable {
    let token: String
    let secret: String

    private static let base = "https://api.switch-bot.com/v1.1"

    private func call(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> Any {
        guard let url = URL(string: Self.base + path) else { throw NetError.unreachable }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 12
        let t = String(Int64(Date().timeIntervalSince1970 * 1000))
        let nonce = UUID().uuidString
        let mac = HMAC<SHA256>.authenticationCode(
            for: Data((token + t + nonce).utf8),
            using: SymmetricKey(data: Data(secret.utf8))
        )
        req.setValue(token, forHTTPHeaderField: "Authorization")
        req.setValue(Data(mac).base64EncodedString(), forHTTPHeaderField: "sign")
        req.setValue(t, forHTTPHeaderField: "t")
        req.setValue(nonce, forHTTPHeaderField: "nonce")
        req.setValue("application/json; charset=utf8", forHTTPHeaderField: "Content-Type")
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }

        let (data, response) = try await URLSession.shared.data(for: req)
        let http = response as? HTTPURLResponse
        if http?.statusCode == 401 || http?.statusCode == 403 { throw SwitchBotError.api(401, "Unauthorized") }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SwitchBotError.api(http?.statusCode ?? -1, "Unexpected response")
        }
        let code = obj["statusCode"] as? Int ?? -1
        guard code == 100 else { throw SwitchBotError.api(code, obj["message"] as? String ?? "Unknown error") }
        return obj["body"] ?? [String: Any]()
    }

    func devices() async throws -> [SBDevice] {
        let body = try await call("/devices") as? [String: Any] ?? [:]
        var out: [SBDevice] = []
        for d in body["deviceList"] as? [[String: Any]] ?? [] {
            out.append(SBDevice(
                id: d["deviceId"] as? String ?? "",
                name: d["deviceName"] as? String ?? "SwitchBot",
                type: d["deviceType"] as? String ?? "",
                infrared: false
            ))
        }
        for d in body["infraredRemoteList"] as? [[String: Any]] ?? [] {
            out.append(SBDevice(
                id: d["deviceId"] as? String ?? "",
                name: d["deviceName"] as? String ?? "IR Remote",
                type: d["remoteType"] as? String ?? "",
                infrared: true
            ))
        }
        return out.filter { !$0.id.isEmpty }
    }

    func status(_ id: String) async throws -> [String: Any] {
        try await call("/devices/\(id)/status") as? [String: Any] ?? [:]
    }

    func command(_ id: String, _ command: String, parameter: Any = "default", commandType: String = "command") async throws {
        _ = try await call("/devices/\(id)/commands", method: "POST", body: [
            "command": command,
            "parameter": parameter,
            "commandType": commandType,
        ])
    }

    func scenes() async throws -> [SBScene] {
        let list = try await call("/scenes") as? [[String: Any]] ?? []
        return list.compactMap { s in
            guard let id = s["sceneId"] as? String else { return nil }
            return SBScene(id: id, name: s["sceneName"] as? String ?? "Scene")
        }
    }

    func runScene(_ id: String) async throws {
        _ = try await call("/scenes/\(id)/execute", method: "POST", body: [:])
    }

    /// Which Hearth tile a SwitchBot device type becomes. nil = hide (hubs etc).
    static func kind(for type: String, infrared: Bool) -> DeviceKind? {
        let t = type.lowercased()
        if infrared {
            if t.contains("light") { return .light }
            if t.contains("fan") { return .fan }
            return .irRemote
        }
        if t.contains("hub") || t == "remote" || t.contains("keypad") { return nil }
        if t == "bot" { return .bot }
        if t.contains("plug") || t.contains("relay") { return .plug }
        if t.contains("bulb") || t.contains("light") || t.contains("strip") { return .light }
        if t.contains("curtain") || t.contains("blind") || t.contains("roller") || t.contains("shade") { return .curtain }
        if t.contains("lock") { return .lock }
        if t.contains("fan") { return .fan }
        if t.contains("meter") || t.contains("sensor") || t.contains("contact") || t.contains("motion") || t.contains("thermo") || t.contains("leak") {
            return .sensor
        }
        if t.contains("humidifier") || t.contains("purifier") || t.contains("heater") { return .plug }
        return .other
    }

    static func state(from body: [String: Any]) -> DeviceState {
        var s = DeviceState()
        if let power = body["power"] as? String { s.isOn = power.lowercased() == "on" }
        if let b = body["brightness"] as? Int { s.brightness = b }
        if let pos = body["slidePosition"] as? Int {
            s.position = pos
            s.isOn = pos < 50
        }
        if let t = body["temperature"] as? Double { s.temperature = t }
        if let h = body["humidity"] as? Int { s.humidity = h }
        if let b = body["battery"] as? Int { s.battery = b }
        if let lock = body["lockState"] as? String { s.isOn = lock.lowercased() == "locked" }
        return s
    }
}
