import SwiftUI

struct RemotePad: View {
    @Environment(HomeStore.self) private var store
    let tv: Device
    @AppStorage("remote.touchpad") private var touchpad = false

    var body: some View {
        VStack(spacing: 22) {
            // Top row
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 14) {
                    RemoteKey(symbol: "power", tint: .red) { store.sendKey(tv, .power) }
                    Spacer()
                    RemoteKey(symbol: "magnifyingglass") { store.sendKey(tv, .search) }
                    RemoteKey(symbol: "gearshape.fill") { store.sendKey(tv, .settings) }
                    RemoteKey(symbol: touchpad ? "circle.grid.cross.fill" : "hand.draw.fill") {
                        Haptics.tap()
                        withAnimation(.snappy) { touchpad.toggle() }
                    }
                }
            }

            // Navigation
            Group {
                if touchpad {
                    TouchPad { store.sendKey(tv, $0) }
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                } else {
                    DPad { store.sendKey(tv, $0) }
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                }
            }
            .frame(height: 290)

            // Back / Home / Menu
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 18) {
                    RemoteKey(symbol: "arrow.uturn.backward", size: 66) { store.sendKey(tv, .back) }
                    RemoteKey(symbol: "house.fill", size: 66) { store.sendKey(tv, .home) }
                    RemoteKey(symbol: "line.3.horizontal", size: 66) { store.sendKey(tv, .menu) }
                }
            }

            // Media + volume
            HStack(alignment: .center, spacing: 16) {
                GlassEffectContainer(spacing: 0) {
                    HStack(spacing: 0) {
                        MediaKey(symbol: "backward.fill") { store.sendKey(tv, .rewind) }
                        MediaKey(symbol: "playpause.fill", big: true) { store.sendKey(tv, .playPause) }
                        MediaKey(symbol: "forward.fill") { store.sendKey(tv, .fastForward) }
                    }
                    .padding(.horizontal, 6)
                    .glassCapsule(interactive: true)
                }
                VolumeRocker(
                    up: { store.sendKey(tv, .volumeUp) },
                    down: { store.sendKey(tv, .volumeDown) },
                    mute: { store.sendKey(tv, .mute) }
                )
            }
        }
        .padding(.top, 4)
    }
}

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

private struct MediaKey: View {
    let symbol: String
    var big = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: big ? 22 : 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: big ? 64 : 54, height: 60)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct VolumeRocker: View {
    let up: () -> Void
    let down: () -> Void
    let mute: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: down) {
                Image(systemName: "minus")
                    .frame(width: 46, height: 60)
                    .contentShape(.rect)
            }
            Button(action: mute) {
                Image(systemName: "speaker.slash.fill")
                    .font(.footnote)
                    .frame(width: 34, height: 60)
                    .contentShape(.rect)
            }
            Button(action: up) {
                Image(systemName: "plus")
                    .frame(width: 46, height: 60)
                    .contentShape(.rect)
            }
        }
        .font(.system(size: 18, weight: .bold))
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .glassCapsule(interactive: true)
    }
}

/// Classic circular D-pad with an OK button in the middle.
private struct DPad: View {
    let send: (FireKey) -> Void

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.clear)
                .glassEffect(.regular, in: .circle)

            VStack {
                arrow(.up, "chevron.up")
                Spacer()
                arrow(.down, "chevron.down")
            }
            .padding(8)

            HStack {
                arrow(.left, "chevron.left")
                Spacer()
                arrow(.right, "chevron.right")
            }
            .padding(8)

            Button {
                send(.center)
            } label: {
                Text("OK")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 104, height: 104)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassCircle(tint: Color.white.opacity(0.08), interactive: true)
        }
        .frame(width: 290, height: 290)
    }

    private func arrow(_ key: FireKey, _ symbol: String) -> some View {
        Button {
            send(key)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 80, height: 80)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Swipe surface: every ~45pt of travel sends one arrow; a tap sends OK.
private struct TouchPad: View {
    let send: (FireKey) -> Void
    @State private var anchor: CGPoint?
    @State private var moved = false
    @State private var touch: CGPoint?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 40)
                .fill(Color.clear)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 40))
            if let touch {
                Circle()
                    .fill(RadialGradient(colors: [.white.opacity(0.35), .clear], center: .center, startRadius: 2, endRadius: 60))
                    .frame(width: 120, height: 120)
                    .position(touch)
                    .allowsHitTesting(false)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "hand.draw")
                        .font(.system(size: 30))
                    Text("Swipe to move · Tap to select")
                        .font(.footnote)
                }
                .foregroundStyle(.white.opacity(0.55))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 290)
        .contentShape(.rect(cornerRadius: 40))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    touch = g.location
                    let start = anchor ?? g.startLocation
                    if anchor == nil { anchor = start }
                    let dx = g.location.x - start.x
                    let dy = g.location.y - start.y
                    let step: CGFloat = 45
                    if abs(dx) > step || abs(dy) > step {
                        moved = true
                        if abs(dx) > abs(dy) {
                            send(dx > 0 ? .right : .left)
                        } else {
                            send(dy > 0 ? .down : .up)
                        }
                        anchor = g.location
                    }
                }
                .onEnded { _ in
                    if !moved { send(.center) }
                    anchor = nil
                    moved = false
                    withAnimation(.easeOut(duration: 0.25)) { touch = nil }
                }
        )
    }
}
