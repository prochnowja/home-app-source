import Foundation

// F3g - Living Room Template: when a room without a bedtime is in use, from its recorded occupancy
// (S4), and what its lights did then (S7, S8). Pure: the history, the sun and the light limit come in,
// and only counts and times come out.

nonisolated struct RoomDayUse: Equatable, Sendable {
    /// The numbers behind the times and the rows, all in one place. They're a proposal, not measured.
    enum Rule {
        /// How far back it looks, in full days.
        static let lookBack = 28
        /// How many days have to say when the room is first or last used.
        static let leastDays = 5
        /// Someone there for less than this only passed through.
        static let stay = 5 * 60
        /// A day is from 4 AM to 2 AM, and a first use is before noon.
        static let dayStart = 4 * 60, dayEnd = 26 * 60
        /// The usual times are rounded out to this, in minutes.
        static let step = 15
        /// The lights stayed off, for this long or as long as someone was there.
        static let dark = 10 * 60
        /// Match the Hours: how many times someone came into the dark.
        static let leastMissed = 3
        /// At dusk: how many evenings have to be recorded, the part of them that says so, and how far
        /// from sunset it can go dark.
        static let leastEvenings = 14, duskPart = 0.5, aroundSunset = 3600
        /// How much has to be recorded, in seconds, to say that a sensor never detects anyone (F46).
        static let silent = 3 * 86400
        /// When the one at dusk can check, in minutes after sunset, and how many evenings have to say that it
        /// goes dark later than that (F3m, M4).
        static let duskOffsets = [0, 15, 30, 45, 60], leastLater = 3
        /// Without a Turn Off After, this long without motion ends a visit, in minutes (F30, M5).
        static let motionGap = 10
        /// Lights left on after the last motion (F30, M8): how long after it that's looked at, in minutes, how
        /// long there was no motion by then, in seconds, the nights that are looked at, and how many say so.
        static let lateAfter = 30, quiet = 30 * 60, nights = 14, leastNights = 2
        // Add Evening Lights (S9) isn't offered: the record says that a light changed, not whether a
        // person or an automation changed it.
    }

    /// The evenings that say what happened as it went dark.
    struct Evenings: Equatable, Sendable {
        var recorded = 0
        /// Someone was there already, and the lights stayed off.
        var unlit = 0
        /// Of those, how many were under the light limit by sunset, when the automation would start.
        var bySunset = 0
    }

    /// The days whose record has no gap.
    var days = 0
    /// Minutes since midnight: past 1440 it's after midnight.
    var first: Int?
    var last: Int?
    /// When someone came into the dark and the lights stayed off, in minutes since midnight, between
    /// 4 AM and the usual last time.
    var missed: [Int] = []
    /// Nil where that can't be known: a light that isn't recorded, or no place for the sunset.
    var evenings: Evenings?
    /// How long after sunset the room went dark, in minutes, on each evening it did within the hour, by its
    /// light sensor (F3m, M4).
    var darkAfter: [Int] = []
    /// How often each light is used, by the light (N3). One that isn't recorded has none.
    var lights: [String: LightRole.Use] = [:]
    /// The trips out of the room each light was left on for, by the light (F43, L1). Only where they could be enough.
    var leftOn: [String: LightTrips] = [:]
    /// How many days its occupancy sensors were recorded without ever detecting anyone (F46). Nil once
    /// one did, and until enough is recorded.
    var silentDays: Int?
    /// What its lights did as it read vacant behind a shut door (F3.37). Nil where nothing asks.
    var shutDoor: ShutDoorUse?

    /// What was still on after the last motion (F30, M8). Nil without a usual one.
    var late: Late?
    /// How long a room that only senses motion was without any (F30, M13). Nil in any other.
    var pauses: MotionPauses?

    /// The lights half an hour after the usual last motion.
    struct Late: Equatable, Sendable {
        /// When that is, in minutes since midnight: past 1440 it's after midnight.
        var minutes: Int
        /// How many recorded nights each light has, the last 14 at most.
        var nights: [String: Int]
        /// The nights each light was on then without any motion for a while before it, by the light.
        var lights: [String: Set<Int>]
    }

    /// What the lights did: when any was on, and when all of them were recorded.
    struct Lights: Equatable, Sendable {
        var on: [Range<Int>]
        var recorded: [Range<Int>]
    }

    init() {}

    /// `occupied` and `empty` are in order and don't touch. `lights`: nil unless every one of them is
    /// recorded. `lux`: nil without a light sensor, and then the sun says when it's dark. `limit` is the
    /// level the room counts as dark below.
    init(occupied: [Range<Int>], empty: [Range<Int>], lights: Lights?, each: [String: Lights] = [:], lux: RoomLux?, hasLightSensor: Bool, limit: Double, place: HomeUsagePlace?, now: Date, calendar: Calendar) {
        let known = UsageRanges.union(occupied + empty)
        // Today isn't over, so it's never one of them.
        let all = UsageDate.last(Rule.lookBack + 1, endingWith: now, calendar: calendar).compactMap { Day($0, calendar) }.filter { $0.window.upperBound <= Int(now.timeIntervalSince1970) }
        // Too short a gap to hide a stay is none.
        let whole = all.suffix(Rule.lookBack).filter { day in UsageRanges.subtract(known, from: day.window).allSatisfy { $0.count < Rule.stay } }
        days = whole.count
        let stays = whole.map { day in occupied.filter { $0.count >= Rule.stay && day.window.contains($0.lowerBound) } }
        let firsts = zip(whole, stays).compactMap { day, stays in stays.first.map { day.minutes($0.lowerBound) }.flatMap { $0 < BedroomDay.noon ? $0 : nil } }
        let lasts = zip(whole, stays).compactMap { day, stays in stays.last.map { day.minutes(min($0.upperBound, day.window.upperBound), roundedUp: true) } }
        first = Self.quarter(firsts, isLate: false)
        last = Self.quarter(lasts, isLate: true)

        func level(_ second: Int) -> Double? {
            guard let lux, second >= lux.start else { return nil }
            let slot = (second - lux.start) / UsageBlock.slot
            return lux.lux.indices.contains(slot) ? lux.lux[slot] : nil
        }
        self.lights = each.mapValues { light in
            zip(whole, stays).reduce(into: LightRole.Use()) { use, day in
                guard UsageRanges.subtract(light.recorded, from: day.0.window).allSatisfy({ $0.count < Rule.stay }) else { return }
                use.days += 1
                let on = day.1.flatMap { stay in light.on.map { $0.clamped(to: stay) } }.filter { $0.count >= Rule.stay }
                guard !on.isEmpty else { return }
                use.used += 1
                // Once it's on the room isn't dark any more, so what counts is the level before, or the night.
                let isDark = light.on.contains { run in
                    on.contains { $0.overlaps(run) } && (level(run.lowerBound - UsageBlock.slot).map { $0 < limit } ?? false)
                } || on.contains { day.0.isNight($0.lowerBound, place, calendar) || day.0.isNight($0.upperBound - 1, place, calendar) }
                if isDark { use.dark += 1 }
            }
        }

        guard let lights else { return }
        /// Every light known to be off then.
        func isOff(_ range: Range<Int>) -> Bool {
            UsageRanges.subtract(lights.recorded, from: range).isEmpty && UsageRanges.intersection(lights.on, [range]).isEmpty
        }
        if let last {
            missed = zip(whole, stays).flatMap { day, stays in
                stays.compactMap { stay -> Int? in
                    let minute = day.minutes(stay.lowerBound)
                    guard minute < last, isOff(stay.lowerBound..<min(stay.upperBound, stay.lowerBound + Rule.dark)) else { return nil }
                    let isDark = hasLightSensor ? level(stay.lowerBound).map { $0 < limit } ?? false : day.isNight(stay.lowerBound, place, calendar)
                    return isDark ? minute : nil
                }
            }
        }
        guard let place else { return }
        var later: [Int] = []
        evenings = all.suffix(Rule.lookBack).reduce(into: Evenings()) { evenings, day in
            guard case .light(let light) = HomeUsageSun.day(day.date, place, calendar) else { return }
            let sunset = light.upperBound, around = sunset - Rule.aroundSunset..<sunset + Rule.aroundSunset
            guard UsageRanges.subtract(known, from: around).isEmpty,
                  UsageRanges.subtract(lights.recorded, from: around.lowerBound..<around.upperBound + Rule.dark).isEmpty else { return }
            let dark: Int?
            if hasLightSensor {
                let slots = stride(from: around.lowerBound, to: around.upperBound, by: UsageBlock.slot).map { (second: $0, level: level($0)) }
                guard slots.allSatisfy({ $0.level != nil }) else { return }
                // One that's dark before that didn't go dark around sunset.
                let crossing = zip(slots, slots.dropFirst()).first { before, after in (before.level ?? 0) >= limit && (after.level ?? 0) < limit }
                dark = crossing.map { _, after in after.second }
            } else { dark = sunset }
            evenings.recorded += 1
            if let dark, dark > sunset { later.append((dark - sunset + 59) / 60) }
            guard let dark, occupied.contains(where: { $0.lowerBound < dark && $0.upperBound > dark }), isOff(dark..<dark + Rule.dark) else { return }
            evenings.unlit += 1
            if dark <= sunset { evenings.bySunset += 1 }
        }
        darkAfter = later
    }

    /// For a room that only senses motion (F30, M5). `motion` and `recorded` are in order and don't touch.
    /// `gap`: how long without motion ends a visit, in minutes. No visit is too short: a sensor can see
    /// someone for only a moment. `lights`: each one that's recorded.
    init(motion: [Range<Int>], recorded: [Range<Int>], gap: Int, lights: [String: Lights], now: Date, calendar: Calendar) {
        let all = UsageDate.last(Rule.lookBack + 1, endingWith: now, calendar: calendar).compactMap { Day($0, calendar) }.filter { $0.window.upperBound <= Int(now.timeIntervalSince1970) }
        let whole = all.suffix(Rule.lookBack).filter { day in UsageRanges.subtract(recorded, from: day.window).allSatisfy { $0.count < Rule.stay } }
        days = whole.count
        let visits = motion.reduce(into: [Range<Int>]()) { visits, range in
            if let last = visits.last, range.lowerBound - last.upperBound < gap * 60 { visits[visits.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound) } else { visits.append(range) }
        }
        let own = whole.map { day in visits.filter { day.window.contains($0.lowerBound) } }
        first = Self.quarter(zip(whole, own).compactMap { day, visits in visits.first.map { day.minutes($0.lowerBound) }.flatMap { $0 < BedroomDay.noon ? $0 : nil } }, isLate: false)
        last = Self.quarter(zip(whole, own).compactMap { day, visits in visits.last.map { day.minutes(min($0.upperBound, day.window.upperBound), roundedUp: true) } }, isLate: true)

        pauses = whole.reduce(into: MotionPauses()) { pauses, day in
            let moves = UsageRanges.intersection(motion, [day.window])
            pauses.days += 1
            guard !moves.isEmpty else { return }
            pauses.moved += 1
            pauses.motion += UsageRanges.seconds(moves)
            pauses.gaps += zip(moves, moves.dropFirst()).map { $1.lowerBound - $0.upperBound }
        }

        guard let last else { return }
        let minutes = (last + Rule.lateAfter + Rule.step - 1) / Rule.step * Rule.step
        // Only what's known: the motion for a while before, and the light then.
        let times = all.compactMap { $0.second(at: minutes) }.filter { UsageRanges.subtract(recorded, from: $0 - Rule.quiet..<$0 + 1).isEmpty }
        let nights = lights.mapValues { light in times.filter { second in light.recorded.contains { $0.contains(second) } }.suffix(Rule.nights) }
        late = Late(minutes: minutes, nights: nights.mapValues(\.count), lights: lights.reduce(into: [:]) { found, light in
            let on = nights[light.key, default: []].filter { second in
                light.value.on.contains { $0.contains(second) } && UsageRanges.intersection(motion, [second - Rule.quiet..<second + 1]).isEmpty
            }
            if !on.isEmpty { found[light.key] = Set(on) }
        })
    }

    /// `sensors`: what each occupancy or motion sensor of those accessories said. One that isn't recorded may
    /// work, so then it isn't known.
    static func silentDays(_ sensors: [[UsagePiece]]) -> Int? {
        guard !sensors.isEmpty, sensors.allSatisfy({ $0.allSatisfy { $0.value == 0 } }) else { return nil }
        let least = sensors.map { UsageRanges.seconds(UsageRanges.union($0.map { $0.start..<$0.end })) }.min() ?? 0
        return least >= Rule.silent ? least / 86400 : nil
    }

    /// When the one at dusk checks unless someone picks another time: at sunset, or by the middle one of the
    /// evenings the room went dark later (F3m, M4).
    var duskOffset: Int {
        guard darkAfter.count >= Rule.leastLater else { return 0 }
        let sorted = darkAfter.sorted(), half = sorted.count / 2
        let middle = sorted.count.isMultiple(of: 2) ? (sorted[half - 1] + sorted[half] + 1) / 2 : sorted[half]
        return Rule.duskOffsets.first { $0 >= middle } ?? Rule.duskOffsets[Rule.duskOffsets.count - 1]
    }

    /// Whether enough evenings were recorded to say what happens at dusk.
    var saysEvenings: Bool { (evenings?.recorded ?? 0) >= Rule.leastEvenings }

    /// Whether most evenings are as At Dusk is for.
    var hasDarkEvenings: Bool {
        guard let evenings, evenings.recorded >= Rule.leastEvenings, evenings.bySunset > 0 else { return false }
        return Double(evenings.unlit) >= Double(evenings.recorded) * Rule.duskPart
    }

    /// The early quarter of the days, rounded down, or the late quarter, rounded up.
    static func quarter(_ minutes: [Int], isLate: Bool) -> Int? {
        guard minutes.count >= Rule.leastDays else { return nil }
        let sorted = minutes.sorted(), index = (sorted.count - 1) / 4
        return isLate ? (sorted[sorted.count - 1 - index] + Rule.step - 1) / Rule.step * Rule.step : sorted[index] / Rule.step * Rule.step
    }

    static func time(_ minutes: Int) -> TimeOfDay { TimeOfDay(hour: minutes % 1440 / 60, minute: minutes % 60) }

    /// One day, from 4 AM to 2 AM.
    private struct Day {
        var date: UsageDate
        var window: Range<Int>
        private var calendar: Calendar

        init?(_ date: UsageDate, _ calendar: Calendar) {
            guard let from = calendar.date(bySettingHour: Rule.dayStart / 60, minute: 0, second: 0, of: date.start),
                  let next = calendar.date(byAdding: .day, value: 1, to: date.start),
                  let to = calendar.date(bySettingHour: Rule.dayEnd / 60 - 24, minute: 0, second: 0, of: next), from < to else { return nil }
            (self.date, self.calendar) = (date, calendar)
            window = Int(from.timeIntervalSince1970)..<Int(to.timeIntervalSince1970)
        }

        /// By the clock, since this day's midnight.
        func minutes(_ second: Int, roundedUp: Bool = false) -> Int {
            let parts = calendar.dateComponents([.hour, .minute, .second], from: Date(timeIntervalSince1970: TimeInterval(second)))
            let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0) + (roundedUp && (parts.second ?? 0) > 0 ? 1 : 0)
            return second >= date.range.upperBound ? minutes + 1440 : minutes
        }

        /// The moment that many minutes after its midnight, by the clock.
        func second(at minutes: Int) -> Int? {
            calendar.date(byAdding: .day, value: minutes / 1440, to: date.start)
                .flatMap { calendar.date(bySettingHour: minutes % 1440 / 60, minute: minutes % 60, second: 0, of: $0) }.map { Int($0.timeIntervalSince1970) }
        }

        /// After sunset or before sunrise; false where the sun isn't known.
        func isNight(_ second: Int, _ place: HomeUsagePlace?, _ calendar: Calendar) -> Bool {
            guard let place else { return false }
            // After midnight this day's sun has set too.
            return switch HomeUsageSun.day(date, place, calendar) {
            case .light(let light): !light.contains(second)
            case .always: false
            case .never: true
            }
        }
    }
}
