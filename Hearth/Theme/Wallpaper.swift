import SwiftUI

/// Full-screen background behind every tab: an animated mesh gradient or the user's photo.
struct WallpaperView: View {
    @Environment(HomeStore.self) private var store
    var dim: Double = 0.22

    var body: some View {
        ZStack {
            if store.data.wallpaper == .photo, let image = store.wallpaperImage {
                GeometryReader { geo in
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
            } else {
                AnimatedMesh(palette: store.data.wallpaper.palette)
            }
            LinearGradient(
                colors: [.black.opacity(dim), .black.opacity(dim * 0.2), .black.opacity(dim * 1.8)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }
}

struct AnimatedMesh: View {
    let palette: [Color]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { context in
            mesh(time: Float(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000)))
        }
    }

    private func mesh(time t: Float) -> some View {
        let topX: Float = 0.5 + 0.18 * sin(t / 6.0)
        let leftY: Float = 0.5 + 0.14 * cos(t / 7.0)
        let midX: Float = 0.5 + 0.2 * sin(t / 5.0)
        let midY: Float = 0.5 + 0.16 * cos(t / 8.0)
        let rightY: Float = 0.5 + 0.14 * sin(t / 9.0)
        let bottomX: Float = 0.5 + 0.18 * cos(t / 6.5)
        let points: [SIMD2<Float>] = [
            SIMD2<Float>(0, 0), SIMD2<Float>(topX, 0), SIMD2<Float>(1, 0),
            SIMD2<Float>(0, leftY), SIMD2<Float>(midX, midY), SIMD2<Float>(1, rightY),
            SIMD2<Float>(0, 1), SIMD2<Float>(bottomX, 1), SIMD2<Float>(1, 1),
        ]
        let c = palette.count >= 4 ? palette : [Color.black, Color.blue, Color.purple, Color.teal]
        let colors: [Color] = [
            c[0], c[1], c[0],
            c[2], c[3], c[1],
            c[0], c[2], c[0],
        ]
        return MeshGradient(width: 3, height: 3, points: points, colors: colors)
    }
}

/// Small preview swatch used in the wallpaper picker.
struct WallpaperSwatch: View {
    let choice: WallpaperChoice
    var image: UIImage?
    var selected: Bool

    var body: some View {
        ZStack {
            if choice == .photo {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Color.white.opacity(0.08)
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.8))
                }
            } else {
                AnimatedMesh(palette: choice.palette)
            }
        }
        .frame(width: 92, height: 150)
        .clipShape(.rect(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .strokeBorder(selected ? Color.white : Color.white.opacity(0.15), lineWidth: selected ? 3 : 1)
        }
        .overlay(alignment: .bottom) {
            Text(choice.title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .glassCapsule()
                .padding(.bottom, 8)
        }
        .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
    }
}
