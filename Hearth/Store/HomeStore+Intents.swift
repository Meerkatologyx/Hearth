import SwiftUI

/// Control that waits for the device to answer, for Shortcuts and Siri. These can run with
/// Hearth in the background (no screen, `start()` never ran), so they set up what they need.
extension HomeStore {
    struct ActionFailure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Everything a background run needs that the UI normally sets up.
    func prepareForBackground() async {
        await TPLinkService.shared.setCredentials(tpEmail, tpPassword)
    }

    /// Turns a device on or off and waits until it's done.
    func setPowerAndWait(_ d: Device, _ on: Bool) async throws {
        await prepareForBackground()
        if d.kind == .bot, state(d).isOn == nil {
            try await pressAndWait(d)
            return
        }
        do {
            try await DeviceIO.setPower(d, on: on, accounts: accounts)
        } catch {
            throw ActionFailure(message: "Couldn't reach \(d.name): \(error.localizedDescription)")
        }
        withAnimation(.snappy) {
            var s = state(d)
            s.isOn = on
            s.reachable = true
            s.pending = false
            states[d.id] = s
        }
    }

    /// Flips a device, checking first whether it's on.
    func toggleAndWait(_ d: Device) async throws -> Bool {
        await prepareForBackground()
        if d.kind == .bot, state(d).isOn == nil {
            try await pressAndWait(d)
            return true
        }
        await refresh([d], cloud: true)
        let on = !(state(d).isOn ?? false)
        try await setPowerAndWait(d, on)
        return on
    }

    /// Presses a SwitchBot Bot and waits for it.
    func pressAndWait(_ d: Device) async throws {
        do {
            if case .switchbotBLE(let id) = d.source {
                try await SwitchBotBLE.shared.send(.press, to: id)
            } else {
                try await DeviceIO.switchBotCommand(d, "press", switchBot: switchBot)
            }
        } catch {
            throw ActionFailure(message: "Couldn't press \(d.name): \(error.localizedDescription)")
        }
    }

    /// Runs one of Hearth's scenes. Returns the names of devices that didn't respond.
    func runAndWait(_ scene: HomeScene) async -> [String] {
        await prepareForBackground()
        var failed: [String] = []
        await withTaskGroup(of: String?.self) { group in
            for action in scene.actions {
                guard let d = device(action.deviceId) else { continue }
                group.addTask { @MainActor in
                    do {
                        try await self.setPowerAndWait(d, action.on)
                        return nil
                    } catch {
                        return d.name
                    }
                }
            }
            for await name in group {
                if let name { failed.append(name) }
            }
        }
        return failed
    }

    /// Same rule as the All Off button: lights, backlights, plugs, switches and TVs, never fans.
    func allOffAndWait() async -> [String] {
        await prepareForBackground()
        let targets = data.devices.filter { [.light, .backlight, .plug, .wallSwitch, .tv].contains($0.kind) }
        // A TV that's already asleep often doesn't answer; that's not worth reporting.
        let quietIfMissing = Set(targets.filter { $0.kind == .tv }.map { $0.id })
        var failed: [String] = []
        await withTaskGroup(of: String?.self) { group in
            for d in targets {
                group.addTask { @MainActor in
                    do {
                        try await self.setPowerAndWait(d, false)
                        return nil
                    } catch {
                        return quietIfMissing.contains(d.id) ? nil : d.name
                    }
                }
            }
            for await name in group {
                if let name { failed.append(name) }
            }
        }
        return failed
    }
}
