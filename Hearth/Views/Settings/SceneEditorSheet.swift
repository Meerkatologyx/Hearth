import SwiftUI

struct SceneEditorSheet: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var scene: HomeScene

    private let iconColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 6)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    IconBadge(symbol: scene.icon, tint: scene.color, active: true, size: 80)
                        .padding(.top, 8)

                    TextField("Scene name, e.g. Movie Night", text: $scene.name)
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 14)
                        .glassCapsule()

                    VStack(spacing: 14) {
                        LazyVGrid(columns: iconColumns, spacing: 10) {
                            ForEach(HomeScene.iconChoices, id: \.self) { icon in
                                Button {
                                    scene.icon = icon
                                } label: {
                                    Image(systemName: icon)
                                        .foregroundStyle(.white)
                                        .frame(width: 46, height: 46)
                                }
                                .buttonStyle(.plain)
                                .glassCircle(tint: scene.icon == icon ? scene.color.opacity(0.8) : nil, interactive: true)
                            }
                        }
                        HStack(spacing: 10) {
                            ForEach(HomeScene.colorChoices, id: \.self) { hex in
                                Button {
                                    scene.colorHex = hex
                                } label: {
                                    Circle()
                                        .fill(Color(hex: hex).gradient)
                                        .frame(width: 30, height: 30)
                                        .overlay {
                                            Circle().strokeBorder(.white, lineWidth: scene.colorHex == hex ? 3 : 0)
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(16)
                    .glassCard(26)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("What it does")
                            .font(.headline)
                            .padding(.horizontal, 4)
                            .padding(.bottom, 6)
                        ForEach(store.data.devices.filter { $0.kind.isToggleable }) { device in
                            ActionRow(device: device, action: binding(for: device))
                        }
                        if store.data.devices.isEmpty {
                            Text("Add some accessories first.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(16)
                    .glassCard(26)
                }
                .foregroundStyle(.white)
                .padding(20)
            }
            .navigationTitle(store.data.scenes.contains { $0.id == scene.id } ? "Edit Scene" : "New Scene")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.saveScene(scene)
                        Haptics.success()
                        dismiss()
                    }
                    .disabled(scene.name.trimmingCharacters(in: .whitespaces).isEmpty || scene.actions.isEmpty)
                }
            }
        }
        .presentationDetents([.large])
    }

    /// nil = leave alone, true = turn on, false = turn off.
    private func binding(for device: Device) -> Binding<Bool?> {
        Binding(
            get: { scene.actions.first { $0.deviceId == device.id }?.on },
            set: { value in
                scene.actions.removeAll { $0.deviceId == device.id }
                if let value { scene.actions.append(SceneAction(deviceId: device.id, on: value)) }
            }
        )
    }
}

private struct ActionRow: View {
    let device: Device
    @Binding var action: Bool?

    var body: some View {
        HStack(spacing: 12) {
            IconBadge(symbol: device.kind.symbol(on: action == true), tint: device.kind.tint, active: action == true, size: 34)
            Text(device.name)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Spacer()
            Picker("", selection: $action) {
                Text("—").tag(Bool?.none)
                Text(device.kind == .lock ? "Lock" : "On").tag(Bool?.some(true))
                Text(device.kind == .lock ? "Unlock" : "Off").tag(Bool?.some(false))
            }
            .pickerStyle(.segmented)
            .frame(width: 150)
        }
        .padding(.vertical, 6)
    }
}
