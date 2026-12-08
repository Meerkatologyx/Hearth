import SwiftUI

struct AppsPanel: View {
    @Environment(HomeStore.self) private var store
    let tv: Device

    @State private var apps: [TVApp] = []
    @State private var loading = false
    @State private var error: String?
    @State private var query = ""
    @State private var confirmUninstall: TVApp?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 4)

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.white.opacity(0.6))
                TextField("Search apps", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if loading {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    Button {
                        Task { await load() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .foregroundStyle(.white.opacity(0.8))
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 48)
            .glassCapsule()

            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .padding()
                    .glassCard(20)
            }

            if let current = store.state(tv).detail {
                HStack(spacing: 12) {
                    AppIcon(app: TVCatalog.app(for: current), size: 40, image: store.appIcons[current])
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Now open")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                        Text(TVCatalog.name(for: current))
                            .font(.subheadline.weight(.semibold))
                    }
                    Spacer()
                    Button("Close") { store.forceStop(tv, current) }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.glass)
                }
                .foregroundStyle(.white)
                .padding(12)
                .glassCard(22)
            }

            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(filtered) { app in
                    Button {
                        store.launch(tv, app.package)
                    } label: {
                        VStack(spacing: 6) {
                            AppIcon(app: app, size: 64, image: store.appIcons[app.package])
                            Text(app.name)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Open", systemImage: "arrow.up.forward.app") { store.launch(tv, app.package) }
                        Button("Force Stop", systemImage: "xmark.circle") { store.forceStop(tv, app.package) }
                        Button("App Info on TV", systemImage: "info.circle") { store.openAppInfo(tv, app.package) }
                        Button("Uninstall", systemImage: "trash", role: .destructive) { confirmUninstall = app }
                    }
                }
            }
            .animation(.easeInOut(duration: 0.35), value: store.appIcons.count)

            if !loading && apps.isEmpty && error == nil {
                Text("No apps yet. Make sure the TV is connected.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
            }

            Text("Long-press an app for more options.")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
        }
        .task(id: tv.id) {
            if apps.isEmpty { await load() }
        }
        .confirmationDialog(
            "Uninstall \(confirmUninstall?.name ?? "")?",
            isPresented: Binding(get: { confirmUninstall != nil }, set: { if !$0 { confirmUninstall = nil } }),
            titleVisibility: .visible
        ) {
            Button("Uninstall from TV", role: .destructive) {
                guard let app = confirmUninstall else { return }
                Task {
                    if await store.uninstall(tv, app.package) {
                        apps.removeAll { $0.package == app.package }
                    }
                }
            }
        } message: {
            Text("This removes the app and its data from the Fire TV.")
        }
    }

    private var filtered: [TVApp] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return apps }
        return apps.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.package.localizedCaseInsensitiveContains(q) }
    }

    private func load() async {
        loading = true
        error = nil
        do {
            let list = try await store.loadApps(tv)
            withAnimation(.snappy) { apps = list }
            loading = false
            await store.loadIcons(tv, list.map { $0.package })
        } catch {
            self.error = "Couldn't load apps: \(error.localizedDescription)"
        }
        loading = false
    }
}

struct AppIcon: View {
    let app: TVApp
    var size: CGFloat = 60
    /// The real icon from the TV, when Hearth has it.
    var image: UIImage? = nil
    var glow = true

    var body: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(.rect(cornerRadius: size * 0.24))
                .overlay {
                    RoundedRectangle(cornerRadius: size * 0.24)
                        .strokeBorder(.white.opacity(0.18), lineWidth: 1)
                }
                .shadow(color: .black.opacity(glow ? 0.35 : 0), radius: 8, y: 4)
                .transition(.opacity)
        } else {
            tile
        }
    }

    private var tile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28)
                .fill(LinearGradient(colors: [app.color, app.color.opacity(0.65)], startPoint: .topLeading, endPoint: .bottomTrailing))
            if let symbol = app.symbol {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.4, weight: .bold))
            } else {
                Text(app.initial)
                    .font(.system(size: size * 0.46, weight: .heavy, design: .rounded))
            }
        }
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.28)
                .strokeBorder(.white.opacity(0.25), lineWidth: 1)
        }
        .overlay(alignment: .top) {
            RoundedRectangle(cornerRadius: size * 0.28)
                .fill(LinearGradient(colors: [.white.opacity(0.3), .clear], startPoint: .top, endPoint: .center))
                .frame(height: size * 0.5)
                .allowsHitTesting(false)
        }
        .clipShape(.rect(cornerRadius: size * 0.28))
        .shadow(color: app.color.opacity(glow ? 0.45 : 0), radius: 8, y: 4)
    }
}
