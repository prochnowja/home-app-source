import Foundation

// F63 - Air on the Usage tab and the Air page: a reading by day, by room
// and by weekday, and how its last 7 days compare. Every number is `HomeUsageReadings`' own, over other
// days, so a day's bar, the card above it and the list of rooms say the same. All of it is worked out
// with the report; only a day that's picked is asked for as it's tapped.

nonisolated extension HomeUsageRule {
    /// How a reading changed, or nil when it's no more than days differ anyway (F50, E6). As for time, it's
    /// at least 5% of what it was, and at least this much of its own unit. A share of a temperature means
    /// nothing, since its 0 isn't none.
    static func change(from before: Double, to after: Double, _ reading: HomeUsageReading) -> Double? {
        let least: Double = switch reading {
        case .zones, .humidity: 2
        case .airQuality, .temperature: 0.5
        }
        let change = after - before, size = abs(change) + 1e-6
        return size >= least && (reading == .temperature || size >= before * leastShare) ? change : nil
    }
}

/// A reading on each day or week shown, and its last 7 days beside the rest.
nonisolated struct HomeUsageAirDays: Equatable, Sendable {
    struct Bar: Equatable, Sendable {
        /// The days it's for, as the lights' bars have them.
        var span: HomeUsageTrend.Bar
        /// Nil when less than half was recorded, or the purifier was off throughout.
        var value: HomeUsageReadingValue?
    }

    var bars: [Bar]
    /// Nil when that isn't known, or says nothing.
    var trend: Double?

    /// The bar that begins on this day. A day that's picked stays picked in a room or a reading where
    /// it's hatched: By Room lists rooms with too few hours for a bar, and one with none says so.
    func bar(_ start: Date?) -> HomeUsageTrend.Bar? { index(start).map { bars[$0].span } }
    func index(_ start: Date?) -> Int? { start.flatMap { start in bars.firstIndex { $0.span.start == start } } }

    /// For drawing Zones.
    var columns: [HomeUsageReadingChart.Column] {
        bars.map { bar in bar.value?.zones.map { .shares($0) } ?? .none(bar.span.isPending ? .pending : .notRecorded) }
    }
}

/// A reading by weekday and hour, over all the days shown.
nonisolated struct HomeUsageAirWeek: Equatable, Sendable {
    /// 0 for Monday.
    var weekdays: [Int]
    /// The reading in its own unit as the amount.
    var squares: [[HomeUsage.Square]]
    /// The lowest and highest hours; nil without any.
    var range: ClosedRange<Double>?

    func numbers(_ row: Int) -> [Double?] { squares[row].map { if case .amount(let value) = $0 { value } else { nil } } }
}

nonisolated struct HomeUsageAir: Equatable, Sendable {
    /// Of the whole home, or the picked room, for all hours.
    private(set) var charts: [HomeUsageReading: HomeUsageReadingChart] = [:]
    private(set) var weeks: [HomeUsageReading: HomeUsageAirWeek] = [:]
    /// Every room's, in order; none with a room picked.
    private(set) var rooms: [HomeUsageReading: [HomeUsageReadingRoom]] = [:]
    private var days: [HomeUsageReading: HomeUsageAirDays] = [:]
    private var roomDays: [String: [HomeUsageReading: HomeUsageAirDays]] = [:]

    init(_ usage: HomeUsage, firstDay: Date?) {
        guard let readings = usage.readings else { return }
        for reading in readings.available {
            let all = readings.rooms.filter { $0.records(reading) }
            charts[reading] = usage.chart(reading, isCombined: !usage.isRoom)
            days[reading] = usage.days(reading, all, firstDay: firstDay)
            weeks[reading] = usage.week(reading, all)
            guard !usage.isRoom else { continue }
            for room in all { roomDays[room.id, default: [:]][reading] = usage.days(reading, [room], firstDay: firstDay) }
            rooms[reading] = usage.rooms(reading).map { room in
                var room = room
                room.trend = roomDays[room.id]?[reading]?.trend
                return room
            }
        }
    }

    /// The whole home's or the picked room's, or those of one of the rooms.
    func days(_ reading: HomeUsageReading, room: String? = nil) -> HomeUsageAirDays? {
        if let room { roomDays[room]?[reading] } else { days[reading] }
    }

    /// What the Usage tab's card shows; nil without any ratings, when Air is a row in Also Used (V3).
    var card: (chart: HomeUsageReadingChart, days: HomeUsageAirDays)? {
        if let chart = charts[.zones], let days = days[.zones] { (chart, days) } else { nil }
    }
}

nonisolated private extension HomeUsage {
    /// The average of the rooms' own averages, every one counting the same (F36, A2), as the card above has it.
    func value(_ reading: HomeUsageReading, _ rooms: [HomeUsageReadings.Room], _ days: some Sequence<Int>) -> HomeUsageReadingValue? {
        let every = [[Int]](repeating: Array(days), count: 24)
        return .mean(rooms.compactMap { $0.value(reading, every) })
    }

    /// The most any of the rooms was recorded, as the lights' bars go by.
    func recorded(_ reading: HomeUsageReading, _ rooms: [HomeUsageReadings.Room], _ days: Range<Int>) -> Int {
        rooms.map { $0.recorded(reading, days, clock) }.max() ?? 0
    }

    func days(_ reading: HomeUsageReading, _ rooms: [HomeUsageReadings.Room], firstDay: Date?) -> HomeUsageAirDays {
        let bars = barSpans.map { days -> HomeUsageAirDays.Bar in
            let recorded = recorded(reading, rooms, days)
            let value = 2 * recorded >= length(days) ? value(reading, rooms, days) : nil
            return .init(span: .init(days: days, start: clock.days[days.lowerBound].start, end: clock.days[days.upperBound - 1].start, values: value.map { [$0.number] },
                                     isPending: recorded == 0 && isPending(.air, clock.days[days.lowerBound].range.lowerBound)), value: value)
        }
        return HomeUsageAirDays(bars: bars, trend: trend(reading, rooms, firstDay: firstDay))
    }

    /// How the last 7 recorded days differ from the average of all those shown, or at 7 Days from the 7
    /// before (F50, E6), as `trend(_:_:firstDay:)` has it for time on.
    func trend(_ reading: HomeUsageReading, _ rooms: [HomeUsageReadings.Room], firstDay: Date?) -> Double? {
        let first: [Int], last: [Int]
        if range == .week {
            guard firstDay.map({ $0 <= clock.days[before.lowerBound].start }) ?? true else { return nil }
            (first, last) = (Array(before), Array(shown))
        } else {
            // A day the purifiers were off throughout has nothing to compare.
            let known = shown.filter { isFull(recorded(reading, rooms, $0..<$0 + 1), $0) && value(reading, rooms, $0..<$0 + 1) != nil }
            guard known.count >= Self.leastTrendDays else { return nil }
            (first, last) = (known, Array(known.suffix(Self.trendDays)))
        }
        // Only rooms with enough on both sides, and the hours both have: others would look like a change.
        let sides = rooms.compactMap { room -> (before: HomeUsageReadingValue, after: HomeUsageReadingValue)? in
            guard [first, last].allSatisfy({ HomeUsageRule.isEnough(recorded: room.recorded(reading, $0, clock), of: length($0)) }) else { return nil }
            let both = (0..<24).map { hour in room.value(reading, first, hour) != nil && room.value(reading, last, hour) != nil }
            func value(_ days: [Int]) -> HomeUsageReadingValue? { room.value(reading, both.map { $0 ? days : [] }) }
            guard let before = value(first), let after = value(last) else { return nil }
            return (before, after)
        }
        guard let before = HomeUsageReadingValue.mean(sides.map(\.before)), let after = HomeUsageReadingValue.mean(sides.map(\.after)) else { return nil }
        return HomeUsageRule.change(from: before.number, to: after.number, reading)
    }

    func week(_ reading: HomeUsageReading, _ rooms: [HomeUsageReadings.Room]) -> HomeUsageAirWeek {
        let rows = rows
        let squares = rows.map { row in
            (0..<24).map { hour in
                HomeUsageReadingValue.mean(rooms.compactMap { $0.value(reading, row.days, hour) }).map { Square.amount($0.number) } ?? square([], nil, row.days, hour)
            }
        }
        let numbers = squares.joined().compactMap { if case .amount(let value) = $0 { value } else { nil } }
        return HomeUsageAirWeek(weekdays: rows.map(\.weekday), squares: squares, range: numbers.min().flatMap { least in numbers.max().map { least...$0 } })
    }
}
