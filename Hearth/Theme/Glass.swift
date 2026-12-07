import SwiftUI
import UIKit

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let r, g, b, a: Double
        if s.count == 8 {
            r = Double((v >> 24) & 0xFF) / 255
            g = Double((v >> 16) & 0xFF) / 255
            b = Double((v >> 8) & 0xFF) / 255
            a = Double(v & 0xFF) / 255
        } else {
            r = Double((v >> 16) & 0xFF) / 255
            g = Double((v >> 8) & 0xFF) / 255
            b = Double(v & 0xFF) / 255
            a = 1
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}

func makeGlass(tint: Color?, interactive: Bool, clear: Bool = false) -> Glass {
    var glass = clear ? Glass.clear : Glass.regular
    if let tint { glass = glass.tint(tint) }
    if interactive { glass = glass.interactive() }
    return glass
}

extension View {
    /// Rounded-rect Liquid Glass.
    func glassCard(_ radius: CGFloat = 26, tint: Color? = nil, interactive: Bool = false, clear: Bool = false) -> some View {
        glassEffect(makeGlass(tint: tint, interactive: interactive, clear: clear), in: .rect(cornerRadius: radius))
    }

    func glassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        glassEffect(makeGlass(tint: tint, interactive: interactive), in: .capsule)
    }

    func glassCircle(tint: Color? = nil, interactive: Bool = false) -> some View {
        glassEffect(makeGlass(tint: tint, interactive: interactive), in: .circle)
    }
}

@MainActor
enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func soft() { UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.7) }
    static func rigid() { UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.6) }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String? = nil
    var actionLabel: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.weight(.bold))
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            Spacer()
            if let actionLabel, let action {
                Button(actionLabel, action: action)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 4)
    }
}

/// Icon in a soft, tinted circle — the building block of tiles and rows.
struct IconBadge: View {
    let symbol: String
    var tint: Color
    var active: Bool = true
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            Circle()
                .fill(active ? tint.gradient : Color.white.opacity(0.14).gradient)
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(active ? Color.white : Color.white.opacity(0.85))
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: size, height: size)
        .shadow(color: active ? tint.opacity(0.55) : .clear, radius: 10)
    }
}

struct ToastView: View {
    @Environment(HomeStore.self) private var store

    var body: some View {
        if let t = store.toast {
            HStack(spacing: 12) {
                Image(systemName: t.symbol)
                    .font(.headline)
                    .foregroundStyle(t.isError ? Color.orange : Color.white)
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title)
                        .font(.subheadline.weight(.semibold))
                    if let m = t.message {
                        Text(m)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
            .padding(.horizontal, 24)
            .padding(.top, 6)
            .transition(.move(edge: .top).combined(with: .opacity))
            .onTapGesture { withAnimation { store.toast = nil } }
            .id(t.id)
        }
    }
}
