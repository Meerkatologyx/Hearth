import SwiftUI

/// A remote laid out like the Siri Remote: a touch clickpad on top (swipe to move, click the
/// center to select, click the ring's edge for one step, hold for the Fire TV menu), then
/// Back and TV (Home; hold for Settings), Play/Pause, Mute and the volume rocker.
struct RemotePad: View {
    @Environment(HomeStore.self) private var store
    let tv: Device
    /// Room the remote has, so all of it stays above the player and tab bar.
    var height: CGFloat = 640

    /// The remote's height at full size.
    private static let natural: CGFloat = 620

    var body: some View {
        let s = min(1, max(0.68, height / Self.natural))
        let pad = 236 * s
        let key = 80 * s
        let gap = 16 * s
        let columns = 22 * s

        VStack(spacing: 0) {
            HStack {
                SmallKey(symbol: "magnifyingglass", size: 40 * s) { store.sendKey(tv, .search) }
                Spacer()
                SmallKey(symbol: "power", size: 40 * s, tint: .red) { store.sendKey(tv, .power) }
            }
            .padding(.bottom, 14 * s)

            ClickPad(
                diameter: pad,
                send: { store.sendKey(tv, $0) },
                sendMany: { store.sendKeys(tv, $0, count: $1) },
                hold: { store.sendKey(tv, .menu) }
            )
            .padding(.bottom, 22 * s)

            HStack(spacing: columns) {
                RoundKey(symbol: "chevron.left", size: key) { store.sendKey(tv, .back) }
                RoundKey(symbol: "tv", size: key, hold: { store.sendKey(tv, .settings) }) { store.sendKey(tv, .home) }
            }
            .padding(.bottom, gap)

            HStack(alignment: .top, spacing: columns) {
                VStack(spacing: gap) {
                    RoundKey(symbol: "playpause.fill", size: key) { store.sendKey(tv, .playPause) }
                    RoundKey(symbol: "speaker.slash", size: key) { store.sendKey(tv, .mute) }
                }
                VolumeRocker(width: key, height: key * 2 + gap,
                             up: { store.sendKey(tv, .volumeUp) },
                             down: { store.sendKey(tv, .volumeDown) })
            }
        }
        .padding(.horizontal, 22 * s)
        .padding(.top, 18 * s)
        .padding(.bottom, 26 * s)
        .background { RemoteBody(radius: 54 * s) }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Body and keys

/// The brushed, frosted slab the keys sit on.
private struct RemoteBody: View {
    let radius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(.ultraThinMaterial)
            .overlay {
                shape.fill(LinearGradient(
                    colors: [.white.opacity(0.32), .white.opacity(0.14), .white.opacity(0.22)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay {
                shape.strokeBorder(LinearGradient(
                    colors: [.white.opacity(0.7), .white.opacity(0.15), .white.opacity(0.4)],
                    startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.35), radius: 24, y: 14)
    }
}

/// Black glass, like the Siri Remote's keys.
private let keyGlass = Glass.regular.tint(.black.opacity(0.62)).interactive()

/// Tap = action. Hold = `hold` if given, otherwise keeps repeating `action` when `repeats`.
private struct PressArea: ViewModifier {
    let action: () -> Void
    var hold: (() -> Void)? = nil
    var repeats = false

    @State private var down = false
    @State private var held = false
    @State private var holdTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .scaleEffect(down ? 0.93 : 1)
            .animation(.snappy(duration: 0.18), value: down)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !down else { return }
                        down = true
                        held = false
                        guard hold != nil || repeats else { return }
                        holdTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(450))
                            guard !Task.isCancelled else { return }
                            held = true
                            if let hold {
                                Haptics.rigid()
                                hold()
                                return
                            }
                            while !Task.isCancelled {
                                action()
                                try? await Task.sleep(for: .milliseconds(150))
                            }
                        }
                    }
                    .onEnded { _ in
                        holdTask?.cancel()
                        holdTask = nil
                        down = false
                        if !held { action() }
                    }
            )
    }
}

private struct RoundKey: View {
    let symbol: String
    let size: CGFloat
    var hold: (() -> Void)? = nil
    let action: () -> Void

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.3, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .glassEffect(keyGlass, in: .circle)
            .contentShape(.circle)
            .modifier(PressArea(action: action, hold: hold))
    }
}

private struct SmallKey: View {
    let symbol: String
    let size: CGFloat
    var tint: Color? = nil
    let action: () -> Void

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(tint ?? .white)
            .frame(width: size, height: size)
            .glassEffect(keyGlass, in: .circle)
            .contentShape(.circle)
            .modifier(PressArea(action: action))
    }
}

private struct VolumeRocker: View {
    let width: CGFloat
    let height: CGFloat
    let up: () -> Void
    let down: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            half("plus", up)
            half("minus", down)
        }
        .frame(width: width, height: height)
        .glassEffect(keyGlass, in: .capsule)
    }

    private func half(_ symbol: String, _ action: @escaping () -> Void) -> some View {
        Image(systemName: symbol)
            .font(.system(size: width * 0.3, weight: .light))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .modifier(PressArea(action: action, repeats: true))
    }
}

// MARK: - Clickpad

/// Swipe anywhere on it to move (a quick flick keeps going a few more steps), click the
/// center to select, click the outer ring's edge for one step, hold to open the menu.
private struct ClickPad: View {
    let diameter: CGFloat
    let send: (FireKey) -> Void
    let sendMany: (FireKey, Int) -> Void
    let hold: () -> Void

    @State private var touch: CGPoint?
    @State private var anchor: CGPoint?
    @State private var moved = false
    @State private var held = false
    @State private var lastDirection: FireKey?
    @State private var holdTask: Task<Void, Never>?
    @State private var clicked: FireKey?

    private var inner: CGFloat { diameter * 0.58 }
    private var step: CGFloat { diameter * 0.16 }

    var body: some View {
        ZStack {
            Circle()
                .fill(.clear)
                .glassEffect(.regular.tint(.black.opacity(0.62)), in: .circle)

            ForEach([FireKey.up, .down, .left, .right], id: \.rawValue) { dir in
                Circle()
                    .fill(.white.opacity(clicked == dir ? 1 : 0.8))
                    .frame(width: diameter * 0.022, height: diameter * 0.022)
                    .offset(offset(dir, diameter * 0.42))
            }

            Circle()
                .fill(
                    RadialGradient(colors: [.white.opacity(clicked == .center ? 0.16 : 0.07), .black.opacity(0.25)],
                                   center: .center, startRadius: 0, endRadius: inner / 2)
                )
                .overlay { Circle().strokeBorder(.white.opacity(0.1), lineWidth: 1) }
                .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                .frame(width: inner, height: inner)

            if let touch {
                Circle()
                    .fill(RadialGradient(colors: [.white.opacity(0.28), .clear], center: .center, startRadius: 2, endRadius: diameter * 0.22))
                    .frame(width: diameter * 0.44, height: diameter * 0.44)
                    .position(touch)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(.circle)
        .contentShape(.circle)
        .scaleEffect(clicked == nil ? 1 : 0.985)
        .animation(.snappy(duration: 0.15), value: clicked)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged(changed)
                .onEnded(ended)
        )
    }

    private func changed(_ g: DragGesture.Value) {
        if touch == nil {
            held = false
            holdTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(550))
                guard !Task.isCancelled, !moved else { return }
                held = true
                Haptics.rigid()
                hold()
            }
        }
        touch = g.location
        let start = anchor ?? g.startLocation
        if anchor == nil { anchor = start }
        let dx = g.location.x - start.x
        let dy = g.location.y - start.y
        guard abs(dx) > step || abs(dy) > step else { return }
        moved = true
        holdTask?.cancel()
        let dir: FireKey = abs(dx) > abs(dy) ? (dx > 0 ? .right : .left) : (dy > 0 ? .down : .up)
        lastDirection = dir
        send(dir)
        // Keep the leftover travel so slow and fast swipes feel the same.
        var next = start
        switch dir {
        case .right: next.x += step
        case .left: next.x -= step
        case .down: next.y += step
        default: next.y -= step
        }
        if dir == .left || dir == .right { next.y = g.location.y } else { next.x = g.location.x }
        anchor = next
    }

    private func ended(_ g: DragGesture.Value) {
        holdTask?.cancel()
        holdTask = nil
        if moved, let dir = lastDirection {
            // A flick carries on a little, like scrolling a list on the real remote.
            let fling = dir == .left || dir == .right
                ? g.predictedEndLocation.x - g.location.x
                : g.predictedEndLocation.y - g.location.y
            let extra = min(5, Int(abs(fling) / (step * 1.6)))
            if extra > 0 { sendMany(dir, extra) }
        } else if !held {
            let key = tapKey(g.location)
            send(key)
            clicked = key
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(140))
                clicked = nil
            }
        }
        anchor = nil
        moved = false
        lastDirection = nil
        withAnimation(.easeOut(duration: 0.25)) { touch = nil }
    }

    /// Center = select; the ring's edge = one step that way.
    private func tapKey(_ p: CGPoint) -> FireKey {
        let dx = p.x - diameter / 2
        let dy = p.y - diameter / 2
        if (dx * dx + dy * dy).squareRoot() < inner / 2 + 4 { return .center }
        return abs(dx) > abs(dy) ? (dx > 0 ? .right : .left) : (dy > 0 ? .down : .up)
    }

    private func offset(_ dir: FireKey, _ r: CGFloat) -> CGSize {
        switch dir {
        case .up: CGSize(width: 0, height: -r)
        case .down: CGSize(width: 0, height: r)
        case .left: CGSize(width: -r, height: 0)
        default: CGSize(width: r, height: 0)
        }
    }
}

/// Plain glass key (used by the Keyboard tab's arrow row).
struct RemoteKey: View {
    let symbol: String
    var tint: Color? = nil
    var size: CGFloat = 52
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.36, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassCircle(tint: tint?.opacity(0.7), interactive: true)
    }
}
