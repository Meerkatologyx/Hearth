import Foundation

/// Talks to devices. Everything here is nonisolated so refreshes run in parallel off the main actor.
enum DeviceIO {
    static func fetchAll(_ devices: [Device], switchBot: SwitchBotAPI?, includeTVs: Bool) async -> [(UUID, DeviceState)] {
        var tpGroups: [String: [Device]] = [:]
        var others: [Device] = []
        for d in devices {
            switch d.source {
            case .tplink(let ip, let proto, _):
                tpGroups["\(ip)|\(proto.rawValue)", default: []].append(d)
            case .switchbot(_, _, let infrared):
                if switchBot != nil && !infrared { others.append(d) }
            case .fireTV:
                if includeTVs { others.append(d) }
            case .switchbotBLE:
                break // Bots don't report state without a hub; we track it locally.
            }
        }
        let groups = Array(tpGroups.values)
        return await withTaskGroup(of: [(UUID, DeviceState)].self) { group in
            for list in groups {
                group.addTask { await fetchTPLink(list) }
            }
            for d in others {
                group.addTask { await fetchOne(d, switchBot: switchBot) }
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

    private static func fetchOne(_ d: Device, switchBot: SwitchBotAPI?) async -> [(UUID, DeviceState)] {
        switch d.source {
        case .switchbot(let id, _, _):
            guard let sb = switchBot else { return [] }
            do {
                return [(d.id, SwitchBotAPI.state(from: try await sb.status(id)))]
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
        case .tplink, .switchbotBLE:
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

    static func setPower(_ d: Device, on: Bool, switchBot: SwitchBotAPI?) async throws {
        switch d.source {
        case .tplink(let ip, let proto, let childId):
            try await TPLinkService.shared.setPower(host: ip, proto: proto, childId: childId, on: on, isLight: d.kind == .light)
        case .switchbot(let id, _, _):
            guard let sb = switchBot else { throw SwitchBotError.notConfigured }
            let command: String
            switch d.kind {
            case .lock: command = on ? "lock" : "unlock"
            default: command = on ? "turnOn" : "turnOff"
            }
            try await sb.command(id, command)
        case .fireTV(let ip):
            let client = await FireTVHub.shared.client(ip)
            _ = try await client.shell("input keyevent \(on ? FireKey.wakeUp.rawValue : FireKey.sleep.rawValue)", timeout: 8)
        case .switchbotBLE(let id):
            try await SwitchBotBLE.shared.send(on ? .on : .off, to: id)
        }
    }

    static func setBrightness(_ d: Device, _ value: Int, switchBot: SwitchBotAPI?) async throws {
        switch d.source {
        case .tplink(let ip, let proto, _):
            try await TPLinkService.shared.setBrightness(host: ip, proto: proto, brightness: value, isLight: d.kind == .light)
        case .switchbot(let id, _, _):
            guard let sb = switchBot else { throw SwitchBotError.notConfigured }
            try await sb.command(id, "setBrightness", parameter: min(100, max(1, value)))
        case .fireTV, .switchbotBLE:
            break
        }
    }

    static func switchBotCommand(_ d: Device, _ command: String, parameter: Any = "default", switchBot: SwitchBotAPI?) async throws {
        guard case .switchbot(let id, _, _) = d.source else { return }
        guard let sb = switchBot else { throw SwitchBotError.notConfigured }
        try await sb.command(id, command, parameter: parameter)
    }
}
