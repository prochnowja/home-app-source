import Foundation

// F47 - what the air was like before and after a marked change.
// The icon on By Day and the Change page both read this. It compares the room's PM2.5 only at one purifier
// speed and in one state of the humidifier, since both change it by themselves. Nothing here says that the
// change caused a difference (M10).

nonisolated struct HomeUsageMarkedChange: Equatable, Sendable, Identifiable {
    /// Which readings are compared (M6).
    enum Setting: String, CaseIterable, Identifiable, Sendable {
        case misting, notMisting, fanOn
        var id: String { rawValue }

        static func all(for device: UsageSubject.Kind) -> [Self] { device == .humidifier ? [.misting, .notMisting] : [.fanOn] }
    }

    enum Result: Equatable, Sendable {
        /// How much higher it was after; nil when it's no more than days differ anyway (M10).
        case full(Double?)
        /// Until there are three nights or days after it, how many there are.
        case waiting(Int)
        /// Too little was recorded to ever say.
        case notEnough
        /// The purifier had no speed in common, for long enough (M7).
        case noSpeed
    }

    /// The room's purifier on each side, while the readings that count were taken.
    struct Purifier: Equatable, Sendable {
        /// What the numbers are at: the same before and after.
        var speed: [Int]?
        /// Without that, or until there are readings after, what it ran at most on each side; nil where it doesn't say.
        var before: [Int]?
        var after: [Int]?
        /// Its mode when that's another one after: 0 is manual, 1 auto (M11).
        var modes: Modes?
        /// Whether there are any readings after yet.
        var hasAfter = true
    }

    struct Modes: Equatable, Sendable {
        var before: Int
        var after: Int
    }

    struct Comparison: Equatable, Sendable {
        var result: Result
        /// The medians; nil until there's enough on that side.
        var before: Double?
        var after: Double?
        /// Each day shown.
        var bars: [HomeUsageChange.Bar]
        /// Each clock hour's median on each side.
        var hoursBefore: [Double?]
        var hoursAfter: [Double?]
        /// Nil in a room without one.
        var purifier: Purifier?
    }

    /// Another marked change in the room, on one side only (M11).
    struct Other: Equatable, Sendable, Identifiable {
        var mark: MarkedChange
        var device: String
        var date: Date
        var id: String { mark.id }
    }

    var mark: MarkedChange
    var device: HomeUsageDevice
    var date: Date
    /// Its day in the report's clock.
    var day: Int
    /// Empty in a room without PM2.5 (M12).
    var comparisons: [Setting: Comparison]
    var others: [Other]

    var id: String { mark.id }
    var room: HomeUsageRoom { HomeUsageRoom(id: device.roomID, name: device.room) }
    var settings: [Setting] { Setting.all(for: device.subject.kind) }

    /// The most days on each side (M9).
    static let mostDays = 14
    /// How many nights or days with this many readings make a result (M10).
    static let leastDays = 3, leastReadings = 6
    /// A night begins at 8 PM and ends at 8 AM.
    static let evening = 20, morning = 8
    /// How long there's no mist before it's Not Misting (M8), in 5 minutes.
    static let dry = 6
}

nonisolated extension HomeUsageMarkedChange {
    /// Every change on the days shown of a humidifier or purifier the report is about, oldest first.
    static func make(_ usage: HomeUsage, _ marked: UsageMarkedChanges, snapshot: UsageSnapshot) -> [Self] {
        guard !marked.isEmpty, let last = usage.clock.days.last else { return [] }
        let calendar = usage.calendar, all = marked.all
        let devices = Dictionary(usage.entries.filter { [.humidifier, .purifier].contains($0.device.subject.kind) }.flatMap { entry in entry.main.map { ($0, entry.device) } },
                                 uniquingKeysWith: { first, _ in first })
        func date(_ mark: MarkedChange) -> Date? { MarkedChange.date(mark.day, calendar) }
        let shown: [(mark: MarkedChange, date: Date, day: Int, device: HomeUsageDevice)] = all.reversed().compactMap { mark in
            guard let device = devices[mark.device], let date = date(mark), let day = usage.shown.first(where: { usage.clock.days[$0].start == date }) else { return nil }
            return (mark, date, day, device)
        }
        guard !shown.isEmpty else { return [] }
        let history = snapshot.longer ?? snapshot.history
        return shown.map { mark, date, day, device in
            // Its sides end at the device's changes before and after it (M3, M9).
            let own = all.filter { $0.device == mark.device }
            let sides = Sides(date: date, before: own.filter { $0.day < mark.day }.compactMap { Self.date($0, calendar) }.max(), after: own.filter { $0.day > mark.day }.compactMap { Self.date($0, calendar) }.min(),
                              last: last.start, calendar: calendar)
            let others = all.reversed().compactMap { other -> Other? in
                guard other.id != mark.id, let place = devices[other.device], place.roomID == device.roomID, let date = Self.date(other, calendar), sides.has(date) else { return nil }
                return Other(mark: other, device: place.name, date: date)
            }
            let air = HomeUsageMarkedAir(mark.device, device.subject.kind, sides: sides, shown: usage.shown.map { usage.clock.days[$0] }, directory: snapshot.directory, history: history, calendar: calendar)
            return Self(mark: mark, device: device, date: date, day: day, comparisons: air?.comparisons ?? [:], others: others)
        }
    }

    private static func date(_ mark: MarkedChange, _ calendar: Calendar) -> Date? { MarkedChange.date(mark.day, calendar) }

    /// The report's of one room, for its By Day (M5).
    static func of(_ room: String, _ all: [Self]) -> [Self] { all.filter { $0.device.roomID == room } }

    /// The days read for changes on the ones shown, for a range that has too few (as `HomeUsage.longerDays`).
    static func longerDays(_ range: HomeUsageRange, _ marked: UsageMarkedChanges, now: Date, calendar: Calendar) -> [UsageDate]? {
        guard range == .week, let first = UsageDate.last(range.days + 1, endingWith: now, calendar: calendar).first,
              marked.all.contains(where: { $0.day >= MarkedChange.day(first.start, calendar) && $0.day < MarkedChange.day(now, calendar) }) else { return nil }
        return UsageDate.last(range.days + mostDays + 1, endingWith: now, calendar: calendar).dropLast()
    }

    /// The whole days on each side (M9).
    struct Sides: Equatable, Sendable {
        var date: Date
        var before: [UsageDate]
        /// Up to yesterday.
        var after: [UsageDate]
        /// There can be more after it.
        var isOpen: Bool

        /// `before` and `after`: the days of the device's own changes next to it; `last`: the last whole day.
        init(date: Date, before previous: Date?, after next: Date?, last: Date, calendar: Calendar) {
            self.date = date
            func day(_ by: Int) -> UsageDate? { calendar.date(byAdding: .day, value: by, to: date).map { UsageDate(containing: $0, calendar: calendar) } }
            before = (1...mostDays).reversed().compactMap { day(-$0) }.filter { day in previous.map { day.start > $0 } ?? true }
            let all = (1...mostDays).compactMap { day($0) }.filter { day in next.map { day.start < $0 } ?? true }
            after = all.filter { $0.start <= last }
            isOpen = after.count < all.count
        }

        /// Whether a day is one of these, or the change's own.
        func has(_ day: Date) -> Bool { day >= before.first?.start ?? date && day <= after.last?.start ?? date }
    }
}

/// The room's PM2.5 around a change, 5 minutes at a time.
nonisolated private struct HomeUsageMarkedAir {
    private(set) var comparisons: [HomeUsageMarkedChange.Setting: HomeUsageMarkedChange.Comparison] = [:]

    /// A sensor with the purifiers that change what it reads. Only one of a purifier's own counts for a
    /// change of the purifier, unless it has none.
    private struct Source {
        var values: [Double?]
        /// Which 5 minutes count: every purifier on, for the 5 before them too (F34, Q0).
        var counts: [Bool]?
        /// Each purifier's speed in those 5 minutes, 0 with its fan stopped; nil when it isn't one or isn't known.
        var speeds: [[Int]?]?
        var modes: [[Int]?]?
    }

    /// What the numbers are held to (M7).
    private struct Held: Hashable {
        var source: Int
        /// Empty in a room without a purifier.
        var speeds: [Int]
    }

    private struct Reading {
        var slot: Int
        var value: Double
        var source: Int
        var held: Held?
        var mode: [Int]?
    }

    private struct Side {
        var readings: [Reading]

        func at(_ held: Held?) -> [Reading] { readings.filter { $0.held == held } }
    }

    private typealias Change = HomeUsageMarkedChange

    /// Nil without any PM2.5 there (M12).
    init?(_ id: String, _ kind: UsageSubject.Kind, sides: HomeUsageMarkedChange.Sides, shown: [UsageDate], directory: UsageDirectory, history all: UsageHistory, calendar: Calendar) {
        guard let first = shown.first, let last = shown.last, let room = all.room(of: [id]) else { return nil }
        let range = min(first.range.lowerBound, sides.before.first?.range.lowerBound ?? .max)..<last.range.upperBound
        // One block more, for what was on or misting when the first day began.
        let history = UsageHistory(all.blocks.filter { $0.end > range.lowerBound - UsageBlock.seconds && $0.start < range.upperBound })
        let slots = Slots(range)
        let sources = Self.sources(id, kind, in: room, slots, directory, history)
        guard !sources.isEmpty else { return nil }

        let mist = kind == .humidifier ? history.activity(.misting, of: [id]) : UsageActivity()
        let wet = slots.touched(by: mist.runs.map { $0.start..<$0.end }), known = slots.covered(by: mist.recorded)
        let running = kind == .purifier ? slots.covered(by: HomeUsageReadingRow.running(id, history)) : []
        // How long it has been known to be dry, up to and with these 5 minutes.
        var dry = [Int](repeating: 0, count: slots.count)
        if kind == .humidifier { for slot in 0..<slots.count { dry[slot] = known[slot] && !wet[slot] ? (slot > 0 ? dry[slot - 1] : 0) + 1 : 0 } }
        func has(_ setting: Change.Setting, _ slot: Int) -> Bool {
            switch setting {
            case .misting: wet[slot]
            case .notMisting: dry[slot] > Change.dry
            case .fanOn: running[slot]
            }
        }
        func readings(_ setting: Change.Setting, _ days: [UsageDate]) -> [Reading] {
            sources.enumerated().flatMap { index, source in
                days.flatMap { day in
                    slots.of(day).compactMap { slot -> Reading? in
                        guard let value = source.values[slot], source.counts?[slot] != false, has(setting, slot) else { return nil }
                        let held = source.speeds.map { speeds in speeds[slot].map { Held(source: index, speeds: $0) } } ?? Held(source: index, speeds: [])
                        return Reading(slot: slot, value: value, source: index, held: held, mode: source.modes?[slot])
                    }
                }
            }
        }

        let clock = Clock(slots, calendar)
        for setting in Change.Setting.all(for: kind) {
            let before = Side(readings: readings(setting, sides.before)), after = Side(readings: readings(setting, sides.after))
            // The speed with the most readings on the side that has fewer; until there are any after, the most before.
            let counts = (Self.count(before), Self.count(after))
            let held = Set(counts.0.keys).union(counts.1.keys).max { a, b in
                func order(_ held: Held) -> (Int, Int, Int, Int) {
                    let one = counts.0[held] ?? 0, other = counts.1[held] ?? 0
                    return (min(one, other), one, -held.source, -(held.speeds.first ?? 0))
                }
                return order(a) < order(b)
            }
            /// How many of a side's nights or days have enough readings. A night is the side's when the evening it
            /// began is: the morning after the change's own evening isn't a night after it (M10).
            func enough(_ readings: [Reading], _ days: [UsageDate]) -> Int {
                let own = Set(days.map { slots.index($0.range.lowerBound) })
                var counts: [[Int]: Int] = [:]
                for reading in readings {
                    if let part = setting == .misting ? clock.nights[reading.slot] : clock.days[reading.slot], own.contains(part) { counts[[reading.source, part], default: 0] += 1 }
                }
                return Set(counts.filter { $0.value >= Change.leastReadings }.keys.map { $0[1] }).count
            }
            let atBefore = held.map { before.at($0) } ?? [], atAfter = held.map { after.at($0) } ?? []
            let b = enough(atBefore, sides.before), a = enough(atAfter, sides.after), from = Self.median(atBefore), to = Self.median(atAfter)
            var result: Change.Result
            if enough(before.readings, sides.before) < Change.leastDays {
                result = .notEnough
            } else if b >= Change.leastDays, a >= Change.leastDays, let from, let to {
                result = .full(HomeUsageRule.change(from: from, to: to, .airQuality))
            } else if b >= Change.leastDays, a > 0, sides.isOpen {
                result = .waiting(a)
            } else if enough(after.readings, sides.after) >= Change.leastDays {
                result = .noSpeed
            } else {
                result = sides.isOpen ? .waiting(min(a, Change.leastDays - 1)) : .notEnough
            }
            // Until there's a result with mist, there's none without it either. Its count is of days that have enough of both.
            if setting == .notMisting, let misting = comparisons[.misting]?.result {
                switch misting {
                case .full: break
                case .waiting(let nights): result = .waiting(min(nights, a))
                case .notEnough, .noSpeed: result = misting
                }
            }
            let isFull = if case .full = result { true } else { false }, isWaiting = if case .waiting = result { true } else { false }
            let hasBefore = b >= Change.leastDays && (isFull || isWaiting)

            var purifier: Change.Purifier?
            if sources.contains(where: { $0.speeds != nil }) {
                let isHeld = hasBefore && held != nil, isShared = isHeld && !atAfter.isEmpty
                let modes = (Self.most((isHeld ? atBefore : before.readings).compactMap(\.mode)), Self.most((isShared ? atAfter : after.readings).compactMap(\.mode)))
                purifier = Change.Purifier(speed: isShared ? held?.speeds : nil, before: isShared ? nil : isHeld ? held?.speeds : Self.most(before.readings.compactMap(\.held?.speeds)),
                                           after: isShared ? nil : Self.most(after.readings.compactMap(\.held?.speeds)),
                                           modes: modes.0.flatMap { from in modes.1.flatMap { to in zip(from, to).first { $0 != $1 }.map { Change.Modes(before: $0, after: $1) } } }, hasAfter: !after.readings.isEmpty)
            }
            let hours = { (readings: [Reading]) -> [Double?] in
                let grouped = Dictionary(grouping: readings) { clock.hours[$0.slot] }
                return (0..<24).map { Self.median(grouped[$0] ?? []) }
            }
            let days = Dictionary(grouping: hasBefore ? readings(setting, shown).filter { $0.held == held } : []) { clock.days[$0.slot] ?? -1 }
            let compared = Set((sides.before + sides.after).map(\.range.lowerBound))
            comparisons[setting] = Change.Comparison(
                result: result, before: hasBefore ? from : nil, after: isFull ? to : nil,
                bars: !hasBefore ? [] : shown.map { day in
                    let own = days[slots.index(day.range.lowerBound)] ?? []
                    let side: HomeUsageChange.Side = day.start == sides.date ? .during : day.start < sides.date ? .before : .after
                    return .init(date: day.start, side: side, value: side == .during || own.count < Change.leastReadings ? nil : Self.median(own), isPending: false,
                                 isLeftOut: side != .during && !compared.contains(day.range.lowerBound))
                },
                hoursBefore: hasBefore ? hours(atBefore) : [], hoursAfter: isFull ? hours(atAfter) : [], purifier: purifier)
        }
    }

    // MARK: What there is to read

    /// The room's sensors, while they and the device were both in it.
    private static func sources(_ id: String, _ kind: UsageSubject.Kind, in room: String, _ slots: Slots, _ directory: UsageDirectory, _ history: UsageHistory) -> [Source] {
        let what = HomeUsageReading.airQuality.what, accessories = Dictionary(directory.devices.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var values: [String: [Double?]] = [:], purifiers: Set<String> = []
        for block in history.blocks where block.rooms[id] == room {
            for (device, place) in block.rooms where place == room {
                if accessories[device]?.kind == "purifier" { purifiers.insert(device) }
                guard let own = block.averages[device]?[what] else { continue }
                let first = slots.index(block.start)
                for (slot, value) in own.enumerated() where value != nil && (0..<slots.count).contains(first + slot) {
                    values[device, default: .init(repeating: nil, count: slots.count)][first + slot] = value
                }
            }
        }
        var units = HomeUsagePurifiers(directory, history, slots.range)
        func isOwn(_ sensor: String) -> Bool { accessories[sensor].flatMap { sensor in accessories[id].map { $0.accessory == sensor.accessory } } ?? false }
        let hasOwn = kind == .purifier && values.keys.contains(where: isOwn)
        return values.sorted { $0.key < $1.key }.compactMap { sensor, values in
            if hasOwn, !isOwn(sensor) { return nil }
            let own: [String]
            switch units.unit(of: sensor) {
            case .unknown: return nil
            case .some:
                // Another purifier's says nothing about this one.
                if kind == .purifier, !hasOwn { return nil }
                own = purifiers.filter { accessories[$0]?.accessory == accessories[sensor]?.accessory }.sorted()
                if own.isEmpty { return nil }
            case .none: own = kind == .purifier ? [id] : purifiers.sorted()
            }
            guard !own.isEmpty else { return Source(values: values) }
            let all = own.map { purifier in
                let on = if case .some(let unit) = units.unit(of: purifier) { unit.counts } else { [Bool](repeating: false, count: slots.count) }
                return (on: on, speed: speeds(purifier, slots, history), mode: slots.values(history.pieces(purifier, "purifierMode").map { ($0.start..<$0.end, Int($0.value)) }))
            }
            func every(_ value: (Int, Int) -> Int?) -> [[Int]?] {
                (0..<slots.count).map { slot in
                    let known = all.indices.compactMap { value($0, slot) }
                    return known.count == all.count ? known : nil
                }
            }
            return Source(values: values, counts: (0..<slots.count).map { slot in all.allSatisfy { $0.on[slot] } }, speeds: every { all[$0].speed[$1] }, modes: every { all[$0].mode[$1] })
        }
    }

    /// 0 while its fan is stopped, whatever speed it's set to.
    private static func speeds(_ purifier: String, _ slots: Slots, _ history: UsageHistory) -> [Int?] {
        let speed = history.pieces(purifier, "speed").map { ($0.start..<$0.end, Int($0.value.rounded())) }
        guard !speed.isEmpty else { return .init(repeating: nil, count: slots.count) }
        let idle = slots.covered(by: HomeUsageReadingRow.idle(purifier, history)), running = slots.covered(by: HomeUsageReadingRow.running(purifier, history))
        return slots.values(speed).enumerated().map { slot, speed in idle[slot] ? 0 : running[slot] ? speed : nil }
    }

    private static func count(_ side: Side) -> [Held: Int] { side.readings.reduce(into: [:]) { counts, reading in if let held = reading.held { counts[held, default: 0] += 1 } } }

    private static func most(_ values: [[Int]]) -> [Int]? {
        Dictionary(values.map { ($0, 1) }, uniquingKeysWith: +).max { ($0.value, $1.key.first ?? 0) < ($1.value, $0.key.first ?? 0) }?.key
    }

    private static func median(_ readings: [Reading]) -> Double? {
        let values = readings.map(\.value).sorted(), middle = values.count / 2
        guard !values.isEmpty else { return nil }
        return values.count % 2 == 1 ? values[middle] : (values[middle - 1] + values[middle]) / 2
    }

    // MARK: 5 minutes at a time

    private struct Slots {
        let range: Range<Int>
        let count: Int

        init(_ range: Range<Int>) { (self.range, count) = (range, range.count / UsageBlock.slot) }

        func index(_ second: Int) -> Int { (second - range.lowerBound) / UsageBlock.slot }
        func second(_ slot: Int) -> Int { range.lowerBound + slot * UsageBlock.slot }
        func of(_ day: UsageDate) -> Range<Int> { max(index(day.range.lowerBound), 0)..<min(index(day.range.upperBound), count) }

        /// Those that are all in one of these.
        func covered(by ranges: [Range<Int>]) -> [Bool] {
            var result = [Bool](repeating: false, count: count)
            for part in ranges { for slot in within(part) { result[slot] = true } }
            return result
        }

        private func within(_ part: Range<Int>) -> Range<Int> {
            let first = max((part.lowerBound - range.lowerBound + UsageBlock.slot - 1) / UsageBlock.slot, 0)
            return first..<max(first, min((part.upperBound - range.lowerBound) / UsageBlock.slot, count))
        }

        /// Those with any of one of these in them.
        func touched(by ranges: [Range<Int>]) -> [Bool] {
            var result = [Bool](repeating: false, count: count)
            for part in ranges where part.upperBound > range.lowerBound && part.lowerBound < range.upperBound && !part.isEmpty {
                for slot in max(index(max(part.lowerBound, range.lowerBound)), 0)...min(index(part.upperBound - 1), count - 1) { result[slot] = true }
            }
            return result
        }

        /// What it was for all of each; nil when it changed in them, or wasn't known.
        func values(_ pieces: [(range: Range<Int>, value: Int)]) -> [Int?] {
            var result = [Int?](repeating: nil, count: count), last: (range: Range<Int>, value: Int)?
            func fill() { if let last { for slot in within(last.range) { result[slot] = last.value } } }
            for piece in pieces {
                if let before = last, before.value == piece.value, before.range.upperBound == piece.range.lowerBound {
                    last = (before.range.lowerBound..<piece.range.upperBound, piece.value)
                } else {
                    fill()
                    last = piece
                }
            }
            fill()
            return result
        }
    }

    /// Each 5 minutes on the home's clock: its hour, and the first 5 minutes of its day and of the day its
    /// night began. A night in which the clocks change is an hour shorter or longer, and still one.
    private struct Clock {
        var hours: [Int] = []
        var days: [Int?] = []
        var nights: [Int?] = []

        init(_ slots: Slots, _ calendar: Calendar) {
            var day = UsageDate(containing: Date(timeIntervalSince1970: TimeInterval(slots.range.lowerBound)), calendar: calendar), before: UsageDate?
            var hour = 0
            for slot in 0..<slots.count {
                let second = slots.second(slot), date = Date(timeIntervalSince1970: TimeInterval(second))
                if second >= day.range.upperBound { (before, day) = (day, UsageDate(containing: date, calendar: calendar)) }
                // Clocks change on the quarter hour at the finest.
                if slot == 0 || second % 900 == 0 { hour = calendar.component(.hour, from: date) }
                hours.append(hour)
                days.append(slots.index(day.range.lowerBound))
                // The first day's morning belongs to an evening that isn't read, and to no side.
                nights.append(hour >= HomeUsageMarkedChange.evening ? slots.index(day.range.lowerBound) : hour < HomeUsageMarkedChange.morning ? before.map { slots.index($0.range.lowerBound) } ?? -1 : nil)
            }
        }
    }
}
