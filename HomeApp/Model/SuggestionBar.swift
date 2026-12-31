import Foundation

// F3b - Refine the Bedroom Template: what a suggestion needs before it's worth making (R10, R11),
// and the hours a bedroom's keep to (R12). Checked in code after the model answers and after its
// lights are joined; the model has no say in it.

/// How often and how long something is left on in the empty room before it's worth suggesting
/// anything: one set of numbers, for the lights' suggestions and the fans' row (W3, K5).
nonisolated enum LeftOnBar {
    /// Times of this long count, this many of them and this much in all, over the 7 days.
    static let leastTime = 10 * 60, leastTimes = 2, leastInAll = 30 * 60

    static func isMet(times: Int, seconds: Int) -> Bool { times >= leastTimes && seconds >= leastInAll }
}

/// The trips out of the room that something was left on for: each once, however many lights were
/// on, for as long as any of them was (R11).
nonisolated struct LeftOnTrips: Equatable, Sendable {
    /// Every one, however short, in seconds since 1970: what a card says.
    var all: [Range<Int>]
    /// Those long enough to count toward the bar.
    var trips: [Range<Int>] { all.filter { $0.count >= LeftOnBar.leastTime } }

    /// `ranges`: when each light was on during them, every light's together.
    init(_ ranges: [Range<Int>]) { all = UsageRanges.union(ranges) }

    var count: Int { trips.count }
    var seconds: Int { trips.reduce(0) { $0 + $1.count } }
    var isEnough: Bool { LeftOnBar.isMet(times: count, seconds: seconds) }
}

nonisolated extension SuggestionPlan {
    /// It would turn a light off in more ways or at more times than now, which has to be worth it.
    /// Shorter hours, or one that only turns lights on, isn't about lights left on.
    var turnsLightsOff: Bool {
        changes.contains { $0.settings.contains { !$0.on } }
            || after.contains { automation in automation.isChanged && automation.newMinutes?.isEmpty != true && lights.contains { automation.turns($0, on: false) } }
    }

    /// The trips this change itself would have turned a light off for (R10): in the hours it adds,
    /// on the days it runs, and at none that another automation already takes care of. What can't
    /// be told from the clock, such as hours that follow the sun, or a button, counts for nothing.
    var fixes: LeftOnTrips {
        let sensors = roomSensorIDs
        let changed = after.filter { $0.isChanged && $0.isInUse && $0.isReadable && $0.newMinutes?.isEmpty != true && !Self.followsSun($0.conditions) }
        return LeftOnTrips(facts.flatMap { facts -> [Range<Int>] in
            let mine = changed.filter { $0.turns(facts.light, on: false) }
            // One that came on in the empty room is there too, for what a set time would turn off.
            let missed = facts.use.stretches.filter { $0.range.count >= SuggestionFacts.leastStretch && !facts.isCovered($0) }
            // Nobody can tell when a scene is run by hand, so it's judged by the most it could help.
            let isByHand = changes.contains { change in
                if case .scene(let id, let settings) = change { scene(id)?.runBy.isEmpty == true && settings.contains { $0.light == facts.light.id && !$0.on } } else { false }
            }
            guard !isByHand else { return missed.map(\.range) }
            return missed.compactMap { stretch in
                mine.compactMap { automation in
                    automation.starts.compactMap { start -> Range<Int>? in
                        switch start {
                        case _ where start.isEmpty(sensors):
                            // It was on already as the room emptied, which is what starts it.
                            guard stretch.began == .leftOn else { return nil }
                            let minutes = automation.newMinutes ?? automation.minutes
                            return SuggestionFacts.runs(automation.conditions, minutes, at: stretch.range.lowerBound, facts.use) ? stretch.range : nil
                        case .time(let time):
                            // What was left of it when the time came.
                            guard let at = facts.use.first(time, in: stretch.range), SuggestionFacts.runs(automation.conditions, automation.minutes, at: at, facts.use) else { return nil }
                            return at..<stretch.range.upperBound
                        case .presence, .sun, .reading, .button, .power, .lastPersonLeaves, .unknown: return nil
                        }
                    }.max { $0.count < $1.count }
                }.max { $0.count < $1.count }
            }
        })
    }

    private static func followsSun(_ conditions: [AutomationDraft.Condition]) -> Bool {
        conditions.contains { if case .dark = $0 { true } else { false } }
    }

    // MARK: What's worth making

    /// Those that are, with each joined as its card will be (S1a) before it's judged. One that turns
    /// lights back on goes with the one that turns them off, so it goes when that does (T0a).
    static func worthMaking(_ plans: [SuggestionPlan]) -> (kept: [SuggestionPlan], dropped: [SuggestionPlan]) {
        var kept: [SuggestionPlan] = [], dropped: [SuggestionPlan] = []
        for group in joined(plans) {
            let whole = merge(group)
            if !whole.turnsLightsOff || whole.fixes.isEnough { kept += group } else { dropped += group }
        }
        let lost = dropped.reduce(into: Set<String>()) { $0.formUnion($1.turned(on: false)) }
            .subtracting(kept.reduce(into: Set<String>()) { $0.formUnion($1.turned(on: false)) })
        let alone = kept.filter { !$0.turnsLightsOff && !$0.turned(on: true).isEmpty && $0.turned(on: true).isSubset(of: lost) }
        kept.removeAll(where: alone.contains)
        return (kept, dropped + alone)
    }

    // MARK: Hours from wake-up to bedtime (R12)

    /// With no hours it suggests going outside these, "any hour" included; nil when nothing's left
    /// of a change. An automation's own hours past them are left as they are, not cut.
    func kept(to day: SuggestionHours) -> SuggestionPlan? {
        var plan = self
        plan.changes = changes.compactMap { change in
            switch change {
            case .new(let start, let hours, let settings):
                if case .time(let time) = start { return day.minutes.contains(time.minutes) ? change : nil }
                return day.cutting(hours, own: []).map { .new(start: start, hours: $0, settings) }
            case .hours(let id, let hours):
                let own = automation(id)?.hours
                // Any hour can't get longer.
                guard automation(id) != nil, let own else { return change }
                guard !(hours?.minutes ?? SuggestionHours.allDay).subtracting(own.minutes).isSubset(of: day.minutes) else { return change }
                guard let cut = day.cutting(hours, own: own.minutes), cut != own, !cut.minutes.isSubset(of: own.minutes) else { return nil }
                return .hours(automation: id, cut)
            case .add, .turnOn, .scene: return change
            }
        }
        return plan.changes.isEmpty ? nil : plan
    }
}

nonisolated extension SuggestionFacts {
    /// Whether an automation that runs as the room empties took care of it: in its hours, on its
    /// days. None does for one that came on after that.
    func isCovered(_ stretch: SuggestionUse.Stretch) -> Bool {
        stretch.began == .leftOn && cause.offs.contains {
            Self.runs($0.draft.conditions, SuggestionHours.minutes($0.draft.conditions), at: stretch.range.lowerBound, use)
        }
    }

    /// Whether these minutes, and the days it's kept to, take in this second.
    static func runs(_ conditions: [AutomationDraft.Condition], _ minutes: Set<Int>, at second: Int, _ use: SuggestionUse) -> Bool {
        minutes.contains(use.minute(second)) && conditions.allSatisfy { if case .days(let days) = $0 { days.contains(use.weekday(second)) } else { true } }
    }
}

nonisolated extension SuggestionHours {
    /// `hours`, or any hour, without what's outside these: one stretch, the one that holds `own`
    /// (which stays whole) or else the longest.
    func cutting(_ hours: SuggestionHours?, own: Set<Int>) -> SuggestionHours? {
        let wanted = hours?.minutes ?? Self.allDay
        let left = wanted.intersection(minutes).union(wanted.intersection(own))
        guard left.count < 1440 else { return hours }
        // The stretches that are left, past midnight as one.
        let stretches = left.filter { !left.contains(($0 + 1439) % 1440) }.map { start in
            var end = start
            repeat { end = (end + 1) % 1440 } while left.contains(end)
            return SuggestionHours(from: TimeOfDay(hour: start / 60, minute: start % 60), to: TimeOfDay(hour: end / 60, minute: end % 60))
        }
        func rank(_ hours: SuggestionHours) -> (Int, Int, Int) { (hours.minutes.intersection(own).count, hours.minutes.count, -hours.from.minutes) }
        return stretches.max { rank($0) < rank($1) }
    }
}

nonisolated extension SuggestionUse {
    /// The first time it's this time of day in the range.
    func first(_ time: TimeOfDay, in range: Range<Int>) -> Int? {
        calendar.nextDate(after: Date(timeIntervalSince1970: TimeInterval(range.lowerBound - 1)), matching: DateComponents(hour: time.hour, minute: time.minute), matchingPolicy: .nextTime)
            .map { Int($0.timeIntervalSince1970) }.flatMap { range.contains($0) ? $0 : nil }
    }
}
