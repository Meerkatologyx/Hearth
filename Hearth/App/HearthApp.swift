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
    @Environment(HomeStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var store = store
        TabView(selection: $store.selectedTab) {
            Tab("Home", systemImage: "house.fill", value: AppTab.home) {
                HomeView()
            }
            Tab("Rooms", systemImage: "square.grid.2x2.fill", value: AppTab.rooms) {
                RoomsView()
            }
            Tab("Remote", systemImage: "av.remote.fill", value: AppTab.remote) {
                RemoteView()
            }
            Tab("Settings", systemImage: "gearshape.fill", value: AppTab.settings) {
                SettingsView()
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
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
