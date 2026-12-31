import Foundation

/// A room's saved light state as plain values (from `RoomLights`), for `RoomLightsLogic`.
nonisolated struct SavedState: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var isOn: Bool
        var brightness: Int?
    }

    var entries: [String: Entry] = [:]
    var excludedLightIDs: Set<String> = []
    /// Lights not counted by default (an outlet) that were added to the room's lights.
    var includedLightIDs: Set<String> = []

    var hasSavedLights: Bool { !entries.isEmpty }
}

/// Which of a room's lights were on, and at what level, when the room was turned off from the
/// app while only some were on (12d). The next On brings back exactly these; lights that were
/// off stay off. Kept until a light in the room is on again.
nonisolated struct RoomLightRestore: Codable, Equatable, Sendable {
    struct Light: Codable, Equatable, Sendable {
        var channelID: String
        /// nil for a light with no level.
        var level: Int?
    }

    var lights: [Light]
}

/// What the Lights header and its button write, worked out from the room's lights and its saved state.
/// Pure, so it's tested without HomeKit.
nonisolated enum RoomLightsLogic {
    /// The lights that count as the room's lights (B7): the ones counted by default and not
    /// left out, and the others that were added.
    static func included(_ lights: [Device], _ saved: SavedState) -> [Device] {
        lights.filter { isIncluded($0, saved) }
    }

    /// By the row's own ID, or by what item 1 stored for the accessories it came from: left out
    /// when all of them were, added when any was.
    static func isIncluded(_ light: Device, _ saved: SavedState) -> Bool {
        let sources = light.sourceAccessoryIDs
        if light.roomLightByDefault {
            let excluded = saved.excludedLightIDs.contains(light.id)
                || (!sources.isEmpty && sources.allSatisfy(saved.excludedLightIDs.contains))
            return !excluded
        }
        return saved.includedLightIDs.contains(light.id) || sources.contains(where: saved.includedLightIDs.contains)
    }

    /// "5 of 6 on": included lights, a light on when any of its channels is on, unreachable ones
    /// counted as they last read.
    static func summary(_ lights: [Device], _ saved: SavedState) -> (on: Int, total: Int) {
        let rows = included(lights, saved)
        return (rows.filter(\.isOn).count, rows.count)
    }

    /// The Lights header's dots (A5): one per counted row, in order, lit when it responds and is
    /// on. A service group's row counts once.
    static func dots(_ lights: [Device], _ saved: SavedState) -> [Bool] {
        included(lights, saved).map { $0.reachable && $0.isOn }
    }

    /// Whether the header button is All Off (any counted light that responds is on) or On. An
    /// unreachable light's last reading doesn't count, since Off couldn't reach it.
    static func isOn(_ lights: [Device], _ saved: SavedState) -> Bool {
        included(lights, saved).contains { $0.reachable && $0.isOn }
    }

    /// On (B4, B5): the saved state where there is one; a light with no saved entry turns on at
    /// its last brightness.
    static func turnOn(_ lights: [Device], _ saved: SavedState) -> [ChannelWrite] {
        scaled(lights, saved, by: 1)
    }

    /// On with a remembered mix (12d): each remembered channel that's still one of the room's
    /// lights back on at its level times `scale`; the others left off. With none of them left,
    /// On as usual.
    static func restore(_ lights: [Device], _ saved: SavedState, _ restore: RoomLightRestore, scale: Double = 1) -> [ChannelWrite] {
        let channels = included(lights, saved).flatMap(\.channels)
        let writes = restore.lights.compactMap { remembered -> ChannelWrite? in
            guard let channel = channels.first(where: { $0.id == remembered.channelID }) else { return nil }
            let level = channel.level != nil ? remembered.level.map { scaledLevel($0, scale) } : nil
            return ChannelWrite(channelID: channel.id, on: true, level: level)
        }
        guard !writes.isEmpty else { return scaled(lights, saved, by: scale, levelUnsaved: scale < 1) }
        return writes
    }

    /// What to remember when the room is turned off: the responding channels that are on, with
    /// their levels, if only some of the room's lights are on; nil otherwise (all on goes back to
    /// the saved state or last brightness, as before).
    static func remember(_ lights: [Device], _ saved: SavedState, reachable: (Channel) -> Bool) -> RoomLightRestore? {
        let channels = included(lights, saved).flatMap(\.channels)
        let on = channels.filter { $0.isOn && reachable($0) }
        guard !on.isEmpty, on.count < channels.count else { return nil }
        return RoomLightRestore(lights: on.map { .init(channelID: $0.id, level: $0.level) })
    }

    /// Off: every included light's channels off.
    static func turnOff(_ lights: [Device], _ saved: SavedState) -> [ChannelWrite] {
        included(lights, saved).flatMap { light in
            light.channels.map { ChannelWrite(channelID: $0.id, on: false, level: nil) }
        }
    }

    /// The slider at `scale` (0…1). At 0 the room turns off. With the room off, it turns on as On
    /// does, each saved brightness times `scale`, and a dimmable light with no saved entry at
    /// `scale`, as it would be with the room on. With the room on, it changes only the lights that are on, so a light turned off
    /// by hand stays off: a saved light to its saved brightness times `scale`, any other dimmable
    /// light to `scale`. Levels never go below 1% (0% reads as off).
    /// With a remembered mix (12d) and the room off, the slider brings back that mix at `scale`.
    static func slide(_ lights: [Device], _ saved: SavedState, to scale: Double, restoring restore: RoomLightRestore? = nil) -> [ChannelWrite] {
        let scale = min(max(scale, 0), 1)
        guard scale > 0 else { return turnOff(lights, saved) }
        guard isOn(lights, saved) else {
            if let restore { return self.restore(lights, saved, restore, scale: scale) }
            return scaled(lights, saved, by: scale, levelUnsaved: true)
        }
        return included(lights, saved).flatMap { light in
            light.channels.compactMap { channel -> ChannelWrite? in
                guard channel.isOn, channel.level != nil else { return nil }
                if let entry = saved.entries[channel.id], entry.isOn, let brightness = entry.brightness {
                    return ChannelWrite(channelID: channel.id, on: true, level: scaledLevel(brightness, scale))
                }
                return ChannelWrite(channelID: channel.id, on: true, level: scaledLevel(100, scale))
            }
        }
    }

    /// Where the slider sits now: with a saved state, the largest current ÷ saved brightness among
    /// lights that are on and saved on with a level; with none, the brightest dimmable light
    /// that's on. 0 when the room is off.
    static func currentScale(_ lights: [Device], _ saved: SavedState) -> Double {
        let channels = included(lights, saved).filter(\.reachable).flatMap(\.channels).filter(\.isOn)
        guard !channels.isEmpty else { return 0 }
        var best = 0.0
        for channel in channels {
            guard let level = channel.level else { continue }
            if let entry = saved.entries[channel.id] {
                if entry.isOn, let savedLevel = entry.brightness, savedLevel > 0 {
                    best = max(best, Double(level) / Double(savedLevel))
                }
            } else if !saved.hasSavedLights {
                best = max(best, Double(level) / 100)
            }
        }
        // On lights with no level to read (a relay) still mean the room is on.
        return best > 0 ? min(best, 1) : 1
    }

    /// Each included channel to its saved state with its brightness times `scale`; a channel with
    /// no saved entry on at its last brightness, or at `scale` when `levelUnsaved`.
    private static func scaled(_ lights: [Device], _ saved: SavedState, by scale: Double, levelUnsaved: Bool = false) -> [ChannelWrite] {
        included(lights, saved).flatMap { light in
            light.channels.map { channel -> ChannelWrite in
                let dimmable = channel.level != nil
                if let entry = saved.entries[channel.id] {
                    guard entry.isOn else { return ChannelWrite(channelID: channel.id, on: false, level: nil) }
                    let level = dimmable ? entry.brightness.map { scaledLevel($0, scale) } : nil
                    return ChannelWrite(channelID: channel.id, on: true, level: level)
                }
                let level = dimmable && levelUnsaved ? scaledLevel(100, scale) : nil
                return ChannelWrite(channelID: channel.id, on: true, level: level)
            }
        }
    }

    /// `level` × `scale`, rounded, never below 1% (a light at 0% reads as off).
    static func scaledLevel(_ level: Int, _ scale: Double) -> Int {
        max(1, min(100, Int((Double(level) * scale).rounded())))
    }
}
