import SwiftUI

struct HomeView: View {
    @Environment(HomeStore.self) private var store
    @State private var detail: Device?
    @State private var category: DeviceCategory?
    @State private var showAdd = false
    @State private var editingScene: HomeScene?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    HomeHeader()
                    StatusChips { category = $0 }
                    ScenesRow(onNew: { editingScene = newScene() }, onEdit: { editingScene = $0 })

                    if store.localNetwork == .denied {
                        LocalNetworkBanner()
                    }

                    if store.data.devices.isEmpty {
                        EmptyHomeCard { showAdd = true }
                    }

                    if !store.favorites.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionHeader(title: "Favorites")
                            DeviceGrid(devices: store.favorites) { detail = $0 }
                        }
                    }

                    ForEach(store.data.rooms) { room in
                        let devices = store.devices(in: room.id)
                        if !devices.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                SectionHeader(title: room.name, subtitle: roomSummary(devices))
                                DeviceGrid(devices: devices) { detail = $0 }
                            }
                        }
                    }

                    let unassigned = store.devices(in: nil)
                    if !unassigned.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionHeader(title: "Other", subtitle: "Long-press a tile to pick its room")
                            DeviceGrid(devices: unassigned) { detail = $0 }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 4)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .background { WallpaperView() }
            .navigationTitle(store.data.homeName)
            .refreshable { await store.refreshAll(cloud: true) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Add Accessories", systemImage: "plus.circle") { showAdd = true }
                        Button("New Scene", systemImage: "sparkles") { editingScene = newScene() }
                        Divider()
                        Button("All Off", systemImage: "moon.fill") { store.allOff() }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(item: $detail) { device in
                DeviceDetailSheet(deviceId: device.id)
            }
            .sheet(item: $category) { cat in
                CategorySheet(category: cat)
            }
            .sheet(isPresented: $showAdd) {
                AddDevicesSheet()
            }
            .sheet(item: $editingScene) { scene in
                SceneEditorSheet(scene: scene)
            }
        }
    }

    private func newScene() -> HomeScene {
        HomeScene(name: "", icon: "sparkles", colorHex: HomeScene.colorChoices.randomElement() ?? "#7C6CFF", actions: [])
    }

    private func roomSummary(_ devices: [Device]) -> String {
        let on = devices.filter { store.isOn($0) && $0.kind != .sensor && $0.kind != .lock }.count
        let count = devices.count
        let accessories = count == 1 ? "1 accessory" : "\(count) accessories"
        return on == 0 ? accessories : "\(accessories) · \(on) on"
    }
}

private struct HomeHeader: View {
    @Environment(HomeStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()).uppercased())
                .font(.caption.weight(.semibold))
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.65))
            Text(summary)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 4)
    }

    private var summary: String {
        let devices = store.data.devices
        if devices.isEmpty { return "Welcome home." }
        let lightsOn = devices.filter { ($0.kind == .light || $0.kind == .backlight) && store.isOn($0) }.count
        let powerOn = devices.filter { [.plug, .wallSwitch, .fan].contains($0.kind) && store.isOn($0) }.count
        var parts: [String] = []
        if lightsOn > 0 { parts.append(lightsOn == 1 ? "1 light on" : "\(lightsOn) lights on") }
        if powerOn > 0 { parts.append(powerOn == 1 ? "1 plug on" : "\(powerOn) plugs on") }
        if let tv = store.selectedTV, store.isOn(tv) { parts.append("TV on") }
        if parts.isEmpty { return "\(greeting). Everything's off." }
        return "\(greeting). " + parts.joined(separator: ", ") + "."
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: .now)
        switch hour {
        case 5..<12: return "Good morning"
        case 12..<17: return "Good afternoon"
        case 17..<22: return "Good evening"
        default: return "Good night"
        }
    }
}

/// Glass capsules summarising each category, like a status bar for the house.
private struct StatusChips: View {
    @Environment(HomeStore.self) private var store
    var onSelect: (DeviceCategory) -> Void

    var body: some View {
        let categories = DeviceCategory.allCases.filter { !store.devices(in: $0).isEmpty }
        if !categories.isEmpty {
            ScrollView(.horizontal) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 10) {
                        ForEach(categories) { cat in
                            Button { onSelect(cat) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: cat.symbol)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(cat.tint)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(cat.title)
                                            .font(.caption.weight(.semibold))
                                        Text(subtitle(cat))
                                            .font(.caption2)
                                            .foregroundStyle(.white.opacity(0.7))
                                    }
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                            }
                            .buttonStyle(.plain)
                            .glassCapsule(interactive: true)
                        }
                    }
                }
                .padding(.horizontal, 18)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -18)
        }
    }

    private func subtitle(_ cat: DeviceCategory) -> String {
        let devices = store.devices(in: cat)
        switch cat {
        case .climate:
            let temps = devices.compactMap { store.state($0).temperature }
            guard !temps.isEmpty else { return "\(devices.count) sensors" }
            let avg = temps.reduce(0, +) / Double(temps.count)
            return Measurement(value: avg, unit: UnitTemperature.celsius)
                .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
        case .security:
            let unlocked = devices.filter { store.state($0).isOn == false }.count
            return unlocked == 0 ? "Locked" : "\(unlocked) unlocked"
        case .shades:
            let open = devices.filter { store.isOn($0) }.count
            return open == 0 ? "All closed" : "\(open) open"
        default:
            let on = devices.filter { store.isOn($0) }.count
            return on == 0 ? "All off" : "\(on) on"
        }
    }
}

private struct EmptyHomeCard: View {
    var onAdd: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "house.lodge.fill")
                .font(.system(size: 44))
                .foregroundStyle(.white.opacity(0.9))
                .symbolEffect(.pulse)
            Text("Let's find your stuff")
                .font(.title3.weight(.bold))
            VStack(alignment: .leading, spacing: 10) {
                SetupStep(n: 1, text: "Tap Add Accessories, then Scan. Your Kasa plugs and Fire TV show up. Tap + on each.")
                SetupStep(n: 2, text: "Big Light / Fan switches need your Kasa app login. Type it in right there and tap Sign In & Scan Again.")
                SetupStep(n: 3, text: "Tap Search under Bluetooth for the Sound Machine Bot and the TV backlight (close the Govee app first).")
                SetupStep(n: 4, text: "Open the Remote tab and choose Allow on the TV.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                onAdd()
            } label: {
                Label("Add Accessories", systemImage: "plus")
                    .font(.headline)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.glassProminent)
            .padding(.top, 4)
        }
        .foregroundStyle(.white)
        .padding(26)
        .frame(maxWidth: .infinity)
        .glassCard(30)
    }
}

struct CategorySheet: View {
    @Environment(HomeStore.self) private var store
    let category: DeviceCategory
    @State private var detail: Device?

    var body: some View {
        NavigationStack {
            ScrollView {
                DeviceGrid(devices: store.devices(in: category)) { detail = $0 }
                    .padding(18)
            }
            .navigationTitle(category.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if category != .climate && category != .security {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("All Off") {
                            for d in store.devices(in: category) where store.isOn(d) {
                                store.setPower(d, false)
                            }
                        }
                    }
                }
            }
            .sheet(item: $detail) { DeviceDetailSheet(deviceId: $0.id) }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct SetupStep: View {
    let n: Int
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)")
                .font(.caption.weight(.bold))
                .frame(width: 24, height: 24)
                .glassCircle(tint: Color.accentColor.opacity(0.6))
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Shown when iOS blocks Hearth from the Wi-Fi: nothing local can work until this is on.
private struct LocalNetworkBanner: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Hearth can't see your Wi-Fi devices", systemImage: "wifi.exclamationmark")
                .font(.headline)
            Text("iOS is blocking Local Network access. Turn it on and your plugs, switches and TV will show up.")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.8))
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .buttonStyle(.glassProminent)
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(26, tint: Color.red.opacity(0.25))
    }
}
