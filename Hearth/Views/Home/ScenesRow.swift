import SwiftUI

struct ScenesRow: View {
    @Environment(HomeStore.self) private var store
    var onNew: () -> Void
    var onEdit: (HomeScene) -> Void
    @State private var pulse: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Scenes")
            ScrollView(.horizontal) {
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        SceneChip(name: "All Off", symbol: "moon.fill", color: Color(hex: "#7C6CFF"), active: pulse == "alloff") {
                            flash("alloff")
                            store.allOff()
                        }

                        ForEach(store.data.scenes) { scene in
                            SceneChip(name: scene.name, symbol: scene.icon, color: scene.color, active: pulse == scene.id.uuidString) {
                                flash(scene.id.uuidString)
                                store.run(scene)
                            }
                            .contextMenu {
                                Button("Edit Scene", systemImage: "pencil") { onEdit(scene) }
                                Button("Delete", systemImage: "trash", role: .destructive) { store.deleteScene(scene.id) }
                            }
                        }

                        ForEach(store.switchBotScenes) { scene in
                            SceneChip(name: scene.name, symbol: "sparkles", color: Color(hex: "#E11D48"), active: pulse == scene.id) {
                                flash(scene.id)
                                store.run(scene)
                            }
                        }

                        Button(action: onNew) {
                            Image(systemName: "plus")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 58, height: 58)
                        }
                        .buttonStyle(.plain)
                        .glassCircle(interactive: true)
                    }
                }
                .padding(.horizontal, 18)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -18)
        }
    }

    private func flash(_ id: String) {
        withAnimation(.spring(duration: 0.25)) { pulse = id }
        Task {
            try? await Task.sleep(for: .seconds(0.9))
            withAnimation(.easeOut(duration: 0.5)) { if pulse == id { pulse = nil } }
        }
    }
}

private struct SceneChip: View {
    let name: String
    let symbol: String
    let color: Color
    var active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IconBadge(symbol: symbol, tint: color, active: true, size: 34)
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(.leading, 12)
            .padding(.trailing, 18)
            .frame(height: 58)
        }
        .buttonStyle(.plain)
        .glassCapsule(tint: active ? color.opacity(0.6) : nil, interactive: true)
        .scaleEffect(active ? 1.05 : 1)
    }
}
