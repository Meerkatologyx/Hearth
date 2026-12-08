import SwiftUI
import Observation

@MainActor
@Observable
final class NetworkScanner {
    var found: [Discovered] = []
    var loginNeeded = 0
    var loginNotes: [String] = []
    var scanning = false
    var progress: Double = 0
    var message: String?

    func scan() async {
        guard !scanning else { return }
        guard let ip = LocalNetwork.wifiIPv4() else {
            message = "Connect your iPhone to the same Wi-Fi as your devices."
            return
        }
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return }
        let prefix = parts.dropLast().joined(separator: ".")
        let hosts = (1...254).map { "\(prefix).\($0)" }.filter { $0 != ip }

        scanning = true
        message = nil
        progress = 0
        found = []
        loginNeeded = 0
        loginNotes = []
        if await LocalNetworkPermission.request(timeout: 15) == .denied {
            scanning = false
            message = "iOS is blocking Hearth from your Wi-Fi. Open Settings → Hearth and turn on Local Network, then scan again."
            return
        }
        var done = 0
        let total = Double(hosts.count)

        await withTaskGroup(of: [Discovered].self) { group in
            var iterator = hosts.makeIterator()
            for _ in 0..<32 {
                if let host = iterator.next() {
                    group.addTask { await Self.probe(host) }
                }
            }
            while let result = await group.next() {
                done += 1
                progress = Double(done) / total
                let usable = result.filter { $0.source != nil }
                loginNeeded += result.count - usable.count
                for item in result where item.source == nil {
                    if let note = item.note, !loginNotes.contains(note) { loginNotes.append(note) }
                }
                if !usable.isEmpty {
                    withAnimation(.snappy) { found.append(contentsOf: usable) }
                }
                if let host = iterator.next() {
                    group.addTask { await Self.probe(host) }
                }
            }
        }
        scanning = false
        if found.isEmpty {
            message = "Nothing found. If iOS asked about Local Network access, allow it in Settings → Privacy → Local Network, then scan again."
        }
    }

    nonisolated static func probe(_ host: String) async -> [Discovered] {
        // Generous waits, retried once: switches on power-saving 2.4 GHz Wi-Fi can take ~2.5 s to answer.
        async let kasa = LANScan.open(host, 9999)
        async let http = LANScan.open(host, 80)
        async let adb = LANScan.open(host, 5555)
        let (hasKasa, hasHTTP, hasADB) = await (kasa, http, adb)

        var out: [Discovered] = []
        if hasKasa, let info = try? await TPLinkService.shared.info(host: host, proto: .legacy) {
            out += discoveries(info, host: host, proto: .legacy)
        } else if hasHTTP {
            switch await TPLinkService.shared.probeKlap(host) {
            case .ok(let proto):
                if let info = try? await TPLinkService.shared.info(host: host, proto: proto) {
                    out += discoveries(info, host: host, proto: proto)
                }
            case .needsLogin(let why):
                out.append(Discovered(
                    id: "tp|\(host)|login",
                    name: "Kasa switch",
                    subtitle: host,
                    kind: .wallSwitch,
                    source: nil,
                    note: why ?? "Sign in below with your Kasa app email and password to use this one."
                ))
            case .notKlap:
                break
            }
        }
        if hasADB {
            out.append(Discovered(
                id: "adb|\(host)",
                name: "Fire TV",
                subtitle: "\(host) · ADB",
                kind: .tv,
                source: .fireTV(ip: host)
            ))
        }
        return out
    }

    nonisolated private static func discoveries(_ info: TPInfo, host: String, proto: TPProtocol) -> [Discovered] {
        let brand = proto == .klapSmart ? "Tapo" : "Kasa"
        if !info.children.isEmpty {
            return info.children.map { child in
                Discovered(
                    id: "tp|\(host)|\(child.id)",
                    name: child.name,
                    subtitle: "\(brand) \(info.model) outlet · \(host)",
                    kind: child.name.localizedCaseInsensitiveContains("fan") ? .fan : .plug,
                    source: .tplink(ip: host, proto: proto, childId: child.id),
                    mac: info.mac
                )
            }
        }
        return [Discovered(
            id: "tp|\(host)",
            name: info.name,
            subtitle: "\(brand) \(info.model) · \(host)",
            // Like the TV launcher: anything named "fan" is treated as a fan.
            kind: info.name.localizedCaseInsensitiveContains("fan") ? .fan : info.kind,
            source: .tplink(ip: host, proto: proto, childId: nil),
            mac: info.mac
        )]
    }
}

struct AddDevicesSheet: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var scanner = NetworkScanner()
    @State private var switchBotFound: [Discovered] = []
    @State private var switchBotError: String?
    @State private var loadingSwitchBot = false
    @State private var showManual = false
    @State private var bleFound: [Discovered] = []
    @State private var bleScanning = false
    @State private var bleError: String?
    @State private var goveeFound: [Discovered] = []
    @State private var goveeError: String?
    @State private var loadingGovee = false
    @State private var tpEmail = ""
    @State private var tpPassword = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .stroke(Color.white.opacity(0.15), lineWidth: 4)
                            Circle()
                                .trim(from: 0, to: scanner.progress)
                                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Image(systemName: "wifi")
                                .font(.headline)
                                .symbolEffect(.variableColor.iterative, isActive: scanner.scanning)
                        }
                        .frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(scanner.scanning ? "Scanning your Wi-Fi…" : "Wi-Fi devices")
                                .font(.headline)
                            Text(scanner.scanning ? "\(Int(scanner.progress * 100))% · \(scanner.found.count) found" : "Kasa, Tapo and Fire TV")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !scanner.scanning {
                            Button("Scan") { Task { await scanner.scan() } }
                                .buttonStyle(.glassProminent)
                        }
                    }
                    .padding(.vertical, 4)

                    if let msg = scanner.message {
                        Text(msg)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(scanner.found) { item in
                        FoundRow(item: item)
                    }
                } footer: {
                    Text("Finds Kasa plugs and switches, Tapo, and your Fire TV. Takes about 20 seconds. Fire TV needs ADB Debugging on (Settings → My Fire TV → Developer Options).")
                }

                if scanner.loginNeeded > 0 || store.tpEmail.isEmpty {
                    tpLoginSection
                }

                Section {
                    if store.switchBot == nil {
                        Label("Add your SwitchBot token in Settings to import devices.", systemImage: "key.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if loadingSwitchBot {
                        HStack {
                            ProgressView()
                            Text("Asking SwitchBot…").foregroundStyle(.secondary)
                        }
                    } else if let switchBotError {
                        Text(switchBotError)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    } else if switchBotFound.isEmpty {
                        Text("No SwitchBot devices on this account.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(switchBotFound) { item in
                        FoundRow(item: item)
                    }
                } header: {
                    HStack {
                        Text("SwitchBot")
                        Spacer()
                        if store.switchBot != nil {
                            Button("Refresh") { Task { await loadSwitchBot() } }
                                .font(.caption.weight(.semibold))
                        }
                    }
                }

                Section {
                    if store.govee == nil {
                        Label("Add your Govee API key in Settings to import lights, or add one by IP below.", systemImage: "key.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if loadingGovee {
                        HStack {
                            ProgressView()
                            Text("Asking Govee…").foregroundStyle(.secondary)
                        }
                    } else if let goveeError {
                        Text(goveeError)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    } else if goveeFound.isEmpty {
                        Text("No Govee devices on this account.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(goveeFound) { item in
                        FoundRow(item: item)
                    }
                } header: {
                    HStack {
                        Text("Govee")
                        Spacer()
                        if store.govee != nil {
                            Button("Refresh") { Task { await loadGovee() } }
                                .font(.caption.weight(.semibold))
                        }
                    }
                }

                Section {
                    HStack {
                        Label(bleScanning ? "Searching…" : "SwitchBot Bot & Govee backlight", systemImage: "dot.radiowaves.left.and.right")
                            .symbolEffect(.variableColor.iterative, isActive: bleScanning)
                        Spacer()
                        if bleScanning {
                            ProgressView()
                        } else {
                            Button("Search") { Task { await scanBluetooth() } }
                                .buttonStyle(.glass)
                        }
                    }
                    if let bleError {
                        Text(bleError)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    ForEach(bleFound) { item in
                        FoundRow(item: item)
                    }
                } header: {
                    Text("Bluetooth")
                } footer: {
                    Text("No hub needed. Your iPhone talks to them directly, so it has to be within Bluetooth range. Close the Govee Home app first: the backlight only takes one connection at a time.")
                }

                Section {
                    Button {
                        showManual = true
                    } label: {
                        Label("Add by IP Address", systemImage: "keyboard")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background { WallpaperView(dim: 0.45) }
            .navigationTitle("Add Accessories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    let addable = (scanner.found + switchBotFound + bleFound + goveeFound).filter { item in
                        guard let source = item.source else { return false }
                        return !store.contains(source)
                    }
                    if !addable.isEmpty {
                        Button("Add All (\(addable.count))") {
                            for item in addable { store.add(item) }
                            Haptics.success()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showManual) { ManualAddSheet() }
            .task {
                async let wifi: Void = scanner.scan()
                async let cloud: Void = loadSwitchBot()
                async let govee: Void = loadGovee()
                _ = await (wifi, cloud, govee)
            }
        }
    }

    private func scanBluetooth() async {
        bleScanning = true
        bleError = nil
        defer { bleScanning = false }
        do {
            async let botScan = SwitchBotBLE.shared.scanForBots(seconds: 6)
            async let lightScan = GoveeBLE.shared.scan(seconds: 6)
            let bots = try await botScan
            let lights = (try? await lightScan) ?? []
            var items: [Discovered] = []
            for (index, bot) in bots.enumerated() {
                var detail = "Bluetooth · signal \(bot.rssi) dBm"
                if let b = bot.battery { detail += " · battery \(b)%" }
                items.append(Discovered(
                    id: "ble|\(bot.id.uuidString)",
                    name: bots.count > 1 ? "SwitchBot Bot \(index + 1)" : "SwitchBot Bot",
                    subtitle: detail,
                    kind: .bot,
                    source: .switchbotBLE(id: bot.id)
                ))
            }
            for light in lights {
                let model = light.model ?? ""
                let isTV = GoveeAPI.kind(sku: model, name: light.name) == .backlight
                items.append(Discovered(
                    id: "goveeble|\(light.id.uuidString)",
                    name: isTV ? "TV Backlight" : "Govee \(model.isEmpty ? "Light" : model)",
                    subtitle: "\(light.name) · signal \(light.rssi) dBm",
                    kind: isTV ? .backlight : .light,
                    source: .goveeBLE(id: light.id)
                ))
            }
            withAnimation(.snappy) { bleFound = items }
            if bleFound.isEmpty { bleError = "Nothing found. Move closer, close the Govee Home app (the light only takes one connection), and search again." }
        } catch {
            bleError = error.localizedDescription
        }
    }

    /// Kasa HS200 switches (newer firmware) only answer to your TP-Link account login.
    private var tpLoginSection: some View {
        Section {
            if scanner.loginNeeded > 0 {
                Label("\(scanner.loginNeeded) TP-Link \(scanner.loginNeeded == 1 ? "device needs" : "devices need") your login", systemImage: "lock.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                ForEach(scanner.loginNotes, id: \.self) { note in
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            TextField("TP-Link / Kasa email", text: $tpEmail)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Password", text: $tpPassword)
                .textContentType(.password)
            Button {
                store.saveTPLink(email: tpEmail, password: tpPassword)
                Task {
                    await TPLinkService.shared.setCredentials(store.tpEmail, store.tpPassword)
                    await TPLinkService.shared.retryLogins()
                    await scanner.scan()
                }
            } label: {
                Label("Sign In & Scan Again", systemImage: "arrow.clockwise")
            }
            .disabled(tpEmail.isEmpty || tpPassword.isEmpty || scanner.scanning)
        } header: {
            Text("Kasa switches")
        } footer: {
            Text("Your Big Light / Fan switches (HS200) need the same email and password you use in the Kasa app. It stays in this iPhone's Keychain and is only used to talk to the switches on your Wi-Fi. Plugs like the HS103 don't need it.")
        }
        .onAppear {
            if tpEmail.isEmpty { tpEmail = store.tpEmail }
            if tpPassword.isEmpty { tpPassword = store.tpPassword }
        }
    }

    private func loadGovee() async {
        guard store.govee != nil else { return }
        loadingGovee = true
        goveeError = nil
        do {
            goveeFound = try await store.goveeDiscoveries()
        } catch {
            goveeError = error.localizedDescription
        }
        loadingGovee = false
    }

    private func loadSwitchBot() async {
        guard store.switchBot != nil else { return }
        loadingSwitchBot = true
        switchBotError = nil
        do {
            switchBotFound = try await store.switchBotDiscoveries()
        } catch {
            switchBotError = error.localizedDescription
        }
        loadingSwitchBot = false
    }
}

private struct FoundRow: View {
    @Environment(HomeStore.self) private var store
    let item: Discovered

    var body: some View {
        let added = item.source.map { store.contains($0) } ?? false
        HStack(spacing: 12) {
            IconBadge(symbol: item.kind.symbol(on: true), tint: item.kind.tint, active: item.source != nil, size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.subheadline.weight(.semibold))
                Text(item.note ?? item.subtitle)
                    .font(.caption)
                    .foregroundStyle(item.note == nil ? Color.secondary : Color.orange)
                    .lineLimit(2)
            }
            Spacer()
            if item.source != nil {
                if added {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.green)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    Button("Add") {
                        withAnimation(.snappy) { _ = store.add(item) }
                        Haptics.tap()
                    }
                    .buttonStyle(.glass)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct ManualAddSheet: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    enum Kind: String, CaseIterable, Identifiable {
        case fireTV = "Fire TV"
        case kasa = "Kasa (older)"
        case tplink = "Tapo / newer Kasa"
        case goveeLAN = "Govee (LAN Control)"
        var id: String { rawValue }
    }

    @State private var kind: Kind = .fireTV
    @State private var ip = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Picker("Type", selection: $kind) {
                    ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
                }
                TextField("IP address, e.g. 192.168.1.40", text: $ip)
                    .keyboardType(.decimalPad)
                if let error {
                    Text(error).foregroundStyle(.orange).font(.footnote)
                }
            }
            .navigationTitle("Add by IP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("Add") { Task { await add() } }
                            .disabled(ip.split(separator: ".").count != 4)
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func add() async {
        let host = ip.trimmingCharacters(in: .whitespaces)
        working = true
        error = nil
        defer { working = false }
        switch kind {
        case .fireTV:
            store.add(Discovered(id: "adb|\(host)", name: "Fire TV", subtitle: host, kind: .tv, source: .fireTV(ip: host)))
            dismiss()
        case .goveeLAN:
            store.add(Discovered(id: "goveelan|\(host)", name: "TV Backlight", subtitle: host, kind: .backlight, source: .goveeLAN(ip: host)))
            dismiss()
        case .kasa, .tplink:
            do {
                var proto: TPProtocol = .legacy
                if kind == .tplink {
                    switch await TPLinkService.shared.probeKlap(host) {
                    case .ok(let p): proto = p
                    case .needsLogin(let why): throw why.map { NetError.badResponse($0) as Error } ?? KlapError.badCredentials
                    case .notKlap: throw KlapError.notKlap
                    }
                }
                let info = try await TPLinkService.shared.info(host: host, proto: proto)
                if info.children.isEmpty {
                    store.add(Discovered(id: "tp|\(host)", name: info.name, subtitle: host, kind: info.kind, source: .tplink(ip: host, proto: proto, childId: nil)))
                } else {
                    for child in info.children {
                        store.add(Discovered(id: "tp|\(host)|\(child.id)", name: child.name, subtitle: host, kind: .plug, source: .tplink(ip: host, proto: proto, childId: child.id)))
                    }
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
