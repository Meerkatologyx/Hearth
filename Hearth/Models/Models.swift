import SwiftUI

enum DeviceKind: String, Codable, CaseIterable, Hashable {
    case light, backlight, plug, wallSwitch, bot, fan, curtain, sensor, lock, tv, irRemote, other

    var label: String {
        switch self {
        case .light: return "Light"
        case .backlight: return "Backlight"
        case .plug: return "Plug"
        case .wallSwitch: return "Switch"
        case .bot: return "Bot"
        case .fan: return "Fan"
        case .curtain: return "Shade"
        case .sensor: return "Sensor"
        case .lock: return "Lock"
        case .tv: return "TV"
        case .irRemote: return "IR Remote"
        case .other: return "Accessory"
        }
    }

    func symbol(on: Bool) -> String {
        switch self {
        case .light: return on ? "lightbulb.fill" : "lightbulb"
        case .backlight: return on ? "tv.inset.filled" : "tv"
        case .plug: return on ? "powerplug.fill" : "powerplug"
        case .wallSwitch: return on ? "lightswitch.on" : "lightswitch.off"
        case .bot: return "hand.point.up.left.fill"
        case .fan: return on ? "fan.fill" : "fan"
        case .curtain: return on ? "blinds.horizontal.open" : "blinds.horizontal.closed"
        case .sensor: return "thermometer.medium"
        case .lock: return on ? "lock.fill" : "lock.open.fill"
        case .tv: return on ? "tv.fill" : "tv"
        case .irRemote: return "av.remote.fill"
        case .other: return "switch.2"
        }
    }

    var tint: Color {
        switch self {
        case .light: return Color(hex: "#FFC53D")
        case .backlight: return Color(hex: "#FF5FA2")
        case .plug: return Color(hex: "#34D399")
        case .wallSwitch: return Color(hex: "#FF9F43")
        case .bot: return Color(hex: "#2DD4BF")
        case .fan: return Color(hex: "#60A5FA")
        case .curtain: return Color(hex: "#A78BFA")
        case .sensor: return Color(hex: "#38BDF8")
        case .lock: return Color(hex: "#4ADE80")
        case .tv: return Color(hex: "#5B8CFF")
        case .irRemote: return Color(hex: "#C084FC")
        case .other: return Color(hex: "#94A3B8")
        }
    }

    var isToggleable: Bool { self != .sensor }
}

enum DeviceSource: Codable, Hashable {
    case tplink(ip: String, proto: TPProtocol, childId: String?)
    case switchbot(id: String, type: String, infrared: Bool)
    case fireTV(ip: String)
    case switchbotBLE(id: UUID)
    case govee(sku: String, device: String)
    case goveeLAN(ip: String)
    case goveeBLE(id: UUID)

    var brand: String {
        switch self {
        case .tplink(_, let proto, _): return proto == .klapSmart ? "Tapo" : "Kasa"
        case .switchbot(_, _, let ir): return ir ? "SwitchBot IR" : "SwitchBot"
        case .fireTV: return "Fire TV"
        case .switchbotBLE: return "SwitchBot"
        case .govee, .goveeLAN, .goveeBLE: return "Govee"
        }
    }

    var address: String {
        switch self {
        case .tplink(let ip, _, let child): return child == nil ? ip : "\(ip) · outlet"
        case .switchbot(_, let type, _): return type.isEmpty ? "Cloud" : type
        case .fireTV(let ip): return ip
        case .switchbotBLE: return "Bluetooth"
        case .govee(let sku, _): return "\(sku) · Cloud"
        case .goveeLAN(let ip): return "\(ip) · LAN"
        case .goveeBLE: return "Bluetooth"
        }
    }
}

struct Device: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var kind: DeviceKind
    var source: DeviceSource
    var roomId: UUID?
    var isFavorite = false
    /// Hardware address (TP-Link). Lets Hearth find the device again when the router hands out a new IP.
    var mac: String?
}

struct Room: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var icon: String

    static let iconChoices = [
        "sofa.fill", "bed.double.fill", "fork.knife", "shower.fill", "desktopcomputer",
        "tv.fill", "gamecontroller.fill", "washer.fill", "car.fill", "tree.fill",
        "books.vertical.fill", "figure.run", "door.left.hand.open", "stairs", "lamp.floor.fill", "house.fill",
    ]
}

struct SceneAction: Codable, Hashable {
    var deviceId: UUID
    var on: Bool
}

struct HomeScene: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var icon: String
    var colorHex: String
    var actions: [SceneAction]

    var color: Color { Color(hex: colorHex) }

    static let iconChoices = [
        "sun.max.fill", "moon.stars.fill", "sparkles", "film.fill", "cup.and.saucer.fill",
        "bed.double.fill", "figure.walk.arrival", "figure.walk.departure", "party.popper.fill", "book.fill",
        "gamecontroller.fill", "leaf.fill",
    ]
    static let colorChoices = ["#FFB340", "#7C6CFF", "#FF5E7E", "#34D399", "#38BDF8", "#F472B6", "#A3E635", "#FB923C"]
}

/// Live state; never persisted.
struct DeviceState: Equatable {
    var isOn: Bool?
    var brightness: Int?
    var position: Int?
    var temperature: Double?
    var humidity: Int?
    var battery: Int?
    var detail: String?
    var reachable = true
    var pending = false
}

enum DeviceCategory: String, CaseIterable, Identifiable {
    case lights, power, climate, shades, security, media

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lights: return "Lights"
        case .power: return "Power"
        case .climate: return "Climate"
        case .shades: return "Shades"
        case .security: return "Security"
        case .media: return "Media"
        }
    }

    var symbol: String {
        switch self {
        case .lights: return "lightbulb.fill"
        case .power: return "bolt.fill"
        case .climate: return "thermometer.medium"
        case .shades: return "blinds.horizontal.closed"
        case .security: return "lock.fill"
        case .media: return "tv.fill"
        }
    }

    var tint: Color {
        switch self {
        case .lights: return DeviceKind.light.tint
        case .power: return DeviceKind.plug.tint
        case .climate: return DeviceKind.sensor.tint
        case .shades: return DeviceKind.curtain.tint
        case .security: return DeviceKind.lock.tint
        case .media: return DeviceKind.tv.tint
        }
    }

    func includes(_ kind: DeviceKind) -> Bool {
        switch self {
        case .lights: return kind == .light || kind == .backlight
        case .power: return [.plug, .wallSwitch, .bot, .fan, .other].contains(kind)
        case .climate: return kind == .sensor
        case .shades: return kind == .curtain
        case .security: return kind == .lock
        case .media: return kind == .tv || kind == .irRemote
        }
    }
}

enum WallpaperChoice: String, Codable, CaseIterable, Identifiable {
    case aurora, lagoon, sunset, forest, ember, orchid, midnight, photo

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photo: return "Photo"
        default: return rawValue.capitalized
        }
    }

    /// Four colours that drive the animated mesh background.
    var palette: [Color] {
        let hexes: [String]
        switch self {
        case .aurora: hexes = ["#0B1030", "#14806F", "#5B2A9E", "#1FB5A8"]
        case .lagoon: hexes = ["#03192B", "#0E7490", "#1D4ED8", "#22D3EE"]
        case .sunset: hexes = ["#24081F", "#C2410C", "#BE185D", "#F59E0B"]
        case .forest: hexes = ["#0A1A12", "#1F5C3F", "#4D7C5A", "#9BC28A"]
        case .ember: hexes = ["#140808", "#7F1D1D", "#EA580C", "#FBBF24"]
        case .orchid: hexes = ["#120A26", "#7E22CE", "#DB2777", "#818CF8"]
        case .midnight: hexes = ["#04050A", "#1E1B4B", "#312E81", "#0F2747"]
        case .photo: hexes = ["#0B1030", "#14806F", "#5B2A9E", "#1FB5A8"]
        }
        return hexes.map { Color(hex: $0) }
    }
}

struct HomeData: Codable {
    var homeName = "My Home"
    var rooms: [Room] = [
        Room(name: "Living Room", icon: "sofa.fill"),
        Room(name: "Bedroom", icon: "bed.double.fill"),
        Room(name: "Kitchen", icon: "fork.knife"),
    ]
    var devices: [Device] = []
    var scenes: [HomeScene] = []
    var wallpaper: WallpaperChoice = .aurora
    var selectedTV: UUID?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fresh = HomeData()
        homeName = try c.decodeIfPresent(String.self, forKey: .homeName) ?? fresh.homeName
        rooms = try c.decodeIfPresent([Room].self, forKey: .rooms) ?? fresh.rooms
        devices = try c.decodeIfPresent([Device].self, forKey: .devices) ?? []
        scenes = try c.decodeIfPresent([HomeScene].self, forKey: .scenes) ?? []
        wallpaper = try c.decodeIfPresent(WallpaperChoice.self, forKey: .wallpaper) ?? .aurora
        selectedTV = try c.decodeIfPresent(UUID.self, forKey: .selectedTV)
    }
}

/// Something the network scan or SwitchBot import found.
struct Discovered: Identifiable, Hashable {
    var id: String
    var name: String
    var subtitle: String
    var kind: DeviceKind
    var source: DeviceSource?
    var note: String?
    var mac: String?
}
