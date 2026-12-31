import Foundation

// Air Quality on the Air page (F34, Q0 to Q12): a room's air
// quality, humidity and temperature by clock hour, over rows of what may change them. It's in the
// same table of days by clock hours as the rest of Home Usage, from what's already recorded.
// Nothing here is about the Air page itself, so another reading or row can join it on another page.
// Zones and the average of all rooms (F36) are the same card.
// `HomeUsageAir` has its days, rooms and weekdays (F63).

/// What the card's line is about (Q1a), or its columns (Z1), in the order the Air page offers them:
/// it opens on the first there is (F63, V4).
nonisolated enum HomeUsageReading: String, CaseIterable, Identifiable, Sendable {
    case zones, airQuality, humidity, temperature

    var id: String { rawValue }
    /// `UsageNames`' short name for the averages it's read from, or for a rating's own times.
    var what: String {
        switch self {
        case .airQuality: "pm25"
        case .humidity: "humidity"
        case .temperature: "temperature"
        case .zones: "airQuality"
        }
    }

    /// Those with an average for every 5 minutes.
    static let averaged: [HomeUsageReading] = [.airQuality, .humidity, .temperature]
    /// A purifier's own counts only while it's on (Q0).
    var needsPower: Bool { self == .airQuality || self == .zones }

    /// `UsageNames`' short names for the sensors that measure them.
    static let services: Set<String> = ["airQualitySensor", "humiditySensor", "temperatureSensor"]
}

/// Several sensors as one: each 5 minutes is the average of those that said something.
nonisolated struct HomeUsageSlots: Sendable {
    /// When the first 5 minutes begin.
    let start: Int
    private var sums: [Double]
    /// How many sensors each is from.
    private(set) var sensors: [Int8]

    init(_ range: Range<Int>) {
        start = range.lowerBound
        sums = .init(repeating: 0, count: range.count / UsageBlock.slot)
        sensors = .init(repeating: 0, count: sums.count)
    }

    /// One sensor's block. `counts` says which of these slots count; nil is all of them.
    mutating func add(_ values: [Double?], of block: UsageBlock, where counts: [Bool]? = nil) {
        let first = (block.start - start) / UsageBlock.slot
        for (slot, value) in values.enumerated() {
            guard let value, sums.indices.contains(first + slot), counts?[first + slot] != false else { continue }
            sums[first + slot] += value
            sensors[first + slot] += 1
        }
    }

    var averages: [Double?] { zip(sums, sensors).map { $1 > 0 ? $0 / Double($1) : nil } }

    static func levels(_ averages: [Double?], from start: Int) -> [UsageLevel] {
        averages.enumerated().compactMap { slot, value in
            let from = start + slot * UsageBlock.slot
            return value.map { UsageLevel(range: from..<from + UsageBlock.slot, level: $0) }
        }
    }
}

/// A row under the line (Q2): what may change the air, as one however many devices it is.
nonisolated struct HomeUsageReadingRow: Equatable, Sendable, Identifiable {
    enum Kind: String, CaseIterable, Identifiable, Sendable {
        case purifier, humidifier, heating, inUse, door
        var id: String { rawValue }
    }

    var kind: Kind
    /// Any of them on: a purifier's fan running, a humidifier misting, someone there, a door open.
    /// Nil when none of them was recorded.
    var on: HomeUsageOpen?
    /// A purifier that's on with its fan stopped, which is what Fan Off is for its own PM2.5 (Q5a).
    var idle: HomeUsageOpen?
    /// For Air Quality and Zones, the seconds in each day's hour with a reading from a sensor that
    /// isn't a purifier's, which counts while a purifier is off too; none without one.
    var separate: [HomeUsageReading: [Int32]] = [:]
    /// Of those two, the ones where Fan Off has an hour to match, on the days shown.
    fileprivate(set) var fanOff: Set<HomeUsageReading> = []
    /// All that's known of it is whether it's on: neither a purifier's fan nor a humidifier's misting.
    var isPower = false
    /// The home's heating, from another room's thermostat (Q3).
    var isHome = false
    var id: String { kind.id }

    /// What its icon goes through after All Hours: on, then off (Q5). Fan Off is left out for
    /// Air Quality and Zones when no hour can match it (Q5a).
    func choices(_ reading: HomeUsageReading) -> [Bool] {
        guard kind == .purifier, reading.needsPower else { return [true, false] }
        return fanOff.contains(reading) ? [true, false] : [true]
    }

    /// Whether it was on, or off, in one day's hour, by the rule Only When has (R6, D7).
    func matches(_ isOn: Bool, _ cell: Int, _ reading: HomeUsageReading) -> Bool {
        if kind == .door { return on?.isOpen(isOn, cell) == true }
        if !isOn, kind == .purifier, reading.needsPower { return isFanOff(cell, reading) }
        return on?.isMostly(isOn, cell) == true
    }

    /// Whether that much is known of the hour, so that one that doesn't match really is another (A4).
    func isRecorded(_ cell: Int) -> Bool {
        guard let on else { return false }
        return kind == .door ? on.isOpen(true, cell) || on.isOpen(false, cell) : on.isRecorded(cell)
    }
}

nonisolated extension HomeUsageReadingRow {
    /// Off for most of an hour with a reading that counts: a purifier's own needs it to be on (Q0).
    private func isFanOff(_ cell: Int, _ reading: HomeUsageReading) -> Bool {
        idle?.isMostly(true, cell) == true || separate[reading].map { $0[cell] >= HomeUsageTally.least } == true && on?.isMostly(false, cell) == true
    }

    /// With the room's separate readings, which decide what Fan Off can match.
    fileprivate func with(separate: [HomeUsageReading: [Int32]], shown: Range<Int>) -> Self {
        guard kind == .purifier else { return self }
        var row = self
        row.separate = separate
        row.fanOff = Set([.airQuality, .zones].filter { reading in
            (shown.lowerBound * 24..<shown.upperBound * 24).contains { row.isFanOff($0, reading) }
        })
        return row
    }

    /// For all rooms, a row for each kind any of them has, with the words and choices of its icon
    /// (A3). Each room's own row says when it was on.
    fileprivate static func combined(_ rooms: [[Self]]) -> [Self] {
        Kind.allCases.compactMap { kind in
            let own = rooms.compactMap { $0.first { $0.kind == kind } }
            guard !own.isEmpty else { return nil }
            return Self(kind: kind, fanOff: own.reduce(into: []) { $0.formUnion($1.fanOff) }, isPower: own.allSatisfy(\.isPower), isHome: own.allSatisfy(\.isHome))
        }
    }
}

/// What the icons are set to: on or off. One that isn't here is all hours.
typealias HomeUsageReadingStates = [HomeUsageReadingRow.Kind: Bool]

/// A reading over some time: its number, and for Zones the shares that number is from. Everything the
/// card says is one of these, so the number, the line, the popover and the list can't disagree.
nonisolated struct HomeUsageReadingValue: Equatable, Sendable {
    let number: Double
    let zones: HomeUsageZoneShares?

    init(_ number: Double) { (self.number, zones) = (number, nil) }
    init(_ zones: HomeUsageZoneShares) { (number, self.zones) = (zones.good, zones) }

    /// Several rooms' average, every one counting the same (A2). One alone is exactly its own.
    static func mean(_ all: [Self]) -> Self? {
        guard all.count > 1 else { return all.first }
        if let zones = HomeUsageZoneShares.mean(all.compactMap(\.zones)) { return Self(zones) }
        return Self(all.reduce(0) { $0 + $1.number } / Double(all.count))
    }
}

nonisolated struct HomeUsageReadings: Equatable, Sendable {
    struct Room: Equatable, Sendable, Identifiable {
        var room: HomeUsageRoom
        /// Only what was recorded on the days shown.
        var levels: [HomeUsageReading: HomeUsageLevel]
        var zones: HomeUsageZones?
        /// What may change its air.
        var rows: [HomeUsageReadingRow] = []
        /// For Air Quality and Zones, the seconds in each day's hour that a purifier with its own
        /// reading was known to be off.
        var unitOff: [HomeUsageReading: [Int32]] = [:]
        /// Among all rooms its heating is the home's; this is its own thermostat's, for its own page (F63, V7).
        var heating: HomeUsageReadingRow?
        var id: String { room.id }

        /// As it is when it's picked alone.
        var alone: Self {
            var room = self
            room.rows = HomeUsageReadingRow.Kind.allCases.compactMap { kind in kind == .heating && heating != nil ? heating : rows.first { $0.kind == kind } }
            return room
        }

        func records(_ reading: HomeUsageReading) -> Bool { known(reading) != nil }

        /// The seconds in each day's hour with a reading that counts.
        func known(_ reading: HomeUsageReading) -> [Int32]? { reading == .zones ? zones?.known : levels[reading]?.known }

        /// The seconds of these days that are accounted for: with a reading that counts, or with the
        /// purifier it's from known to be off, which isn't time that wasn't recorded.
        func recorded(_ reading: HomeUsageReading, _ days: some Sequence<Int>, _ clock: HomeUsageClock) -> Int {
            guard let known = known(reading) else { return 0 }
            let off = unitOff[reading]
            return days.reduce(0) { sum, day in
                (day * 24..<(day + 1) * 24).reduce(sum) { $0 + Int(min(known[$1] + (off?[$1] ?? 0), clock.lengths[$1])) }
            }
        }

        /// In a clock hour over some days.
        func value(_ reading: HomeUsageReading, _ days: [Int], _ hour: Int) -> HomeUsageReadingValue? {
            reading == .zones ? zones?.shares(days, hour).map { .init($0) } : levels[reading]?.average(days, hour).map { .init($0) }
        }

        /// Over many hours: for each clock hour, some days.
        func value(_ reading: HomeUsageReading, _ days: [[Int]]) -> HomeUsageReadingValue? {
            reading == .zones ? zones?.shares(days).map { .init($0) } : levels[reading]?.average(days).map { .init($0) }
        }
    }

    /// The rooms that record any of them; the picked one alone.
    let rooms: [Room]
    /// The picked room's.
    var rows: [HomeUsageReadingRow] { rooms.first?.rows ?? [] }

    /// What the squircle goes through, for all of these rooms or one.
    var available: [HomeUsageReading] { available(in: nil) }

    func available(in room: String?) -> [HomeUsageReading] {
        HomeUsageReading.allCases.filter { reading in rooms.contains { (room == nil || $0.id == room) && $0.records(reading) } }
    }

    /// The rooms with recorded devices or sensors, by name, each with the Mac's ID for it.
    static func rooms(_ entries: [HomeUsageEntry], _ sensors: [HomeUsageSensors], keys: UsageKeys, snapshot: UsageSnapshot) -> [(room: HomeUsageRoom, id: String)] {
        var recorded: [String: (room: HomeUsageRoom, devices: [String])] = [:]
        func add(_ devices: [String], _ room: HomeUsageRoom) { recorded[room.id, default: (room, [])].devices += devices }
        for entry in entries { add(entry.main, HomeUsageRoom(id: entry.device.roomID, name: entry.device.room)) }
        for each in sensors {
            add(each.accessories.flatMap { keys.services(of: $0, kinds: HomeUsageReading.services) }.compactMap {
                if case .found(let entry) = snapshot.directory.match($0, in: keys) { entry.id } else { nil }
            }, each.room)
        }
        return recorded.values.compactMap { room, devices in snapshot.history.room(of: devices).map { (room, $0) } }
            .sorted { HomeUsageRoom.isBefore($0.room, $1.room) }
    }

    /// The rooms, each with the Mac's ID for it, which `rows` is asked for, with its own heating where
    /// theirs is the home's. `days` are those read, which may begin before the ones shown. Nil with no reading.
    init?(_ rooms: [(room: HomeUsageRoom, id: String)], shown: Range<Int>, days: Range<Int>, rows: (_ room: HomeUsageRoom, _ id: String) -> (all: [HomeUsageReadingRow], heating: HomeUsageReadingRow?),
          snapshot: UsageSnapshot, clock: HomeUsageClock) {
        guard !rooms.isEmpty, !shown.isEmpty else { return nil }
        let range = clock.days[days.lowerBound].range.lowerBound..<clock.days[days.upperBound - 1].range.upperBound
        let history = snapshot.history, wanted = Set(rooms.map(\.id))
        var units = HomeUsagePurifiers(snapshot.directory, history, range)
        var found = Dictionary(uniqueKeysWithValues: wanted.map { ($0, Found()) })
        for block in history.blocks where block.end > range.lowerBound && block.start < range.upperBound {
            for (device, values) in block.averages {
                guard let room = block.rooms[device], wanted.contains(room) else { continue }
                for reading in HomeUsageReading.averaged {
                    guard let values = values[reading.what] else { continue }
                    var counts: [Bool]?
                    if reading.needsPower {
                        switch units.unit(of: device) {
                        case .none: found[room]?.addSeparate(values, of: block, range)
                        case .unknown: continue
                        case .some(let unit):
                            counts = unit.counts
                            found[room]?.units[reading, default: []].insert(device)
                        }
                    }
                    found[room]?.slots[reading, default: HomeUsageSlots(range)].add(values, of: block, where: counts)
                }
            }
            let time = range.clamped(to: block.start..<block.end)
            for (device, values) in block.pieces {
                guard let ratings = values[HomeUsageReading.zones.what], let room = block.rooms[device], wanted.contains(room) else { continue }
                switch units.unit(of: device) {
                case .none:
                    found[room]?.ratings.add(ratings, in: time, during: nil)
                    found[room]?.separateRatings.add(ratings, in: time, during: nil)
                case .unknown: continue
                case .some(let unit):
                    found[room]?.ratings.add(ratings, in: time, during: unit.warm)
                    found[room]?.units[.zones, default: []].insert(device)
                }
            }
        }
        self.rooms = rooms.compactMap { room -> Room? in
            guard let found = found[room.id] else { return nil }
            // Only what was recorded on the days shown.
            func isEnough(_ known: [Int32]) -> Bool { known[shown.lowerBound * 24..<shown.upperBound * 24].reduce(0) { $0 + Int($1) } >= Int(HomeUsageTally.least) }
            let levels = found.slots.mapValues { clock.level(HomeUsageSlots.levels($0.averages, from: $0.start)) }.filter { isEnough($0.value.known) }
            let zones = found.ratings.isEmpty ? nil : found.ratings.zones(clock)
            var own = Room(room: room.room, levels: levels, zones: zones.flatMap { isEnough($0.known) ? $0 : nil })
            guard !levels.isEmpty || own.zones != nil else { return nil }
            own.unitOff = found.units.mapValues { sensors in clock.seconds(UsageRanges.union(sensors.flatMap { units.off($0) })) }
            var separate: [HomeUsageReading: [Int32]] = [:]
            if let slots = found.separate { separate[.airQuality] = clock.level(HomeUsageSlots.levels(slots.averages, from: slots.start)).known }
            if !found.separateRatings.isEmpty { separate[.zones] = found.separateRatings.zones(clock).known }
            let made = rows(room.room, room.id)
            own.rows = made.all.map { $0.with(separate: separate, shown: shown) }
            own.heating = made.heating
            return own
        }
        if self.rooms.isEmpty { return nil }
    }

    /// What's read of a room on the way.
    private struct Found {
        var slots: [HomeUsageReading: HomeUsageSlots] = [:]
        var ratings = HomeUsageRatings()
        /// Only from sensors that aren't a purifier's.
        var separate: HomeUsageSlots?
        var separateRatings = HomeUsageRatings()
        /// The sensors that are, by what they're read for.
        var units: [HomeUsageReading: Set<String>] = [:]

        mutating func addSeparate(_ values: [Double?], of block: UsageBlock, _ range: Range<Int>) {
            if separate == nil { separate = HomeUsageSlots(range) }
            separate?.add(values, of: block)
        }
    }
}

/// When a purifier's own PM2.5 and rating count (Q0): one that's off repeats a number that isn't the
/// room's, and jumps when it starts.
nonisolated struct HomeUsagePurifiers {
    enum Unit {
        /// The sensor isn't part of a purifier, so it always counts.
        case none
        /// Nothing says what it's part of.
        case unknown
        /// `counts` is for each 5 minutes, `warm` the time on less its first 5 (Z2).
        case some((counts: [Bool], warm: [Range<Int>], off: [Range<Int>]))
    }

    private let accessories: [String: String]
    /// By accessory, with one that left the home too: its readings were still a purifier's.
    private let purifiers: [String: [String]]
    private let history: UsageHistory
    private let range: Range<Int>
    /// By the sensor that was asked about.
    private var known: [String: Unit] = [:]

    init(_ directory: UsageDirectory, _ history: UsageHistory, _ range: Range<Int>) {
        accessories = Dictionary(directory.devices.map { ($0.id, $0.accessory) }, uniquingKeysWith: { first, _ in first })
        purifiers = Dictionary(grouping: directory.devices.filter { $0.kind == "purifier" }, by: \.accessory).mapValues { $0.map(\.id) }
        self.history = history
        self.range = range
    }

    mutating func unit(of sensor: String) -> Unit {
        if let unit = known[sensor] { return unit }
        let unit = find(sensor)
        known[sensor] = unit
        return unit
    }

    /// When the purifier of one that was asked about was known to be off.
    func off(_ sensor: String) -> [Range<Int>] {
        if let unit = known[sensor], case .some(let own) = unit { own.off } else { [] }
    }

    private func find(_ sensor: String) -> Unit {
        guard let accessory = accessories[sensor] else { return .unknown }
        guard let purifiers = purifiers[accessory] else { return .none }
        let power = history.activity(.on, of: purifiers), on = power.runs.map { $0.start..<$0.end }
        // On for all of the 5 minutes and the 5 before them.
        var counts = [Bool](repeating: false, count: range.count / UsageBlock.slot)
        for run in on {
            let first = max((run.lowerBound - range.lowerBound + 2 * UsageBlock.slot - 1) / UsageBlock.slot, 0)
            let last = min((run.upperBound - range.lowerBound) / UsageBlock.slot, counts.count)
            if first < last { for slot in first..<last { counts[slot] = true } }
        }
        let warm = on.compactMap { $0.count > UsageBlock.slot ? $0.lowerBound + UsageBlock.slot..<$0.upperBound : nil }
        return .some((counts, warm, power.recorded.flatMap { UsageRanges.subtract(on, from: $0) }))
    }
}

// MARK: The rows

nonisolated extension HomeUsageReadingRow {
    /// When something was on, and when that's known.
    private struct Known {
        var on: [Range<Int>]
        var known: [Range<Int>]
    }

    /// When a purifier's fan ran, and when it was on with it stopped (F47).
    static func running(_ purifier: String, _ history: UsageHistory) -> [Range<Int>] { fan(purifier, history).fan.on }
    static func idle(_ purifier: String, _ history: UsageHistory) -> [Range<Int>] { fan(purifier, history).idle }

    /// The home's heating, whichever room each thermostat is in (Q3); nil without one.
    static func heating(entries: [HomeUsageEntry], missing: [HomeUsageDevice], snapshot: UsageSnapshot, clock: HomeUsageClock) -> HomeUsageReadingRow? {
        let own = entries.filter { $0.device.kind == .heating }
        guard !own.isEmpty || missing.contains(where: { $0.kind == .heating }) else { return nil }
        return heating(own.flatMap(\.main), isHome: true, snapshot.history, clock)
    }

    /// A room's own thermostat's; nil without one, when it has the home's.
    static func heating(of room: String, entries: [HomeUsageEntry], missing: [HomeUsageDevice], snapshot: UsageSnapshot, clock: HomeUsageClock) -> HomeUsageReadingRow? {
        func isOwn(_ device: HomeUsageDevice) -> Bool { device.kind == .heating && device.roomID == room }
        let own = entries.filter { isOwn($0.device) }
        guard !own.isEmpty || missing.contains(where: isOwn) else { return nil }
        return heating(own.flatMap(\.main), isHome: false, snapshot.history, clock)
    }

    private static func heating(_ ids: [String], isHome: Bool, _ history: UsageHistory, _ clock: HomeUsageClock) -> HomeUsageReadingRow {
        let runs = ids.map { history.activity(.heating, of: [$0]) }.filter { !$0.recorded.isEmpty }
        return HomeUsageReadingRow(kind: .heating, on: HomeUsageOpen(runs.map { on in HomeUsageOpen(on.runs.map { $0.start..<$0.end }, known: on.recorded, clock: clock) }, clock: clock),
                                   isHome: isHome)
    }

    /// The rows a room has (Q2). `heating` are the home's thermostats, `use` the room's own.
    static func make(entries: [HomeUsageEntry], missing: [HomeUsageDevice], heating: [String], use: UsageHistory.Occupancy?, doors: HomeUsageOpen?,
                     shown: Range<Int>, keys: UsageKeys, snapshot: UsageSnapshot, clock: HomeUsageClock) -> [HomeUsageReadingRow] {
        let history = snapshot.history
        let days = clock.days[shown.lowerBound].range.lowerBound..<clock.days[shown.upperBound - 1].range.upperBound
        func isRecorded(_ each: Known) -> Bool { each.known.contains { $0.overlaps(days) } }
        func open(_ on: [Range<Int>], _ known: [Range<Int>]) -> HomeUsageOpen { HomeUsageOpen(on, known: known, clock: clock) }
        func any(_ all: [Known]) -> HomeUsageOpen? { HomeUsageOpen(all.map { open($0.on, $0.known) }, clock: clock) }
        func known(_ activity: UsageActivity) -> Known { Known(on: activity.runs.map { $0.start..<$0.end }, known: activity.recorded) }
        return Kind.allCases.compactMap { kind in
            switch kind {
            case .purifier:
                let own = entries.filter { $0.device.subject.kind == .purifier }
                guard !own.isEmpty || missing.contains(where: { $0.subject.kind == .purifier }) else { return nil }
                // One without a history says nothing about the others.
                let units = own.flatMap(\.main).map { fan($0, history) }.filter { isRecorded($0.fan) }
                let running = UsageRanges.union(units.flatMap(\.fan.on))
                let every = units.dropFirst().reduce(units.first?.fan.known ?? []) { UsageRanges.intersection($0, $1.fan.known) }
                let idle = UsageRanges.union(units.flatMap(\.idle)).flatMap { UsageRanges.subtract(running, from: $0) }
                let stopped = units.isEmpty ? nil : open(idle, UsageRanges.union(every + running))
                return HomeUsageReadingRow(kind: kind, on: any(units.map(\.fan)), idle: stopped, isPower: !units.isEmpty && units.allSatisfy(\.isPower))
            case .humidifier:
                let own = entries.filter { $0.device.subject.kind == .humidifier }
                guard !own.isEmpty || missing.contains(where: { $0.subject.kind == .humidifier }) else { return nil }
                return HomeUsageReadingRow(kind: kind, on: any(own.map { known(history.activity($0.activity, of: $0.main)) }.filter(isRecorded)),
                                           isPower: !own.isEmpty && own.allSatisfy { $0.activity == .on })
            case .heating:
                let own = entries.filter { $0.device.kind == .heating }
                // A room's own that was never recorded isn't the home's.
                let isHome = own.isEmpty && !missing.contains { $0.kind == .heating }
                guard !isHome || !heating.isEmpty else { return nil }
                let ids = isHome ? heating.compactMap { service -> String? in
                    if case .found(let entry) = snapshot.directory.match(service, in: keys) { entry.id } else { nil }
                } : own.flatMap(\.main)
                return Self.heating(ids, isHome: isHome, history, clock)
            case .inUse:
                return use.map { HomeUsageReadingRow(kind: kind, on: open($0.occupied, UsageRanges.union($0.empty + $0.occupied))) }
            case .door:
                guard doors != nil || missing.contains(where: { $0.kind == .doors }) else { return nil }
                return HomeUsageReadingRow(kind: kind, on: doors)
            }
        }
    }

    /// A purifier's fan running (Q5a): by what it says it's doing (2 is purifying, 1 idle), or by a
    /// speed above 0 while it's on. One that says neither is only known to be on.
    private static func fan(_ purifier: String, _ history: UsageHistory) -> (fan: Known, idle: [Range<Int>], isPower: Bool) {
        let power = history.activity(.on, of: [purifier]), on = power.runs.map { $0.start..<$0.end }
        let off = power.recorded.flatMap { UsageRanges.subtract(on, from: $0) }
        func ranges(_ pieces: [UsagePiece]) -> [Range<Int>] { UsageRanges.union(pieces.map { $0.start..<$0.end }) }
        let activity = history.pieces(purifier, "purifierActivity"), speed = activity.isEmpty ? history.pieces(purifier, "speed") : []
        guard !activity.isEmpty || !speed.isEmpty else { return (Known(on: on, known: power.recorded), [], true) }
        let running: [Range<Int>], said: [Range<Int>]
        if speed.isEmpty {
            // Off is off, whatever it last said.
            running = ranges(activity.filter { $0.value == 2 }).flatMap { UsageRanges.subtract(off, from: $0) }
            said = ranges(activity)
        } else {
            running = UsageRanges.intersection(on, ranges(speed.filter { $0.value > 0 }))
            said = UsageRanges.intersection(on, ranges(speed))
        }
        let idle = UsageRanges.intersection(on, said).flatMap { UsageRanges.subtract(running, from: $0) }
        return (Known(on: running, known: UsageRanges.union(said + off)), idle, false)
    }
}

// MARK: One room's card, or the average of all rooms

/// The picked reading by clock hour with its rows, narrowed by the icons (Q5, Q6). For all rooms
/// it's the average of the rooms' own averages (F36, A2).
nonisolated struct HomeUsageReadingChart: Equatable, Sendable {
    struct Lane: Equatable, Sendable, Identifiable {
        var row: HomeUsageReadingRow
        var strip: HomeUsageTogether.Strip
        /// What its icon is set to; nil for all hours.
        var state: Bool?
        var id: String { row.id }
    }

    /// An hour of Zones (Z2).
    enum Column: Equatable, Sendable {
        case shares(HomeUsageZoneShares)
        /// Never an amount: why there's none.
        case none(HomeUsage.Square)
    }

    /// Of all the rooms with the reading, those the numbers are about (A2, A4).
    struct Rooms: Equatable, Sendable {
        var used: Int
        var of: Int
    }

    /// A room with what the icons leave of it.
    fileprivate struct Part: Equatable, Sendable {
        var room: HomeUsageReadings.Room
        /// For each clock hour, the days its numbers are about.
        var days: [[Int]]
        /// Each clock hour on those days.
        var values: [HomeUsageReadingValue?]
        func row(_ kind: HomeUsageReadingRow.Kind) -> HomeUsageReadingRow? { room.rows.first { $0.kind == kind } }
    }

    let reading: HomeUsageReading
    /// Each clock hour's average over the days shown; nil where there's no reading. For all rooms
    /// with an icon set, each hour is about the rooms that have one that matches (A4).
    let all: [Double?]
    /// The same for the hours that match; nil while no icon is set.
    let matching: [Double?]?
    /// The number on top: of the hours that match, or of all of them.
    let average: Double?
    let lanes: [Lane]
    /// Of Zones, the hours that match or all of them; none for the others.
    let columns: [Column]
    /// The zones that were reported at all, each with its share of the hours that match or of all of
    /// them; nil when there are none.
    let zones: [HomeUsageZone]
    let shares: HomeUsageZoneShares?
    /// Nil for one room.
    let rooms: Rooms?
    /// Whether any hour matches, also in a room that has none to compare it with.
    let hasMatch: Bool
    /// The hours the numbers are about.
    fileprivate let values: [HomeUsageReadingValue?]
    fileprivate let parts: [Part]

    /// The line that isn't dashed.
    var line: [Double?] { matching ?? all }
}

nonisolated extension HomeUsage {
    /// The picked room's card, with `isCombined` all rooms' (A2), or one of those by its ID (F63, V7).
    /// Nil when none records it. A choice a reading doesn't have is all hours. `days` are the day or week
    /// picked, or all of those shown.
    func chart(_ reading: HomeUsageReading, _ states: HomeUsageReadingStates = [:], isCombined: Bool = false, room: String? = nil, days: Range<Int>? = nil) -> HomeUsageReadingChart? {
        guard isRoom != (isCombined || room != nil), let found = readings?.rooms.filter({ $0.records(reading) && (room == nil || $0.id == room) }), !found.isEmpty else { return nil }
        let shown = days ?? shown, every = [[Int]](repeating: Array(shown), count: 24)
        // On a picked day it's of the rooms By Room lists. When none has it, the rows are still that day's.
        let listed = isCombined && days != nil ? found.filter { $0.value(reading, every) != nil } : []
        let rooms = !listed.isEmpty ? listed : isCombined ? found : found.map(\.alone)
        func hours(_ room: HomeUsageReadings.Room, _ days: [[Int]]) -> [HomeUsageReadingValue?] { days.enumerated().map { room.value(reading, $1, $0) } }
        let whole = rooms.map { HomeUsageReadingChart.Part(room: $0, days: every, values: hours($0, every)) }
        let rows = isCombined ? HomeUsageReadingRow.combined(rooms.map(\.rows)) : rooms[0].rows
        let set = rows.compactMap { row in states[row.kind].flatMap { row.choices(reading).contains($0) ? (kind: row.kind, state: $0) : nil } }
        var hasMatch = true, used = whole, parts = whole
        if !set.isEmpty {
            (hasMatch, used, parts) = (false, [], [])
            for all in whole {
                // An icon goes by the room's own device (A3), so a room without it can't match.
                let own = set.compactMap { choice in all.row(choice.kind).map { (row: $0, state: choice.state) } }
                guard own.count == set.count else { continue }
                var days = [[Int]](repeating: [], count: 24), others = days
                for hour in 0..<24 {
                    for day in shown {
                        let cell = day * 24 + hour
                        if own.allSatisfy({ $0.row.matches($0.state, cell, reading) }) {
                            days[hour].append(day)
                        } else if isCombined, own.allSatisfy({ $0.row.isRecorded(cell) }) { others[hour].append(day) }
                    }
                }
                if isCombined {
                    // One with nothing to compare would compare rooms, not the device (A4).
                    guard all.room.value(reading, days) != nil else { continue }
                    hasMatch = true
                    guard all.room.value(reading, others) != nil else { continue }
                } else { hasMatch = days.contains { !$0.isEmpty } }
                used.append(all)
                parts.append(.init(room: all.room, days: days, values: hours(all.room, days)))
            }
        }
        // For one room all hours are just that; for all of them, each is about the rooms in the line beside it.
        let all = (0..<24).map { hour in
            HomeUsageReadingValue.mean(zip(used, parts).compactMap { !isCombined || $1.values[hour] != nil ? $0.values[hour] : nil })
        }
        let values = set.isEmpty ? all : (0..<24).map { hour in HomeUsageReadingValue.mean(parts.compactMap { $0.values[hour] }) }
        let average = HomeUsageReadingValue.mean(parts.compactMap { $0.room.value(reading, $0.days) })
        let lanes = rows.map { row in
            // Each goes by its own busiest hour (Q2).
            HomeUsageReadingChart.Lane(row: row, strip: .init((0..<24).map { hour in
                averaged(parts.compactMap { part in part.row(row.kind).map { part.days[hour].isEmpty ? .unmatched : square($0.on, part.days[hour], hour) } })
            }), state: set.first { $0.kind == row.kind }?.state)
        }
        let shares = reading == .zones ? rooms.compactMap { $0.value(reading, every)?.zones } : []
        return HomeUsageReadingChart(
            reading: reading, all: all.map { $0?.number }, matching: set.isEmpty ? nil : values.map { $0?.number }, average: average?.number, lanes: lanes,
            columns: reading == .zones ? columns(values, parts.map(\.days)) : [], zones: HomeUsageZone.allCases.filter { zone in shares.contains { $0[zone] > 0 } },
            shares: average?.zones, rooms: isCombined ? .init(used: average == nil ? 0 : parts.count, of: rooms.count) : nil, hasMatch: hasMatch, values: values, parts: parts)
    }

    /// Several rooms' time in an hour as one: the average of those where it's known (A3).
    private func averaged(_ rooms: [Square]) -> Square {
        guard rooms.count > 1 else { return rooms.first ?? .unmatched }
        let amounts = rooms.compactMap { square -> Double? in
            switch square {
            case .amount(let amount): amount
            case .nothing: 0
            case .notRecorded, .pending, .skipped, .unmatched: nil
            }
        }
        guard !amounts.isEmpty else { return rooms.first { $0 != .unmatched } ?? .unmatched }
        let sum = amounts.reduce(0, +)
        return sum > 0 ? .amount(sum / Double(amounts.count)) : .nothing
    }

    /// Zones' columns, and for an hour without one, why. `days` are each room's.
    private func columns(_ values: [HomeUsageReadingValue?], _ days: [[[Int]]]) -> [HomeUsageReadingChart.Column] {
        values.enumerated().map { hour, value in
            if let zones = value?.zones { return .shares(zones) }
            guard let some = days.first(where: { !$0[hour].isEmpty }) else { return .none(.unmatched) }
            return .none(square([], nil, some[hour], hour))
        }
    }

    // MARK: All rooms (Q4)

    /// The rooms that record a reading, the highest average first; for Zones the lowest (Z5). On the
    /// day or week picked, only those that have it then.
    func rooms(_ reading: HomeUsageReading, days: Range<Int>? = nil) -> [HomeUsageReadingRoom] {
        let every = [[Int]](repeating: Array(days ?? shown), count: 24)
        return (readings?.rooms ?? []).compactMap { room -> HomeUsageReadingRoom? in
            guard let average = room.value(reading, every) else { return nil }
            let hours = every.enumerated().map { room.value(reading, $1, $0) }
            return HomeUsageReadingRoom(room: room.room, average: average.number, hours: hours.map { $0?.number }, columns: reading == .zones ? columns(hours, [every]) : [])
        }
        .sorted {
            if $0.average == $1.average { return HomeUsageRoom.isBefore($0.room, $1.room) }
            return reading == .zones ? $0.average < $1.average : $0.average > $1.average
        }
    }
}

nonisolated struct HomeUsageReadingRoom: Equatable, Sendable, Identifiable {
    var room: HomeUsageRoom
    var average: Double
    var hours: [Double?]
    /// For Zones.
    var columns: [HomeUsageReadingChart.Column] = []
    /// How its last 7 days compare (F63, V7).
    var trend: Double?
    var id: String { room.id }
}

// MARK: An hour's popover (Q7)

nonisolated struct HomeUsageReadingMoment: Equatable, Sendable {
    struct Line: Equatable, Sendable, Identifiable {
        var row: HomeUsageReadingRow
        /// Seconds of the hour; nil when it wasn't recorded.
        var amount: Double?
        /// A purifier that wasn't running because it was off.
        var isOff = false
        var id: String { row.id }
    }

    /// The hour and the days it's about, as All Together's popover has them.
    var when: HomeUsageTogether.Moment
    var reading: HomeUsageReading
    var value: Double?
    /// For Zones, what `value` is from.
    var zones: HomeUsageZoneShares?
    /// The days without a reading because the purifier was off (Q0). For all rooms, only when none
    /// of them has one.
    var offDays = 0
    /// Of all rooms, those with a reading at this hour, and of how many the card is about.
    var rooms: HomeUsageReadingChart.Rooms?
    /// Hours match, but in no room that has others to compare them with (A4).
    var hasNoRooms = false
    var lines: [Line] = []
}

nonisolated extension HomeUsage {
    func moment(_ hour: Int, in chart: HomeUsageReadingChart) -> HomeUsageReadingMoment {
        let parts = chart.parts, isCombined = chart.rooms != nil
        func isEnough(_ seconds: [Int32]?, _ day: Int) -> Bool { seconds.map { $0[day * 24 + hour] >= HomeUsageTally.least } ?? false }
        // Any of it at all is in the number.
        func isKnown(_ part: HomeUsageReadingChart.Part, _ day: Int) -> Bool { part.room.known(chart.reading).map { $0[day * 24 + hour] > 0 } ?? false }
        let days = shown.filter { day in parts.contains { $0.days[hour].contains(day) } }
        let recorded = days.filter { day in
            parts.contains { part in
                part.days[hour].contains(day) && (part.values[hour] != nil && isKnown(part, day) || part.room.rows.contains { isEnough($0.on?.tally.recorded, day) })
            }
        }
        let one = recorded.count == 1 ? recorded.first : nil
        // How much of the hour is about one room.
        let known = isCombined ? 0 : one.map { day in chart.lanes.compactMap { $0.row.on?.tally.recorded[day * 24 + hour] }.max().map(Int.init) ?? 0 } ?? 0
        let length = one.map { Int(clock.lengths[$0 * 24 + hour]) } ?? 0
        var moment = HomeUsageReadingMoment(
            when: .init(hour: hour, day: one.map { clock.days[$0].start }, averaged: recorded.count, recorded: known > 0 && known < length - 60 ? known : nil,
                        isPending: square([], nil, days, hour) == .pending, isMatch: chart.matching != nil, lines: []),
            reading: chart.reading, hasNoRooms: isCombined && parts.isEmpty && chart.hasMatch)
        guard !recorded.isEmpty else { return moment }
        moment.value = chart.values[hour]?.number
        moment.zones = chart.values[hour]?.zones
        if isCombined { moment.rooms = .init(used: parts.count { $0.values[hour] != nil }, of: parts.count) }
        if chart.reading.needsPower, !isCombined || moment.value == nil {
            moment.offDays = recorded.count { day in
                parts.contains { $0.days[hour].contains(day) && !isKnown($0, day) && isEnough($0.room.unitOff[chart.reading], day) }
            }
        }
        moment.lines = chart.lanes.map { lane in
            /// One room's. One day is what happened then, as in the other popovers.
            func time(_ open: HomeUsageOpen?, _ days: [Int]) -> Double? {
                switch square(open, days, hour) {
                case .amount(let average): isCombined ? average : one.flatMap { day in open.map { Double($0.tally.amount[day * 24 + hour]) } } ?? average
                case .nothing: 0
                default: nil
                }
            }
            let amount: Double? = if isCombined {
                switch lane.strip.squares[hour] {
                case .amount(let average): average
                case .nothing: 0
                default: nil
                }
            } else { time(lane.row.on, recorded) }
            let isIdle = parts.contains { part in (time(part.row(lane.row.kind)?.idle, isCombined ? part.days[hour] : recorded) ?? 0) > 0 }
            return .init(row: lane.row, amount: amount, isOff: lane.row.kind == .purifier && amount == 0 && !isIdle)
        }
        return moment
    }
}

// MARK: The scale (Q1b)

/// What the line's height goes by, in the units it's shown in.
nonisolated struct HomeUsageReadingScale: Equatable, Sendable {
    var low: Double
    var high: Double

    /// From 0 for air quality, else from a round number below the lowest hour, to one at or above
    /// the highest.
    init(_ values: [Double], _ reading: HomeUsageReading) {
        let step: Double = switch reading {
        case .airQuality: 4
        case .humidity: 10
        case .temperature: 2
        case .zones: 100
        }
        let least = values.min() ?? 0, most = values.max() ?? 0
        // Zones are always out of the whole hour.
        if reading == .zones {
            (low, high) = (0, 100)
            return
        }
        low = reading == .airQuality ? 0 : (least / step).rounded(.up) * step - step
        if reading == .humidity { low = max(low, 0) }
        high = max((most / step).rounded(.up) * step, low + step)
    }

    /// 0 at the bottom, 1 at the top.
    func place(_ value: Double) -> Double { min(max((value - low) / (high - low), 0), 1) }

    /// The next round top with this part of it free over the highest value (F47).
    func leaving(_ part: Double, over most: Double, _ step: Double = 4) -> Self {
        var scale = self
        scale.high = max(((low + (most - low) / (1 - min(max(part, 0), 0.5))) / step).rounded(.up) * step, high)
        return scale
    }
}
