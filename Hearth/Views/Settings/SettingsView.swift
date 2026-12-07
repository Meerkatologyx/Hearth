import SwiftUI
import PhotosUI

struct SettingsView: View {
    @Environment(HomeStore.self) private var store
    @State private var showAdd = false
    @State private var homeName = ""
    @State private var email = ""
    @State private var password = ""
    @State private var token = ""
    @State private var secret = ""
    @State private var goveeKey = ""
    @State private var photoItem: PhotosPickerItem?

    var body: some View {
        NavigationStack {
            Form {
                Section("Home") {
                    HStack {
                        Label("Name", systemImage: "house.fill")
                        TextField("My Home", text: $homeName)
                            .multilineTextAlignment(.trailing)
                            .onSubmit { saveName() }
                    }
                    Button {
                        showAdd = true
                    } label: {
                        Label("Add Accessories", systemImage: "plus.circle.fill")
                    }
                    LabeledContent {
                        Text("\(store.data.devices.count)")
                    } label: {
                        Label("Accessories", systemImage: "square.grid.2x2.fill")
                    }
                }

                Section("Wallpaper") {
                    ScrollView(.horizontal) {
                        HStack(spacing: 12) {
                            ForEach(WallpaperChoice.allCases.filter { $0 != .photo }) { choice in
                                Button {
                                    Haptics.tap()
                                    withAnimation(.easeInOut(duration: 0.5)) { store.setWallpaper(choice) }
                                } label: {
                                    WallpaperSwatch(choice: choice, selected: store.data.wallpaper == choice)
                                }
                                .buttonStyle(.plain)
                            }
                            let photo = store.wallpaperImage
                            let photoSelected = store.data.wallpaper == .photo
                            PhotosPicker(selection: $photoItem, matching: .images) {
                                WallpaperSwatch(choice: .photo, image: photo, selected: photoSelected)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 8)
                    }
                    .scrollIndicators(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                }

                Section {
                    TextField("Email", text: $email)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                    Button("Save TP-Link Login") {
                        store.saveTPLink(email: email, password: password)
                    }
                    .disabled(email.isEmpty || password.isEmpty)
                } header: {
                    Label("TP-Link (Kasa & Tapo)", systemImage: "powerplug.fill")
                } footer: {
                    Text("Tapo and newer Kasa devices need the same login you use in the Kasa or Tapo app. It's stored in your iPhone's Keychain and only used to talk to your devices on your Wi-Fi. Older Kasa plugs work without it.")
                }

                Section {
                    SecureField("Token", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Secret key", text: $secret)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Connect SwitchBot") {
                        store.saveSwitchBot(token: token, secret: secret)
                    }
                    .disabled(token.isEmpty || secret.isEmpty)
                } header: {
                    Label("SwitchBot", systemImage: "hand.point.up.left.fill")
                } footer: {
                    Text("In the SwitchBot app: Profile → Preferences → About → tap App Version 10 times → Developer Options. Copy the token and secret here. This is only needed for devices behind a SwitchBot Hub — Bots without a hub work over Bluetooth.")
                }

                Section {
                    SecureField("API key", text: $goveeKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Connect Govee") {
                        store.saveGovee(key: goveeKey)
                    }
                    .disabled(goveeKey.isEmpty)
                } header: {
                    Label("Govee", systemImage: "tv.inset.filled")
                } footer: {
                    Text("In the Govee Home app: Profile → ⚙︎ Settings → Apply for API Key. Govee emails you the key. Or skip the key: turn on LAN Control in the light's settings and add it by IP from Add Accessories → Add Manually.")
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Settings → My Fire TV → About → click the device name 7 times.")
                        Text("2. My Fire TV → Developer Options → ADB Debugging: ON.")
                        Text("3. Add it from Add Accessories, then choose Allow on the TV.")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    ForEach(store.tvs) { tv in
                        HStack {
                            Label(tv.name, systemImage: "tv.fill")
                            Spacer()
                            Text(store.tvConnection(tv).label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Label("Fire TV", systemImage: "av.remote.fill")
                }

                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                    LabeledContent("Build", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—")
                    if let last = store.lastRefresh {
                        LabeledContent("Last refresh", value: last.formatted(date: .omitted, time: .standard))
                    }
                } header: {
                    Text("About Hearth")
                }
            }
            .scrollContentBackground(.hidden)
            .background { WallpaperView(dim: 0.5) }
            .navigationTitle("Settings")
            .sheet(isPresented: $showAdd) { AddDevicesSheet() }
            .onAppear {
                homeName = store.data.homeName
                email = store.tpEmail
                password = store.tpPassword
                token = store.sbToken
                secret = store.sbSecret
                goveeKey = store.goveeKey
            }
            .onChange(of: homeName) { _, _ in saveName() }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        withAnimation(.easeInOut(duration: 0.5)) { store.setWallpaperPhoto(data) }
                    }
                    photoItem = nil
                }
            }
        }
    }

    private func saveName() {
        let trimmed = homeName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != store.data.homeName else { return }
        store.update { $0.homeName = trimmed }
    }
}
