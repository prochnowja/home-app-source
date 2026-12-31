import Foundation

// F50 - the Lights page: the rooms and lights that make up a number,
// and how the last 7 days compare. Read from the same table as the rest of Home Usage, so a room's
// hours add up to its number and a day's lights to its bar.

nonisolated extension HomeUsage {
    /// The days compared, and how many have to be recorded before anything is (E6).
    static let trendDays = 7, leastTrendDays = 14

    /// How the last 7 recorded days differ from the average of all those shown, or at 7 Days from the 7
    /// before. Nil when it's no more than days differ anyway (H3), or before there's enough to say.
    func trend(_ entries: [HomeUsageEntry], _ part: HomeUsagePart, firstDay: Date?) -> Double? {
        guard range != .week else {
            // One of the 14 may be missing, but not because recording had yet to begin.
            guard firstDay.map({ $0 <= clock.days[before.lowerBound].start }) ?? true else { return nil }
            return change(entries, part, counted: false)
        }
        let known = shown.filter { isFull(recorded(entries, part, $0), $0) }
        guard known.count >= Self.leastTrendDays, let sides = sides(entries, part, known, known.suffix(Self.trendDays)) else { return nil }
        return HomeUsageRule.change(from: sides.before, to: sides.after, counted: false)
    }

    /// Each hour of the average light's day, which add up to `perDay`.
    func hours(_ entries: [HomeUsageEntry], _ part: HomeUsagePart, _ days: Range<Int>) -> [Double?] {
        let known = entries.compactMap { entry -> (hours: [Double?], recorded: Int)? in
            guard let tally = entry.tally(part) else { return nil }
            let hours = tally.hours(days)
            return hours.knownSum == nil ? nil : (hours, tally.recordedSeconds(days))
        }
        return (0..<24).map { hour in
            guard known.contains(where: { $0.hours[hour] != nil }) else { return nil }
            return Self.average(known.map { ($0.hours[hour] ?? 0, $0.recorded) })
        }
    }

    /// Hours as squares, for drawing and saying them.
    static func squares(_ hours: [Double?]) -> [Square] { hours.map { $0.map { $0 > 0 ? .amount($0) : .nothing } ?? .notRecorded } }
}

/// Left On, or On for another part of the time: each room with its lights, most first (E5).
nonisolated struct HomeUsageLightList: Equatable, Sendable {
    struct Light: Equatable, Sendable, Identifiable {
        var device: HomeUsageDevice
        var perDay: Double
        var trend: Double?
        var hours: [Double?]
        var id: String { device.id }
    }

    struct Room: Equatable, Sendable, Identifiable {
        var room: HomeUsageRoom
        /// Its average light, also counting those that were hardly on. With one listed, that light's own.
        var perDay: Double
        var trend: Double?
        var hours: [Double?]
        var lights: [Light]
        var id: String { room.id }
        /// The only light listed. The row opens its page, as there's nothing else to show under it.
        var only: Light? { lights.count == 1 ? lights[0] : nil }
    }

    var rooms: [Room] = []
    /// The strongest color, the same for every row.
    var most = 0.0

    /// Every light, whatever its room.
    var lights: [Light] { rooms.flatMap(\.lights).sorted(by: Self.isBefore) }

    init() {}

    /// Over the range, or only the days picked, which have nothing to compare; for every room, or one.
    init(_ usage: HomeUsage, _ lights: HomeUsageLights, _ part: HomeUsagePart, room only: String? = nil, days picked: Range<Int>? = nil, firstDay: Date? = nil) {
        let days = picked ?? usage.shown
        func trend(_ entries: [HomeUsageEntry]) -> Double? { picked == nil ? usage.trend(entries, part, firstDay: firstDay) : nil }
        let entries = usage.entries(.lights, lights).filter { $0.tally(part) != nil && (only == nil || $0.device.roomID == only) }
        rooms = Dictionary(grouping: entries, by: \.device.roomID).compactMap { id, own -> Room? in
            let listed = own.compactMap { entry -> Light? in
                // Under a minute is left out, as in the grid.
                guard let perDay = usage.perDay([entry], part, days, counted: false), perDay >= 60 else { return nil }
                return Light(device: entry.device, perDay: perDay, trend: trend([entry]), hours: usage.hours([entry], part, days))
            }
            let room = HomeUsageRoom(id: id, name: own[0].device.room)
            if listed.count == 1 { return Room(room: room, perDay: listed[0].perDay, trend: listed[0].trend, hours: listed[0].hours, lights: listed) }
            guard !listed.isEmpty, let perDay = usage.perDay(own, part, days, counted: false) else { return nil }
            return Room(room: room, perDay: perDay, trend: trend(own), hours: usage.hours(own, part, days),
                        lights: listed.sorted(by: Self.isBefore))
        }
        .sorted { $0.perDay == $1.perDay ? HomeUsageRoom.isBefore($0.room, $1.room) : $0.perDay > $1.perDay }
        most = rooms.flatMap { [$0.hours] + $0.lights.map(\.hours) }.joined().compactMap(\.self).max() ?? 0
    }

    private static func isBefore(_ a: Light, _ b: Light) -> Bool { a.perDay == b.perDay ? a.device.name < b.device.name : a.perDay > b.perDay }
}
