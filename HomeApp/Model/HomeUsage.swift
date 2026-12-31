import Foundation

// Home Usage's numbers (P3d): the whole home by kind, day and hour.
// Each device's time comes from the same code as its own Usage page (`UsagePageMaker` finds it and
// says what it's timed by, `UsageHistory` reads it). It's put into one table of days by clock hours,
// and every total, square, strip, bar and popover is read from that table, so they agree. Pure, so
// it's tested with made-up blocks; `HomeUsagePage` only draws it.
//
// How an average is made: for each clock hour, the time on divided by the time recorded, over the
// days asked about. So a day or an hour that wasn't recorded is left out rather than counted as off.
// A device's day is those 24 hours added up. A kind's is its average device's, each counting for as
// long as it was recorded (F28); doors, and the grid's squares, are all devices added up.

/// When a change is worth showing (H3). Both sides are added up over the clock hours recorded on
/// both, so an hour only one of them has isn't a change.
nonisolated enum HomeUsageRule {
    /// Enough recorded: at least three quarters of each side, so a week needs more than 5 days.
    static let enough = 0.75
    /// More than noise: at least 5 minutes a day (or 0.3 openings a day), and at least 5% of what
    /// it was before. Day-to-day use differs by more than that on its own.
    static let leastSeconds = 300.0, leastTimes = 0.3, leastShare = 0.05

    static func isEnough(recorded: Int, of length: Int) -> Bool { length > 0 && Double(recorded) >= enough * Double(length) }

    /// The change, or nil when it's too small to mean anything.
    static func change(from before: Double, to after: Double, counted: Bool) -> Double? {
        let change = after - before
        // A hair under the line from adding fractions up is still on it.
        let size = abs(change) + 1e-6
        return size >= (counted ? leastTimes : leastSeconds) && size >= before * leastShare ? change : nil
    }
}

/// Days by clock hours, 24 to a day. When the clocks change, one hour has no time in it or twice
/// as much, so each still means the same time of day.
nonisolated struct HomeUsageClock: Equatable, Sendable {
    private struct Slot: Equatable { var range: Range<Int>; var cell: Int }

    let days: [UsageDate]
    /// How long each day's hour lasts, in seconds.
    let lengths: [Int32]
    private let slots: [Slot]
    private let hours: [Range<Int>]

    init(days: [UsageDate], calendar: Calendar) {
        self.days = days
        var slots: [Slot] = [], lengths = [Int32](repeating: 0, count: days.count * 24)
        for (number, day) in days.enumerated() {
            let step = day.range.count == 24 * 3600 ? 3600 : 1800
            for start in stride(from: day.range.lowerBound, to: day.range.upperBound, by: step) {
                let end = min(start + step, day.range.upperBound)
                let hour = step == 3600 ? (start - day.range.lowerBound) / 3600
                    : calendar.component(.hour, from: Date(timeIntervalSince1970: TimeInterval(start)))
                let cell = number * 24 + hour
                lengths[cell] += Int32(end - start)
                if let last = slots.last, last.cell == cell { slots[slots.count - 1].range = last.range.lowerBound..<end } else {
                    slots.append(Slot(range: start..<end, cell: cell))
                }
            }
        }
        self.slots = slots
        self.lengths = lengths
        var hours = [Range<Int>](repeating: 0..<0, count: lengths.count)
        for slot in slots { hours[slot.cell] = slot.range }
        self.hours = hours
    }

    /// Seconds of these ranges (in order, not touching) in each day's hour.
    func seconds(_ ranges: [Range<Int>]) -> [Int32] {
        var result = [Int32](repeating: 0, count: lengths.count)
        each(ranges) { _, cell, seconds in result[cell] += Int32(seconds) }
        return result
    }

    /// The seconds of each of these ranges (in order, not touching) in each day's hour it's in.
    func each(_ ranges: [Range<Int>], _ add: (_ range: Int, _ cell: Int, _ seconds: Int) -> Void) {
        pieces(ranges) { add($0, $1.cell, $2.count) }
    }

    /// Where these ranges (in order, not touching) are on each day's own clock, 0 to 24 (F54). One over
    /// midnight is on both days. An hour the clocks repeat has both its times in it, and one that goes
    /// on over an hour they skip isn't broken there.
    func places(_ ranges: [Range<Int>]) -> [[Range<Double>]] {
        var result = [[Range<Double>]](repeating: [], count: days.count), last: (range: Int, day: Int)?
        pieces(ranges) { range, slot, piece in
            let day = slot.cell / 24, hour = Double(slot.cell % 24), length = Double(slot.range.count)
            let from = hour + Double(piece.lowerBound - slot.range.lowerBound) / length, to = hour + Double(piece.upperBound - slot.range.lowerBound) / length
            if let last, last == (range, day), let before = result[day].popLast() { result[day].append(before.lowerBound..<max(before.upperBound, to)) } else {
                result[day].append(from..<to)
            }
            last = (range, day)
        }
        return result
    }

    /// The part of each range in each stretch of an hour.
    private func pieces(_ ranges: [Range<Int>], _ visit: (_ range: Int, _ slot: Slot, _ piece: Range<Int>) -> Void) {
        var first = 0
        for (index, range) in ranges.enumerated() {
            while first < slots.count, slots[first].range.upperBound <= range.lowerBound { first += 1 }
            var at = first
            while at < slots.count, slots[at].range.lowerBound < range.upperBound {
                visit(index, slots[at], slots[at].range.clamped(to: range))
                at += 1
            }
        }
    }

    /// How many of these moments (in order) are in each day's hour.
    func counts(_ moments: [Int]) -> [Int32] {
        var result = [Int32](repeating: 0, count: lengths.count), at = 0
        for moment in moments {
            while at < slots.count, slots[at].range.upperBound <= moment { at += 1 }
            if at < slots.count, slots[at].range.contains(moment) { result[slots[at].cell] += 1 }
        }
        return result
    }

    /// The time in one day's hour; empty for one the clocks skipped.
    func range(day: Int, hour: Int) -> Range<Int> { hours[day * 24 + hour] }
}

/// One device's time on, or its openings, in each day's hour, for one part of what it does.
nonisolated struct HomeUsageTally: Equatable, Sendable {
    var amount: [Int32]
    var recorded: [Int32]
    /// When it was on, for finding which times on a square is about.
    var spans: [Range<Int>]

    /// Less recorded than this says nothing about an hour.
    static let least: Int32 = 300

    /// Seconds on, or openings, in an average hour; nil when too little of it was recorded.
    func perHour(_ days: some Sequence<Int>, _ hour: Int) -> Double? {
        var amount = 0, recorded = 0
        for day in days {
            amount += Int(self.amount[day * 24 + hour])
            recorded += Int(self.recorded[day * 24 + hour])
        }
        return recorded >= Self.least ? Double(amount) * 3600 / Double(recorded) : nil
    }

    func hours(_ days: some Sequence<Int>) -> [Double?] { (0..<24).map { perHour(days, $0) } }

    func recordedSeconds(_ days: some Sequence<Int>) -> Int {
        days.reduce(0) { sum, day in recorded[day * 24..<(day + 1) * 24].reduce(sum) { $0 + Int($1) } }
    }
}

nonisolated extension Sequence<Double?> {
    /// What's known, added up; nil when nothing is.
    var knownSum: Double? { reduce(nil) { sum, value in value.map { (sum ?? 0) + $0 } ?? sum } }
}

/// A device with everything Home Usage counts about it.
nonisolated struct HomeUsageEntry: Equatable, Sendable {
    var device: HomeUsageDevice
    /// The Mac's IDs for it.
    var main: [String]
    var activity: UsageWhat.Activity
    var tallies: [HomeUsagePart: HomeUsageTally]
    /// From each time it was turned on until it was off, and the scene saved for when it came on
    /// (`UsageBlock.scenes`). A humidifier is timed by its misting, which starts and stops many
    /// times in one of these.
    var turnedOn: [Range<Int>]
    var scenes: [Int: String]
    /// A door's time open or a lock's unlocked; nil for anything else.
    var open: HomeUsageOpen?

    /// The tally a part uses; nil when the device isn't in it.
    func tally(_ part: HomeUsagePart) -> HomeUsageTally? {
        key(part).flatMap { tallies[$0] }
    }

    /// The tally a part's average uses. A TV that never played an app counts as none of it, for as
    /// long as the TV was recorded; a speaker only counts for an app it played on the days shown.
    func averaged(_ part: HomeUsagePart, shown: Range<Int>) -> HomeUsageTally? {
        guard case .app = part else { return tally(part) }
        if let tally = tally(part), !device.isSpeaker || tally.amount[shown.lowerBound * 24..<shown.upperBound * 24].contains(where: { $0 > 0 }) { return tally }
        guard !device.isSpeaker, let all = tallies[.all] else { return nil }
        return HomeUsageTally(amount: .init(repeating: 0, count: all.amount.count), recorded: all.recorded, spans: [])
    }

    /// A part that's whole devices counts all of what they do.
    func key(_ part: HomeUsagePart) -> HomeUsagePart? {
        switch part {
        case .purifiers: device.subject.kind == .purifier ? .all : nil
        case .fans: device.subject.kind == .fan ? .all : nil
        case .humidifiers: device.subject.kind == .humidifier ? .all : nil
        default: part
        }
    }
}

/// The table, and what's asked of it.
nonisolated struct HomeUsage: Equatable, Sendable {
    let range: HomeUsageRange
    /// About one room, not all of them.
    let isRoom: Bool
    /// Main and secondary lights, recorded or not, so there's something to tell apart (F41, U10).
    let hasBothLights: Bool
    let calendar: Calendar
    let clock: HomeUsageClock
    /// Every device the Mac has recorded.
    let entries: [HomeUsageEntry]
    /// The rest: nothing recorded, or another has the same room, name and type.
    let missing: [HomeUsageDevice]
    /// When each room with an occupancy sensor was in use, by the same readings as Occupied and Vacant.
    let inUse: [RoomInUse]
    /// A room's shades and light level (Room Patterns); nil for all rooms, and for one with neither.
    let patterns: HomeUsagePatterns?
    /// Any door open, and any lock unlocked; nil without one that's recorded.
    let doors: HomeUsageOpen?, locks: HomeUsageOpen?
    /// Each door with its lock, and each lock without a door, for the Doors page (F54).
    let doorways: [HomeUsageDoor]
    /// Any main light on, or in a room with only secondary lights any of those (F41, U5), for Only When; nil for all rooms.
    let lit: HomeUsageLit?
    /// Air quality, humidity, temperature and zones, for the Air page (F34, F36); nil without that page or any of them.
    let readings: HomeUsageReadings?
    /// Up to when each log says something: after it, there's nothing to say yet.
    let throughHome: Int, throughMedia: Int

    struct RoomInUse: Equatable, Sendable {
        var room: HomeUsageRoom
        var tally: HomeUsageTally
    }

    /// Days in the clock: the ones before, then the ones shown.
    var before: Range<Int> { 0..<range.days }
    var shown: Range<Int> { range.days..<2 * range.days }

    /// Full days, ending yesterday, after as many before them.
    static func days(_ range: HomeUsageRange, now: Date, calendar: Calendar) -> [UsageDate] {
        UsageDate.last(2 * range.days + 1, endingWith: now, calendar: calendar).dropLast()
    }

    init(_ devices: [HomeUsageDevice], range: HomeUsageRange, room: HomeUsagePatterns.Room? = nil, sensors: [HomeUsageSensors] = [], keys: UsageKeys, snapshot: UsageSnapshot,
         fetch: UsageFetch?, now: Date, calendar: Calendar) {
        self.range = range
        isRoom = room != nil
        let kinds = Set(devices.filter { $0.kind == .lights }.map(\.isSecondary))
        hasBothLights = kinds.count == 2
        self.calendar = calendar
        let clock = HomeUsageClock(days: Self.days(range, now: now, calendar: calendar), calendar: calendar)
        self.clock = clock
        let history = snapshot.history
        var rooms = UsageHistory.RoomUse()
        let entries = Self.entries(devices, clock, history, &rooms, keys: keys, snapshot: snapshot, fetch: fetch, now: now, calendar: calendar)
        // A lock that isn't listed here itself, such as one in another room, is still its door's: on the Doors
        // page and in All Together's Locks (F54). It isn't one of the room's devices for anything else.
        let otherLocks = HomeUsageDoor.otherLocks(devices)
        let others = Self.entries(otherLocks, clock, history, &rooms, keys: keys, snapshot: snapshot, fetch: fetch, now: now, calendar: calendar)
        self.entries = entries + others
        let found = Set(entries.map(\.device.id))
        let missing = devices.filter { !found.contains($0.id) }
        self.missing = missing + otherLocks.filter { lock in !others.contains { $0.device.id == lock.id } }
        patterns = room.flatMap { room in
            HomeUsagePatterns(room, lights: entries.filter { $0.device.kind == .lights }, missing: missing.filter { $0.kind == .lights },
                              others: entries.filter { $0.device.kind != .lights }, shown: range.days..<2 * range.days, keys: keys, snapshot: snapshot, clock: clock)
        }
        doors = HomeUsageOpen(entries.filter { $0.device.kind == .doors }.compactMap(\.open), clock: clock)
        locks = HomeUsageOpen((entries + others).filter { $0.device.kind == .locks }.compactMap(\.open), clock: clock)
        doorways = HomeUsageDoor.make(devices, entries + others)
        let known: HomeUsageLights = kinds.contains(false) ? .main : .secondary
        lit = room == nil ? nil : HomeUsageLit(entries.filter { $0.device.kind == .lights && known.has($0.device) }.flatMap(\.main), history, clock)
        // The bridge's TVs and speakers have no room in the log; the room's other devices say which it is.
        let recordedRooms = Dictionary(grouping: entries, by: \.device.roomID).compactMap { id, own -> (room: HomeUsageRoom, id: String)? in
            history.room(of: own.flatMap(\.main)).map { (HomeUsageRoom(id: id, name: own[0].device.room), $0) }
        }
        .sorted { HomeUsageRoom.isBefore($0.room, $1.room) }
        let use = recordedRooms.map { ($0.room, history.occupancy(in: $0.id, &rooms)) }
        inUse = use.compactMap { room, use in
            use.map { RoomInUse(room: room, tally: HomeUsageTally(amount: clock.seconds($0.occupied), recorded: clock.seconds(UsageRanges.union($0.empty + $0.occupied)), spans: [])) }
        }
        // Without a room, only for the Air page, which needs one of its devices. A room can be opened from that page's list.
        let measured = room == nil && !devices.contains { $0.kind == .air } ? [] : HomeUsageReadings.rooms(entries, sensors, keys: keys, snapshot: snapshot)
        let doors = doors, shown = range.days..<2 * range.days
        // All rooms' average has each one's rows (F36, A3).
        let owned = room == nil ? Dictionary(grouping: entries, by: \.device.roomID) : [:]
        let heating = room == nil && !measured.isEmpty ? HomeUsageReadingRow.heating(entries: entries, missing: missing, snapshot: snapshot, clock: clock) : nil
        // At 7 Days the arrow compares with the 7 before (F50, E6); the other ranges have enough in their own.
        let read = range == .week ? 0..<shown.upperBound : shown
        readings = HomeUsageReadings(measured, shown: shown, days: read, rows: { each, id in
            let use = history.occupancy(in: id, &rooms)
            guard let room else {
                // Heating is the home's, also in a room with a thermostat.
                let own = (owned[each.id] ?? []).filter { $0.device.kind != .heating }
                let rows = HomeUsageReadingRow.make(entries: own, missing: missing.filter { $0.roomID == each.id && $0.kind != .heating }, heating: [], use: use,
                                                    doors: HomeUsageOpen(own.filter { $0.device.kind == .doors }.compactMap(\.open), clock: clock),
                                                    shown: shown, keys: keys, snapshot: snapshot, clock: clock)
                return (rows + [heating].compactMap(\.self), .heating(of: each.id, entries: entries, missing: missing, snapshot: snapshot, clock: clock))
            }
            return (HomeUsageReadingRow.make(entries: entries, missing: missing, heating: room.heating, use: use, doors: doors, shown: shown, keys: keys, snapshot: snapshot, clock: clock), nil)
        }, snapshot: snapshot, clock: clock)
        // Nothing after the last day is asked about, so a newer time alone isn't a new report.
        let end = clock.days.last?.range.upperBound ?? 0
        func through(_ lastSeen: Date?) -> Int {
            guard let lastSeen else { return min(Int(now.timeIntervalSince1970), end) }
            if case .recorderLate = UsageFreshness.make(lastSeen: lastSeen, heartbeat: snapshot.heartbeat, fetch: fetch, now: now) { return min(Int(now.timeIntervalSince1970), end) }
            return min(Int(min(now, lastSeen).timeIntervalSince1970), end)
        }
        throughHome = through(snapshot.heartbeat.home)
        throughMedia = through(snapshot.heartbeat.media)
    }

    /// The devices the Mac has recorded, on any clock.
    private static func entries(_ devices: [HomeUsageDevice], _ clock: HomeUsageClock, _ history: UsageHistory, _ rooms: inout UsageHistory.RoomUse, keys: UsageKeys, snapshot: UsageSnapshot,
                                fetch: UsageFetch?, now: Date, calendar: Calendar) -> [HomeUsageEntry] {
        let nights = HomeUsageLeft.nights(clock.days, calendar)
        return devices.compactMap { device -> HomeUsageEntry? in
            guard let maker = try? UsagePageMaker(subject: device.subject, keys: keys, directory: snapshot.directory, history: history,
                                                  heartbeat: snapshot.heartbeat, fetch: fetch, now: now, calendar: calendar) else { return nil }
            return entry(device, maker, clock, nights, untilNow: snapshot.untilNow ?? history, &rooms)
        }
    }

    /// How many full days a change at the start of 7 Days may need (F50, C9): 14 before it, and the
    /// earlier ones that share its row. 30 and 90 Days have more than that already.
    static let changeDays = 42

    /// Those days, for a range that has too few and only while something changed on the days it shows.
    static func longerDays(_ range: HomeUsageRange, _ automations: UsageAutomations, now: Date, calendar: Calendar) -> [UsageDate]? {
        guard range == .week, let first = UsageDate.last(range.days + 1, endingWith: now, calendar: calendar).first,
              automations.entries.contains(where: { $0.marks.contains { $0.at >= first.range.lowerBound } }) else { return nil }
        return UsageDate.last(changeDays + 1, endingWith: now, calendar: calendar).dropLast()
    }

    /// The lights over those, where more was read than the days shown and as many before.
    static func longer(_ devices: [HomeUsageDevice], keys: UsageKeys, snapshot: UsageSnapshot, fetch: UsageFetch?, now: Date,
                       calendar: Calendar) -> (clock: HomeUsageClock, entries: [HomeUsageEntry])? {
        guard let history = snapshot.longer else { return nil }
        let clock = HomeUsageClock(days: UsageDate.last(changeDays + 1, endingWith: now, calendar: calendar).dropLast(), calendar: calendar)
        var rooms = UsageHistory.RoomUse()
        return (clock, entries(devices.filter { $0.kind == .lights }, clock, history, &rooms, keys: keys, snapshot: snapshot, fetch: fetch, now: now, calendar: calendar))
    }

    private static func entry(_ device: HomeUsageDevice, _ maker: UsagePageMaker, _ clock: HomeUsageClock, _ nights: [Int], untilNow: UsageHistory,
                              _ rooms: inout UsageHistory.RoomUse) -> HomeUsageEntry {
        let history = maker.history, main = maker.main
        // Heating is only that; a thermostat's own page may be about cooling.
        let activity = device.kind == .heating ? .heating : maker.activity
        let on = history.activity(activity, of: main)
        // Today isn't shown, so what's on now doesn't make other numbers.
        let end = clock.days.last?.range.upperBound ?? 0
        func trimmed(_ runs: [Range<Int>]) -> [Range<Int>] { runs.filter { $0.lowerBound < end }.map { $0.lowerBound..<min($0.upperBound, end) } }
        let spans = trimmed(on.runs.map { $0.start..<$0.end })
        let recorded = clock.seconds(on.recorded)
        func tally(_ spans: [Range<Int>], _ recorded: [Int32]) -> HomeUsageTally {
            HomeUsageTally(amount: clock.seconds(spans), recorded: recorded, spans: spans)
        }
        var tallies: [HomeUsagePart: HomeUsageTally] = [:], open: HomeUsageOpen?
        if device.kind == .doors || device.kind == .locks {
            open = HomeUsageOpen(on, spans: spans, left: HomeUsageLeft.find(untilNow.activity(activity, of: main), device: device.name, alertMinutes: device.alertMinutes, nights: nights, clock: clock),
                                 clock: clock)
        }
        switch device.kind {
        case .doors:
            tallies[.all] = HomeUsageTally(amount: clock.counts(on.runs.filter(\.changed).map(\.start)), recorded: recorded, spans: spans)
        case .lights:
            tallies[.all] = tally(spans, recorded)
            // Only while the room's sensor was recorded too, so the two add up to all of that time.
            // The lights of a group are all in one room.
            var use: UsageHistory.Occupancy?
            for light in main where use == nil { use = history.occupancy(around: light, &rooms) }
            if let use {
                let known = clock.seconds(UsageRanges.intersection(on.recorded, UsageRanges.union(use.empty + use.occupied)))
                tallies[.occupied] = tally(UsageRanges.intersection(spans, use.occupied), known)
                tallies[.vacant] = tally(UsageRanges.intersection(spans, use.empty), known)
            }
        case .media:
            tallies[.all] = tally(spans, recorded)
            var apps: [String: [Range<Int>]] = [:]
            if activity == .playing {
                for piece in main.flatMap({ history.pieces($0, UsageWhat.playing) }) where piece.end > piece.start {
                    if let app = piece.app { apps[app, default: []].append(piece.start..<piece.end) }
                }
            }
            for (app, ranges) in apps {
                let ranges = trimmed(UsageRanges.union(ranges))
                if !ranges.isEmpty { tallies[.app(app)] = tally(ranges, recorded) }
            }
            let named = UsageRanges.union(apps.values.flatMap(\.self))
            tallies[device.isSpeaker ? .speakers : .noApp] = tally(spans.flatMap { UsageRanges.subtract(UsageRanges.intersection(named, [$0]), from: $0) }, recorded)
        case .air, .heating, .locks:
            tallies[.all] = tally(spans, recorded)
        }
        let hasScenes = device.kind == .lights || device.kind == .air
        let power = !hasScenes ? [] : activity == .on ? on.runs : history.activity(.on, of: main).runs
        return HomeUsageEntry(device: device, main: main, activity: activity, tallies: tallies, turnedOn: trimmed(power.map { $0.start..<$0.end }),
                              scenes: hasScenes ? history.scenes(of: main).filter { $0.key < end } : [:], open: open)
    }

    // MARK: Asking

    /// By its row's ID, recorded or not.
    func device(_ id: String) -> HomeUsageDevice? { entries.first { $0.device.id == id }?.device ?? missing.first { $0.id == id } }

    func entries(_ kind: HomeUsageKind, _ lights: HomeUsageLights = .all) -> [HomeUsageEntry] { entries.filter { $0.device.kind == kind && lights.has($0.device) } }

    /// The number on top (F28): the average device's seconds on in a day, or for doors the openings
    /// of all of them.
    func perDay(_ entries: [HomeUsageEntry], _ part: HomeUsagePart, _ days: Range<Int>, counted: Bool) -> Double? {
        if counted { return total(entries, part, days) }
        return Self.average(entries.compactMap { entry in
            guard let tally = entry.averaged(part, shown: shown), let value = tally.hours(days).knownSum else { return nil }
            return (value, tally.recordedSeconds(days))
        })
    }

    /// Each value counts for as long as it was recorded.
    static func average(_ values: [(value: Double, recorded: Int)]) -> Double? {
        let recorded = values.reduce(0) { $0 + $1.recorded }
        guard recorded > 0 else { return nil }
        // The share first, so one device's average is exactly its own number.
        return values.reduce(0) { $0 + $1.value * (Double($1.recorded) / Double(recorded)) }
    }

    /// One day's average of each device, added up: seconds on, or openings.
    func total(_ entries: [HomeUsageEntry], _ part: HomeUsagePart, _ days: Range<Int>) -> Double? {
        entries.map { $0.tally(part)?.hours(days).knownSum ?? nil }.knownSum
    }

    /// Against the days before (H3): only devices with enough recorded on both sides, and only when
    /// it's more than noise. Like the number on top, it's the average device's, or all doors'.
    func change(_ entries: [HomeUsageEntry], _ part: HomeUsagePart, counted: Bool) -> Double? {
        sides(entries, part, before, shown, counted: counted).flatMap { HomeUsageRule.change(from: $0.before, to: $0.after, counted: counted) }
    }

    /// What some days and some later ones are compared by, over the devices with enough recorded on
    /// both; nil when none has.
    func sides(_ entries: [HomeUsageEntry], _ part: HomeUsagePart, _ first: some Collection<Int>, _ last: some Collection<Int>, counted: Bool = false) -> (before: Double, after: Double)? {
        let sides = entries.compactMap { compared($0, part, first, last) }
        guard !sides.isEmpty else { return nil }
        if counted { return (sides.reduce(0) { $0 + $1.before }, sides.reduce(0) { $0 + $1.after }) }
        // A device counts the same on both sides, or one recorded less than before would look like a change.
        guard let before = Self.average(sides.map { ($0.before, $0.recorded) }), let after = Self.average(sides.map { ($0.after, $0.recorded) }) else { return nil }
        return (before, after)
    }

    func compared(_ entry: HomeUsageEntry, _ part: HomeUsagePart) -> (before: Double, after: Double, recorded: Int)? { compared(entry, part, before, shown) }

    private func compared(_ entry: HomeUsageEntry, _ part: HomeUsagePart, _ first: some Collection<Int>, _ last: some Collection<Int>) -> (before: Double, after: Double, recorded: Int)? {
        guard let tally = entry.averaged(part, shown: shown) else { return nil }
        let old = tally.recordedSeconds(first), new = tally.recordedSeconds(last)
        guard HomeUsageRule.isEnough(recorded: new, of: length(last)), HomeUsageRule.isEnough(recorded: old, of: length(first)) else { return nil }
        // An hour only one side has would look like a change.
        let both = zip(tally.hours(first), tally.hours(last)).compactMap { old, new in old.flatMap { old in new.map { (old, $0) } } }
        return both.isEmpty ? nil : (both.reduce(0) { $0 + $1.0 }, both.reduce(0) { $0 + $1.1 }, old + new)
    }

    // MARK: What a number leaves out

    /// Whether some clock hour was never recorded on the days shown, for a device that was recorded
    /// otherwise: its time then is missing from the number.
    func missesHours(_ entries: [HomeUsageEntry], _ kind: HomeUsageKind, _ part: HomeUsagePart) -> Bool {
        let tallies = entries.filter(isRecorded).compactMap { $0.averaged(part, shown: shown) }
        return (0..<24).contains { hour in
            // One the clocks skipped, or that hasn't reached this device yet, isn't missing.
            let due = shown.contains { day in clock.lengths[day * 24 + hour] > 0 && !isPending(kind, clock.range(day: day, hour: hour).lowerBound) }
            return due && tallies.contains { $0.perHour(shown, hour) == nil }
        }
    }

    /// How many of a part's devices have nothing recorded on the days shown, and of how many.
    func uncounted(_ kind: HomeUsageKind, _ part: HomeUsagePart, _ lights: HomeUsageLights = .all) -> (missing: Int, count: Int) {
        let missing = (self.missing + entries.filter { !isRecorded($0) }.map(\.device)).filter { $0.kind == kind && $0.isIn(part) && lights.has($0) }
        return (missing.count, missing.count + entries(kind, lights).count { isRecorded($0) && $0.device.isIn(part) })
    }

    func isRecorded(_ entry: HomeUsageEntry) -> Bool { entry.tally(.all)?.hours(shown).knownSum != nil }

    /// The most any of these was recorded that day, and whether that's enough to count as all of it.
    func recorded(_ entries: [HomeUsageEntry], _ part: HomeUsagePart, _ day: Int) -> Int {
        entries.compactMap { $0.tally(part)?.recordedSeconds(day..<day + 1) }.max() ?? 0
    }

    func isFull(_ recorded: Int, _ day: Int) -> Bool { HomeUsageRule.isEnough(recorded: recorded, of: length(day..<day + 1)) }

    /// A bar for each day; at 90 Days one for each week, the first a day short.
    var barSpans: [Range<Int>] {
        range == .quarter ? stride(from: shown.upperBound, to: shown.lowerBound, by: -7).reversed().map { max($0 - 7, shown.lowerBound)..<$0 }
            : shown.map { $0..<$0 + 1 }
    }

    func length(_ days: some Collection<Int>) -> Int { days.reduce(0) { $0 + clock.days[$1].range.count } }

    /// Nothing from these days has reached this device yet, which isn't the same as not recorded.
    func isPending(_ kind: HomeUsageKind?, _ second: Int) -> Bool { second >= (kind == .media ? throughMedia : throughHome) }

    // MARK: A grid

    /// A weekday and the days it stands for: one at 7 Days, an average of several at 30 and 90.
    struct Row: Equatable, Sendable {
        /// 0 for Monday.
        var weekday: Int
        var days: [Int]
    }

    var rows: [Row] {
        let weekdays = shown.map { (calendar.component(.weekday, from: clock.days[$0].start) + 5) % 7 }
        return (0..<7).map { weekday in Row(weekday: weekday, days: zip(shown, weekdays).filter { $0.1 == weekday }.map(\.0)) }
    }

    enum Square: Equatable, Sendable {
        /// Seconds on, or openings, in the hour, all devices added up.
        case amount(Double)
        case nothing
        case notRecorded
        case pending
        /// The clocks went forward over it.
        case skipped
        /// No day matches Only When (R6).
        case unmatched
    }

    func square(_ entries: [HomeUsageEntry], _ kind: HomeUsageKind, _ part: HomeUsagePart, _ row: Row, _ hour: Int) -> Square {
        square(entries.compactMap { $0.tally(part) }, kind, row.days, hour)
    }

    /// A clock hour over these days, whatever they are. No kind is a room in use, which is timed.
    func square(_ tallies: [HomeUsageTally], _ kind: HomeUsageKind?, _ days: [Int], _ hour: Int) -> Square {
        square(values: tallies.compactMap { $0.perHour(days, hour) }, kind, days, hour)
    }

    /// The same from what each device's hour was, where that's known already.
    func square(values: [Double], _ kind: HomeUsageKind?, _ days: [Int], _ hour: Int) -> Square {
        guard !values.isEmpty else {
            let there = days.filter { clock.lengths[$0 * 24 + hour] > 0 }
            if there.isEmpty { return .skipped }
            return there.allSatisfy { isPending(kind, clock.range(day: $0, hour: hour).lowerBound) } ? .pending : .notRecorded
        }
        return values.contains { isListed($0, kind, days) } ? .amount(values.reduce(0, +)) : .nothing
    }

    /// The same for a level: how far open, or lux. Under `least` is none.
    func square(_ level: Double?, least: Double, _ days: [Int], _ hour: Int) -> Square {
        // What isn't there at all is told apart as for any other row.
        guard let level else { return square([], nil, days, hour) }
        return level < least ? .nothing : .amount(level)
    }

    /// How long any door was open or lock unlocked. Any time at all shows: most openings last a
    /// minute or two, so an average over the days is soon under one. Of several, none was open only
    /// when that's known of each of them (D8).
    func square(_ open: HomeUsageOpen?, _ days: [Int], _ hour: Int) -> Square {
        guard let open, let average = open.tally.perHour(days, hour) else { return square([], nil, days, hour) }
        if average > 0 { return .amount(average) }
        return days.contains { open.sure[$0 * 24 + hour] >= HomeUsageTally.least } ? .nothing : square([], nil, days, hour)
    }

    /// Worth a line in a square's list: anything on one day, but not an average under a minute.
    private func isListed(_ perHour: Double, _ kind: HomeUsageKind?, _ days: [Int]) -> Bool {
        days.count == 1 ? perHour > 0 : perHour >= (kind?.isCounted == true ? 0.05 : 60)
    }

    // MARK: A square's popover (H6)

    struct Moment: Equatable, Sendable {
        struct Line: Equatable, Sendable, Identifiable {
            var device: HomeUsageDevice
            /// Seconds on, or openings.
            var amount: Double
            var scene: Scene?
            var id: String { device.id }
        }

        /// The scene most often shown when it came on, how many times, and of how many checked.
        struct Scene: Equatable, Sendable {
            var key: String
            var count: Int
            var checked: Int
        }

        var kind: HomeUsageKind
        var part: HomeUsagePart
        /// Main or secondary lights; all for any other kind, and where there's one kind of light.
        var lights = HomeUsageLights.all
        var weekday: Int
        var hour: Int
        var square: Square
        /// One day, or how many recorded ones it's the average of.
        var day: Date?
        var averaged: Int
        /// On one day, how much of the hour was recorded when it wasn't all of it.
        var recorded: Int?
        /// Longest first.
        var lines: [Line]
    }

    func moment(_ kind: HomeUsageKind, _ part: HomeUsagePart, _ lights: HomeUsageLights = .all, row: Row, hour: Int) -> Moment {
        let entries = entries(kind, lights)
        let tallies = entries.compactMap { entry in entry.tally(part).map { (entry, $0) } }
        let recorded = row.days.map { day in tallies.map { Int($0.1.recorded[day * 24 + hour]) }.max() ?? 0 }
        let square = square(entries, kind, part, row, hour)
        let isOneDay = row.days.count == 1
        let lines = tallies.compactMap { entry, tally -> Moment.Line? in
            guard let perHour = tally.perHour(row.days, hour), isListed(perHour, kind, row.days) else { return nil }
            // One day is what happened, not an average, so it's never more than was recorded.
            let amount = isOneDay ? Double(tally.amount[row.days[0] * 24 + hour]) : perHour
            return .init(device: entry.device, amount: amount, scene: scene(entry, tally, row, hour))
        }
        let length = row.days.first.map { Int(clock.lengths[$0 * 24 + hour]) } ?? 0
        return Moment(kind: kind, part: part, lights: lights, weekday: row.weekday, hour: hour, square: square,
                      day: isOneDay ? clock.days[row.days[0]].start : nil, averaged: recorded.count { $0 >= Int(HomeUsageTally.least) },
                      recorded: isOneDay && recorded[0] < length - 60 ? recorded[0] : nil,
                      lines: lines.sorted { ($0.amount, $1.device.name) > ($1.amount, $0.device.name) })
    }

    /// Of the times it was turned on that this square's time belongs to, following the squircle. One
    /// turn-on counts once, however often a humidifier mists before it's off again.
    private func scene(_ entry: HomeUsageEntry, _ tally: HomeUsageTally, _ row: Row, _ hour: Int) -> Moment.Scene? {
        guard !entry.scenes.isEmpty else { return nil }
        let within = row.days.map { clock.range(day: $0, hour: hour) }
        let spans = UsageRanges.intersection(tally.spans, within)
        var next = 0
        // Both are in order, so each time on is looked at once.
        let saved = entry.turnedOn.compactMap { on -> (start: Int, key: String)? in
            while next < spans.count, spans[next].upperBound <= on.lowerBound { next += 1 }
            guard next < spans.count, spans[next].lowerBound < on.upperBound else { return nil }
            return entry.scenes[on.lowerBound].map { (on.lowerBound, $0) }
        }
        let times = Dictionary(grouping: saved.filter { $0.key != UsageBlock.noScene }, by: \.key)
        guard let most = times.max(by: { ($0.value.count, $0.value.last?.start ?? 0) < ($1.value.count, $1.value.last?.start ?? 0) }) else { return nil }
        return .init(key: most.key, count: most.value.count, checked: saved.count)
    }
}

/// Everything the screen shows for one range, worked out ahead so drawing it does no sums.
nonisolated struct HomeUsageReport: Sendable {
    struct Bar: Equatable, Sendable {
        var days: Range<Int>
        var start: Date
        /// The same average as the kind's number, for these days; nil when less than half was recorded.
        var value: Double?
        var isPending: Bool
    }

    struct Kind: Equatable, Sendable, Identifiable {
        var kind: HomeUsageKind
        /// Its page's number: the average device's day, or all doors' openings. Nil when none of it was recorded.
        /// Lights are the main ones where there are both (F41, U3).
        var perDay: Double?
        var change: Double?
        var bars: [Bar]
        /// The average secondary light's day, where there are both.
        var secondary: Double?
        var id: String { kind.id }
    }

    struct Page: Equatable, Sendable {
        struct Line: Equatable, Sendable, Identifiable {
            var device: HomeUsageDevice
            var total: Double
            var change: Double?
            /// Each clock hour's average; nil when it wasn't recorded.
            var hours: [Double?]
            var id: String { device.id }
        }

        var part: HomeUsagePart
        /// The average device's day, or all doors' openings (F28).
        var perDay: Double?
        var change: Double?
        var rows: [HomeUsage.Row]
        var squares: [[HomeUsage.Square]]
        /// The strongest color.
        var most: Double
        /// Most first; one that wasn't used is left out.
        var lines: [Line]
        /// Devices and hours the number leaves out.
        var notes: [String] = []
    }

    /// Whether there's a lock, which has a row in All Together but none under By Kind.
    private let hasLocks: Bool

    /// Why there's nothing to show.
    enum Empty: Equatable, Sendable {
        case noDevices
        /// Recording began today, and only full days are shown.
        case firstDay
        case nothingRecorded
    }

    /// Stays the same while the numbers do, so what's drawn from it is left alone.
    let id = UUID()
    let usage: HomeUsage
    private(set) var heartbeat: UsageHeartbeat
    /// Whether anything at all was recorded on the days shown.
    var hasUsage = false
    /// What was added or changed on the days shown (F50); only about lights so far.
    let changes: HomeUsageChanges
    /// What someone marked as changed on the days shown, oldest first (F47).
    let marked: [HomeUsageMarkedChange]
    var kinds: [Kind] = []
    var pages: [HomeUsageKind: [Page]] = [:]
    /// A kind's time over the range (F31); only the lights' so far.
    private(set) var trends: [HomeUsageKind: HomeUsageTrend] = [:]
    /// Main and secondary lights' own pages and trends (F41, U2). Empty with one kind of light, whose
    /// page is `pages[.lights]`; with both, that's All.
    private var lights: [HomeUsageLights: (pages: [Page], trend: HomeUsageTrend?)] = [:]
    /// Left On and the like, for the lights and the part of their time picked (F50, E5).
    private var lists: [HomeUsageLights: [HomeUsagePart: HomeUsageLightList]] = [:]
    /// The Doors page (F54): all of them, then those with and without locks where there are both.
    private(set) var doors: [HomeUsageDoorChoice: HomeUsageDoorPage] = [:]
    /// The first day anything was recorded.
    let firstDay: Date?
    /// Every type on one clock.
    let together: HomeUsageTogether
    /// The Air page and its card on the overview (F63); empty without any reading.
    let air: HomeUsageAir
    /// Whether recording began after the days shown.
    private var isFirstDay = false

    init(_ usage: HomeUsage, kinds present: Set<HomeUsageKind>, heartbeat: UsageHeartbeat, firstDay: Date?, changes: HomeUsageChanges = .none,
         marked: [HomeUsageMarkedChange] = []) {
        self.usage = usage
        self.marked = marked
        self.heartbeat = heartbeat
        self.changes = changes
        self.firstDay = firstDay
        // One may only be here with its door (F54).
        let present = (usage.entries.map(\.device) + usage.missing).contains { $0.kind == .locks } ? present.union([.locks]) : present
        hasLocks = present.contains(.locks)
        together = HomeUsageTogether(usage, kinds: present)
        air = HomeUsageAir(usage, firstDay: firstDay)
        let shown = usage.shown
        isFirstDay = firstDay.map { Int($0.timeIntervalSince1970) >= usage.clock.days[shown.upperBound - 1].range.upperBound } ?? false
        if let locks = usage.locks { hasUsage = locks.tally.recordedSeconds(shown) > 0 }
        for kind in HomeUsageKind.listed where present.contains(kind) {
            let entries = usage.entries(kind)
            let hours = Dictionary(uniqueKeysWithValues: Self.parts(kind, entries, usage).map { ($0, Self.hours(kind, $0, entries, usage)) })
            func pages(_ lights: HomeUsageLights = .all) -> [Page] {
                let own = lights == .all ? entries : entries.filter { lights.has($0.device) }
                return Self.parts(kind, own, usage).map { Self.page(kind, $0, lights, hours[$0] ?? [], own, usage) }
            }
            func trend(_ lights: HomeUsageLights = .all) -> HomeUsageTrend? { HomeUsageTrend.make(kind, usage, lights, changes: changes, firstDay: firstDay) }
            let all = pages()
            self.pages[kind] = all
            if all[0].perDay != nil {
                hasUsage = true
                trends[kind] = trend()
            }
            if kind == .doors { doors = HomeUsageDoorPage.make(usage, firstDay: firstDay) }
            if kind == .lights {
                for picked in usage.hasBothLights ? HomeUsageLights.allCases : [.all] {
                    lists[picked] = Dictionary(uniqueKeysWithValues: all.map { ($0.part, HomeUsageLightList(usage, picked, $0.part, firstDay: firstDay)) })
                }
            }
            if kind == .lights, usage.hasBothLights {
                let main = pages(.main), secondary = pages(.secondary)
                lights = [.main: (main, trend(.main)), .secondary: (secondary, trend(.secondary))]
                kinds.append(Kind(kind: kind, perDay: main[0].perDay, change: main[0].change, bars: Self.bars(kind, usage.entries(kind, .main), usage), secondary: secondary[0].perDay))
            } else {
                kinds.append(Kind(kind: kind, perDay: all[0].perDay, change: all[0].change, bars: Self.bars(kind, entries, usage)))
            }
        }
    }

    /// This one when the new one says the same, with only the time the recorder was last seen
    /// brought up to date. Everything else is worked out from what's compared here.
    func updated(to new: HomeUsageReport) -> HomeUsageReport {
        guard usage == new.usage, kinds.map(\.kind) == new.kinds.map(\.kind), isFirstDay == new.isFirstDay,
              changes == new.changes, marked == new.marked else { return new }
        var same = self
        same.heartbeat = new.heartbeat
        return same
    }

    /// The rooms and lights that make up a part's time (F50, E5).
    func list(_ picked: HomeUsageLights, _ part: HomeUsagePart) -> HomeUsageLightList { lists[hasBothLights ? picked : .all]?[part] ?? HomeUsageLightList() }

    /// Whether the Lights page goes through main and secondary (F41, U2).
    var hasBothLights: Bool { !lights.isEmpty }

    /// A kind's pages, for the lights picked where there are both.
    func pages(_ kind: HomeUsageKind, _ picked: HomeUsageLights) -> [Page]? { (kind == .lights ? lights[picked]?.pages : nil) ?? pages[kind] }

    func trend(_ kind: HomeUsageKind, _ picked: HomeUsageLights) -> HomeUsageTrend? {
        // One without anything recorded has none, which isn't all of them's.
        if kind == .lights, let own = lights[picked] { own.trend } else { trends[kind] }
    }

    /// What to say instead of the overview, or of a kind's page; nil when there's something to show.
    func empty(_ kind: HomeUsageKind? = nil) -> Empty? {
        if kind == .air {
            // The room's readings are enough for its page (F34, Q4).
            if usage.readings != nil { return nil }
            if pages[.air] == nil { return isFirstDay ? .firstDay : .nothingRecorded }
        }
        if (kinds.isEmpty && !hasLocks) || kind.map({ pages[$0] == nil }) == true { return .noDevices }
        return hasUsage ? nil : isFirstDay ? .firstDay : .nothingRecorded
    }

    /// Whether a kind has something to show; the Air page has a room's readings without its devices.
    func hasPage(_ kind: HomeUsageKind) -> Bool { pages[kind] != nil || kind == .air && usage.readings != nil }

    /// Whether the number of any of these kinds is missing some hours.
    func missesHours(_ kinds: [HomeUsageKind]) -> Bool { kinds.contains { pages[$0]?[0].notes.contains(HomeUsageText.missesHours) == true } }

    /// The TVs and speakers have their own log; the overview goes by whichever is older.
    func lastSeen(_ kind: HomeUsageKind?) -> Date? {
        let hasMedia = usage.entries.contains { $0.device.subject.bridgeID != nil }
        return switch kind {
        case .media: hasMedia ? heartbeat.media : heartbeat.home
        case nil where hasMedia: heartbeat.home.flatMap { home in heartbeat.media.map { min(home, $0) } }
        default: heartbeat.home
        }
    }

    /// The squircle's choices, All first; only All when there's nothing to cycle.
    private static func parts(_ kind: HomeUsageKind, _ entries: [HomeUsageEntry], _ usage: HomeUsage) -> [HomeUsagePart] {
        func used(_ part: HomeUsagePart) -> Double { usage.total(entries, part, usage.shown) ?? 0 }
        let parts: [HomeUsagePart]
        switch kind {
        case .lights: parts = entries.contains { $0.tallies[.vacant] != nil } ? [.occupied, .vacant] : []
        case .media:
            let apps = Set(entries.flatMap(\.tallies.keys)).filter { if case .app = $0 { true } else { false } }
            parts = apps.map { ($0, used($0)) }.filter { $0.1 > 0 }.sorted { ($0.1, "\($1.0)") > ($1.1, "\($0.0)") }.map(\.0)
                + [.speakers, .noApp].filter { used($0) > 0 }
        case .air: parts = [.purifiers, .fans, .humidifiers].filter { part in entries.contains { $0.key(part) != nil } }
        // The Doors page goes through `HomeUsageDoorChoice`.
        case .doors, .heating, .locks: parts = []
        }
        // One part alone is all of it.
        return [.all] + (parts.count > 1 ? parts : [])
    }

    /// What a device adds to a part's page, worked out once however many pages it's on.
    private struct Hours {
        var device: HomeUsageDevice
        /// For each of the grid's rows, its hours.
        var rows: [[Double?]]
        /// Nil when it was hardly used.
        var line: Page.Line?
    }

    private static func hours(_ kind: HomeUsageKind, _ part: HomeUsagePart, _ entries: [HomeUsageEntry], _ usage: HomeUsage) -> [Hours] {
        let rows = usage.rows
        return entries.compactMap { entry in
            guard let tally = entry.tally(part) else { return nil }
            var line = Self.line(entry, tally, usage.shown)
            line?.change = usage.change([entry], part, counted: kind.isCounted)
            return Hours(device: entry.device, rows: rows.map { tally.hours($0.days) }, line: line)
        }
    }

    /// A device's average day over some days; nil when it was hardly used.
    private static func line(_ entry: HomeUsageEntry, _ tally: HomeUsageTally, _ days: Range<Int>) -> Page.Line? {
        let hours = tally.hours(days)
        guard let total = hours.knownSum, total >= (entry.device.kind.isCounted ? 0.05 : 60) else { return nil }
        return Page.Line(device: entry.device, total: total, hours: hours)
    }

    /// By Device: all of a kind's devices or one room's, over the range or the day or week picked, which
    /// has nothing to compare (F63, V6).
    func devices(_ kind: HomeUsageKind, room: String? = nil, days: Range<Int>? = nil) -> [Page.Line] {
        guard let days else { return (pages[kind]?[0].lines ?? []).filter { room == nil || $0.device.roomID == room } }
        return Self.sorted(usage.entries(kind).filter { room == nil || $0.device.roomID == room }.compactMap { entry in entry.tally(.all).flatMap { Self.line(entry, $0, days) } })
    }

    /// Whether any of them was recorded on the day or week picked: an empty By Device then means none ran.
    func isRecorded(_ kind: HomeUsageKind, room: String? = nil, days: Range<Int>) -> Bool {
        usage.entries(kind).contains { (room == nil || $0.device.roomID == room) && $0.tally(.all)?.hours(days).knownSum != nil }
    }

    /// Most first.
    private static func sorted(_ lines: [Page.Line]) -> [Page.Line] { lines.sorted { ($0.total, $1.device.name) > ($1.total, $0.device.name) } }

    private static func page(_ kind: HomeUsageKind, _ part: HomeUsagePart, _ lights: HomeUsageLights, _ hours: [Hours], _ entries: [HomeUsageEntry], _ usage: HomeUsage) -> Page {
        let rows = usage.rows, own = lights == .all ? hours : hours.filter { lights.has($0.device) }
        let squares = rows.enumerated().map { index, row in
            (0..<24).map { hour in usage.square(values: own.compactMap { $0.rows[index][hour] }, kind, row.days, hour) }
        }
        let most = squares.joined().reduce(0.0) { if case .amount(let amount) = $1 { max($0, amount) } else { $0 } }
        let lines = own.compactMap(\.line)
        let perDay = usage.perDay(entries, part, usage.shown, counted: kind.isCounted), uncounted = usage.uncounted(kind, part, lights)
        let notes = perDay == nil ? [] : [HomeUsageText.uncounted(uncounted.missing, of: uncounted.count, kind),
                                         usage.missesHours(entries, kind, part) ? HomeUsageText.missesHours : nil].compactMap(\.self)
        return Page(part: part, perDay: perDay, change: usage.change(entries, part, counted: kind.isCounted),
                    rows: rows, squares: squares, most: most, lines: sorted(lines), notes: notes)
    }

    private static func bars(_ kind: HomeUsageKind, _ entries: [HomeUsageEntry], _ usage: HomeUsage) -> [Bar] {
        usage.barSpans.map { days in
            let start = usage.clock.days[days.lowerBound].range.lowerBound, length = usage.length(days)
            let recorded = entries.compactMap { $0.tally(.all)?.recordedSeconds(days) }.max() ?? 0
            // A bar for an hour or two would look like a day of little use.
            return Bar(days: days, start: usage.clock.days[days.lowerBound].start,
                       value: 2 * recorded >= length ? usage.perDay(entries, .all, days, counted: kind.isCounted) : nil,
                       isPending: recorded == 0 && usage.isPending(kind, start))
        }
    }
}
