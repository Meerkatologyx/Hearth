import Foundation

/// Cloud logins needed for some devices. Empty fields mean "skip those devices".
struct Accounts: Sendable {
    var switchBot: SwitchBotAPI?
    var govee: GoveeAPI?
    /// Read Bluetooth lights too (only on full refreshes: holding the connection blocks the Govee app).
    var bluetooth = false
}

/// Talks to devices. Everything here is nonisolated so refreshes run in parallel off the main actor.
enum DeviceIO {
    static func fetchAll(_ devices: [Device], accounts: Accounts) async -> [(UUID, DeviceState)] {
        var tpGroups: [String: [Device]] = [:]
        var others: [Device] = []
        for d in devices {
            switch d.source {
            case .tplink(let ip, let proto, _):
                tpGroups["\(ip)|\(proto.rawValue)", default: []].append(d)
            case .switchbot(_, _, let infrared):
                if accounts.switchBot != nil && !infrared { others.append(d) }
            case .govee:
                if accounts.govee != nil { others.append(d) }
            case .goveeBLE:
                if accounts.bluetooth { others.append(d) }
            case .fireTV:
                others.append(d)
            case .switchbotBLE, .goveeLAN:
                break // No state reporting; tracked locally.
            }
        }
        let groups = Array(tpGroups.values)
        return await withTaskGroup(of: [(UUID, DeviceState)].self) { group in
            for list in groups {
                group.addTask { await fetchTPLink(list) }
            }
            for d in others {
                group.addTask { await fetchOne(d, accounts: accounts) }
            }
            var all: [(UUID, DeviceState)] = []
            for await r in group { all += r }
            return all
        }
    }

    private static func fetchTPLink(_ list: [Device]) async -> [(UUID, DeviceState)] {
        guard let first = list.first, case .tplink(let ip, let proto, _) = first.source else { return [] }
        do {
            let info = try await TPLinkService.shared.info(host: ip, proto: proto)
            return list.map { d in
                var s = DeviceState()
                if case .tplink(_, _, let childId) = d.source, let childId {
                    s.isOn = info.children.first(where: { $0.id == childId })?.isOn
                } else {
                    s.isOn = info.isOn
                    s.brightness = info.brightness
                }
                return (d.id, s)
            }
        } catch {
            return list.map { ($0.id, DeviceState(reachable: false)) }
        }
    }

    private static func fetchOne(_ d: Device, accounts: Accounts) async -> [(UUID, DeviceState)] {
        switch d.source {
        case .switchbot(let id, _, _):
            guard let sb = accounts.switchBot else { return [] }
            do {
                return [(d.id, SwitchBotAPI.state(from: try await sb.status(id)))]
            } catch {
                return [(d.id, DeviceState(reachable: false))]
            }
        case .govee(let sku, let device):
            guard let gv = accounts.govee else { return [] }
            do {
                return [(d.id, try await gv.state(sku: sku, device: device))]
            } catch {
                return [(d.id, DeviceState(reachable: false))]
            }
        case .fireTV(let ip):
            let client = await FireTVHub.shared.client(ip)
            do {
                let out = try await client.shell("dumpsys power | grep mWakefulness= | head -n 1; dumpsys window | grep mCurrentFocus | head -n 1", timeout: 8)
                var s = DeviceState()
                s.isOn = out.contains("Awake") || out.contains("Dreaming")
                if let pkg = currentPackage(from: out) { s.detail = pkg }
                return [(d.id, s)]
            } catch {
                return [(d.id, DeviceState(reachable: false))]
            }
        case .goveeBLE(let id):
            do {
                var s = DeviceState()
                s.isOn = try await GoveeBLE.shared.run(id, power: nil)
                return [(d.id, s)]
            } catch {
                return [(d.id, DeviceState(reachable: false))]
            }
        case .tplink, .switchbotBLE, .goveeLAN:
            return []
        }
    }

    /// Pulls "com.netflix.ninja" out of "mCurrentFocus=Window{… u0 com.netflix.ninja/…}".
    static func currentPackage(from text: String) -> String? {
        guard let line = text.split(separator: "\n").first(where: { $0.contains("mCurrentFocus") }),
              let slash = line.firstIndex(of: "/") else { return nil }
        let before = line[..<slash]
        guard let space = before.lastIndex(of: " ") else { return nil }
        let pkg = String(before[before.index(after: space)...])
        return pkg.contains(".") ? pkg : nil
    }

    static func setPower(_ d: Device, on: Bool, accounts: Accounts) async throws {
        switch d.source {
        case .tplink(let ip, let proto, let childId):
            try await TPLinkService.shared.setPower(host: ip, proto: proto, childId: childId, on: on, isLight: d.kind == .light)
        case .switchbot(let id, _, _):
            guard let sb = accounts.switchBot else { throw SwitchBotError.notConfigured }
            let command: String
            switch d.kind {
            case .lock: command = on ? "lock" : "unlock"
            default: command = on ? "turnOn" : "turnOff"
            }
            try await sb.command(id, command)
        case .govee(let sku, let device):
            guard let gv = accounts.govee else { throw GoveeError.notConfigured }
            try await gv.setPower(sku: sku, device: device, on: on)
        case .goveeLAN(let ip):
            try await GoveeLAN.setPower(ip, on: on)
        case .goveeBLE(let id):
            _ = try await GoveeBLE.shared.run(id, power: on)
        case .fireTV(let ip):
            let client = await FireTVHub.shared.client(ip)
            _ = try await client.shell("input keyevent \(on ? FireKey.wakeUp.rawValue : FireKey.sleep.rawValue)", timeout: 8)
        case .switchbotBLE(let id):
            try await SwitchBotBLE.shared.send(on ? .on : .off, to: id)
        }
    }

    static func setBrightness(_ d: Device, _ value: Int, accounts: Accounts) async throws {
        switch d.source {
        case .tplink(let ip, let proto, _):
            try await TPLinkService.shared.setBrightness(host: ip, proto: proto, brightness: value, isLight: d.kind == .light)
        case .switchbot(let id, _, _):
            guard let sb = accounts.switchBot else { throw SwitchBotError.notConfigured }
            try await sb.command(id, "setBrightness", parameter: min(100, max(1, value)))
        case .govee(let sku, let device):
            guard let gv = accounts.govee else { throw GoveeError.notConfigured }
            try await gv.setBrightness(sku: sku, device: device, value)
        case .goveeLAN(let ip):
            try await GoveeLAN.setBrightness(ip, value)
        case .fireTV, .switchbotBLE, .goveeBLE:
            break
        }
    }

    static func setColor(_ d: Device, rgb: Int, accounts: Accounts) async throws {
        switch d.source {
        case .govee(let sku, let device):
            guard let gv = accounts.govee else { throw GoveeError.notConfigured }
            try await gv.setColor(sku: sku, device: device, rgb: rgb)
        case .goveeLAN(let ip):
            try await GoveeLAN.setColor(ip, rgb: rgb)
        case .switchbot(let id, _, _):
            guard let sb = accounts.switchBot else { throw SwitchBotError.notConfigured }
            try await sb.command(id, "setColor", parameter: "\((rgb >> 16) & 0xFF):\((rgb >> 8) & 0xFF):\(rgb & 0xFF)")
        default:
            break
        }
    }

    static func supportsColor(_ d: Device) -> Bool {
        switch d.source {
        case .govee, .goveeLAN: return true
        case .switchbot(_, let type, let ir): return !ir && (type.lowercased().contains("color") || type.lowercased().contains("strip"))
        default: return false
        }
    }

    static func switchBotCommand(_ d: Device, _ command: String, parameter: Any = "default", switchBot: SwitchBotAPI?) async throws {
        guard case .switchbot(let id, _, _) = d.source else { return }
        guard let sb = switchBot else { throw SwitchBotError.notConfigured }
        try await sb.command(id, command, parameter: parameter)
    }
}
