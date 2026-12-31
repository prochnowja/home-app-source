import Foundation

// F50 - what changed: the automations added or changed in one room, and how long their lights were
// left on before and after. The Usage tab's list, an opened change and the mark's popover on the
// Lights page all read this, so they agree (C16). Nothing here says that one caused the other (C12).

/// When someone sleeps in a room with a bedtime, in minutes since midnight (C8).
nonisolated struct HomeUsageSleep: Hashable, Sendable {
    /// Bedtime.
    var from: Int
    /// Wake-up, or 7 AM without one.
    var to = 7 * 60

    /// Every clock hour with any of it in it, since what's recorded is read by the hour.
    var hours: Set<Int> {
        guard from != to else { return [] }
        let end = to > from ? to : to + 1440
        return Set((from / 60...(end - 1) / 60).map { $0 % 24 })
    }
}

nonisolated extension HomeUsageSleep {
    /// The room's, from its bedtime to its wake-up; nil without a bedtime, and in one read only for its locks (F3.32, W3).
    static func of(_ read: StandardRoom?) -> HomeUsageSleep? {
        guard let read = read?.full, case .bedtime(let bedtime) = read.night else { return nil }
        let wakeUp = read.wakeUp(read.items)
        return wakeUp.source == .usual ? HomeUsageSleep(from: bedtime.time.minutes) : HomeUsageSleep(from: bedtime.time.minutes, to: wakeUp.time.minutes)
    }
}

/// What narrows both sides of a change by hour (C14).
nonisolated struct HomeUsageChangeFilter: Hashable, Sendable {
    enum Days: CaseIterable, Sendable { case all, weekdays, weekends }
    enum Hours: CaseIterable, Sendable { case all, dark, daytime }

    var days = Days.all
    var hours = Hours.all

    /// After dark without a place to know sunrise and sunset for.
    static func isDark(_ hour: Int) -> Bool { hour >= 18 || hour < 7 }
}

/// The automations of one room, less than 7 days apart (C6), and what their lights did around them.
nonisolated struct HomeUsageChange: Equatable, Sendable, Identifiable {
    struct Mark: Equatable, Sendable {
        var automation: HomeUsageAutomation
        var mark: AutomationMark
        var day: Int
        var date: Date
    }

    enum Result: Equatable, Sendable {
        /// Seconds a day more or less; nil when it's only noise (C10).
        case full(Double?)
        /// The same with fewer than 7 recorded days on a side (C11).
        case early(Double?)
        /// Until there are 7 days after it, how many there are.
        case waiting(Int)
        /// Too little was recorded to ever say.
        case notEnough

        var change: Double? {
            switch self {
            case .full(let change), .early(let change): change
            case .waiting, .notEnough: nil
            }
        }

        var isEarly: Bool { if case .early = self { true } else { false } }

        var isKnown: Bool {
            switch self {
            case .full, .early: true
            case .waiting, .notEnough: false
            }
        }
    }

    enum Side: Equatable, Sendable { case before, during, after }

    struct Bar: Equatable, Sendable {
        var date: Date
        var side: Side
        /// How long the average light was left on; nil when too little of the day was recorded.
        var value: Double?
        var isPending: Bool
        /// Shown, but not one of the days that are compared (F47).
        var isLeftOut = false
    }

    /// One light with a notable change (C13).
    struct Light: Equatable, Sendable, Identifiable {
        var device: HomeUsageDevice
        var before: Double
        var after: Double
        var id: String { device.id }
    }

    var room: HomeUsageRoom
    /// Oldest first, also those before the days shown.
    var marks: [Mark]
    /// The recorded days on each side, in the table's clock.
    var before: [Int]
    var after: [Int]
    /// The lights both sides are about.
    var compared: Set<String>
    /// The average light's seconds left on in a day; nil without enough on both sides.
    var from: Double?
    var to: Double?
    var result: Result
    var bars: [Bar]
    var lights: [Light]

    var id: String { "\(room.id)|\(marks[0].automation.id)|\(marks[0].mark.at)" }
    /// Each once, in order.
    var automations: [HomeUsageAutomation] {
        var seen: Set<String> = []
        return marks.map(\.automation).filter { seen.insert($0.id).inserted }
    }
    /// In the bars: the first and last day something changed.
    var changedBars: Range<Int> {
        let days = bars.indices.filter { bars[$0].side == .during }
        return (days.first ?? 0)..<(days.last ?? -1) + 1
    }

    /// Largest first, then those that made no clear difference, then those still waiting (C5a).
    static func isBefore(_ a: Self, _ b: Self) -> Bool {
        func rank(_ change: Self) -> Int {
            switch change.result {
            case .full(let by), .early(let by): by == nil ? 1 : 0
            case .waiting: 2
            case .notEnough: 3
            }
        }
        func size(_ change: Self) -> Double { abs(change.result.change ?? 0) }
        if rank(a) != rank(b) { return rank(a) < rank(b) }
        if size(a) != size(b) { return size(a) > size(b) }
        if a.marks.last?.mark.at != b.marks.last?.mark.at { return (a.marks.last?.mark.at ?? 0) > (b.marks.last?.mark.at ?? 0) }
        return a.id < b.id
    }
}

/// The lights in rooms with an occupancy sensor, by day and hour, and every change among them.
nonisolated struct HomeUsageChanges: Equatable, Sendable {
    /// Marks closer than this share a row (C6).
    static let together = 7
    /// The most days on each side (C9), and how many recorded ones say something for sure, or early (C11).
    static let mostDays = 14, leastDays = 7, earlyDays = 2
    /// A light is only listed from here (C13).
    static let leastLight = 600.0

    let clock: HomeUsageClock
    let calendar: Calendar
    /// Each light's time left on, and the room it's in.
    private let entries: [HomeUsageEntry]
    private let sleeps: [String: HomeUsageSleep]
    /// Up to when the log says something.
    private let through: Int
    /// In the order they're listed.
    private(set) var rows: [HomeUsageChange] = []

    /// How far the report's days are into this clock, which can begin earlier.
    let offset: Int

    static let none = HomeUsageChanges()
    private init() {
        (calendar, entries, sleeps, through, offset) = (.current, [], [:], 0, 0)
        clock = HomeUsageClock(days: [], calendar: .current)
    }

    /// `usage` has every light of the rooms it's about. `longer`: the same lights over more days, for a
    /// range that has too few before the first it shows.
    init(_ usage: HomeUsage, longer: (clock: HomeUsageClock, entries: [HomeUsageEntry])? = nil, sleeps: [String: HomeUsageSleep], automations: [HomeUsageAutomation], marks: UsageAutomations) {
        clock = longer?.clock ?? usage.clock
        calendar = usage.calendar
        entries = (longer?.entries ?? usage.entries).filter { $0.device.kind == .lights && $0.tally(.vacant) != nil }
        self.sleeps = sleeps
        through = usage.throughHome
        offset = clock.days.count - usage.clock.days.count
        rows = Self.groups(entries, automations, marks, clock).flatMap { room, groups in
            groups.indices.compactMap { index -> HomeUsageChange? in
                // One that ended before the days shown only says where the next one's days begin.
                guard let last = groups[index].last?.day, last >= offset + usage.shown.lowerBound else { return nil }
                return row(room, groups[index], after: index > 0 ? groups[index - 1].last?.day : nil, until: index + 1 < groups.count ? groups[index + 1][0].day : nil)
            }
        }
        .sorted(by: HomeUsageChange.isBefore)
    }

    subscript(id: String?) -> HomeUsageChange? { id.flatMap { id in rows.first { $0.id == id } } }

    /// Each room's marks, in groups less than 7 days apart (C6). A mark is in every room where its automation sets a light.
    private static func groups(_ entries: [HomeUsageEntry], _ automations: [HomeUsageAutomation], _ changes: UsageAutomations,
                               _ clock: HomeUsageClock) -> [(room: HomeUsageRoom, groups: [[HomeUsageChange.Mark]])] {
        guard !changes.entries.isEmpty, !entries.isEmpty else { return [] }
        let keys = automations.map { UsageID.automation($0.name) }, counts = Dictionary(keys.map { ($0, 1) }, uniquingKeysWith: +)
        let all = zip(automations, keys).flatMap { automation, key -> [HomeUsageChange.Mark] in
            // A name two of them share says nothing about which is which.
            guard counts[key] == 1 else { return [] }
            return changes.marks(key).compactMap { mark in
                clock.days.firstIndex { $0.range.contains(mark.at) }.map { .init(automation: automation, mark: mark, day: $0, date: clock.days[$0].start) }
            }
        }
        .sorted { ($0.mark.at, $0.automation.name) < ($1.mark.at, $1.automation.name) }
        return Dictionary(grouping: entries, by: \.device.roomID).sorted { $0.key < $1.key }.map { id, own in
            let services = own.reduce(into: Set<String>()) { $0.formUnion($1.device.subject.services) }
            var groups: [[HomeUsageChange.Mark]] = []
            for mark in all where !mark.automation.services.isDisjoint(with: services) {
                if let last = groups.last?.last, mark.day - last.day < together { groups[groups.count - 1].append(mark) } else { groups.append([mark]) }
            }
            return (HomeUsageRoom(id: id, name: own[0].device.room), groups)
        }
    }

    private func row(_ room: HomeUsageRoom, _ marks: [HomeUsageChange.Mark], after previous: Int?, until next: Int?) -> HomeUsageChange {
        let services = marks.reduce(into: Set<String>()) { $0.formUnion($1.automation.services) }
        let own = entries.filter { $0.device.roomID == room.id && !services.isDisjoint(with: $0.device.subject.services) }
        let first = marks[0].day, last = marks[marks.count - 1].day, hours = waking(room.id)
        // Another change's days on the other side of either would be part of it too (C9).
        let old = max(first - Self.mostDays, previous.map { $0 + 1 } ?? 0)..<first, new = last + 1..<max(min(last + 1 + Self.mostDays, next ?? .max, clock.days.count), last + 1)
        let before = old.filter { isRecorded(own, $0, hours) }, after = new.filter { isRecorded(own, $0, hours) }
        // A light recorded on one side only would look like a change.
        let both = own.filter { isEnough($0, before, hours) && isEnough($0, after, hours) }
        let isIn: (Int, Int) -> Bool = { hours.contains($1) }
        let sides = compare(both, before, after, isIn), shown = both.isEmpty ? own : both
        func day(_ day: Int) -> Double? { isRecorded(own, day, hours) ? left(shown, day, hours) : nil }
        let bars = (old.lowerBound..<new.upperBound).map { number in
            HomeUsageChange.Bar(date: clock.days[number].start, side: number < first ? .before : number > last ? .after : .during, value: day(number),
                                isPending: clock.days[number].range.lowerBound >= through)
        }
        // Nothing more comes once those days are full, or the next change has begun.
        let isOver = new.count == Self.mostDays || next.map { new.upperBound == max($0, last + 1) } ?? false
        let result = result(sides, before.count, after.count, isOver: isOver) { (before.compactMap(day), after.compactMap(day)) }
        let lights = !result.isKnown ? [] : (sides?.each ?? []).filter {
            HomeUsageRule.change(from: $0.before, to: $0.after, counted: false).map { abs($0) >= Self.leastLight } ?? false
        }
        return HomeUsageChange(room: room, marks: marks, before: before, after: after, compared: Set(both.map(\.device.id)), from: sides?.before, to: sides?.after, result: result, bars: bars,
                               lights: lights.sorted { (abs($0.after - $0.before), $1.device.name) > (abs($1.after - $1.before), $0.device.name) })
    }

    /// C10 and C11. `isOver`: there are no more days after it to wait for.
    private func result(_ sides: Compared?, _ before: Int, _ after: Int, isOver: Bool, days: () -> (before: [Double], after: [Double])) -> HomeUsageChange.Result {
        guard before >= Self.earlyDays else { return .notEnough }
        let isWaiting = after < Self.leastDays && !isOver
        guard after >= Self.earlyDays, let sides else { return isWaiting ? .waiting(after) : .notEnough }
        let change = HomeUsageRule.change(from: sides.before, to: sides.after, counted: false)
        if before >= Self.leastDays, after >= Self.leastDays { return .full(change) }
        let days = days()
        if change != nil, let mostOld = days.before.max(), let leastOld = days.before.min(), let mostNew = days.after.max(), let leastNew = days.after.min(),
           mostNew < leastOld || leastNew > mostOld { return .early(change) }
        return isWaiting ? .waiting(after) : .early(nil)
    }

    // MARK: The table

    /// The clock hours no one sleeps in there (C8).
    private func waking(_ room: String) -> [Int] {
        let asleep = sleeps[room]?.hours ?? []
        return (0..<24).filter { !asleep.contains($0) }
    }

    private func recorded(_ entry: HomeUsageEntry, _ days: some Sequence<Int>, _ hours: [Int]) -> Int {
        guard let tally = entry.tally(.vacant) else { return 0 }
        return days.reduce(0) { sum, day in hours.reduce(sum) { $0 + Int(tally.recorded[day * 24 + $1]) } }
    }

    private func length(_ days: some Sequence<Int>, _ hours: [Int]) -> Int {
        days.reduce(0) { sum, day in hours.reduce(sum) { $0 + Int(clock.lengths[day * 24 + $1]) } }
    }

    /// Enough of that day to count as all of it, going by the light that was recorded the most.
    private func isRecorded(_ entries: [HomeUsageEntry], _ day: Int, _ hours: [Int]) -> Bool {
        HomeUsageRule.isEnough(recorded: entries.map { recorded($0, CollectionOfOne(day), hours) }.max() ?? 0, of: length(CollectionOfOne(day), hours))
    }

    private func isEnough(_ entry: HomeUsageEntry, _ days: [Int], _ hours: [Int]) -> Bool {
        HomeUsageRule.isEnough(recorded: recorded(entry, days, hours), of: length(days, hours))
    }

    /// The average light on one day.
    private func left(_ entries: [HomeUsageEntry], _ day: Int, _ hours: [Int]) -> Double? {
        let each = entries.compactMap { entry -> (value: Double, recorded: Double)? in
            guard let tally = entry.tally(.vacant), let value = hours.map({ tally.perHour(CollectionOfOne(day), $0) }).knownSum else { return nil }
            return (value, Double(recorded(entry, CollectionOfOne(day), hours)))
        }
        let all = each.reduce(0) { $0 + $1.recorded }
        return all > 0 ? each.reduce(0) { $0 + $1.value * ($1.recorded / all) } : nil
    }

    /// The average light's seconds left on.
    struct Sides: Equatable, Sendable {
        var before = 0.0
        var after = 0.0
    }

    struct Compared: Equatable, Sendable {
        /// In each clock hour; nil when either side doesn't have it.
        var hours: [Sides?]
        var each: [HomeUsageChange.Light]
        var before: Double { hours.reduce(0) { $0 + ($1?.before ?? 0) } }
        var after: Double { hours.reduce(0) { $0 + ($1?.after ?? 0) } }
    }

    /// Only the clock hours recorded on both sides (C9). A light counts for as long as it was recorded,
    /// and the same on both. Nil when nothing is left.
    private func compare(_ entries: [HomeUsageEntry], _ before: [Int], _ after: [Int], _ isIn: (_ day: Int, _ hour: Int) -> Bool) -> Compared? {
        let old = (0..<24).map { hour in before.filter { isIn($0, hour) } }, new = (0..<24).map { hour in after.filter { isIn($0, hour) } }
        var each: [HomeUsageChange.Light] = [], lights: [(hours: [Sides?], recorded: Double)] = []
        for entry in entries {
            guard let tally = entry.tally(.vacant) else { continue }
            var hours: [Sides?] = [], seconds = 0
            for hour in 0..<24 {
                guard let was = tally.perHour(old[hour], hour), let now = tally.perHour(new[hour], hour) else {
                    hours.append(nil)
                    continue
                }
                hours.append(Sides(before: was, after: now))
                for day in old[hour] + new[hour] { seconds += Int(tally.recorded[day * 24 + hour]) }
            }
            guard seconds > 0 else { continue }
            lights.append((hours, Double(seconds)))
            each.append(.init(device: entry.device, before: hours.reduce(0) { $0 + ($1?.before ?? 0) }, after: hours.reduce(0) { $0 + ($1?.after ?? 0) }))
        }
        let all = lights.reduce(0) { $0 + $1.recorded }
        guard all > 0 else { return nil }
        let hours = (0..<24).map { hour -> Sides? in
            var sum: Sides?
            for light in lights {
                guard let own = light.hours[hour] else { continue }
                let share = light.recorded / all
                sum = Sides(before: (sum?.before ?? 0) + own.before * share, after: (sum?.after ?? 0) + own.after * share)
            }
            return sum
        }
        return Compared(hours: hours, each: each)
    }

    /// A change by hour, narrowed on both sides (C14). Without a filter it adds up to the change itself.
    func byHour(_ change: HomeUsageChange, _ filter: HomeUsageChangeFilter = .init(), sun: HomeUsageSun? = nil) -> Compared? {
        let hours = Set(waking(change.room.id))
        func isIn(_ day: Int) -> Bool {
            guard filter.days != .all else { return true }
            return calendar.isDateInWeekend(clock.days[day].start) == (filter.days == .weekends)
        }
        return compare(entries.filter { change.compared.contains($0.device.id) }, change.before.filter(isIn), change.after.filter(isIn)) { day, hour in
            guard hours.contains(hour) else { return false }
            guard filter.hours != .all else { return true }
            let range = clock.range(day: day, hour: hour)
            // Most of the hour decides.
            let isDark = sun.map { 2 * $0.seconds(day, range) < range.count } ?? HomeUsageChangeFilter.isDark(hour)
            return isDark == (filter.hours == .dark)
        }
    }

    /// An hour that has nothing: left out by the choices or because someone sleeps then, rather than not recorded.
    func isLeftOut(_ hour: Int, _ change: HomeUsageChange, _ filter: HomeUsageChangeFilter) -> Bool {
        isAsleep(hour, in: change.room.id) || filter.hours != .all && byHour(change, .init(days: filter.days))?.hours[hour] != nil
    }

    /// Whether someone sleeps then, so the hour is left out.
    func isAsleep(_ hour: Int, in room: String) -> Bool { sleeps[room]?.hours.contains(hour) == true }
}
