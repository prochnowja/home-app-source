import Foundation

/// The light row's level math (12d, light controls option A). Pure, so it's tested without HomeKit.
nonisolated enum LightLevels {
    /// How close to a multiple of 10 a drag sticks to it.
    static let stickiness = 3.0

    /// A raw drag position (0…100) as a level: within ±3 of a multiple of 10 it's that stop,
    /// otherwise the nearest whole percent. Never below 1% (0% reads as off) or above 100%.
    static func snap(_ raw: Double) -> Int {
        let clamped = min(max(raw, 1), 100)
        let stop = (clamped / 10).rounded() * 10
        if stop >= 10, abs(clamped - stop) <= stickiness { return Int(stop) }
        return max(1, min(100, Int(clamped.rounded())))
    }

    /// Whether a level sits on a stop, for the haptic when a drag lands on one.
    static func isStop(_ level: Int) -> Bool { level % 10 == 0 }

    /// The group row's level: its brightest member that's on; nil when none is on (or none dims).
    static func groupLevel(_ members: [Channel]) -> Int? {
        members.filter(\.isOn).compactMap(\.level).max()
    }

    /// Each dimmable member's share of the brightest, taken when a group drag starts so the
    /// members keep their relative levels for the whole drag.
    static func ratios(_ members: [Channel]) -> [String: Double] {
        let dimmable = members.filter { $0.level != nil }
        let lit = dimmable.filter(\.isOn)
        let basis = lit.isEmpty ? dimmable : lit
        let brightest = basis.compactMap(\.level).max() ?? 0
        guard brightest > 0 else { return Dictionary(uniqueKeysWithValues: basis.map { ($0.id, 1.0) }) }
        return Dictionary(uniqueKeysWithValues: basis.map { ($0.id, Double($0.level ?? brightest) / Double(brightest)) })
    }

    /// The group row set to `level`: the members in `ratios` (the dimmable ones that were on, or
    /// every dimmable one when none was) on at `level` × their share, never below 1%. The brightest
    /// lands on `level`. Members without a dimmer and members that were off stay as they are.
    static func groupWrites(_ ratios: [String: Double], to level: Int) -> [ChannelWrite] {
        ratios.keys.sorted().map { id in
            ChannelWrite(channelID: id, on: true, level: RoomLightsLogic.scaledLevel(level, ratios[id] ?? 1))
        }
    }
}
