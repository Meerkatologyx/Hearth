import SwiftUI

// MARK: - Mini player (bottom accessory above the tab bar)

/// Puts the mini player above the tab bar while the TV is playing something,
/// and opens the full player from it with a zoom.
struct NowPlayingAccessory: ViewModifier {
    @Environment(HomeStore.self) private var store
    @Namespace private var zoom

    func body(content: Content) -> some View {
        @Bindable var store = store
        Group {
            if #available(iOS 26.1, *) {
                content.tabViewBottomAccessory(isEnabled: store.nowPlaying != nil) {
                    MiniPlayer(zoom: zoom)
                }
            } else {
                content.tabViewBottomAccessory {
                    MiniPlayer(zoom: zoom)
                }
            }
        }
        .fullScreenCover(isPresented: $store.showPlayer) {
            PlayerView()
                .environment(store)
                .preferredColorScheme(.dark)
                .navigationTransition(.zoom(sourceID: "now-playing", in: zoom))
        }
    }
}

struct MiniPlayer: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let zoom: Namespace.ID

    var body: some View {
        let np = store.nowPlaying
        let compact = placement == .inline
        HStack(spacing: 10) {
            NowPlayingArtwork(size: compact ? 26 : 34, radius: compact ? 6 : 8)
            VStack(alignment: .leading, spacing: 0) {
                Text(np?.title ?? "Not Playing")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if !compact, let artist = np?.artist {
                    Text(artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.snappy, value: np?.title)

            Button {
                store.togglePlayback()
            } label: {
                Image(systemName: np?.isPlaying == true ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
            }
            .disabled(np == nil)

            if !compact {
                Button {
                    if np?.canSkip == true { store.media(.next) } else { store.skip(by: 10) }
                } label: {
                    Image(systemName: np?.canSkip == false ? "goforward.10" : "forward.fill")
                        .font(.title3)
                        .frame(width: 36, height: 36)
                        .contentShape(.rect)
                }
                .disabled(np == nil)
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, compact ? 8 : 10)
        .padding(.trailing, 6)
        .contentShape(.rect)
        .onTapGesture {
            guard np != nil else { return }
            Haptics.soft()
            store.showPlayer = true
        }
        .matchedTransitionSource(id: "now-playing", in: zoom)
    }
}

/// The artwork, or the playing app's icon while there's none.
struct NowPlayingArtwork: View {
    @Environment(HomeStore.self) private var store
    var size: CGFloat
    var radius: CGFloat

    var body: some View {
        ZStack {
            if let art = store.nowPlayingArt {
                Image(uiImage: art)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(.rect(cornerRadius: radius))
                    .transition(.opacity)
            } else if let pkg = store.nowPlaying?.package {
                AppIcon(app: TVCatalog.app(for: pkg), size: size, image: store.appIcons[pkg], glow: false)
            } else {
                RoundedRectangle(cornerRadius: radius)
                    .fill(.white.opacity(0.12))
                    .overlay {
                        Image(systemName: "tv")
                            .font(.system(size: size * 0.45))
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Full player

struct PlayerView: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Where the finger is while scrubbing (seconds).
    @State private var scrub: Double?

    var body: some View {
        let np = store.nowPlaying
        GeometryReader { geo in
            VStack(spacing: 0) {
                Capsule()
                    .fill(.white.opacity(0.35))
                    .frame(width: 40, height: 5)
                    .padding(.top, 8)

                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.headline)
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .glassCircle(interactive: true)
                    Spacer()
                    if let pkg = np?.package {
                        HStack(spacing: 8) {
                            AppIcon(app: TVCatalog.app(for: pkg), size: 22, image: store.appIcons[pkg], glow: false)
                            Text(TVCatalog.name(for: pkg))
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                        }
                        .padding(.leading, 6)
                        .padding(.trailing, 12)
                        .frame(height: 34)
                        .glassCapsule()
                    }
                    Spacer()
                    Color.clear.frame(width: 40, height: 40)
                }
                .padding(.top, 6)

                Spacer(minLength: 16)
                artwork(width: geo.size.width - 48)
                Spacer(minLength: 16)

                VStack(alignment: .leading, spacing: 4) {
                    Text(np?.title ?? "Not Playing")
                        .font(.title3.weight(.bold))
                        .lineLimit(2)
                    if let artist = np?.artist {
                        Text(artist)
                            .font(.body)
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.snappy, value: np?.title)

                if let np, np.durationMs > 0 {
                    scrubber(np)
                        .padding(.top, 22)
                }

                controls(np)
                    .padding(.top, 26)

                volume
                    .padding(.top, 26)
                    .padding(.bottom, 12)
            }
            .padding(.horizontal, 24)
            .foregroundStyle(.white)
        }
        .background { background }
        .contentShape(.rect)
        // Swipe down anywhere (the zoom also lets you drag the whole player down).
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { v in
                    if v.translation.height > 110, abs(v.translation.width) < v.translation.height {
                        dismiss()
                    }
                }
        )
        .onChange(of: store.nowPlaying == nil) { _, gone in
            if gone { dismiss() }
        }
    }

    // MARK: Pieces

    @ViewBuilder private func artwork(width: CGFloat) -> some View {
        let playing = store.nowPlaying?.isPlaying ?? false
        Group {
            if let art = store.nowPlayingArt {
                let ratio = art.size.width / max(art.size.height, 1)
                Image(uiImage: art)
                    .resizable()
                    .aspectRatio(ratio, contentMode: .fit)
                    .frame(maxWidth: width)
                    .clipShape(.rect(cornerRadius: 22))
                    .overlay {
                        RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.15), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.45), radius: 30, y: 18)
            } else {
                ZStack {
                    if let pkg = store.nowPlaying?.package {
                        AppIcon(app: TVCatalog.app(for: pkg), size: width * 0.4, image: store.appIcons[pkg])
                    } else {
                        Image(systemName: "tv")
                            .font(.system(size: 70, weight: .light))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                .frame(width: width, height: width * 0.75)
                .glassCard(28)
            }
        }
        .scaleEffect(playing ? 1 : 0.9)
        .animation(.spring(duration: 0.5, bounce: 0.3), value: playing)
        .transition(.opacity)
    }

    private func scrubber(_ np: NowPlaying) -> some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = max(np.duration, 1)
            let position = scrub ?? np.position(at: context.date)
            let fraction = min(max(position / duration, 0), 1)
            VStack(spacing: 8) {
                GeometryReader { g in
                    let h: CGFloat = scrub == nil ? 7 : 12
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.22))
                        Capsule().fill(.white)
                            .frame(width: max(h, g.size.width * fraction))
                    }
                    .frame(height: h)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                guard np.canSeek else { return }
                                if scrub == nil { Haptics.soft() }
                                scrub = min(max(v.location.x / g.size.width, 0), 1) * duration
                            }
                            .onEnded { _ in
                                guard let target = scrub else { return }
                                store.seek(to: target)
                                Haptics.rigid()
                                scrub = nil
                            }
                    )
                    .animation(.snappy(duration: 0.2), value: scrub == nil)
                }
                .frame(height: 24)

                HStack {
                    Text(Self.time(position))
                    Spacer()
                    Text("-" + Self.time(max(0, duration - position)))
                }
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.white.opacity(scrub == nil ? 0.6 : 0.95))
            }
        }
    }

    private func controls(_ np: NowPlaying?) -> some View {
        HStack {
            circleButton("backward.fill", size: 54, enabled: np?.canGoBack ?? false) { store.media(.previous) }
            Spacer()
            circleButton("gobackward.10", size: 54, enabled: np != nil) { store.skip(by: -10) }
            Spacer()
            Button {
                store.togglePlayback()
            } label: {
                Image(systemName: np?.isPlaying == true ? "pause.fill" : "play.fill")
                    .font(.system(size: 34, weight: .bold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 80, height: 80)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassCircle(tint: .white.opacity(0.12), interactive: true)
            .disabled(np == nil)
            Spacer()
            circleButton("goforward.10", size: 54, enabled: np != nil) { store.skip(by: 10) }
            Spacer()
            circleButton("forward.fill", size: 54, enabled: np?.canSkip ?? false) { store.media(.next) }
        }
    }

    private var volume: some View {
        HStack(spacing: 0) {
            volumeButton("speaker.slash.fill", .mute)
            Divider().frame(height: 22).overlay(.white.opacity(0.2))
            volumeButton("speaker.minus.fill", .volumeDown)
            Divider().frame(height: 22).overlay(.white.opacity(0.2))
            volumeButton("speaker.plus.fill", .volumeUp)
        }
        .frame(height: 52)
        .glassCapsule()
    }

    private func volumeButton(_ symbol: String, _ key: FireKey) -> some View {
        Button {
            if let tv = store.selectedTV { store.sendKey(tv, key) }
        } label: {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(key == .mute ? .disabled : .enabled)
    }

    private func circleButton(_ symbol: String, size: CGFloat, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.36, weight: .semibold))
                .frame(width: size, height: size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassCircle(interactive: true)
        .opacity(enabled ? 1 : 0.35)
        .disabled(!enabled)
    }

    @ViewBuilder private var background: some View {
        ZStack {
            if let art = store.nowPlayingArt {
                Image(uiImage: art)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 70)
                    .saturation(1.5)
                    .scaleEffect(1.4)
                    .transition(.opacity)
                LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
            } else {
                WallpaperView(dim: 0.5)
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: store.nowPlayingArt)
    }

    static func time(_ seconds: Double) -> String {
        let s = Int(seconds.rounded(.down))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}
