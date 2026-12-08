import Foundation

enum TPProtocol: String, Codable, Hashable {
    /// Classic Kasa, TCP 9999.
    case legacy
    /// Kasa IOT JSON over KLAP (newer Kasa firmware).
    case klapIOT
    /// Tapo SMART JSON over KLAP.
    case klapSmart
    /// SMART JSON over TPAP (newest firmware, e.g. HS200 fw 1.4.0).
    case tpapSmart
    /// Kasa IOT JSON over TPAP.
    case tpapIOT

    var usesSmartJSON: Bool { self == .klapSmart || self == .tpapSmart }
    var usesTPAP: Bool { self == .tpapSmart || self == .tpapIOT }
}

struct TPChild: Hashable {
    var id: String
    var name: String
    var isOn: Bool
}

struct TPInfo {
    var name: String
    var model: String
    var isOn: Bool
    var brightness: Int?
    var kind: DeviceKind
    var children: [TPChild]
    var mac: String? = nil
}

enum KlapProbe {
    case notKlap
    /// The device wants the TP-Link login (with why, when known).
    case needsLogin(String?)
    case ok(TPProtocol)
}

/// What KLAP and TPAP sessions have in common: they carry SMART or IOT JSON.
protocol TPTransport: Actor {
    func smart(_ method: String, _ params: [String: Any]?) async throws -> [String: Any]
    func iot(_ json: [String: Any]) async throws -> [String: Any]
}

extension KlapSession: TPTransport {}
extension TPAPSession: TPTransport {}

actor TPLinkService {
    static let shared = TPLinkService()

    private var sessions: [String: KlapSession] = [:]
    private var tpapSessions: [String: TPAPSession] = [:]
    private var username = ""
    private var password = ""

    func setCredentials(_ user: String, _ pass: String) {
        guard user != username || pass != password else { return }
        username = user
        password = pass
        sessions = [:]
        tpapSessions = [:]
    }

    /// The user tapped Sign In again: switches that turned the password down get one more try.
    func retryLogins() {
        TPAPLoginGuard.shared.forgetRejections()
        tpapSessions = [:]
    }

    private func session(_ host: String) -> KlapSession {
        if let s = sessions[host] { return s }
        let s = KlapSession(host: host, username: username, password: password)
        sessions[host] = s
        return s
    }

    private func tpap(_ host: String) -> TPAPSession {
        if let s = tpapSessions[host] { return s }
        let s = TPAPSession(host: host, email: username, password: password)
        tpapSessions[host] = s
        return s
    }

    private func transport(_ host: String, _ proto: TPProtocol) -> any TPTransport {
        proto.usesTPAP ? tpap(host) : session(host)
    }

    /// Used by the network scan to tell what kind of TP-Link device is on port 80.
    func probeKlap(_ host: String) async -> KlapProbe {
        guard await KlapSession.looksLikeKlap(host) else { return await probeTPAP(host) }
        let s = KlapSession(host: host, username: username, password: password)
        do {
            try await s.ensureReady()
            sessions[host] = s
            // The login variant doesn't reliably tell us the message format (newer Kasa
            // switches like HS200 v5 pair the new login with the classic Kasa JSON), so ask.
            if let raw = try? await s.iot(TPParse.sysinfoQuery), (try? TPParse.iot(raw)) != nil {
                return .ok(.klapIOT)
            }
            if (try? await s.smart("get_device_info"))?["device_on"] != nil {
                return .ok(.klapSmart)
            }
            return await s.variant == .v1 ? .ok(.klapIOT) : .ok(.klapSmart)
        } catch KlapError.badCredentials {
            return .needsLogin(nil)
        } catch {
            return .notKlap
        }
    }

    private func probeTPAP(_ host: String) async -> KlapProbe {
        guard await TPAPSession.looksLikeTPAP(host) else { return .notKlap }
        let s = tpap(host)
        do {
            try await s.ensureReady()
        } catch let error as TPAPError where error.isLoginProblem {
            return .needsLogin(error.errorDescription)
        } catch {
            return .needsLogin(error.localizedDescription)
        }
        if let r = try? await s.smart("get_device_info"), r["device_on"] != nil || r["model"] != nil {
            return .ok(.tpapSmart)
        }
        if let raw = try? await s.iot(TPParse.sysinfoQuery), (try? TPParse.iot(raw)) != nil {
            return .ok(.tpapIOT)
        }
        return .ok(.tpapSmart)
    }

    /// Hosts that are real bulbs (they need the lighting-service commands, not relay commands).
    private var bulbs: Set<String> = []

    func info(host: String, proto: TPProtocol) async throws -> TPInfo {
        if proto == .legacy {
            let info = try TPParse.iot(await KasaLegacy.request(host, TPParse.sysinfoQuery))
            if info.kind == .light { bulbs.insert(host) }
            return info
        }
        let t = transport(host, proto)
        if proto.usesSmartJSON {
            var info = TPParse.smart(try await t.smart("get_device_info", nil))
            if TPParse.isTapoStrip(info.model),
               let list = try? await t.smart("get_child_device_list", nil) {
                info.children = TPParse.smartChildren(list)
            }
            return info
        }
        let info = try TPParse.iot(await t.iot(TPParse.sysinfoQuery))
        if info.kind == .light { bulbs.insert(host) }
        return info
    }

    func setPower(host: String, proto: TPProtocol, childId: String?, on: Bool, isLight _: Bool) async throws {
        let isLight = bulbs.contains(host)
        if proto == .legacy {
            _ = try await KasaLegacy.request(host, TPParse.iotPower(on: on, childId: childId, isLight: isLight))
            return
        }
        let t = transport(host, proto)
        if proto.usesSmartJSON {
            if let childId {
                let inner: [String: Any] = ["method": "set_device_info", "params": ["device_on": on]]
                _ = try await t.smart("control_child", ["device_id": childId, "requestData": inner])
            } else {
                _ = try await t.smart("set_device_info", ["device_on": on])
            }
        } else {
            _ = try await t.iot(TPParse.iotPower(on: on, childId: childId, isLight: isLight))
        }
    }

    func setBrightness(host: String, proto: TPProtocol, brightness: Int, isLight _: Bool) async throws {
        let isLight = bulbs.contains(host)
        let b = min(100, max(1, brightness))
        if proto == .legacy {
            _ = try await KasaLegacy.request(host, TPParse.iotBrightness(b, isLight: isLight))
            return
        }
        let t = transport(host, proto)
        if proto.usesSmartJSON {
            _ = try await t.smart("set_device_info", ["brightness": b, "device_on": true])
        } else {
            _ = try await t.iot(TPParse.iotBrightness(b, isLight: isLight))
        }
    }
}


enum TPParse {
    static var sysinfoQuery: [String: Any] {
        ["system": ["get_sysinfo": [String: Any]()]]
    }

    static func iot(_ resp: [String: Any]) throws -> TPInfo {
        guard let system = resp["system"] as? [String: Any],
              let sys = system["get_sysinfo"] as? [String: Any] else {
            throw NetError.badResponse("Unexpected reply from Kasa device.")
        }
        let alias = sys["alias"] as? String ?? "Kasa Device"
        let model = sys["model"] as? String ?? ""
        let deviceId = sys["deviceId"] as? String ?? ""
        let mac = TPParse.normalizeMAC(sys["mac"] as? String ?? sys["mic_mac"] as? String)

        if let light = sys["light_state"] as? [String: Any] {
            let on = (light["on_off"] as? Int ?? 0) == 1
            var brightness = light["brightness"] as? Int
            if !on, let dft = light["dft_on_state"] as? [String: Any] {
                brightness = dft["brightness"] as? Int ?? brightness
            }
            return TPInfo(name: alias, model: model, isOn: on, brightness: brightness, kind: .light, children: [], mac: mac)
        }

        let on = (sys["relay_state"] as? Int ?? 0) == 1
        let brightness = sys["brightness"] as? Int
        let upper = model.uppercased()
        let isSwitch = upper.hasPrefix("HS2") || upper.hasPrefix("KS") || upper.hasPrefix("ES")
        var children: [TPChild] = []
        if let list = sys["children"] as? [[String: Any]] {
            for child in list {
                var cid = child["id"] as? String ?? ""
                if cid.count <= 2 { cid = deviceId + cid }
                children.append(TPChild(
                    id: cid,
                    name: child["alias"] as? String ?? "Outlet",
                    isOn: (child["state"] as? Int ?? 0) == 1
                ))
            }
        }
        return TPInfo(name: alias, model: model, isOn: on, brightness: brightness, kind: isSwitch ? .wallSwitch : .plug, children: children, mac: mac)
    }

    /// "b0-19-21-9e-19-52" or "B019219E1952" → "B0:19:21:9E:19:52".
    static func normalizeMAC(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let hex = raw.uppercased().filter { $0.isHexDigit }
        guard hex.count == 12 else { return nil }
        var out = ""
        for (i, c) in hex.enumerated() {
            if i > 0, i % 2 == 0 { out.append(":") }
            out.append(c)
        }
        return out
    }

    static func decodeNickname(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        if let data = Data(base64Encoded: raw), let s = String(data: data, encoding: .utf8), !s.isEmpty { return s }
        return raw
    }

    static func smart(_ r: [String: Any]) -> TPInfo {
        let model = r["model"] as? String ?? ""
        let name = decodeNickname(r["nickname"] as? String) ?? (model.isEmpty ? "Tapo Device" : model)
        let type = (r["type"] as? String ?? "").uppercased()
        let kind: DeviceKind
        if type.contains("BULB") || type.contains("LIGHT") {
            kind = .light
        } else if type.contains("SWITCH") || model.uppercased().hasPrefix("S5") {
            kind = .wallSwitch
        } else {
            kind = .plug
        }
        return TPInfo(
            name: name,
            model: model,
            isOn: r["device_on"] as? Bool ?? false,
            brightness: r["brightness"] as? Int,
            kind: kind,
            children: [],
            mac: normalizeMAC(r["mac"] as? String)
        )
    }

    static func isTapoStrip(_ model: String) -> Bool {
        let m = model.uppercased()
        return ["P300", "P304", "P306", "P316", "TP25", "P210"].contains { m.hasPrefix($0) }
    }

    static func smartChildren(_ r: [String: Any]) -> [TPChild] {
        guard let list = r["child_device_list"] as? [[String: Any]] else { return [] }
        return list.compactMap { c in
            guard let id = c["device_id"] as? String else { return nil }
            return TPChild(
                id: id,
                name: decodeNickname(c["nickname"] as? String) ?? "Outlet",
                isOn: c["device_on"] as? Bool ?? false
            )
        }
    }

    static func iotPower(on: Bool, childId: String?, isLight: Bool) -> [String: Any] {
        if isLight {
            return ["smartlife.iot.smartbulb.lightingservice": [
                "transition_light_state": ["on_off": on ? 1 : 0, "transition_period": 0],
            ]]
        }
        var cmd: [String: Any] = ["system": ["set_relay_state": ["state": on ? 1 : 0]]]
        if let childId { cmd["context"] = ["child_ids": [childId]] }
        return cmd
    }

    static func iotBrightness(_ b: Int, isLight: Bool) -> [String: Any] {
        if isLight {
            return ["smartlife.iot.smartbulb.lightingservice": [
                "transition_light_state": ["on_off": 1, "brightness": b, "transition_period": 0],
            ]]
        }
        return ["smartlife.iot.dimmer": ["set_brightness": ["brightness": b]]]
    }
}
