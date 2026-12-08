import Foundation

/// Shared helpers for sweeping the home network (/24), used by Add Accessories and by
/// the background "find a device that moved to a new IP" check.
enum LANScan {
    /// True if host:port accepts a connection. Tries twice (1 s, then 1.5 s) because Kasa
    /// switches on power-saving 2.4 GHz Wi-Fi can be slow to answer: same timing as the TV launcher.
    static func open(_ host: String, _ port: UInt16) async -> Bool {
        if await TCPConnection.probe(host: host, port: port, timeout: 1.0) { return true }
        return await TCPConnection.probe(host: host, port: port, timeout: 1.5)
    }

    /// Every other address on this iPhone's Wi-Fi subnet, e.g. 192.168.0.1 … .254.
    static func hosts() -> [String] {
        guard let ip = LocalNetwork.wifiIPv4() else { return [] }
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return [] }
        let prefix = parts.dropLast().joined(separator: ".")
        return (1...254).map { "\(prefix).\($0)" }.filter { $0 != ip }
    }

    /// Looks for TP-Link devices whose MAC is in `macs`. Returns MAC → (new IP, protocol).
    static func findTPLink(macs: Set<String>, skipping known: Set<String>) async -> [String: (String, TPProtocol)] {
        let candidates = Self.hosts().filter { !known.contains($0) }
        var result: [String: (String, TPProtocol)] = [:]
        await withTaskGroup(of: (String, String, TPProtocol)?.self) { group in
            var iterator = candidates.makeIterator()
            for _ in 0..<32 {
                if let h = iterator.next() { group.addTask { await identify(h) } }
            }
            while let r = await group.next() {
                if let r, macs.contains(r.0) { result[r.0] = (r.1, r.2) }
                if result.count == macs.count { group.cancelAll(); break }
                if let h = iterator.next() { group.addTask { await identify(h) } }
            }
        }
        return result
    }

    private static func identify(_ host: String) async -> (String, String, TPProtocol)? {
        if Task.isCancelled { return nil }
        if await open(host, 9999), let info = try? await TPLinkService.shared.info(host: host, proto: .legacy), let mac = info.mac {
            return (mac, host, .legacy)
        }
        if await open(host, 80), case .ok(let proto) = await TPLinkService.shared.probeKlap(host),
           let info = try? await TPLinkService.shared.info(host: host, proto: proto), let mac = info.mac {
            return (mac, host, proto)
        }
        return nil
    }
}
