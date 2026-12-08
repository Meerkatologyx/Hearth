import SwiftUI

@main
struct HearthApp: App {
    @State private var store = HomeStore.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    /// The Siri Remote symbol (clickpad remote), with older names as fallbacks.
    static let remoteSymbol = ["appletvremote.gen4.fill", "appletvremote.gen3.fill", "av.remote.fill"]
        .first { UIImage(systemName: $0) != nil } ?? "av.remote.fill"

    @Environment(HomeStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var store = store
        TabView(selection: $store.selectedTab) {
            Tab("Home", systemImage: "house.fill", value: AppTab.home) {
                HomeView()
            }
            Tab("Remote", systemImage: Self.remoteSymbol, value: AppTab.remote) {
                RemoteView()
            }
            Tab("Settings", systemImage: "gearshape.fill", value: AppTab.settings) {
                SettingsView()
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .modifier(NowPlayingAccessory())
        .overlay(alignment: .top) { ToastView() }
        .task { await store.start() }
        .onChange(of: scenePhase) { _, phase in
            store.isActive = phase == .active
            if phase == .active {
                Task { await store.refreshAll(cloud: true) }
            }
        }
    }
}
