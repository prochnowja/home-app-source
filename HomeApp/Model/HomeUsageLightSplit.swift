import Foundation

// Telling daylight from the lights (Room Patterns, R5). On its own, so it can be taken out: only
// `HomeUsagePatterns.split` makes one, and everything that uses it does without when it's nil.
//
// The rule. Each time lights change, the room's light level jumps, and the jump is what they add.
// - A change is clean when the 5 minutes before and after it hold still: no other light changed in
//   them or in the 5 minutes it happened in (those are skipped), and the daylight didn't move. That's
//   seen from 5 minutes more on either side, wherever no light changed: by at most 2 lux, or a
//   quarter of the jump. No shade moved from the 5 minutes before to the ones after either, as in a
//   scene that does both, and every shade was recorded.
// - One light alone: the jump for each percent it changed by, at least 10 of them.
// - Several at once, such as a scene: what that set adds at those levels, only from or to all off.
//   It isn't known what each adds, so it's used only while the whole set is on at those levels.
// - Learned from at least 5 clean changes within 30% (or 2 lux) of their median, which have to be
//   at least three quarters of all the clean ones.
// - The room's split shows once every light used there is learned, alone or in a set. An hour where
//   too much is still unknown (a set's light on by itself) stays one color.
// - Every light in the room counts, also ones hidden or left out here. One the Mac never recorded
//   keeps the room one color. A lamp on an outlet or a switch that isn't one of the room's lights,
//   or one that isn't in HomeKit, can't be seen: it counts as daylight.

nonisolated struct HomeUsageLightSplit: Equatable, Sendable {
    static let leastChanges = 5, agreeing = 0.75, nearShare = 0.3, nearLux = 2.0, stillShare = 0.25
    /// In percent.
    static let leastChange = 10, sameLevel = 2
    /// How much of an hour has to be told apart.
    static let enough = 0.75

    /// For each day's hour, over the time it could be told apart: what the lights added, and all of it.
    private var lights: HomeUsageLevel
    private var all: HomeUsageLevel
    /// How long daylight alone was as bright as the room usually is after dark with its lights on
    /// (R7); nil until that's known.
    private(set) var bright: HomeUsageTally?

    /// How much of a room's `lux` in an hour its lights add, never more than all of it; nil when too
    /// much of the hour can't be told apart.
    func added(to lux: Double, _ days: [Int], _ hour: Int, of brightness: HomeUsageLevel) -> Double? {
        let known = days.reduce(0) { $0 + Int(all.known[$1 * 24 + hour]) }, recorded = days.reduce(0) { $0 + Int(brightness.known[$1 * 24 + hour]) }
        guard recorded > 0, Double(known) >= Self.enough * Double(recorded), let lights = lights.average(days, hour, least: 1), let all = all.average(days, hour, least: 1)
        else { return nil }
        return all > 0 ? lux * min(lights / all, 1) : 0
    }

    /// Nil until every light used in the room is learned.
    init?(_ room: RoomLux, lights ids: [[String]], shades: [String], history: UsageHistory, clock: HomeUsageClock) {
        self.init(room, lights: ids.map { Light($0, history: history, start: room.start, count: room.lux.count) },
                  shadeMoves: Self.moves(shades, history, start: room.start, count: room.lux.count), clock: clock)
    }

    /// The 5 minutes a shade moved in, or that weren't recorded all through.
    static func moves(_ shades: [String], _ history: UsageHistory, start: Int, count: Int) -> [Bool] {
        var moves = [Bool](repeating: false, count: count)
        let all = start..<start + count * UsageBlock.slot
        func mark(_ range: Range<Int>) {
            let range = range.clamped(to: all)
            guard !range.isEmpty else { return }
            for slot in (range.lowerBound - start) / UsageBlock.slot...(range.upperBound - 1 - start) / UsageBlock.slot { moves[slot] = true }
        }
        for shade in shades {
            let pieces = history.pieces(shade, "position")
            for gap in UsageRanges.subtract(UsageRanges.union(pieces.map { $0.start..<$0.end }), from: all) { mark(gap) }
            for (before, after) in zip(pieces, pieces.dropFirst()) where before.value != after.value { mark(after.start..<after.start + 1) }
        }
        return moves
    }

    /// `shadeMoves` is for each 5 minutes; empty without a shade.
    init?(_ room: RoomLux, lights every: [Light], shadeMoves: [Bool] = [], clock: HomeUsageClock) {
        // One that was never on added nothing.
        let used = every.filter { $0.mean.contains { $0 > 0 } }
        guard !used.isEmpty else { return nil }
        let learned = Learned(room, used, shadeMoves)
        guard learned.covers(used.count) else { return nil }
        var lights: [UsageLevel] = [], all: [UsageLevel] = [], daylight: [(range: Range<Int>, lux: Double)] = [], dark: [Double] = []
        for slot in room.lux.indices {
            guard let lux = room.lux[slot], let added = learned.added(used, slot).map({ min($0, lux) }) else { continue }
            let range = room.range(slot)
            lights.append(UsageLevel(range: range, level: added))
            all.append(UsageLevel(range: range, level: lux))
            daylight.append((range, lux - added))
            // After dark, going by the reading itself: nearly all of it is from the lights.
            if added > 0, added >= 0.75 * lux { dark.append(lux) }
        }
        self.lights = clock.level(lights)
        self.all = clock.level(all)
        // An hour of them, at least.
        guard dark.count >= 12 else { return }
        let usual = dark.sorted()[dark.count / 2]
        bright = HomeUsageTally(amount: clock.seconds(UsageRanges.union(daylight.filter { $0.lux >= usual }.map(\.range))),
                                recorded: clock.seconds(UsageRanges.union(daylight.map(\.range))), spans: [])
    }

    /// One light's level in each 5 minutes; a group, or a switch with its relay, is one.
    struct Light: Sendable {
        /// The average, 0 when it was off.
        var mean: [Double]
        /// The same all through; nil when it changed or wasn't recorded all of it.
        var steady: [Int?]
        var isRecorded: [Bool]

        /// The level all through each 5 minutes, or nil for one it changed in, averaging half of before and after.
        init(steady: [Int?], mean: [Double]? = nil) {
            self.steady = steady
            self.mean = mean ?? steady.map { Double($0 ?? 50) }
            isRecorded = .init(repeating: true, count: steady.count)
        }

        init(_ ids: [String], history: UsageHistory, start: Int, count: Int) {
            mean = .init(repeating: 0, count: count)
            steady = .init(repeating: 0, count: count)
            isRecorded = .init(repeating: true, count: count)
            // One that was never recorded is left out, as its time on is.
            let parts = ids.map { (history.activity(.on, of: [$0]), history.levels(of: [$0], during: .on)) }.filter { !$0.0.recorded.isEmpty }
            guard !parts.isEmpty else {
                isRecorded = .init(repeating: false, count: count)
                return
            }
            var levels = [Int](repeating: 0, count: count)
            for (on, known) in parts {
                var recorded = [Int](repeating: 0, count: count), lit = recorded, leveled = recorded
                var sum = [Double](repeating: 0, count: count), low = [Double](repeating: 100, count: count), high = [Double](repeating: 0, count: count)
                Self.each(on.recorded, start, count) { recorded[$1] += $2 }
                Self.each(on.runs.map { $0.start..<$0.end }, start, count) { lit[$1] += $2 }
                Self.each(known.map(\.range), start, count) { index, slot, seconds in
                    let level = known[index].level
                    leveled[slot] += seconds
                    sum[slot] += level * Double(seconds)
                    low[slot] = min(low[slot], level)
                    high[slot] = max(high[slot], level)
                }
                for slot in 0..<count {
                    // One without a level is fully on.
                    let full = max(lit[slot] - leveled[slot], 0)
                    if full > 0 { high[slot] = 100 }
                    mean[slot] += (sum[slot] + Double(full * 100)) / Double(UsageBlock.slot) / Double(parts.count)
                    if recorded[slot] < UsageBlock.slot { isRecorded[slot] = false }
                    let isSteady = isRecorded[slot] && (lit[slot] == 0 || (lit[slot] >= UsageBlock.slot && high[slot] - low[slot] < 1))
                    if isSteady { levels[slot] += lit[slot] == 0 ? 0 : Int(high[slot].rounded()) } else { steady[slot] = nil }
                }
            }
            for slot in 0..<count where steady[slot] != nil { steady[slot] = levels[slot] / parts.count }
        }

        /// The seconds of each range in each 5 minutes.
        private static func each(_ ranges: [Range<Int>], _ start: Int, _ count: Int, _ add: (_ range: Int, _ slot: Int, _ seconds: Int) -> Void) {
            for (index, range) in ranges.enumerated() {
                let range = range.clamped(to: start..<start + count * UsageBlock.slot)
                guard !range.isEmpty else { continue }
                for slot in (range.lowerBound - start) / UsageBlock.slot...(range.upperBound - 1 - start) / UsageBlock.slot {
                    let from = start + slot * UsageBlock.slot
                    add(index, slot, range.clamped(to: from..<from + UsageBlock.slot).count)
                }
            }
        }

        /// Whether it changed in these 5 minutes, or right as they began.
        func changed(_ slot: Int) -> Bool {
            guard steady.indices.contains(slot), let level = steady[slot] else { return true }
            guard slot > 0, let before = steady[slot - 1] else { return false }
            return level != before
        }
    }

    /// What the lights add, by their place in the list.
    private struct Learned {
        /// Lux for each percent of a light that changed by itself.
        var alone: [Int: Double] = [:]
        /// Lights that changed together: their levels, and what they add in all.
        var sets: [(levels: [Int: Int], lux: Double)] = []

        init(_ room: RoomLux, _ lights: [Light], _ shadeMoves: [Bool]) {
            var single: [Int: [Double]] = [:], together: [(levels: [Int: Int], jumps: [Double])] = []
            let count = room.lux.count
            guard count > 2 else { return }
            let changes = (0..<count).map { slot in lights.contains { $0.changed(slot) } }
            for slot in 1..<count - 1 where changes[slot] && !changes[slot - 1] && !changes[slot + 1] {
                guard shadeMoves.isEmpty || !shadeMoves[slot - 1...slot + 1].contains(true), let before = room.lux[slot - 1], let after = room.lux[slot + 1], room.sensors[slot - 1] == room.sensors[slot + 1] else { continue }
                let from = lights.map { $0.steady[slot - 1] ?? 0 }, to = lights.map { $0.steady[slot + 1] ?? 0 }, jump = after - before
                // How much it moved with no light changing. Not known on either side, it isn't used.
                let moved = [(slot - 2, slot - 1), (slot + 1, slot + 2)].compactMap { a, b -> Double? in
                    guard a >= 0, b < count, !changes[a], !changes[b], room.sensors[a] == room.sensors[b], let one = room.lux[a], let two = room.lux[b] else { return nil }
                    return abs(two - one)
                }
                guard let most = moved.max(), most <= max(nearLux, stillShare * abs(jump)) else { continue }
                // Every light that did anything then, also one that ended where it began.
                let changed = lights.indices.filter { lights[$0].changed(slot) }
                if changed.count == 1 {
                    let light = changed[0], by = to[light] - from[light]
                    if abs(by) >= leastChange { single[light, default: []].append(jump / Double(by)) }
                } else {
                    let isOn = changed.allSatisfy { from[$0] == 0 && to[$0] > 0 }, isOff = changed.allSatisfy { to[$0] == 0 && from[$0] > 0 }
                    guard isOn || isOff else { continue }
                    let levels = Dictionary(uniqueKeysWithValues: changed.map { ($0, isOn ? to[$0] : from[$0]) })
                    if let same = together.firstIndex(where: { Self.isSame($0.levels, levels) }) { together[same].jumps.append(isOn ? jump : -jump) } else {
                        together.append((levels, [isOn ? jump : -jump]))
                    }
                }
            }
            // A percent's 2 lux are for the whole light.
            alone = single.compactMapValues { Self.agreed($0, near: nearLux / 100) }
            sets = together.compactMap { set in Self.agreed(set.jumps, near: nearLux).map { (set.levels, $0) } }
        }

        private static func isSame(_ a: [Int: Int], _ b: [Int: Int]) -> Bool {
            a.count == b.count && a.allSatisfy { light, level in b[light].map { abs($0 - level) <= sameLevel } ?? false }
        }

        /// The median when enough of them agree with it. One that seems to take light away isn't
        /// what changed it; a hair under none is none.
        private static func agreed(_ jumps: [Double], near: Double) -> Double? {
            guard jumps.count >= leastChanges else { return nil }
            let median = jumps.sorted()[jumps.count / 2]
            guard median >= -near else { return nil }
            let agree = jumps.count { abs($0 - median) <= max(near, nearShare * abs(median)) }
            return agree >= leastChanges && Double(agree) >= agreeing * Double(jumps.count) ? max(median, 0) : nil
        }

        func covers(_ count: Int) -> Bool { (0..<count).allSatisfy { light in alone[light] != nil || sets.contains { $0.levels[light] != nil } } }

        /// What they add in these 5 minutes; nil when it isn't known.
        func added(_ lights: [Light], _ slot: Int) -> Double? {
            guard lights.allSatisfy({ $0.isRecorded[slot] }) else { return nil }
            let on = lights.indices.filter { lights[$0].mean[slot] > 0 }
            /// Those outside a set, by what each adds alone.
            func rest(_ set: [Int: Int]) -> Double? {
                var sum = 0.0
                for light in on where set[light] == nil {
                    guard let lux = alone[light] else { return nil }
                    sum += lux * lights[light].mean[slot]
                }
                return sum
            }
            if let sum = rest([:]) { return sum }
            for set in sets where set.levels.allSatisfy({ light, level in lights[light].steady[slot].map { abs($0 - level) <= sameLevel } ?? false }) {
                if let sum = rest(set.levels) { return set.lux + sum }
            }
            return nil
        }
    }
}
