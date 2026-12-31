import Foundation

// Reading the blocks back (P3): how long, how many times, at what level, and what wasn't recorded.
// Every total the app shows or stores comes from here, so the same number can't come out twice
// differently. Seconds are whole, since 1970.

/// One stretch of a device doing something.
nonisolated struct UsageRun: Equatable, Sendable {
    var start: Int
    var end: Int
    /// It was seen to start, rather than already going when recording began.
    var changed: Bool
}

/// When a device was doing something, and when that's known.
nonisolated struct UsageActivity: Equatable, Sendable {
    var runs: [UsageRun] = []
    /// When it was recorded, on or not.
    var recorded: [Range<Int>] = []

    /// One value's pieces, and which of them count as on (nil: that value says nothing).
    struct Channel {
        var pieces: [UsagePiece]
        var isOn: (Double) -> Bool?
    }

    /// Several values as one device: a group's lights, or a wall switch and its relay. It's on
    /// while any of them is, once, and off only while every one of them is known to be off. One that
    /// was never recorded is left out.
    static func make(_ channels: [Channel]) -> UsageActivity {
        var on: [UsagePiece] = []
        var known: [Range<Int>]?
        for channel in channels where !channel.pieces.isEmpty {
            let read = channel.pieces.compactMap { piece in channel.isOn(piece.value).map { (piece, $0) } }
            on += read.filter(\.1).map(\.0)
            let ranges = UsageRanges.union(read.map { $0.0.start..<$0.0.end })
            known = known.map { UsageRanges.intersection($0, ranges) } ?? ranges
        }
        var runs: [UsageRun] = []
        for piece in on.sorted(by: { ($0.start, $0.end) < ($1.start, $1.end) }) {
            if let last = runs.last, piece.start <= last.end {
                runs[runs.count - 1].end = max(last.end, piece.end)
            } else {
                runs.append(UsageRun(start: piece.start, end: piece.end, changed: piece.changed))
            }
        }
        return UsageActivity(runs: runs, recorded: UsageRanges.union((known ?? []) + runs.map { $0.start..<$0.end }))
    }

    func seconds(in range: Range<Int>) -> Int { runs.reduce(0) { $0 + Self.clip($1, range).count } }

    /// How many times it was seen to start.
    func count(in range: Range<Int>) -> Int { runs.count { $0.changed && range.contains($0.start) } }

    /// The longest stretch, counting only what's within the range.
    func longest(in range: Range<Int>) -> Int { runs.map { Self.clip($0, range).count }.max() ?? 0 }

    func recordedSeconds(in range: Range<Int>) -> Int { UsageRanges.seconds(UsageRanges.intersection(recorded, [range])) }

    func gaps(in range: Range<Int>) -> [Range<Int>] { UsageRanges.subtract(recorded, from: range) }

    /// Nil when that moment wasn't recorded.
    func isOn(at second: Int) -> Bool? {
        guard recorded.contains(where: { $0.contains(second) }) else { return nil }
        return runs.contains { $0.start <= second && second < $0.end }
    }

    static func clip(_ run: UsageRun, _ range: Range<Int>) -> Range<Int> { (run.start..<run.end).clamped(to: range) }
}

/// Sorted lists of ranges that don't touch.
nonisolated enum UsageRanges {
    static func union(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) where !range.isEmpty {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    static func intersection(_ a: [Range<Int>], _ b: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = [], i = 0, j = 0
        while i < a.count, j < b.count {
            let both = a[i].clamped(to: b[j])
            if !both.isEmpty { result.append(both) }
            if a[i].upperBound < b[j].upperBound { i += 1 } else { j += 1 }
        }
        return result
    }

    static func subtract(_ ranges: [Range<Int>], from whole: Range<Int>) -> [Range<Int>] {
        var result: [Range<Int>] = [], at = whole.lowerBound
        for range in ranges {
            let range = range.clamped(to: whole)
            guard !range.isEmpty else { continue }
            if range.lowerBound > at { result.append(at..<range.lowerBound) }
            at = max(at, range.upperBound)
        }
        if at < whole.upperBound { result.append(at..<whole.upperBound) }
        return result
    }

    static func seconds(_ ranges: [Range<Int>]) -> Int { ranges.reduce(0) { $0 + $1.count } }
}

/// A stretch at one level (a light's brightness, a fan's speed), 0 to 100.
nonisolated struct UsageLevel: Equatable, Sendable {
    var range: Range<Int>
    var level: Double
}

/// Blocks in order, read as one.
nonisolated struct UsageHistory: Sendable {
    let blocks: [UsageBlock]

    init(_ blocks: [UsageBlock]) { self.blocks = blocks.sorted { $0.index < $1.index } }

    /// A device's values of one kind, joined where a block boundary split them.
    func pieces(_ device: String, _ what: String) -> [UsagePiece] {
        var result: [UsagePiece] = []
        for piece in blocks.lazy.flatMap({ $0.pieces[device]?[what] ?? [] }) {
            if !piece.changed, let last = result.last, last.end == piece.start, last.value == piece.value, last.app == piece.app {
                result[result.count - 1].end = piece.end
            } else {
                result.append(piece)
            }
        }
        return result
    }

    func activity(_ activity: UsageWhat.Activity, of devices: [String]) -> UsageActivity {
        // One kind of value for each device, the first it has, so one with both Power and Active
        // isn't read twice.
        UsageActivity.make(devices.compactMap { device in
            activity.whats.lazy.map { what in
                UsageActivity.Channel(pieces: pieces(device, what)) { activity.isOn(what, $0) }
            }.first { !$0.pieces.isEmpty }
        })
    }

    /// The level while on, the brightest when there are several; nothing where it isn't known.
    func levels(of devices: [String], during activity: UsageWhat.Activity) -> [UsageLevel] {
        let each = devices.flatMap { device -> [UsageLevel] in
            let on = self.activity(activity, of: [device]).runs.map { $0.start..<$0.end }
            guard let levels = UsageWhat.levels.lazy.map({ pieces(device, $0) }).first(where: { !$0.isEmpty }) else { return [] }
            return levels.flatMap { piece in
                UsageRanges.intersection(on, UsageRanges.union([piece.start..<piece.end])).map { UsageLevel(range: $0, level: piece.value) }
            }
        }
        guard devices.count > 1 else { return each }
        let edges = Set(each.flatMap { [$0.range.lowerBound, $0.range.upperBound] }).sorted()
        var result: [UsageLevel] = []
        for (from, to) in zip(edges, edges.dropFirst()) {
            guard let level = each.filter({ $0.range.contains(from) }).map(\.level).max() else { continue }
            if let last = result.last, last.range.upperBound == from, last.level == level {
                result[result.count - 1].range = last.range.lowerBound..<to
            } else {
                result.append(UsageLevel(range: from..<to, level: level))
            }
        }
        return result
    }

    /// How long at each level, most first.
    static func seconds(at levels: [UsageLevel], in range: Range<Int>) -> [(level: Int, seconds: Int)] {
        var totals: [Int: Int] = [:]
        for level in levels {
            let seconds = level.range.clamped(to: range).count
            if seconds > 0 { totals[Int(level.level.rounded()), default: 0] += seconds }
        }
        return totals.map { (level: $0.key, seconds: $0.value) }.sorted { ($0.seconds, $0.level) > ($1.seconds, $1.level) }
    }

    /// How long each app played, most first.
    func apps(of device: String, in range: Range<Int>) -> [(app: String, seconds: Int)] {
        var totals: [String: Int] = [:]
        for piece in pieces(device, UsageWhat.playing) {
            guard let app = piece.app else { continue }
            let seconds = (piece.start..<piece.end).clamped(to: range).count
            if seconds > 0 { totals[app, default: 0] += seconds }
        }
        return totals.map { (app: $0.key, seconds: $0.value) }.sorted { ($1.seconds, $0.app) < ($0.seconds, $1.app) }
    }

    /// When the room a device is in was known to be empty, or to be in use: nil without an
    /// occupancy sensor there. Motion alone can't say a room is empty, since it stops while someone
    /// sits still; where there's both, all of them have to be clear.
    func occupancy(around device: String) -> Occupancy? {
        var rooms = RoomUse()
        return occupancy(around: device, &rooms)
    }

    typealias Occupancy = (empty: [Range<Int>], occupied: [Range<Int>])

    /// Each block's rooms as worked out so far, for asking about every device in the home.
    struct RoomUse {
        fileprivate var blocks: [Int: [String: Occupancy?]] = [:]
    }

    func occupancy(around device: String, _ rooms: inout RoomUse) -> Occupancy? {
        occupancy(&rooms) { $0.rooms[device] }
    }

    /// A room's own, whichever of its devices were recorded when.
    func occupancy(in room: String, _ rooms: inout RoomUse) -> Occupancy? {
        occupancy(&rooms) { _ in room }
    }

    /// The room these devices were last recorded in.
    func room(of devices: [String]) -> String? {
        for block in blocks.reversed() {
            for device in devices { if let room = block.rooms[device] { return room } }
        }
        return nil
    }

    private func occupancy(_ rooms: inout RoomUse, room: (UsageBlock) -> String?) -> Occupancy? {
        var empty: [Range<Int>] = [], occupied: [Range<Int>] = [], hasSensor = false
        for block in blocks {
            guard let room = room(block), let use = Self.use(of: room, in: block, &rooms) else { continue }
            hasSensor = true
            empty += use.empty
            occupied += use.occupied
        }
        return hasSensor ? (UsageRanges.union(empty), UsageRanges.union(occupied)) : nil
    }

    private static func use(of room: String, in block: UsageBlock, _ rooms: inout RoomUse) -> Occupancy? {
        if let known = rooms.blocks[block.index]?[room] { return known }
        let use = use(of: room, in: block)
        rooms.blocks[block.index, default: [:]][room] = .some(use)
        return use
    }

    private static func use(of room: String, in block: UsageBlock) -> Occupancy? {
        let sensors = block.rooms.filter { $0.value == room }.keys.compactMap { block.pieces[$0] }
        guard sensors.contains(where: { $0["occupancy"] != nil }) else { return nil }
        let activity = UsageActivity.make(sensors.flatMap { [$0["occupancy"], $0["motion"]].compactMap(\.self) }.map { pieces in
            .init(pieces: pieces) { $0 != 0 }
        })
        let inUse = UsageRanges.union(activity.runs.map { $0.start..<$0.end })
        return (activity.recorded.flatMap { UsageRanges.subtract(inUse, from: $0) }, inUse)
    }

    /// The scene saved for each time one of these devices turned on (P3d), by when that was.
    func scenes(of devices: [String]) -> [Int: String] {
        blocks.reduce(into: [:]) { result, block in
            for device in devices {
                for (second, scene) in block.scenes[device] ?? [:] { result[block.start + second] = scene }
            }
        }
    }

    /// When a scene ran (F23a), oldest first.
    func runs(of scene: String) -> [UsageSceneRun] {
        blocks.flatMap { block in
            ((block.runs[scene] ?? []).map { UsageSceneRun(at: block.start + $0) }
                + (block.likelyRuns[scene] ?? []).map { UsageSceneRun(at: block.start + $0, isLikely: true) }).sorted { $0.at < $1.at }
        }
    }

    /// Whether a scene other than these has a likely run, which the recorder saves only since F3e.
    func hasLikelyRun(besides scenes: Set<String>) -> Bool { blocks.contains { $0.likelyRuns.contains { !scenes.contains($0.key) && !$0.value.isEmpty } } }

    func averages(_ device: String, _ what: String, in range: Range<Int>) -> [(second: Int, value: Double)] {
        blocks.flatMap { block in
            (block.averages[device]?[what] ?? []).enumerated().compactMap { slot, value in
                let second = block.start + slot * UsageBlock.slot
                return value.flatMap { range.contains(second) ? (second: second, value: $0) : nil }
            }
        }
    }
}

/// A local day as whole seconds: 23 or 25 hours when the clocks change.
nonisolated struct UsageDate: Equatable, Sendable {
    var range: Range<Int>
    var start: Date { Date(timeIntervalSince1970: TimeInterval(range.lowerBound)) }

    init(containing date: Date, calendar: Calendar) {
        let day = calendar.dateInterval(of: .day, for: date) ?? DateInterval(start: date, duration: 24 * 3600)
        range = Int(day.start.timeIntervalSince1970)..<Int(day.end.timeIntervalSince1970)
    }

    /// The days that end with the one `date` is in, oldest first.
    static func last(_ count: Int, endingWith date: Date, calendar: Calendar) -> [UsageDate] {
        (0..<count).reversed().compactMap { back in
            calendar.date(byAdding: .day, value: -back, to: calendar.startOfDay(for: date)).map { UsageDate(containing: $0, calendar: calendar) }
        }
    }

    /// Every day some of these blocks are in.
    static func days(of blocks: some Sequence<Int>, calendar: Calendar) -> [UsageDate] {
        var days: [Int: UsageDate] = [:]
        for index in blocks {
            var at = index * UsageBlock.seconds
            while at < (index + 1) * UsageBlock.seconds {
                let day = UsageDate(containing: Date(timeIntervalSince1970: TimeInterval(at)), calendar: calendar)
                days[day.range.lowerBound] = day
                at = day.range.upperBound
            }
        }
        return days.values.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    var blocks: ClosedRange<Int> { UsageBlock.index(at: range.lowerBound)...UsageBlock.index(at: range.upperBound - 1) }

    func name(_ calendar: Calendar) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: start)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }
}

/// One day's totals for every device, kept after its blocks go (P3). Everything here is counted
/// only while it was recorded.
nonisolated struct UsageDay: Codable, Equatable, Sendable {
    struct Total: Codable, Equatable, Sendable {
        var seconds: Int
        /// How much of the day is known.
        var recorded: Int
        var count: Int
        var longest: Int
        /// Time on while the room was empty; nil where the room has no occupancy sensor.
        var empty: Int?
        /// Seconds at each level.
        var levels: [String: Int]?
        /// Seconds playing in each app.
        var apps: [String: Int]?
    }

    struct Reading: Codable, Equatable, Sendable {
        var low: Double
        var high: Double
        var average: Double
    }

    var version = 1
    var start: Int
    var end: Int
    /// The room each device was in, for a room's totals.
    var rooms: [String: String] = [:]
    /// Device, then activity (`UsageWhat.Activity`).
    var totals: [String: [String: Total]] = [:]
    /// Device, then temperature, humidity, light level or PM2.5.
    var readings: [String: [String: Reading]] = [:]
    /// Device, then the last value of the day of a target, a filter or a battery.
    var last: [String: [String: Double]] = [:]

    private static let lasting: Set<String> = ["filterLife", "battery", "targetTemperature", "heatTo", "coolTo", "targetHumidity"]

    static func make(_ day: UsageDate, from history: UsageHistory) -> UsageDay {
        let range = day.range
        var result = UsageDay(start: range.lowerBound, end: range.upperBound)
        for block in history.blocks { result.rooms.merge(block.rooms) { $1 } }
        for (device, whats) in history.devices {
            for activity in UsageWhat.Activity.allCases where !whats.isDisjoint(with: activity.whats) {
                let on = history.activity(activity, of: [device])
                let recorded = on.recordedSeconds(in: range), count = on.count(in: range)
                guard recorded > 0 || count > 0 else { continue }
                var total = Total(seconds: on.seconds(in: range), recorded: recorded, count: count, longest: on.longest(in: range))
                if activity == .on || activity == .playing, let empty = history.occupancy(around: device)?.empty {
                    total.empty = UsageRanges.seconds(UsageRanges.intersection(on.runs.map { UsageActivity.clip($0, range) }.filter { !$0.isEmpty }, empty))
                }
                let levels = activity == .on || activity == .open
                    ? UsageHistory.seconds(at: history.levels(of: [device], during: activity), in: range) : []
                if !levels.isEmpty { total.levels = Dictionary(uniqueKeysWithValues: levels.map { (String($0.level), $0.seconds) }) }
                let apps = activity == .playing ? history.apps(of: device, in: range) : []
                if !apps.isEmpty { total.apps = Dictionary(uniqueKeysWithValues: apps.map { ($0.app, $0.seconds) }) }
                result.totals[device, default: [:]][activity.rawValue] = total
            }
            for what in whats where Self.lasting.contains(what) {
                if let value = history.pieces(device, what).last(where: { $0.start < range.upperBound && $0.end >= range.lowerBound })?.value {
                    result.last[device, default: [:]][what] = value
                }
            }
        }
        for (device, whats) in history.measured {
            for what in whats {
                let values = history.averages(device, what, in: range).map(\.value)
                guard let low = values.min(), let high = values.max() else { continue }
                result.readings[device, default: [:]][what] =
                    Reading(low: low, high: high, average: (values.reduce(0, +) / Double(values.count) * 10).rounded() / 10)
            }
        }
        return result
    }
}

private nonisolated extension UsageHistory {
    /// Every device with the kinds of value it has.
    var devices: [String: Set<String>] {
        blocks.reduce(into: [:]) { result, block in
            for (device, values) in block.pieces { result[device, default: []].formUnion(values.keys) }
        }
    }

    var measured: [String: Set<String>] {
        blocks.reduce(into: [:]) { result, block in
            for (device, values) in block.averages { result[device, default: []].formUnion(values.keys) }
        }
    }
}
