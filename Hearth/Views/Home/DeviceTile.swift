import SwiftUI

/// The main accessory tile. Tap toggles; long-press opens controls.
struct DeviceTile: View {
    @Environment(HomeStore.self) private var store
    let device: Device
    var onDetail: () -> Void

    var body: some View {
        let state = store.state(device)
        let on = state.isOn == true && device.kind != .sensor
        let tint = device.kind.tint

        Button {
            if device.kind.isToggleable {
                store.toggle(device)
            } else {
                onDetail()
            }
        } label: {
            HStack(spacing: 12) {
                IconBadge(symbol: device.kind.symbol(on: on), tint: tint, active: on || device.kind == .sensor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(store.statusText(device))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(on ? Color.white.opacity(0.9) : Color.white.opacity(0.6))
                        .lineLimit(1)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 0)
                if state.pending {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
            .contentShape(.rect(cornerRadius: 24))
        }
        .buttonStyle(.plain)
        .glassCard(24, tint: on ? tint.opacity(0.42) : nil, interactive: true)
        .opacity(state.reachable ? 1 : 0.55)
        .animation(.snappy, value: on)
        .contextMenu {
            Button("Controls", systemImage: "slider.horizontal.3") { onDetail() }
            if device.kind.isToggleable {
                Button(on ? "Turn Off" : "Turn On", systemImage: "power") { store.setPower(device, !on) }
            }
            Button(device.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                   systemImage: device.isFavorite ? "star.slash" : "star") {
                store.toggleFavorite(device)
            }
        }
    }
}

struct DeviceGrid: View {
    let devices: [Device]
    var onDetail: (Device) -> Void

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(devices) { device in
                DeviceTile(device: device) { onDetail(device) }
            }
        }
    }
}
