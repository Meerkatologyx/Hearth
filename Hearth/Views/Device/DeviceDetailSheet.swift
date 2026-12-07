import SwiftUI

struct DeviceDetailSheet: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let deviceId: UUID

    var body: some View {
        NavigationStack {
            if let device = store.device(deviceId) {
                DeviceDetailContent(device: device, dismiss: { dismiss() })
            } else {
                ContentUnavailableView("Accessory removed", systemImage: "questionmark.circle")
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

private struct DeviceDetailContent: View {
    @Environment(HomeStore.self) private var store
    let device: Device
    var dismiss: () -> Void

    @State private var level: Double = 50
    @State private var shadeOpen: Double = 100
    @State private var name = ""
    @State private var confirmRemove = false

    var body: some View {
        let state = store.state(device)
        let on = state.isOn == true

        ScrollView {
            VStack(spacing: 28) {
                header(state: state, on: on)
                controls(state: state, on: on)
                settingsCard
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
        .scrollIndicators(.hidden)
        .background {
            ZStack {
                WallpaperView(dim: 0.35)
                if on && device.kind != .sensor {
                    RadialGradient(colors: [device.kind.tint.opacity(0.45), .clear], center: .top, startRadius: 10, endRadius: 520)
                        .ignoresSafeArea()
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.4), value: on)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    store.toggleFavorite(device)
                } label: {
                    Image(systemName: device.isFavorite ? "star.fill" : "star")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done", systemImage: "checkmark") { dismiss() }
                    .buttonStyle(.glassProminent)
            }
        }
        .onAppear {
            name = device.name
            level = Double(state.brightness ?? 50)
            if let p = state.position { shadeOpen = Double(100 - p) }
        }
        .onChange(of: state.brightness) { _, new in
            if let new { level = Double(new) }
        }
        .confirmationDialog("Remove \(device.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove Accessory", role: .destructive) {
                store.remove(device)
                dismiss()
            }
        } message: {
            Text("It will disappear from Hearth. You can add it again with a scan.")
        }
    }

    // MARK: Header

    private func header(state: DeviceState, on: Bool) -> some View {
        VStack(spacing: 10) {
            IconBadge(symbol: device.kind.symbol(on: on), tint: device.kind.tint, active: on || device.kind == .sensor, size: 76)
                .symbolEffect(.bounce, value: on)
            Text(device.name)
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
            HStack(spacing: 6) {
                Text(store.statusText(device))
                if let room = store.room(device.roomId) {
                    Text("·")
                    Text(room.name)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.7))
            .contentTransition(.numericText())
        }
        .foregroundStyle(.white)
        .padding(.top, 8)
    }

    // MARK: Controls

    @ViewBuilder
    private func controls(state: DeviceState, on: Bool) -> some View {
        switch device.kind {
        case .light where state.brightness != nil || DeviceIO.supportsColor(device),
             .backlight where state.brightness != nil || DeviceIO.supportsColor(device):
            VStack(spacing: 22) {
            HStack(alignment: .bottom, spacing: 26) {
                GlassLevelSlider(value: $level, tint: device.kind.tint, symbol: "sun.max.fill") { v in
                    store.setBrightness(device, Int(v.rounded()))
                }
                VStack(spacing: 14) {
                    ForEach([100, 50, 10], id: \.self) { preset in
                        Button("\(preset)%") {
                            level = Double(preset)
                            store.setBrightness(device, preset)
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 64, height: 44)
                        .buttonStyle(.plain)
                        .glassCapsule(interactive: true)
                    }
                    PowerButton(on: on, tint: device.kind.tint, size: 64) { store.setPower(device, !on) }
                }
            }
            if DeviceIO.supportsColor(device) {
                ColorSwatches { rgb in store.setColor(device, rgb: rgb) }
            }
            }
        case .sensor:
            HStack(spacing: 14) {
                ReadingCard(title: "Temperature", value: temperatureText(state.temperature), symbol: "thermometer.medium", tint: .orange)
                ReadingCard(title: "Humidity", value: state.humidity.map { "\($0)%" } ?? "—", symbol: "humidity.fill", tint: .cyan)
            }
            if let b = state.battery {
                Label("Battery \(b)%", systemImage: b > 20 ? "battery.75percent" : "battery.25percent")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
            }
        case .curtain:
            VStack(spacing: 20) {
                GlassLevelSlider(value: $shadeOpen, tint: device.kind.tint, symbol: "blinds.horizontal.open", minimum: 0) { v in
                    store.setPosition(device, openPercent: Int(v.rounded()))
                }
                HStack(spacing: 14) {
                    WideGlassButton(title: "Open", symbol: "arrow.up.to.line") {
                        shadeOpen = 100
                        store.setPower(device, true)
                    }
                    WideGlassButton(title: "Close", symbol: "arrow.down.to.line") {
                        shadeOpen = 0
                        store.setPower(device, false)
                    }
                }
            }
        case .lock:
            PowerButton(on: on, tint: device.kind.tint, size: 140, symbol: on ? "lock.fill" : "lock.open.fill") {
                store.setPower(device, !on)
            }
            Text(on ? "Tap to unlock" : "Tap to lock")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.6))
        case .tv:
            VStack(spacing: 18) {
                PowerButton(on: on, tint: device.kind.tint, size: 130) { store.setPower(device, !on) }
                WideGlassButton(title: "Open Remote", symbol: "av.remote.fill", prominent: true) {
                    store.selectTV(device)
                    store.selectedTab = .remote
                    dismiss()
                }
            }
        case .irRemote, .fan:
            VStack(spacing: 14) {
                HStack(spacing: 14) {
                    WideGlassButton(title: "On", symbol: "power") { store.setPower(device, true) }
                    WideGlassButton(title: "Off", symbol: "poweroff") { store.setPower(device, false) }
                }
                if case .switchbot(_, let type, true) = device.source, type.lowercased().contains("tv") || type.lowercased().contains("box") {
                    HStack(spacing: 14) {
                        WideGlassButton(title: "Vol −", symbol: "speaker.wave.1.fill") { store.sendSwitchBot(device, "volumeSub") }
                        WideGlassButton(title: "Vol +", symbol: "speaker.wave.3.fill") { store.sendSwitchBot(device, "volumeAdd") }
                    }
                    HStack(spacing: 14) {
                        WideGlassButton(title: "Ch −", symbol: "chevron.down") { store.sendSwitchBot(device, "channelSub") }
                        WideGlassButton(title: "Ch +", symbol: "chevron.up") { store.sendSwitchBot(device, "channelAdd") }
                    }
                }
            }
        case .bot:
            VStack(spacing: 18) {
                PowerButton(on: true, tint: device.kind.tint, size: 140, symbol: "hand.point.up.left.fill") { store.press(device) }
                Text("Tap to press")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                HStack(spacing: 14) {
                    WideGlassButton(title: "On", symbol: "power") { store.setPower(device, true) }
                    WideGlassButton(title: "Off", symbol: "poweroff") { store.setPower(device, false) }
                }
            }
        default:
            PowerButton(on: on, tint: device.kind.tint, size: 150) { store.setPower(device, !on) }
            Text(on ? "On" : "Off")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.8))
                .contentTransition(.interpolate)
        }
    }

    private func temperatureText(_ c: Double?) -> String {
        guard let c else { return "—" }
        return Measurement(value: c, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    // MARK: Settings

    private var settingsCard: some View {
        VStack(spacing: 0) {
            SettingRow(symbol: "pencil", title: "Name") {
                TextField("Name", text: $name)
                    .multilineTextAlignment(.trailing)
                    .submitLabel(.done)
                    .onSubmit { store.rename(device, to: name) }
            }
            Divider().overlay(Color.white.opacity(0.1))
            SettingRow(symbol: "square.split.2x2", title: "Room") {
                Menu {
                    Button("None") { store.setRoom(device, nil) }
                    ForEach(store.data.rooms) { room in
                        Button(room.name, systemImage: room.icon) { store.setRoom(device, room.id) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(store.room(device.roomId)?.name ?? "None")
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                    .foregroundStyle(.white.opacity(0.8))
                }
            }
            Divider().overlay(Color.white.opacity(0.1))
            SettingRow(symbol: "square.grid.2x2", title: "Show As") {
                Menu {
                    ForEach(DeviceKind.allCases, id: \.self) { kind in
                        Button(kind.label, systemImage: kind.symbol(on: true)) { store.setKind(device, kind) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(device.kind.label)
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                    .foregroundStyle(.white.opacity(0.8))
                }
            }
            Divider().overlay(Color.white.opacity(0.1))
            SettingRow(symbol: "antenna.radiowaves.left.and.right", title: device.source.brand) {
                Text(device.source.address)
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
            Divider().overlay(Color.white.opacity(0.1))
            Button(role: .destructive) {
                confirmRemove = true
            } label: {
                Label("Remove Accessory", systemImage: "trash")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 16)
        .glassCard(26)
        .onChange(of: name) { _, new in
            if new != device.name, !new.trimmingCharacters(in: .whitespaces).isEmpty {
                store.rename(device, to: new)
            }
        }
    }
}

// MARK: - Building blocks

/// A row of glass color dots for RGB lights like the Govee backlight.
struct ColorSwatches: View {
    var onPick: (Int) -> Void
    @State private var picked: Int?

    private static let colors: [Int] = [
        0xFFFFFF, 0xFFB347, 0xFF3B30, 0xFF2D95, 0xAF52DE, 0x5856D6, 0x007AFF, 0x34C7FF, 0x30D158, 0xFFD60A,
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Color")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 5), spacing: 12) {
                ForEach(Self.colors, id: \.self) { rgb in
                    Button {
                        picked = rgb
                        onPick(rgb)
                    } label: {
                        Circle()
                            .fill(Color(rgb: rgb).gradient)
                            .frame(width: 44, height: 44)
                            .overlay(Circle().strokeBorder(.white.opacity(picked == rgb ? 0.95 : 0.25), lineWidth: picked == rgb ? 3 : 1))
                            .shadow(color: Color(rgb: rgb).opacity(0.5), radius: picked == rgb ? 10 : 4)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .glassCard(26)
    }
}

extension Color {
    init(rgb: Int) {
        self.init(red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}

struct SettingRow<Trailing: View>: View {
    let symbol: String
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .frame(width: 22)
                .foregroundStyle(.white.opacity(0.7))
            Text(title)
                .foregroundStyle(.white)
            Spacer(minLength: 12)
            trailing
        }
        .font(.subheadline)
        .padding(.vertical, 14)
    }
}

struct PowerButton: View {
    var on: Bool
    var tint: Color
    var size: CGFloat = 120
    var symbol: String = "power"
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.34, weight: .semibold))
                .foregroundStyle(on ? Color.white : Color.white.opacity(0.8))
                .frame(width: size, height: size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassCircle(tint: on ? tint.opacity(0.75) : nil, interactive: true)
        .shadow(color: on ? tint.opacity(0.6) : .clear, radius: 24)
        .animation(.snappy, value: on)
    }
}

struct WideGlassButton: View {
    let title: String
    let symbol: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassCapsule(tint: prominent ? Color.accentColor.opacity(0.7) : nil, interactive: true)
    }
}

struct ReadingCard: View {
    let title: String
    let value: String
    let symbol: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(tint)
            Text(value)
                .font(.system(size: 40, weight: .semibold, design: .rounded))
                .contentTransition(.numericText())
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.65))
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(28)
    }
}

/// Tall glass capsule you drag up and down — brightness, shade position.
struct GlassLevelSlider: View {
    @Binding var value: Double
    var tint: Color
    var symbol: String
    var minimum: Double = 1
    var onCommit: (Double) -> Void

    @State private var dragStart: Double?
    @State private var lastStep = 0

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            ZStack(alignment: .bottom) {
                Color.clear
                Rectangle()
                    .fill(LinearGradient(colors: [tint, tint.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                    .frame(height: max(0, height * value / 100))
            }
            .clipShape(.rect(cornerRadius: 40))
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 40))
            .overlay(alignment: .bottom) {
                Image(systemName: symbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.bottom, 22)
            }
            .overlay(alignment: .top) {
                Text("\(Int(value.rounded()))%")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .padding(.top, 18)
            }
            .contentShape(.rect(cornerRadius: 40))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        if dragStart == nil { dragStart = value }
                        let delta = -g.translation.height / max(height, 1) * 100
                        let new = min(100, max(minimum, (dragStart ?? value) + delta))
                        value = new
                        let step = Int(new / 10)
                        if step != lastStep {
                            lastStep = step
                            Haptics.soft()
                        }
                    }
                    .onEnded { _ in
                        dragStart = nil
                        onCommit(value)
                    }
            )
        }
        .frame(width: 120, height: 320)
    }
}
