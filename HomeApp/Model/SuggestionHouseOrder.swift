import Foundation

// W1 - Whole-House Suggestion Queue: which rooms are checked, in what order, and why the others
// aren't (Q10, Q11). Pure, from the usage alone; the model has no say in it.

nonisolated enum SuggestionHouseOrder {
    struct Room: Equatable, Sendable {
        var id: String
        var hasSensor = true
        /// Its lights, by the IDs their usage goes by.
        var lights: [String]
        /// Its fans, the same way (W3, K2).
        var fans: [String] = []
    }

    enum Skip: Equatable, Sendable {
        case noSensor
        /// The most any of its lights has, in seconds.
        case short(Int)
        case noUsage
        case nothingLeftOn

        var text: String {
            switch self {
            case .noSensor: String(localized: "No occupancy sensor")
            case .short(let seconds): String(localized: "Only \(UsageText.duration(seconds)) recorded")
            case .noUsage: String(localized: "No usage found")
            case .nothingLeftOn: String(localized: "Nothing left on")
            }
        }
    }

    struct Skipped: Equatable, Sendable {
        var id: String
        var why: Skip
    }

    /// `rooms` in Rooms' order, which settles ties and orders those that are skipped.
    static func make(_ rooms: [Room], uses: [String: SuggestionLightUse]) -> (check: [String], skip: [Skipped]) {
        var check: [(id: String, seconds: Int)] = [], skip: [Skipped] = []
        for room in rooms {
            if let why = why(room, uses) {
                skip.append(Skipped(id: room.id, why: why))
            } else {
                // By day only: at night someone may be asleep in it (R4).
                check.append((room.id, (found(room.lights, uses) + found(room.fans, uses)).reduce(0) { $0 + $1.empty.day }))
            }
        }
        // `sorted` doesn't promise to keep ties in order.
        let sorted = check.enumerated().sorted { ($1.element.seconds, $0.offset) < ($0.element.seconds, $1.offset) }
        return (sorted.map(\.element.id), skip)
    }

    private static func found(_ devices: [String], _ uses: [String: SuggestionLightUse]) -> [SuggestionUse] {
        devices.compactMap { if case .use(let use) = uses[$0] { use } else { nil } }
    }

    /// Nil for a room to check. One where some lights were hardly on and nothing is known of the
    /// others is checked too, since its own run says which is which.
    private static func why(_ room: Room, _ uses: [String: SuggestionLightUse]) -> Skip? {
        guard room.hasSensor else { return .noSensor }
        // A fan left on is enough, whatever its lights did. When the room's night starts is for its run.
        if found(room.fans, uses).contains(where: { FanUse($0).mayMatter }) { return nil }
        let found = found(room.lights, uses)
        guard let most = found.map(\.recorded).max(), most > 0 else { return .noUsage }
        guard most >= SuggestionUse.leastRecorded else { return .short(most) }
        let isAllHardlyOn = found.count == room.lights.count && found.allSatisfy { $0.isLongEnough && $0.empty.total < SuggestionUse.leastEmpty }
        return isAllHardlyOn ? .nothingLeftOn : nil
    }
}
