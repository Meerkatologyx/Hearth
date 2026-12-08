import SwiftUI

enum RemoteSection: String, CaseIterable, Identifiable {
    case remote, apps, keyboard, tools

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct RemoteView: View {
    @Environment(HomeStore.self) private var store
    @State private var section: RemoteSection = .remote
    @State private var showAdd = false

    var body: some View {
        NavigationStack {
            Group {
                if let tv = store.selectedTV {
                    let connected = store.tvConnection(tv).isConnected
                    GeometryReader { geo in
                        ScrollView {
                            VStack(spacing: 14) {
                                // Only while it needs attention; once connected the status sits up top.
                                if !connected {
                                    TVHeader(tv: tv)
                                        .transition(.opacity.combined(with: .move(edge: .top)))
                                }
                                Picker("Section", selection: $section) {
                                    ForEach(RemoteSection.allCases) { s in
                                        Text(s.title).tag(s)
                                    }
                                }
                                .pickerStyle(.segmented)

                                switch section {
                                case .remote:
                                    // Fit the whole remote between the picker and the player / tab bar.
                                    RemotePad(tv: tv, height: geo.size.height - 60 - (connected ? 0 : 110))
                                case .apps: AppsPanel(tv: tv)
                                case .keyboard: KeyboardPanel(tv: tv)
                                case .tools: ToolsPanel(tv: tv)
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.top, 6)
                            .padding(.bottom, section == .remote ? 10 : 40)
                            .animation(.snappy, value: section)
                            .animation(.snappy, value: connected)
                        }
                        .scrollIndicators(.hidden)
                        // Swipes on the clickpad must never scroll the page.
                        .scrollDisabled(section == .remote && connected)
                    }
                    .task(id: tv.id) {
                        store.connectTV(tv)
                    }
                } else {
                    NoTVView { showAdd = true }
                }
            }
            .background { WallpaperView(dim: 0.4) }
            .navigationTitle("Remote")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let tv = store.selectedTV {
                    ToolbarItem(placement: .principal) {
                        TVStatusPill(tv: tv)
                    }
                }
                if store.tvs.count > 1 {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            ForEach(store.tvs) { tv in
                                Button {
                                    store.selectTV(tv)
                                } label: {
                                    if tv.id == store.selectedTV?.id {
                                        Label(tv.name, systemImage: "checkmark")
                                    } else {
                                        Text(tv.name)
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "tv.badge.wifi")
                        }
                    }
                }
            }
            .sheet(isPresented: $showAdd) { AddDevicesSheet() }
        }
    }
}

private struct TVHeader: View {
    @Environment(HomeStore.self) private var store
    let tv: Device

    var body: some View {
        let status = store.tvConnection(tv)
        let state = store.state(tv)
        VStack(spacing: 10) {
        HStack(spacing: 14) {
            IconBadge(symbol: "tv.fill", tint: DeviceKind.tv.tint, active: state.isOn == true, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(tv.name)
                    .font(.headline)
                HStack(spacing: 6) {
                    Circle()
                        .fill(dotColor(status))
                        .frame(width: 8, height: 8)
                        .shadow(color: dotColor(status), radius: 4)
                    Text(subtitle(status, state))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
            }
            Spacer()
            if status == .connecting {
                ProgressView().tint(.white)
            } else if !status.isConnected {
                Button("Connect") { store.connectTV(tv) }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.glassProminent)
            } else {
                Button {
                    Task { await store.refresh([tv]) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .glassCircle(interactive: true)
            }
        }
        .foregroundStyle(.white)
        .padding(14)
        .glassCard(28)
            if let help = helpText(status) {
                Text(help)
                    .font(.caption)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .glassCard(18, tint: (status == .awaitingApproval ? Color.orange : Color.red).opacity(0.3))
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            let steps = store.tvSteps(tv)
            if !status.isConnected, !steps.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(steps.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.white.opacity(0.8))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .textSelection(.enabled)
                    .padding(.top, 6)
                } label: {
                    Label("Connection details", systemImage: "list.bullet.rectangle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                }
                .tint(.white)
                .padding(12)
                .glassCard(18)
            }
        }
        .animation(.snappy, value: status)
    }

    /// What to do next. Based on the Fire TV notes: ADB debugging switches itself off after some
    /// restarts, and the Allow prompt sometimes only shows from the Home screen.
    private func helpText(_ s: ADBStatus) -> String? {
        switch s {
        case .awaitingApproval:
            return "Look at the TV now: select Allow and tick “Always allow from this computer” (you have 90 seconds). No prompt within a few seconds? The TV is stuck on an old prompt it never showed and skips new ones. On the TV: Settings → My Fire TV → Developer Options → ADB Debugging off, then on. Then tap Connect here."
        case .failed(let reason):
            if reason.contains("ADB debugging is off") {
                return "The Fire TV turns ADB debugging off by itself after some restarts. On the TV: Settings → My Fire TV → Developer Options → ADB Debugging → On. Then tap Connect."
            }
            if reason.contains("Local Network") {
                return "iPhone Settings → Hearth → turn on Local Network. Then come back and tap Connect."
            }
            if reason.contains("Not approved") {
                return "The Allow prompt never got answered. If it never appeared, the TV is stuck on an old prompt: Settings → My Fire TV → Developer Options → ADB Debugging off, then on. With the TV on, tap Connect and watch for Allow."
            }
            return "Make sure the TV is on and your iPhone is on the same Wi-Fi. If the TV's IP changed, remove it and add it again. (Trying \(tv.source.address))"
        default:
            return nil
        }
    }

    private func dotColor(_ s: ADBStatus) -> Color {
        switch s {
        case .connected: return .green
        case .connecting, .awaitingApproval: return .orange
        case .disconnected: return .gray
        case .failed: return .red
        }
    }

    private func subtitle(_ s: ADBStatus, _ state: DeviceState) -> String {
        guard s.isConnected else { return s.label }
        if state.isOn == false { return "Asleep" }
        if let pkg = state.detail { return "Now: \(TVCatalog.name(for: pkg))" }
        return "Connected"
    }
}

/// The TV's name and status in the navigation bar, in place of the big header card.
/// Tap to refresh (or reconnect).
private struct TVStatusPill: View {
    @Environment(HomeStore.self) private var store
    let tv: Device

    var body: some View {
        let status = store.tvConnection(tv)
        let state = store.state(tv)
        Button {
            Haptics.tap()
            if status.isConnected {
                Task { await store.refresh([tv]) }
            } else {
                store.connectTV(tv)
            }
        } label: {
            VStack(spacing: 1) {
                Text(tv.name)
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 5) {
                    Circle()
                        .fill(color(status))
                        .frame(width: 6, height: 6)
                        .shadow(color: color(status), radius: 3)
                    Text(subtitle(status, state))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
        }
        .buttonStyle(.plain)
        .animation(.snappy, value: status)
    }

    private func color(_ s: ADBStatus) -> Color {
        switch s {
        case .connected: .green
        case .connecting, .awaitingApproval: .orange
        case .disconnected: .gray
        case .failed: .red
        }
    }

    private func subtitle(_ s: ADBStatus, _ state: DeviceState) -> String {
        guard s.isConnected else { return s.label }
        if state.isOn == false { return "Asleep" }
        if let pkg = state.detail { return TVCatalog.name(for: pkg) }
        return "Connected"
    }
}

private struct NoTVView: View {
    var onAdd: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "av.remote.fill")
                    .font(.system(size: 54))
                    .symbolEffect(.pulse)
                Text("No Fire TV yet")
                    .font(.title2.weight(.bold))
                VStack(alignment: .leading, spacing: 10) {
                    Step(n: 1, text: "On the Fire TV: Settings → My Fire TV → About → click the device name 7 times.")
                    Step(n: 2, text: "Back in My Fire TV → Developer Options, turn on ADB Debugging.")
                    Step(n: 3, text: "Scan for accessories here, add the Fire TV, then tap Allow on the TV.")
                }
                .padding(18)
                .glassCard(26)
                Button {
                    onAdd()
                } label: {
                    Label("Find my Fire TV", systemImage: "magnifyingglass")
                        .font(.headline)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.glassProminent)
            }
            .foregroundStyle(.white)
            .padding(24)
            .padding(.top, 30)
        }
    }

    private struct Step: View {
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
            }
        }
    }
}
