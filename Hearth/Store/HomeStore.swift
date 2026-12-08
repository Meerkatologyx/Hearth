import SwiftUI
import Observation

enum AppTab: Hashable {
    case home, remote, settings
}

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var message: String?
    var symbol: String
    var isError: Bool
}

enum Persistence {
    static var dir: URL {
        let u = URL.applicationSupportDirectory.appending(path: "Hearth", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static var homeFile: URL { dir.appending(path: "home.json") }
    static var wallpaperFile: URL { dir.appending(path: "wallpaper.jpg") }

    static func load() -> HomeData {
        guard let data = try? Data(contentsOf: homeFile),
              let home = try? JSONDecoder().decode(HomeData.self, from: data) else { return HomeData() }
        return home
    }

    static func save(_ home: HomeData) {
        guard let data = try? JSONEncoder().encode(home) else { return }
        try? data.write(to: homeFile, options: .atomic)
    }
}

@MainActor
@Observable
final class HomeStore {
    static let shared = HomeStore()

    var data: HomeData
    var states: [UUID: DeviceState] = [:]
    var tvStatus: [String: ADBStatus] = [:]
    /// Recent Fire TV connection steps per IP, shown in the Remote tab.
    var tvLog: [String: [String]] = [:]
    /// What the selected Fire TV is playing (from the helper), its artwork, and the player sheet.
    var nowPlaying: NowPlaying?
    var nowPlayingArt: UIImage?
    var showPlayer = false
    /// Real app icons pulled from the TV, by package.
    var appIcons: [String: UIImage] = [:]
    @ObservationIgnored var nowPlayingArtKey: String?
    @ObservationIgnored var mediaHoldUntil: Date = .distantPast
    @ObservationIgnored var mediaPolling = false
    @ObservationIgnored var iconMisses: Set<String> = []
    var switchBotScenes: [SBScene] = []
    var toast: Toast?
    var wallpaperImage: UIImage?
    var selectedTab: AppTab = .home
    var isActive = true
    var lastRefresh: Date?
    /// Whether iOS lets Hearth reach devices on the Wi-Fi (the "Local Network" permission).
    var localNetwork: LocalNetworkPermission.Answer = .unknown

    var tpEmail: String
    var tpPassword: String
    var sbToken: String
    var sbSecret: String
    var goveeKey: String

    @ObservationIgnored private var started = false
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var tvQueues: [String: [String]] = [:]
    @ObservationIgnored private var draining: Set<String> = []
    @ObservationIgnored private var lastRelocate: Date = .distantPast

    private init() {
        data = Persistence.load()
        tpEmail = Keychain.get("tplink.email")
        tpPassword = Keychain.get("tplink.password")
        sbToken = Keychain.get("switchbot.token")
        sbSecret = Keychain.get("switchbot.secret")
        goveeKey = Keychain.get("govee.key")
        if let jpg = try? Data(contentsOf: Persistence.wallpaperFile) {
            wallpaperImage = UIImage(data: jpg)
        }
    }

    // MARK: - Derived

    var switchBot: SwitchBotAPI? {
        let t = sbToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = sbSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || s.isEmpty ? nil : SwitchBotAPI(token: t, secret: s)
    }

    var govee: GoveeAPI? {
        let k = goveeKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return k.isEmpty ? nil : GoveeAPI(key: k)
    }

    var accounts: Accounts { Accounts(switchBot: switchBot, govee: govee) }

    func device(_ id: UUID) -> Device? { data.devices.first { $0.id == id } }
    func room(_ id: UUID?) -> Room? { data.rooms.first { $0.id == id } }

    var favorites: [Device] { data.devices.filter(\.isFavorite) }

    func devices(in roomId: UUID?) -> [Device] {
        data.devices.filter { $0.roomId == roomId }
    }

    func devices(in category: DeviceCategory) -> [Device] {
        data.devices.filter { category.includes($0.kind) }
    }

    var tvs: [Device] {
        data.devices.filter { if case .fireTV = $0.source { return true } else { return false } }
    }

    var selectedTV: Device? {
        if let id = data.selectedTV, let tv = tvs.first(where: { $0.id == id }) { return tv }
        return tvs.first
    }

    func state(_ d: Device) -> DeviceState { states[d.id] ?? DeviceState() }

    func isOn(_ d: Device) -> Bool { states[d.id]?.isOn ?? false }

    func tvIP(_ d: Device) -> String? {
        if case .fireTV(let ip) = d.source { return ip }
        return nil
    }

    func tvConnection(_ d: Device) -> ADBStatus {
        guard let ip = tvIP(d) else { return .disconnected }
        return tvStatus[ip] ?? .disconnected
    }

    func tvSteps(_ d: Device) -> [String] {
        guard let ip = tvIP(d) else { return [] }
        return tvLog[ip] ?? []
    }

    func statusText(_ d: Device) -> String {
        let s = state(d)
        if s.pending { return "Updating…" }
        if !s.reachable { return "Not responding" }
        switch d.kind {
        case .sensor:
            var parts: [String] = []
            if let t = s.temperature {
                parts.append(Measurement(value: t, unit: UnitTemperature.celsius)
                    .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0)))))
            }
            if let h = s.humidity { parts.append("\(h)%") }
            return parts.isEmpty ? "—" : parts.joined(separator: " · ")
        case .curtain:
            guard let p = s.position else { return s.isOn == nil ? "—" : (s.isOn == true ? "Open" : "Closed") }
            if p <= 3 { return "Open" }
            if p >= 97 { return "Closed" }
            return "\(100 - p)% open"
        case .lock:
            guard let on = s.isOn else { return "—" }
            return on ? "Locked" : "Unlocked"
        case .light, .backlight:
            guard let on = s.isOn else { return "—" }
            if on, let b = s.brightness { return "\(b)%" }
            return on ? "On" : "Off"
        case .tv:
            if let ip = tvIP(d), let status = tvStatus[ip], status != .connected, s.isOn == nil {
                return status.label
            }
            guard let on = s.isOn else { return "—" }
            if on, let pkg = s.detail { return TVCatalog.name(for: pkg) }
            return on ? "On" : "Off"
        case .irRemote:
            guard let on = s.isOn else { return "Tap to control" }
            return on ? "On" : "Off"
        default:
            guard let on = s.isOn else { return d.kind == .bot ? "Tap to press" : "—" }
            return on ? "On" : "Off"
        }
    }

    // MARK: - Persistence

    func update(_ change: (inout HomeData) -> Void) {
        change(&data)
        Persistence.save(data)
        // Keep Siri's list of accessory and scene names current.
        HearthShortcuts.updateAppShortcutParameters()
    }

    // MARK: - Lifecycle

    func start() async {
        guard !started else { return }
        started = true
        HearthShortcuts.updateAppShortcutParameters()
        await TPLinkService.shared.setCredentials(tpEmail, tpPassword)
        // Ask iOS for Local Network access up front and wait for the answer, so the first
        // refresh doesn't fail while the permission prompt is still on screen.
        localNetwork = await LocalNetworkPermission.request(timeout: 15)
        Task { await pollNowPlaying() }
        await refreshAll(cloud: true)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(20))
            if isActive { await refreshAll(cloud: false) }
        }
    }

    func refreshAll(cloud: Bool) async {
        if cloud, started, localNetwork == .denied {
            // Back from iOS Settings? See if Local Network was turned on.
            localNetwork = await LocalNetworkPermission.request(timeout: 4)
        }
        await refresh(data.devices, cloud: cloud)
        if cloud, let sb = switchBot, let scenes = try? await sb.scenes() {
            switchBotScenes = scenes
        }
        lastRefresh = .now
    }

    func refresh(_ devices: [Device], cloud: Bool = true) async {
        var acc = cloud ? accounts : Accounts()
        acc.bluetooth = cloud
        let results = await DeviceIO.fetchAll(devices, accounts: acc)
        for (id, new) in results { merge(id, new) }
        await relocateMoved()
    }

    /// Like the TV launcher: TP-Link devices are remembered by MAC address, so if one stops
    /// answering at its old IP (the router handed out a new one), sweep the Wi-Fi for it.
    /// At most once every 90 s.
    private func relocateMoved() async {
        let missing = data.devices.filter { d in
            guard d.mac != nil, case .tplink = d.source else { return false }
            return states[d.id]?.reachable == false
        }
        guard !missing.isEmpty, Date.now.timeIntervalSince(lastRelocate) > 90 else { return }
        lastRelocate = .now
        let macs = Set(missing.compactMap(\.mac))
        let knownIPs = Set(data.devices.compactMap { d -> String? in
            if case .tplink(let ip, _, _) = d.source, states[d.id]?.reachable != false { return ip }
            return nil
        })
        let moved = await LANScan.findTPLink(macs: macs, skipping: knownIPs)
        guard !moved.isEmpty else { return }
        var changed: [Device] = []
        update { home in
            for i in home.devices.indices {
                guard let mac = home.devices[i].mac, let hit = moved[mac],
                      case .tplink(_, _, let child) = home.devices[i].source else { continue }
                home.devices[i].source = .tplink(ip: hit.0, proto: hit.1, childId: child)
                changed.append(home.devices[i])
            }
        }
        let results = await DeviceIO.fetchAll(changed, accounts: Accounts())
        for (id, new) in results { merge(id, new) }
    }

    private func merge(_ id: UUID, _ new: DeviceState) {
        var s = states[id] ?? DeviceState()
        if s.pending { return }
        if !new.reachable {
            s.reachable = false
        } else {
            s.reachable = true
            if let v = new.isOn { s.isOn = v }
            if let v = new.brightness { s.brightness = v }
            if let v = new.position { s.position = v }
            if let v = new.temperature { s.temperature = v }
            if let v = new.humidity { s.humidity = v }
            if let v = new.battery { s.battery = v }
            s.detail = new.detail ?? s.detail
        }
        if states[id] != s { states[id] = s }
    }

    // MARK: - Control

    func toggle(_ d: Device) {
        guard d.kind.isToggleable else { return }
        if d.kind == .bot, state(d).isOn == nil {
            press(d)
            return
        }
        setPower(d, !isOn(d))
    }

    func setPower(_ d: Device, _ on: Bool) {
        let old = state(d)
        var s = old
        s.isOn = on
        s.pending = true
        withAnimation(.snappy) { states[d.id] = s }
        Haptics.tap()
        let acc = accounts
        Task {
            do {
                try await DeviceIO.setPower(d, on: on, accounts: acc)
                states[d.id]?.pending = false
                states[d.id]?.reachable = true
            } catch {
                withAnimation(.snappy) { states[d.id] = old }
                showError("Couldn't control \(d.name)", error)
            }
        }
    }

    func setBrightness(_ d: Device, _ value: Int) {
        let old = state(d)
        var s = old
        s.brightness = value
        s.isOn = true
        states[d.id] = s
        let acc = accounts
        Task {
            do {
                try await DeviceIO.setBrightness(d, value, accounts: acc)
            } catch {
                states[d.id] = old
                showError("Couldn't dim \(d.name)", error)
            }
        }
    }

    func setColor(_ d: Device, rgb: Int) {
        Haptics.tap()
        var s = state(d)
        s.isOn = true
        states[d.id] = s
        let acc = accounts
        Task {
            do {
                try await DeviceIO.setColor(d, rgb: rgb, accounts: acc)
            } catch {
                showError("Couldn't change \(d.name)'s color", error)
            }
        }
    }

    func setPosition(_ d: Device, openPercent: Int) {
        let position = 100 - min(100, max(0, openPercent))
        states[d.id]?.position = position
        states[d.id]?.isOn = position < 50
        sendSwitchBot(d, "setPosition", parameter: "0,ff,\(position)")
    }

    func press(_ d: Device) {
        Haptics.tap()
        if case .switchbotBLE(let id) = d.source {
            states[d.id]?.pending = true
            Task {
                do {
                    try await SwitchBotBLE.shared.send(.press, to: id)
                    states[d.id]?.pending = false
                    Haptics.success()
                } catch {
                    states[d.id]?.pending = false
                    showError("Couldn't press \(d.name)", error)
                }
            }
            return
        }
        sendSwitchBot(d, "press")
    }

    func sendSwitchBot(_ d: Device, _ command: String, parameter: Any = "default") {
        let sb = switchBot
        Task {
            do {
                try await DeviceIO.switchBotCommand(d, command, parameter: parameter, switchBot: sb)
            } catch {
                showError("Couldn't control \(d.name)", error)
            }
        }
    }

    // MARK: - Scenes

    func allOff() {
        Haptics.success()
        // Same rule as the TV launcher: All Off never touches fans.
        for d in data.devices where [.light, .backlight, .plug, .wallSwitch, .tv].contains(d.kind) && isOn(d) {
            setPower(d, false)
        }
        showToast("All off", symbol: "moon.fill")
    }

    func run(_ scene: HomeScene) {
        Haptics.success()
        for action in scene.actions {
            guard let d = device(action.deviceId) else { continue }
            if d.kind == .bot && state(d).isOn == nil {
                press(d)
            } else {
                setPower(d, action.on)
            }
        }
        showToast(scene.name, symbol: scene.icon)
    }

    func run(_ scene: SBScene) {
        guard let sb = switchBot else { return }
        Haptics.success()
        Task {
            do {
                try await sb.runScene(scene.id)
                showToast(scene.name, symbol: "sparkles")
            } catch {
                showError("Scene failed", error)
            }
        }
    }

    func saveScene(_ scene: HomeScene) {
        update { home in
            if let i = home.scenes.firstIndex(where: { $0.id == scene.id }) {
                home.scenes[i] = scene
            } else {
                home.scenes.append(scene)
            }
        }
    }

    func deleteScene(_ id: UUID) {
        update { $0.scenes.removeAll { $0.id == id } }
    }

    // MARK: - Devices & rooms

    func contains(_ source: DeviceSource) -> Bool {
        data.devices.contains { $0.source == source }
    }

    /// A saved TP-Link device with the same MAC (and outlet) as `found`, even if its IP changed.
    private func sameHardware(_ found: Discovered) -> Int? {
        guard let mac = found.mac, case .tplink(_, _, let child)? = found.source else { return nil }
        return data.devices.firstIndex { d in
            guard d.mac == mac, case .tplink(_, _, let c) = d.source else { return false }
            return c == child
        }
    }

    @discardableResult
    func add(_ found: Discovered) -> Device? {
        guard let source = found.source, !contains(source) else { return nil }
        if let i = sameHardware(found) {
            // Already saved under an old IP: just point it at the new address.
            update { $0.devices[i].source = source }
            let d = data.devices[i]
            Task { await refresh([d]) }
            return d
        }
        var device = Device(name: found.name, kind: found.kind, source: source)
        device.mac = found.mac
        device.isFavorite = favorites.count < 8
        update { $0.devices.append(device) }
        if found.kind == .tv && data.selectedTV == nil {
            update { $0.selectedTV = device.id }
        }
        Task { await refresh([device]) }
        return device
    }

    func remove(_ d: Device) {
        update { home in
            home.devices.removeAll { $0.id == d.id }
            for i in home.scenes.indices {
                home.scenes[i].actions.removeAll { $0.deviceId == d.id }
            }
            if home.selectedTV == d.id { home.selectedTV = nil }
        }
        states[d.id] = nil
    }

    func rename(_ d: Device, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update { home in
            if let i = home.devices.firstIndex(where: { $0.id == d.id }) { home.devices[i].name = trimmed }
        }
    }

    func setRoom(_ d: Device, _ roomId: UUID?) {
        update { home in
            if let i = home.devices.firstIndex(where: { $0.id == d.id }) { home.devices[i].roomId = roomId }
        }
    }

    func setKind(_ d: Device, _ kind: DeviceKind) {
        update { home in
            if let i = home.devices.firstIndex(where: { $0.id == d.id }) { home.devices[i].kind = kind }
        }
    }

    func toggleFavorite(_ d: Device) {
        Haptics.tap()
        update { home in
            if let i = home.devices.firstIndex(where: { $0.id == d.id }) { home.devices[i].isFavorite.toggle() }
        }
    }

    func addRoom(name: String, icon: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update { $0.rooms.append(Room(name: trimmed, icon: icon)) }
    }

    func updateRoom(_ room: Room) {
        update { home in
            if let i = home.rooms.firstIndex(where: { $0.id == room.id }) { home.rooms[i] = room }
        }
    }

    func deleteRoom(_ room: Room) {
        update { home in
            home.rooms.removeAll { $0.id == room.id }
            for i in home.devices.indices where home.devices[i].roomId == room.id {
                home.devices[i].roomId = nil
            }
        }
    }

    // MARK: - Accounts

    func saveTPLink(email: String, password: String) {
        tpEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        tpPassword = password
        Keychain.set(tpEmail, for: "tplink.email")
        Keychain.set(tpPassword, for: "tplink.password")
        let e = tpEmail
        let p = tpPassword
        Task {
            await TPLinkService.shared.setCredentials(e, p)
            await refreshAll(cloud: false)
        }
        showToast("TP-Link login saved", symbol: "checkmark.circle.fill")
    }

    func saveSwitchBot(token: String, secret: String) {
        sbToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        sbSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        Keychain.set(sbToken, for: "switchbot.token")
        Keychain.set(sbSecret, for: "switchbot.secret")
        showToast("SwitchBot connected", symbol: "checkmark.circle.fill")
        Task { await refreshAll(cloud: true) }
    }

    func saveGovee(key: String) {
        goveeKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        Keychain.set(goveeKey, for: "govee.key")
        showToast("Govee connected", symbol: "checkmark.circle.fill")
        Task { await refreshAll(cloud: true) }
    }

    func goveeDiscoveries() async throws -> [Discovered] {
        guard let gv = govee else { throw GoveeError.notConfigured }
        return try await gv.devices().map { d in
            Discovered(
                id: "govee|\(d.device)",
                name: d.name,
                subtitle: "Govee \(d.sku)",
                kind: GoveeAPI.kind(sku: d.sku, name: d.name),
                source: .govee(sku: d.sku, device: d.device)
            )
        }
    }

    func switchBotDiscoveries() async throws -> [Discovered] {
        guard let sb = switchBot else { throw SwitchBotError.notConfigured }
        let list = try await sb.devices()
        return list.compactMap { d in
            guard let kind = SwitchBotAPI.kind(for: d.type, infrared: d.infrared) else { return nil }
            return Discovered(
                id: "sb|\(d.id)",
                name: d.name,
                subtitle: d.infrared ? "\(d.type) · via Hub" : d.type,
                kind: kind,
                source: .switchbot(id: d.id, type: d.type, infrared: d.infrared)
            )
        }
    }

    // MARK: - Wallpaper

    func setWallpaper(_ choice: WallpaperChoice) {
        update { $0.wallpaper = choice }
    }

    func setWallpaperPhoto(_ data: Data) {
        guard let image = UIImage(data: data) else { return }
        let maxSide: CGFloat = 1800
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let resized = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        if let jpg = resized.jpegData(compressionQuality: 0.85) {
            try? jpg.write(to: Persistence.wallpaperFile, options: .atomic)
        }
        wallpaperImage = resized
        update { $0.wallpaper = .photo }
    }

    // MARK: - Fire TV

    func selectTV(_ d: Device) {
        update { $0.selectedTV = d.id }
    }

    func connectTV(_ d: Device) {
        guard let ip = tvIP(d) else { return }
        Task {
            let client = await FireTVHub.shared.client(ip)
            do {
                try await client.connect()
                await refresh([d])
                await FireTVHelper.shared.warm(ip)
            } catch {
                // Status pill already shows the reason.
            }
        }
    }

    /// Queues a shell command for the TV so key presses always arrive in order.
    /// Consecutive key presses are merged into one `input keyevent a b c` call.
    func enqueue(_ tv: Device, _ command: String) {
        guard let ip = tvIP(tv) else { return }
        var queue = tvQueues[ip] ?? []
        if command.hasPrefix("input keyevent "), let last = queue.last, last.hasPrefix("input keyevent "),
           last.split(separator: " ").count < 10 {
            queue[queue.count - 1] = last + " " + command.dropFirst("input keyevent ".count)
        } else {
            queue.append(command)
        }
        tvQueues[ip] = queue
        guard !draining.contains(ip) else { return }
        draining.insert(ip)
        Task {
            let client = await FireTVHub.shared.client(ip)
            while let next = tvQueues[ip]?.first {
                tvQueues[ip]?.removeFirst()
                // Key presses go through the always-running helper (~40 ms) when it's up.
                if next.hasPrefix("input keyevent ") {
                    let codes = next.dropFirst("input keyevent ".count).split(separator: " ").compactMap { Int($0) }
                    if await FireTVHelper.shared.keys(ip, codes) { continue }
                }
                do {
                    _ = try await client.shell(next, timeout: 8)
                } catch {
                    tvQueues[ip] = []
                    showError("Remote", error)
                }
            }
            draining.remove(ip)
        }
    }

    func sendKey(_ tv: Device, _ key: FireKey) {
        Haptics.tap()
        enqueue(tv, "input keyevent \(key.rawValue)")
    }

    func sendKeys(_ tv: Device, _ key: FireKey, count: Int) {
        guard count > 0 else { return }
        enqueue(tv, "input keyevent " + Array(repeating: String(key.rawValue), count: count).joined(separator: " "))
    }

    func typeText(_ tv: Device, _ text: String) {
        guard !text.isEmpty else { return }
        let escaped = text
            .replacingOccurrences(of: "'", with: "'\\''")
            .replacingOccurrences(of: " ", with: "%s")
        enqueue(tv, "input text '\(escaped)'")
    }

    func tvShell(_ tv: Device, _ command: String, timeout: TimeInterval = 15) async throws -> String {
        guard let ip = tvIP(tv) else { throw NetError.unreachable }
        return try await FireTVHub.shared.client(ip).shell(command, timeout: timeout)
    }

    func launch(_ tv: Device, _ package: String) {
        Haptics.tap()
        let cmd = """
        act=$(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LEANBACK_LAUNCHER \(package) | tail -n 1); \
        case "$act" in */*) am start -n "$act" ;; *) monkey -p \(package) -c android.intent.category.LAUNCHER 1 ;; esac
        """
        enqueue(tv, cmd)
        showToast("Opening \(TVCatalog.name(for: package))", symbol: "arrow.up.forward.app.fill")
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            await refresh([tv])
        }
    }

    func forceStop(_ tv: Device, _ package: String) {
        enqueue(tv, "am force-stop \(package)")
        showToast("Closed \(TVCatalog.name(for: package))", symbol: "xmark.circle.fill")
    }

    func openAppInfo(_ tv: Device, _ package: String) {
        enqueue(tv, "am start -a android.settings.APPLICATION_DETAILS_SETTINGS -d package:\(package)")
    }

    func clearCache(_ tv: Device, _ package: String) {
        enqueue(tv, "pm trim-caches 999G; am force-stop \(package)")
        showToast("Freed cache space", symbol: "sparkles")
    }

    func uninstall(_ tv: Device, _ package: String) async -> Bool {
        do {
            let out = try await tvShell(tv, "pm uninstall \(package)", timeout: 30)
            let ok = out.contains("Success")
            if ok { showToast("Uninstalled \(TVCatalog.name(for: package))", symbol: "trash.fill") } else {
                showToast("Couldn't uninstall", message: out.trimmingCharacters(in: .whitespacesAndNewlines), symbol: "exclamationmark.triangle.fill", isError: true)
            }
            return ok
        } catch {
            showError("Couldn't uninstall", error)
            return false
        }
    }

    func loadApps(_ tv: Device) async throws -> [TVApp] {
        let out = try await tvShell(tv, "pm list packages -3; echo ===; pm list packages", timeout: 20)
        let halves = out.components(separatedBy: "===")
        func packages(_ s: String) -> [String] {
            s.split(whereSeparator: \.isNewline).compactMap { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                return t.hasPrefix("package:") ? String(t.dropFirst("package:".count)) : nil
            }
        }
        var set = Set(packages(halves.first ?? ""))
        if halves.count > 1 {
            for p in packages(halves[1]) where TVCatalog.isKnown(p) { set.insert(p) }
        }
        return set.map { TVCatalog.app(for: $0) }
            .sorted { a, b in
                let ka = TVCatalog.isKnown(a.package), kb = TVCatalog.isKnown(b.package)
                if ka != kb { return ka }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
    }

    func screenshot(_ tv: Device) async throws -> UIImage {
        guard let ip = tvIP(tv) else { throw NetError.unreachable }
        let png = try await FireTVHub.shared.client(ip).exec("screencap -p", timeout: 30)
        guard let image = UIImage(data: png) else { throw NetError.badResponse("The TV sent an unreadable screenshot.") }
        return image
    }

    func reboot(_ tv: Device) {
        guard let ip = tvIP(tv) else { return }
        showToast("Rebooting \(tv.name)", symbol: "arrow.clockwise")
        Task { await FireTVHub.shared.client(ip).reboot() }
    }

    // MARK: - Toasts

    func showToast(_ title: String, message: String? = nil, symbol: String, isError: Bool = false) {
        toastTask?.cancel()
        withAnimation(.spring(duration: 0.4)) {
            toast = Toast(title: title, message: message, symbol: symbol, isError: isError)
        }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(isError ? 4 : 2.2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { toast = nil }
        }
    }

    func showError(_ title: String, _ error: Error) {
        Haptics.error()
        showToast(title, message: error.localizedDescription, symbol: "exclamationmark.triangle.fill", isError: true)
    }
}
