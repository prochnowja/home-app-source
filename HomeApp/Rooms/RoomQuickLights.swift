/// Resolves the arranged rows to their individual channels. A group's row is marked
/// unreachable if any member fails, but its responding members can still be controlled.
struct RoomQuickLights {
    let lights: [Device]
    let saved: SavedState
    let sourceByChannel: [String: Device]

    init(lights: [Device], saved: SavedState, sources: [Device]) {
        self.lights = lights
        self.saved = saved
        sourceByChannel = Dictionary(sources.flatMap { device in
            device.channels.map { ($0.id, device) }
        }, uniquingKeysWith: { first, _ in first })
    }

    enum Status: Equatable {
        case unavailable, off, mixed, on

        var litBulbs: Int {
            switch self {
            case .unavailable, .off: 0
            case .mixed: 1
            case .on: 3
            }
        }
    }

    var status: Status {
        let included = RoomLightsLogic.included(lights, saved)
        let responding = included.compactMap { light -> Device? in
            var light = light
            light.channels.removeAll { sourceByChannel[$0.id]?.reachable != true }
            guard !light.channels.isEmpty else { return nil }
            light.reachable = true
            return light
        }
        guard !responding.isEmpty else { return .unavailable }
        guard RoomLightsLogic.isOn(responding, saved) else { return .off }
        let onCount = responding.flatMap(\.channels).filter(\.isOn).count
        return onCount == included.flatMap(\.channels).count ? .on : .mixed
    }

    /// On brings back a remembered mix when there is one (12d), else the saved state.
    func toggleWrites(restoring restore: RoomLightRestore? = nil) -> [ChannelWrite] {
        switch status {
        case .unavailable: []
        case .off: restore.map { RoomLightsLogic.restore(lights, saved, $0) } ?? RoomLightsLogic.turnOn(lights, saved)
        case .mixed, .on: RoomLightsLogic.turnOff(lights, saved)
        }
    }

    var toggleWrites: [ChannelWrite] { toggleWrites() }

    /// What a toggle should remember: the mix that's on, when it turns a mixed room off.
    var restoreOnOff: RoomLightRestore? {
        guard status == .mixed else { return nil }
        return RoomLightsLogic.remember(lights, saved) { sourceByChannel[$0.id]?.reachable == true }
    }
}
