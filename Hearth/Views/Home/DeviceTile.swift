import SwiftUI

/// Clear-glass accessory tile: icon top-left, status top-right, name along the bottom.
/// Tap toggles; long-press opens controls.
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
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Image(systemName: device.kind.symbol(on: on))
                        .font(.system(size: 21, weight: .semibold))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(on || device.kind == .sensor ? tint : Color.white.opacity(0.95))
                        .shadow(color: on ? tint.opacity(0.8) : .clear, radius: 8)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(height: 24)
                    Spacer(minLength: 8)
                    if state.pending {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else {
                        Text(store.statusText(device))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                            .contentTransition(.numericText())
                    }
                }
                Spacer(minLength: 10)
                Text(device.name)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
            .contentShape(.rect(cornerRadius: 30))
        }
        .buttonStyle(.plain)
        .glassCard(30, tint: on ? Color.white.opacity(0.14) : nil, interactive: true, clear: true)
        .opacity(state.reachable ? 1 : 0.5)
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
