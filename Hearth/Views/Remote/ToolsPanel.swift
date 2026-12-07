import SwiftUI

struct ToolsPanel: View {
    @Environment(HomeStore.self) private var store
    let tv: Device

    @State private var info: [InfoRow] = []
    @State private var loadingInfo = false
    @State private var screenshot: UIImage?
    @State private var shooting = false
    @State private var confirmReboot = false
    @State private var command = ""
    @State private var output = ""
    @State private var running = false

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        VStack(spacing: 18) {
            LazyVGrid(columns: columns, spacing: 12) {
                ToolTile(title: "Screenshot", symbol: "camera.viewfinder", tint: .pink, busy: shooting) {
                    Task { await takeScreenshot() }
                }
                ToolTile(title: "Sleep", symbol: "moon.zzz.fill", tint: .indigo) { store.sendKey(tv, .sleep) }
                ToolTile(title: "Wake", symbol: "sun.max.fill", tint: .orange) { store.sendKey(tv, .wakeUp) }
                ToolTile(title: "TV Settings", symbol: "gearshape.2.fill", tint: .gray) {
                    Task { _ = try? await store.tvShell(tv, "am start -a android.settings.SETTINGS") }
                }
                ToolTile(title: "Free Up Space", symbol: "sparkles", tint: .teal) {
                    Task {
                        _ = try? await store.tvShell(tv, "pm trim-caches 999G", timeout: 30)
                        store.showToast("Cleared app caches", symbol: "sparkles")
                    }
                }
                ToolTile(title: "Restart TV", symbol: "arrow.clockwise.circle.fill", tint: .red) { confirmReboot = true }
            }

            infoCard
            consoleCard
        }
        .task(id: tv.id) { await loadInfo() }
        .sheet(isPresented: Binding(get: { screenshot != nil }, set: { if !$0 { screenshot = nil } })) {
            if let screenshot {
                ScreenshotSheet(image: screenshot)
            }
        }
        .confirmationDialog("Restart \(tv.name)?", isPresented: $confirmReboot, titleVisibility: .visible) {
            Button("Restart", role: .destructive) { store.reboot(tv) }
        } message: {
            Text("Whatever is playing will stop. The TV comes back in about a minute.")
        }
    }

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Device", systemImage: "info.circle.fill")
                    .font(.headline)
                Spacer()
                if loadingInfo { ProgressView().controlSize(.small).tint(.white) }
            }
            if info.isEmpty && !loadingInfo {
                Text("Connect to the TV to see details.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
            }
            ForEach(info, id: \.0) { row in
                HStack(alignment: .top) {
                    Text(row.title)
                        .foregroundStyle(.white.opacity(0.6))
                    Spacer(minLength: 16)
                    Text(row.value)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                .font(.subheadline)
            }
        }
        .foregroundStyle(.white)
        .padding(18)
        .glassCard(26)
    }

    private var consoleCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("ADB Shell", systemImage: "terminal.fill")
                .font(.headline)
            HStack(spacing: 10) {
                Text("$")
                    .font(.system(.body, design: .monospaced).weight(.bold))
                    .foregroundStyle(.green)
                TextField("e.g. pm list packages", text: $command)
                    .font(.system(.subheadline, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { Task { await runCommand() } }
                if running {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    Button {
                        Task { await runCommand() }
                    } label: {
                        Image(systemName: "play.fill")
                    }
                    .disabled(command.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .glassCapsule()

            if !output.isEmpty {
                ScrollView {
                    Text(output)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 220)
                .padding(12)
                .background(.black.opacity(0.35), in: .rect(cornerRadius: 16))
            }
        }
        .foregroundStyle(.white)
        .padding(18)
        .glassCard(26)
    }

    private func loadInfo() async {
        loadingInfo = true
        defer { loadingInfo = false }
        let cmd = "getprop ro.product.model; getprop ro.build.version.name; getprop ro.build.version.release; wm size | tail -n 1; uptime -p 2>/dev/null || uptime"
        guard let out = try? await store.tvShell(tv, cmd, timeout: 10) else { return }
        let lines = out.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        func line(_ i: Int) -> String { i < lines.count ? lines[i] : "" }
        var rows: [InfoRow] = []
        if !line(0).isEmpty { rows.append(InfoRow(title: "Model", value: line(0))) }
        if !line(1).isEmpty { rows.append(InfoRow(title: "Software", value: line(1))) }
        if !line(2).isEmpty { rows.append(InfoRow(title: "Android", value: line(2))) }
        let size = line(3).replacingOccurrences(of: "Physical size: ", with: "").replacingOccurrences(of: "Override size: ", with: "")
        if !size.isEmpty { rows.append(InfoRow(title: "Resolution", value: size)) }
        if !line(4).isEmpty { rows.append(InfoRow(title: "Uptime", value: line(4).replacingOccurrences(of: "up ", with: ""))) }
        if let ip = store.tvIP(tv) { rows.append(InfoRow(title: "IP Address", value: ip)) }
        withAnimation(.snappy) { info = rows }
    }

    private func takeScreenshot() async {
        shooting = true
        defer { shooting = false }
        do {
            screenshot = try await store.screenshot(tv)
            Haptics.success()
        } catch {
            store.showError("Screenshot failed", error)
        }
    }

    private func runCommand() async {
        let cmd = command.trimmingCharacters(in: .whitespaces)
        guard !cmd.isEmpty else { return }
        running = true
        defer { running = false }
        do {
            let out = try await store.tvShell(tv, cmd, timeout: 30)
            output = out.isEmpty ? "(no output)" : String(out.prefix(20_000))
        } catch {
            output = "Error: \(error.localizedDescription)"
        }
    }
}

private struct ToolTile: View {
    let title: String
    let symbol: String
    let tint: Color
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    IconBadge(symbol: symbol, tint: tint, active: true, size: 38)
                    if busy { ProgressView().tint(.white) }
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 64)
            .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .glassCard(22, interactive: true)
        .disabled(busy)
    }
}

private struct ScreenshotSheet: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: 18))
                    .padding()
                Spacer()
            }
            .navigationTitle("Screenshot")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: Image(uiImage: image), preview: SharePreview("TV Screenshot", image: Image(uiImage: image)))
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct InfoRow: Identifiable {
    var id: String { title }
    let title: String
    let value: String
}
