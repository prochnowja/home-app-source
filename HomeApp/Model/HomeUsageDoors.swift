import Foundation

// The Doors page (F54): each door with its lock, a bar for each day
// from midnight to midnight, and the numbers over them. Open and unlocked time come from the same
// `HomeUsageOpen` as All Together's rows, and openings from the same tally as By Kind. Worked out with
// the report, off the main thread; `HomeUsageDoorsCards` only draws it.

/// Which doors the page is about (R1), by whether they have a lock.
nonisolated enum HomeUsageDoorChoice: String, CaseIterable, Identifiable, Sendable {
    case all, withLocks, withoutLocks

    var id: String { rawValue }

    var name: String {
        switch self {
        case .all: String(localized: "All")
        case .withLocks: String(localized: "With Locks")
        case .withoutLocks: String(localized: "Without Locks")
        }
    }

    func has(_ door: HomeUsageDoor) -> Bool { self == .all || door.hasLock == (self == .withLocks) }
}

/// A door sensor, with the lock combined with it (35) if it has one, or a lock with no door sensor (R2, R3).
nonisolated struct HomeUsageDoor: Equatable, Sendable, Identifiable {
    /// The door's, or the lock's where there's no sensor.
    var device: HomeUsageDevice
    /// What's recorded of the sensor and of the lock; nil where nothing is, or there's none.
    var sensor: HomeUsageEntry?, lock: HomeUsageEntry?

    var id: String { device.id }
    var hasSensor: Bool { device.kind == .doors }
    var hasLock: Bool { !hasSensor || device.subject.lock != nil }

    /// The locks combined with these doors that aren't among them: in another room than the one picked, or
    /// hidden from their own.
    static func otherLocks(_ devices: [HomeUsageDevice]) -> [HomeUsageDevice] {
        let listed = Set(devices.filter { $0.kind == .locks }.flatMap(\.subject.services))
        return devices.compactMap { door in
            guard door.kind == .doors, let lock = door.subject.lock, !listed.contains(lock) else { return nil }
            return HomeUsageDevice(id: door.id + "/" + lock, name: door.name, room: door.room, roomID: door.roomID, kind: .locks, subject: UsageSubject(kind: .lock, services: [lock]))
        }
    }

    /// Every door there is, recorded or not. A lock is listed once: with its door, wherever that is.
    static func make(_ devices: [HomeUsageDevice], _ entries: [HomeUsageEntry]) -> [HomeUsageDoor] {
        let found = Dictionary(entries.map { ($0.device.id, $0) }, uniquingKeysWith: { first, _ in first })
        let locks = Dictionary(entries.filter { $0.device.kind == .locks }.flatMap { entry in entry.device.subject.services.map { ($0, entry) } }, uniquingKeysWith: { first, _ in first })
        let combined = Set(devices.compactMap { $0.kind == .doors ? $0.subject.lock : nil })
        return devices.compactMap { device in
            switch device.kind {
            case .doors: HomeUsageDoor(device: device, sensor: found[device.id], lock: device.subject.lock.flatMap { locks[$0] })
            case .locks where !device.hasDoor && combined.isDisjoint(with: device.subject.services): HomeUsageDoor(device: device, lock: found[device.id])
            default: nil
            }
        }
    }
}

/// One day's bar. Places are hours on the day's own clock, 0 to 24.
nonisolated struct HomeUsageDoorDay: Equatable, Sendable {
    /// Its place in the clock's days.
    var day: Int
    var open: [Range<Double>]
    var unlocked: [Range<Double>]
    /// When it isn't known whether a door was open or a lock unlocked (R8). One that's known to have been
    /// is still in the two above.
    var unknown: [Range<Double>]
    /// Hours the clocks skipped.
    var skipped: [Range<Double>]
    /// Nothing after this has reached this device yet.
    var through: Double
    /// Seconds any door was open, nil without a door sensor, and any lock unlocked, nil without a lock.
    var openTime: Int?, unlockedTime: Int?
    var unknownTime: Int
    var openings: Int
    /// Whether anything at all is known of it.
    var isRecorded: Bool
}

/// The page for some of the doors, or one door's row on it.
nonisolated struct HomeUsageDoorPage: Equatable, Sendable {
    struct Row: Equatable, Sendable, Identifiable {
        var door: HomeUsageDoor
        var numbers: Numbers
        var days: [HomeUsageDoorDay]
        var id: String { door.id }
    }

    /// An average day of the ones shown (R7). Nil where nothing is recorded, or there's no such thing.
    struct Numbers: Equatable, Sendable {
        var hasSensors: Bool, hasLocks: Bool
        /// Seconds any lock was unlocked, and any door open.
        var unlocked: Double?, open: Double?
        /// Every door's, added up.
        var openings: Double?

        /// The main number: unlocked time where there's a lock, else time open.
        var lead: Double? { hasLocks ? unlocked : open }
    }

    var choice: HomeUsageDoorChoice
    var numbers: Numbers
    /// How the main number compares, by the Lights page's rule (F50, E6).
    var trend: Double?
    /// Any door open and any lock unlocked, known only while all of them were recorded; nil where none is.
    var open: HomeUsageOpen?, unlocked: HomeUsageOpen?
    /// A week from Monday to Sunday, as on the other pages; more days oldest first, ending yesterday.
    var days: [HomeUsageDoorDay]
    /// Doors with locks first, each most used first.
    var rows: [Row]
    /// Devices and hours the numbers leave out.
    var notes: [String]

    /// All, and the other two where there are both.
    static func make(_ usage: HomeUsage, firstDay: Date? = nil) -> [HomeUsageDoorChoice: HomeUsageDoorPage] {
        guard !usage.doorways.isEmpty else { return [:] }
        let rows = usage.doorways.map { door in
            let open = door.sensor?.open, unlocked = door.lock?.open
            return Row(door: door, numbers: numbers([door], open, unlocked, usage), days: days([door], open, unlocked, usage))
        }
        .sorted { a, b in
            if a.door.hasLock != b.door.hasLock { return a.door.hasLock }
            let first = a.numbers.lead ?? -1, second = b.numbers.lead ?? -1
            return first == second ? a.door.device.name.localizedStandardCompare(b.door.device.name) == .orderedAscending : first > second
        }
        let kinds = Set(rows.map(\.door.hasLock))
        let choices: [HomeUsageDoorChoice] = kinds.count == 2 ? HomeUsageDoorChoice.allCases : [.all]
        return Dictionary(uniqueKeysWithValues: choices.map { ($0, page($0, rows, usage, firstDay)) })
    }

    private static func page(_ choice: HomeUsageDoorChoice, _ rows: [Row], _ usage: HomeUsage, _ firstDay: Date?) -> HomeUsageDoorPage {
        let rows = rows.filter { choice.has($0.door) }, doors = rows.map(\.door)
        let sensors = doors.compactMap(\.sensor), locks = doors.compactMap(\.lock)
        let open = HomeUsageOpen(sensors.compactMap(\.open), clock: usage.clock), unlocked = HomeUsageOpen(locks.compactMap(\.open), clock: usage.clock)
        let numbers = numbers(doors, open, unlocked, usage)
        var notes: [String] = []
        if numbers.unlocked != nil || numbers.open != nil {
            let missing = doors.count { door in
                door.hasSensor && door.sensor.map(usage.isRecorded) != true || door.hasLock && door.lock.map(usage.isRecorded) != true
            }
            if let note = HomeUsageText.uncounted(missing, of: doors.count, .doors) { notes.append(note) }
            if usage.missesHours(sensors, .doors, .all) || usage.missesHours(locks, .locks, .all) || [open, unlocked].contains(where: { $0?.missesSome(usage.shown) == true }) { notes.append(HomeUsageText.missesHours) }
        }
        let trend = trend(numbers.hasLocks ? locks : sensors, usage, firstDay)
        // The averages are of what's recorded, as on the other pages, but one with nothing recorded may have
        // been open or unlocked at any time (R8).
        let anyOpen = open?.known(ofAll: doors.filter(\.hasSensor).allSatisfy { $0.sensor?.open != nil }, clock: usage.clock)
        let anyUnlocked = unlocked?.known(ofAll: doors.filter(\.hasLock).allSatisfy { $0.lock?.open != nil }, clock: usage.clock)
        return HomeUsageDoorPage(choice: choice, numbers: numbers, trend: trend, open: anyOpen, unlocked: anyUnlocked, days: days(doors, anyOpen, anyUnlocked, usage), rows: rows, notes: notes)
    }

    /// Only over the time all of them were recorded: one that wasn't on one side would look like a change.
    private static func trend(_ entries: [HomeUsageEntry], _ usage: HomeUsage, _ firstDay: Date?) -> Double? {
        let opens = entries.compactMap(\.open)
        guard let first = opens.first else { return nil }
        let known = opens.dropFirst().reduce(first.known) { UsageRanges.intersection($0, $1.known) }
        let together = HomeUsageOpen(UsageRanges.intersection(UsageRanges.union(opens.flatMap(\.tally.spans)), known), known: known, clock: usage.clock)
        let entry = HomeUsageEntry(device: entries[0].device, main: [], activity: entries[0].activity, tallies: [.all: together.tally], turnedOn: [], scenes: [:])
        return usage.trend([entry], .all, firstDay: firstDay)
    }

    private static func numbers(_ doors: [HomeUsageDoor], _ open: HomeUsageOpen?, _ unlocked: HomeUsageOpen?, _ usage: HomeUsage) -> Numbers {
        Numbers(hasSensors: doors.contains(where: \.hasSensor), hasLocks: doors.contains(where: \.hasLock),
                unlocked: unlocked?.perDay(usage.shown), open: open?.perDay(usage.shown), openings: usage.total(doors.compactMap(\.sensor), .all, usage.shown))
    }

    private static func days(_ doors: [HomeUsageDoor], _ open: HomeUsageOpen?, _ unlocked: HomeUsageOpen?, _ usage: HomeUsage) -> [HomeUsageDoorDay] {
        let clock = usage.clock, shown = usage.shown
        let first = clock.days[shown.lowerBound].range.lowerBound, through = min(clock.days[shown.upperBound - 1].range.upperBound, usage.throughHome)
        let hasSensors = doors.contains(where: \.hasSensor), hasLocks = doors.contains(where: \.hasLock)
        // Both have to be known to say it was closed and locked. One nobody recorded isn't.
        var certain = [first..<max(first, through)]
        if hasSensors { certain = UsageRanges.intersection(certain, open?.certain ?? []) }
        if hasLocks { certain = UsageRanges.intersection(certain, unlocked?.certain ?? []) }
        let unknown = first < through ? UsageRanges.subtract(certain, from: first..<through) : []
        let places = (open: clock.places(open?.tally.spans ?? []), unlocked: clock.places(unlocked?.tally.spans ?? []), unknown: clock.places(unknown))
        let unknownSeconds = clock.seconds(unknown), sensors = doors.compactMap { $0.sensor?.tally(.all) }
        func sum(_ amounts: [Int32], _ day: Int) -> Int { amounts[day * 24..<(day + 1) * 24].reduce(0) { $0 + Int($1) } }
        let inOrder = usage.range == .week ? usage.rows.flatMap(\.days) : Array(shown)
        return inOrder.map { day in
            let range = clock.days[day].range, reached = range.clamped(to: first..<max(first, through))
            let unknownTime = sum(unknownSeconds, day), openTime = open.map { sum($0.tally.amount, day) } ?? 0, unlockedTime = unlocked.map { sum($0.tally.amount, day) } ?? 0
            return HomeUsageDoorDay(day: day, open: places.open[day], unlocked: places.unlocked[day], unknown: places.unknown[day],
                                    skipped: (0..<24).filter { clock.lengths[day * 24 + $0] == 0 }.map { Double($0)..<Double($0 + 1) },
                                    through: reached.isEmpty ? 0 : reached == range ? 24 : clock.places([reached])[day].last?.upperBound ?? 0,
                                    openTime: hasSensors ? openTime : nil, unlockedTime: hasLocks ? unlockedTime : nil, unknownTime: unknownTime,
                                    openings: sensors.reduce(0) { $0 + sum($1.amount, day) },
                                    isRecorded: openTime > 0 || unlockedTime > 0 || reached.count - unknownTime >= Int(HomeUsageTally.least))
        }
    }
}

nonisolated extension HomeUsageOpen {
    /// Seconds in an average day of these, by the same hours as All Together's row: one nobody can say was
    /// closed isn't counted as none (D8). Nil when that's all of them.
    func perDay(_ days: Range<Int>) -> Double? {
        (0..<24).map { hour -> Double? in
            guard let average = tally.perHour(days, hour) else { return nil }
            return average > 0 || days.contains { sure[$0 * 24 + hour] >= HomeUsageTally.least } ? average : nil
        }.knownSum
    }

    /// The same where others with nothing recorded belong to it: then it's only known while one of these was on.
    func known(ofAll isAll: Bool, clock: HomeUsageClock) -> HomeUsageOpen {
        guard !isAll else { return self }
        var open = self
        open.certain = tally.spans
        open.sure = tally.amount
        return open
    }

    /// Whether some of several weren't recorded while others were, so their time open then may be missing.
    func missesSome(_ days: Range<Int>) -> Bool {
        (days.lowerBound * 24..<days.upperBound * 24).contains { tally.recorded[$0] - sure[$0] >= HomeUsageTally.least }
    }
}

// MARK: An hour's popover

nonisolated struct HomeUsageDoorMoment: Equatable, Sendable {
    /// What's known of a door or a lock in one hour.
    enum State: Equatable, Sendable {
        /// Seconds open or unlocked.
        case on(Int)
        /// Closed or locked.
        case off
        /// Not recorded, not here yet, or an hour the clocks skipped.
        case unknown(HomeUsage.Square)
    }

    struct States: Equatable, Sendable {
        /// Nil without a door sensor, and without a lock.
        var open: State?, unlocked: State?
        /// Seconds of the hour that are known, when that isn't all of it.
        var recorded: Int?
    }

    struct Line: Equatable, Sendable, Identifiable {
        var device: HomeUsageDevice
        var states: States
        var id: String { device.id }
    }

    var choice: HomeUsageDoorChoice
    var day: Date
    /// 0 is Monday.
    var weekday: Int
    var hour: Int
    /// All of these doors as one, for VoiceOver.
    var all: States
    var lines: [Line]
    /// Why there's nothing to list: the hour hasn't reached this device, or the clocks skipped it.
    var empty: HomeUsage.Square?
}

nonisolated extension HomeUsage {
    /// 0 for Monday.
    func weekday(_ day: Int) -> Int { (calendar.component(.weekday, from: clock.days[day].start) + 5) % 7 }

    private func state(_ open: HomeUsageOpen?, _ cell: Int) -> HomeUsageDoorMoment.State {
        // Seen at all is enough, as the bar shows it.
        if let amount = open?.tally.amount[cell], amount > 0 { return .on(Int(amount)) }
        let square = square(open, [cell / 24], cell % 24)
        return square == .nothing ? .off : .unknown(square)
    }

    private func states(_ open: HomeUsageOpen?, _ unlocked: HomeUsageOpen?, hasSensors: Bool, hasLocks: Bool, _ cell: Int) -> HomeUsageDoorMoment.States {
        let door = hasSensors ? state(open, cell) : nil, lock = hasLocks ? state(unlocked, cell) : nil
        // Of what's said here; "Not recorded" says the rest.
        func known(_ state: HomeUsageDoorMoment.State?, _ open: HomeUsageOpen?) -> Int? {
            switch state {
            case .on?, .off?: open.map { Int($0.sure[cell]) }
            case .unknown?, nil: nil
            }
        }
        let seconds = [known(door, open), known(lock, unlocked)].compactMap(\.self).min()
        return .init(open: door, unlocked: lock, recorded: seconds.flatMap { $0 < Int(clock.lengths[cell]) - 60 ? $0 : nil })
    }

    func moment(_ page: HomeUsageDoorPage, day: Int, hour: Int) -> HomeUsageDoorMoment {
        let cell = day * 24 + hour
        let lines = page.rows.map { row in
            let door = row.door
            return HomeUsageDoorMoment.Line(device: door.device, states: states(door.sensor?.open, door.lock?.open, hasSensors: door.hasSensor, hasLocks: door.hasLock, cell))
        }
        let isPending = isPending(.doors, clock.range(day: day, hour: hour).lowerBound)
        return HomeUsageDoorMoment(choice: page.choice, day: clock.days[day].start, weekday: weekday(day), hour: hour,
                                   all: states(page.open, page.unlocked, hasSensors: page.numbers.hasSensors, hasLocks: page.numbers.hasLocks, cell),
                                   lines: lines, empty: clock.lengths[cell] == 0 ? .skipped : isPending ? .pending : nil)
    }
}

// MARK: Drawing a bar

/// Where things are along one bar, in points (R4, R5, R9).
nonisolated struct HomeUsageDoorBar: Equatable {
    /// An opening or an unlocking is never narrower, so a short one isn't missed.
    static let least = 2.0

    var openings: [Range<Double>]
    var unlocked: [Range<Double>]
    var unknown: [Range<Double>]
    /// Not here yet, or skipped by the clocks: neither closed nor unknown.
    var blank: [Range<Double>]
    /// The left edge of each open-lock symbol.
    var symbols: [Double]

    /// `symbol` is the symbol's width; nil for a bar without them.
    init(_ day: HomeUsageDoorDay, width: Double, symbol: Double? = nil) {
        let scale = width / 24
        func scaled(_ places: [Range<Double>]) -> [Range<Double>] { places.map { $0.lowerBound * scale..<$0.upperBound * scale } }
        func widened(_ places: [Range<Double>]) -> [Range<Double>] {
            scaled(places).map { place in
                guard place.upperBound - place.lowerBound < Self.least else { return place }
                let start = max(0, min(place.lowerBound, width - Self.least))
                return start..<start + Self.least
            }
        }
        let openings = widened(day.open), unlocked = widened(day.unlocked)
        self.openings = openings
        self.unlocked = unlocked
        unknown = scaled(day.unknown)
        blank = scaled(day.skipped + (day.through < 24 ? [day.through..<24] : []))
        symbols = symbol.map { symbol in unlocked.compactMap { Self.spot(in: $0, clear: openings, width: symbol) } } ?? []
    }

    /// The first place in a stretch that's as wide as the symbol and that no opening (in order) covers.
    static func spot(in stretch: Range<Double>, clear openings: [Range<Double>], width: Double, margin: Double = 1) -> Double? {
        var at = stretch.lowerBound + margin
        for opening in openings where opening.upperBound + margin > at {
            if at + width + margin <= opening.lowerBound { break }
            at = opening.upperBound + margin
        }
        return at + width <= stretch.upperBound ? at : nil
    }

    /// How tall the unlocked bar is along the bottom: at most half, so there's room above it for openings.
    static func lockHeight(_ height: Double) -> Double { min(max(height * 0.22, 4), height / 2) }
}
