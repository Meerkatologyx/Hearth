import AppIntents
import SwiftUI

// Shortcuts and Siri: turn accessories on/off, press the Bot, run scenes, all off.
// Everything runs without opening Hearth.

// MARK: - Entities

/// An accessory that can be switched (everything except sensors).
struct DeviceEntity: AppEntity {
    let id: UUID
    let name: String
    let kind: DeviceKind

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Accessory"
    static var defaultQuery = DeviceQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(kind.label)", image: .init(systemName: kind.symbol(on: true)))
    }

    init(_ d: Device) {
        id = d.id
        name = d.name
        kind = d.kind
    }
}

struct DeviceQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [DeviceEntity] {
        Self.all().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [DeviceEntity] {
        Self.all().filter { matches($0.name, string) }
    }

    func suggestedEntities() async throws -> [DeviceEntity] { Self.all() }

    static func all() -> [DeviceEntity] {
        Persistence.load().devices.filter { $0.kind.isToggleable }.map(DeviceEntity.init)
    }
}

/// A SwitchBot Bot.
struct BotEntity: AppEntity {
    let id: UUID
    let name: String

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Bot"
    static var defaultQuery = BotQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", image: .init(systemName: "hand.point.up.left.fill"))
    }
}

struct BotQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [BotEntity] {
        Self.all().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [BotEntity] {
        Self.all().filter { matches($0.name, string) }
    }

    func suggestedEntities() async throws -> [BotEntity] { Self.all() }

    static func all() -> [BotEntity] {
        Persistence.load().devices.filter { d in
            if d.kind == .bot { return true }
            if case .switchbotBLE = d.source { return true }
            return false
        }
        .map { BotEntity(id: $0.id, name: $0.name) }
    }
}

/// One of the scenes made in Hearth.
struct SceneEntity: AppEntity {
    let id: UUID
    let name: String
    let icon: String

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Scene"
    static var defaultQuery = SceneQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", image: .init(systemName: icon))
    }
}

struct SceneQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [SceneEntity] {
        Self.all().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [SceneEntity] {
        Self.all().filter { matches($0.name, string) }
    }

    func suggestedEntities() async throws -> [SceneEntity] { Self.all() }

    static func all() -> [SceneEntity] {
        Persistence.load().scenes.map { SceneEntity(id: $0.id, name: $0.name, icon: $0.icon) }
    }
}

/// Loose name match for Siri ("the big light" finds "Big Light").
private func matches(_ name: String, _ query: String) -> Bool {
    func clean(_ s: String) -> String {
        var t = s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["the ", "my "] where t.hasPrefix(prefix) { t.removeFirst(prefix.count) }
        return t
    }
    let n = clean(name), q = clean(query)
    return q.isEmpty || n.contains(q) || q.contains(n)
}

enum PowerAction: String, AppEnum {
    case on, off, toggle

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Action"
    static var caseDisplayRepresentations: [PowerAction: DisplayRepresentation] = [
        .on: "Turn On",
        .off: "Turn Off",
        .toggle: "Toggle",
    ]
}

// MARK: - Helpers

@MainActor
private func resolve(_ entity: DeviceEntity) throws -> Device {
    guard let d = HomeStore.shared.device(entity.id) else {
        throw HomeStore.ActionFailure(message: "\(entity.name) isn't in Hearth anymore.")
    }
    return d
}

private func report(_ failed: [String], done: String) -> String {
    guard !failed.isEmpty else { return done }
    return done + " " + ListFormatter.localizedString(byJoining: failed) + " didn't respond."
}

// MARK: - Intents

struct SetDeviceIntent: AppIntent {
    static var title: LocalizedStringResource = "Control Accessory"
    static var description = IntentDescription("Turns a Hearth accessory on or off, or toggles it.")
    static var openAppWhenRun = false

    @Parameter(title: "Action", default: .on)
    var action: PowerAction

    @Parameter(title: "Accessory")
    var device: DeviceEntity

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$action) \(\.$device)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let d = try resolve(device)
        let store = HomeStore.shared
        switch action {
        case .on:
            try await store.setPowerAndWait(d, true)
            return .result(dialog: "Turned on \(d.name).")
        case .off:
            try await store.setPowerAndWait(d, false)
            return .result(dialog: "Turned off \(d.name).")
        case .toggle:
            let on = try await store.toggleAndWait(d)
            return .result(dialog: "\(d.name) is \(on ? "on" : "off").")
        }
    }
}

struct TurnOnIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn On Accessory"
    static var description = IntentDescription("Turns a Hearth accessory on.")
    static var openAppWhenRun = false

    @Parameter(title: "Accessory")
    var device: DeviceEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Turn on \(\.$device)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let d = try resolve(device)
        try await HomeStore.shared.setPowerAndWait(d, true)
        return .result(dialog: "Turned on \(d.name).")
    }
}

struct TurnOffIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn Off Accessory"
    static var description = IntentDescription("Turns a Hearth accessory off.")
    static var openAppWhenRun = false

    @Parameter(title: "Accessory")
    var device: DeviceEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Turn off \(\.$device)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let d = try resolve(device)
        try await HomeStore.shared.setPowerAndWait(d, false)
        return .result(dialog: "Turned off \(d.name).")
    }
}

struct PressBotIntent: AppIntent {
    static var title: LocalizedStringResource = "Press Bot"
    static var description = IntentDescription("Presses a SwitchBot Bot.")
    static var openAppWhenRun = false

    @Parameter(title: "Bot")
    var bot: BotEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Press \(\.$bot)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let d = HomeStore.shared.device(bot.id) else {
            throw HomeStore.ActionFailure(message: "\(bot.name) isn't in Hearth anymore.")
        }
        try await HomeStore.shared.pressAndWait(d)
        return .result(dialog: "Pressed \(d.name).")
    }
}

struct RunSceneIntent: AppIntent {
    static var title: LocalizedStringResource = "Run Scene"
    static var description = IntentDescription("Runs one of your Hearth scenes.")
    static var openAppWhenRun = false

    @Parameter(title: "Scene")
    var scene: SceneEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$scene)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let s = HomeStore.shared.data.scenes.first(where: { $0.id == scene.id }) else {
            throw HomeStore.ActionFailure(message: "\(scene.name) isn't in Hearth anymore.")
        }
        let failed = await HomeStore.shared.runAndWait(s)
        return .result(dialog: "\(report(failed, done: "\(s.name) is set."))")
    }
}

struct AllOffIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn Everything Off"
    static var description = IntentDescription("Turns off lights, plugs, switches, the backlight and the TV. Fans are left alone.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let failed = await HomeStore.shared.allOffAndWait()
        return .result(dialog: "\(report(failed, done: "Everything's off."))")
    }
}

// MARK: - Siri

/// Phrases Siri knows without any setup (for example "Turn on Big Light in Hearth").
/// Shortcuts you make yourself can be run by saying their name to Siri.
struct HearthShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunSceneIntent(),
            phrases: [
                "Run \(\.$scene) in \(.applicationName)",
                "Set \(\.$scene) in \(.applicationName)",
                "Start \(\.$scene) with \(.applicationName)",
                "\(.applicationName) \(\.$scene)",
            ],
            shortTitle: "Run Scene",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: TurnOnIntent(),
            phrases: [
                "Turn on \(\.$device) in \(.applicationName)",
                "Turn on the \(\.$device) with \(.applicationName)",
                "\(.applicationName) turn on \(\.$device)",
            ],
            shortTitle: "Turn On",
            systemImageName: "power"
        )
        AppShortcut(
            intent: TurnOffIntent(),
            phrases: [
                "Turn off \(\.$device) in \(.applicationName)",
                "Turn off the \(\.$device) with \(.applicationName)",
                "\(.applicationName) turn off \(\.$device)",
            ],
            shortTitle: "Turn Off",
            systemImageName: "poweroff"
        )
        AppShortcut(
            intent: PressBotIntent(),
            phrases: [
                "Press \(\.$bot) in \(.applicationName)",
                "Press the \(\.$bot) with \(.applicationName)",
                "\(.applicationName) press \(\.$bot)",
            ],
            shortTitle: "Press Bot",
            systemImageName: "hand.point.up.left.fill"
        )
        AppShortcut(
            intent: AllOffIntent(),
            phrases: [
                "Turn everything off in \(.applicationName)",
                "\(.applicationName) all off",
                "Turn off everything with \(.applicationName)",
            ],
            shortTitle: "All Off",
            systemImageName: "moon.fill"
        )
    }

    static var shortcutTileColor: ShortcutTileColor = .orange
}
