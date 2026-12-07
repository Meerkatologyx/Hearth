import SwiftUI

struct RoomsView: View {
    @Environment(HomeStore.self) private var store
    @State private var editingRoom: Room?
    @State private var addingRoom = false

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(store.data.rooms) { room in
                        NavigationLink(value: room.id) {
                            RoomCard(room: room)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Edit Room", systemImage: "pencil") { editingRoom = room }
                            Button("Delete Room", systemImage: "trash", role: .destructive) { store.deleteRoom(room) }
                        }
                    }
                    Button {
                        addingRoom = true
                    } label: {
                        VStack(spacing: 10) {
                            Image(systemName: "plus")
                                .font(.title.weight(.semibold))
                            Text("Add Room")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: .infinity, minHeight: 150)
                        .contentShape(.rect(cornerRadius: 30))
                    }
                    .buttonStyle(.plain)
                    .glassCard(30, interactive: true)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .background { WallpaperView() }
            .navigationTitle("Rooms")
            .navigationDestination(for: UUID.self) { id in
                RoomDetailView(roomId: id)
            }
            .sheet(item: $editingRoom) { room in
                RoomEditorSheet(room: room, isNew: false)
            }
            .sheet(isPresented: $addingRoom) {
                RoomEditorSheet(room: Room(name: "", icon: "sofa.fill"), isNew: true)
            }
        }
    }
}

private struct RoomCard: View {
    @Environment(HomeStore.self) private var store
    let room: Room

    var body: some View {
        let devices = store.devices(in: room.id)
        let onCount = devices.filter { store.isOn($0) && $0.kind != .sensor && $0.kind != .lock }.count
        let temp = devices.compactMap { store.state($0).temperature }.first

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                IconBadge(symbol: room.icon, tint: Color(hex: "#7CC4FF"), active: onCount > 0, size: 46)
                Spacer()
                if let temp {
                    Text(Measurement(value: temp, unit: UnitTemperature.celsius)
                        .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0)))))
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .glassCapsule()
                }
            }
            Spacer(minLength: 18)
            Text(room.name)
                .font(.headline)
                .lineLimit(1)
            Text(devices.isEmpty ? "No accessories" : (onCount > 0 ? "\(onCount) on · \(devices.count) total" : "\(devices.count) accessories"))
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.65))
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .leading)
        .glassCard(30, tint: onCount > 0 ? Color(hex: "#7CC4FF").opacity(0.18) : nil, interactive: true)
    }
}

struct RoomDetailView: View {
    @Environment(HomeStore.self) private var store
    let roomId: UUID
    @State private var detail: Device?
    @State private var assigning = false

    var body: some View {
        let room = store.room(roomId)
        let devices = store.devices(in: roomId)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if devices.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: room?.icon ?? "square.dashed")
                            .font(.system(size: 40))
                        Text("No accessories here yet")
                            .font(.headline)
                        Button("Add Accessories to Room") { assigning = true }
                            .buttonStyle(.glassProminent)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(30)
                    .glassCard(30)
                } else {
                    DeviceGrid(devices: devices) { detail = $0 }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .background { WallpaperView() }
        .navigationTitle(room?.name ?? "Room")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Choose Accessories", systemImage: "checklist") { assigning = true }
                    Button("Turn All On", systemImage: "sun.max.fill") {
                        for d in devices where [.light, .backlight, .plug, .wallSwitch, .fan].contains(d.kind) && !store.isOn(d) {
                            store.setPower(d, true)
                        }
                    }
                    Button("Turn All Off", systemImage: "moon.fill") {
                        for d in devices where [.light, .backlight, .plug, .wallSwitch, .fan, .tv].contains(d.kind) && store.isOn(d) {
                            store.setPower(d, false)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
            }
        }
        .sheet(item: $detail) { DeviceDetailSheet(deviceId: $0.id) }
        .sheet(isPresented: $assigning) { AssignDevicesSheet(roomId: roomId) }
    }
}

private struct AssignDevicesSheet: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let roomId: UUID

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.data.devices) { device in
                    let inRoom = device.roomId == roomId
                    Button {
                        store.setRoom(device, inRoom ? nil : roomId)
                    } label: {
                        HStack(spacing: 12) {
                            IconBadge(symbol: device.kind.symbol(on: true), tint: device.kind.tint, active: true, size: 32)
                            VStack(alignment: .leading) {
                                Text(device.name).foregroundStyle(.white)
                                if let other = store.room(device.roomId), !inRoom {
                                    Text("In \(other.name)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: inRoom ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(inRoom ? Color.accentColor : Color.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Choose Accessories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct RoomEditorSheet: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var room: Room
    let isNew: Bool

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    IconBadge(symbol: room.icon, tint: Color(hex: "#7CC4FF"), active: true, size: 80)
                        .padding(.top, 10)
                    TextField("Room name", text: $room.name)
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 14)
                        .glassCapsule()
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(Room.iconChoices, id: \.self) { icon in
                            Button {
                                room.icon = icon
                            } label: {
                                Image(systemName: icon)
                                    .font(.title3)
                                    .foregroundStyle(.white)
                                    .frame(width: 62, height: 62)
                            }
                            .buttonStyle(.plain)
                            .glassCircle(tint: room.icon == icon ? Color.accentColor.opacity(0.7) : nil, interactive: true)
                        }
                    }
                }
                .padding(20)
            }
            .navigationTitle(isNew ? "New Room" : "Edit Room")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if isNew {
                            store.addRoom(name: room.name, icon: room.icon)
                        } else {
                            store.updateRoom(room)
                        }
                        dismiss()
                    }
                    .disabled(room.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.large])
    }
}
