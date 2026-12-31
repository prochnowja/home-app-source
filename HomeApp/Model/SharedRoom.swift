import Foundation

// F3g - Living Room Template: the day of a room with an occupancy sensor and no bedtime (S1 to S3),
// and the rows only it has (S6 to S8). The rest is the bedroom's own. Pure, like that.

/// When a shared room's day starts and ends, and what says so (F3g, S3). Nothing runs at either.
nonisolated struct RoomDayEnds: Equatable, Sendable {
    struct End: Equatable, Sendable {
        var time: TimeOfDay
        /// It's the time the room's occupied automations share.
        var isAutomations = false
        /// When the room is usually first or last used; nil without enough days.
        var usual: TimeOfDay?
    }

    var first: End
    var last: End
    /// The record was read, whatever it said.
    var isRead: Bool
    /// They're First and Last Motion, in a room that only has that (F30, M5).
    var isByMotion = false

    static let usualFirst = TimeOfDay(hour: 6, minute: 0), usualLast = TimeOfDay(hour: 22, minute: 0)

    var hours: SuggestionHours { SuggestionHours(from: first.time, to: last.time) }

    /// What's under First Occupied. Empty until there's something to say.
    var firstText: String {
        text(first, own: String(localized: "Automations’ start"), differs: first.usual.map { String(localized: "Automations’ start. The room’s is \(SuggestionText.time($0)).") })
    }
    var lastText: String {
        text(last, own: String(localized: "Automations’ end"), differs: last.usual.map { String(localized: "Automations’ end. The room’s is \(SuggestionText.time($0)).") })
    }

    private func text(_ end: End, own: String, differs: String?) -> String {
        if end.isAutomations, end.usual != end.time { return differs ?? own }
        if end.usual != nil { return isByMotion ? String(localized: "Usual time, by the motion sensor") : String(localized: "Usual time, by the occupancy sensor") }
        return isRead ? String(localized: "Not enough days recorded yet") : ""
    }
}

nonisolated extension RoomDayUse {
    /// The usual times, as they're kept when Match the Hours is dismissed. Nil until both are known.
    var usual: [Int]? { first.flatMap { first in last.map { [first, $0] } } }
}

nonisolated extension StandardRoom {
    // MARK: Where (S1)

    /// A room with an occupancy sensor and no bedtime, unless its own list asks which scene is its bedtime.
    var isShared: Bool { usesTemplate && Self.isShared(room, in: home, night: night, morningKey: morningKey, isDismissed: choices.dismissedBedtime) }

    /// `isDismissed`: that question was.
    static func isShared(_ room: RoomSnapshot, in home: HomeAutomations, night: RoomNight, morningKey: String?, isDismissed: Bool) -> Bool {
        guard night == .usual, !occupancy(room).isEmpty else { return false }
        return isDismissed || home.offeredBedtime(in: room, morningKey: morningKey) == nil
    }

    // MARK: First and Last Occupied (S3)

    /// The time every occupied automation with hours shares, else the usual one, else 6 AM and 10 PM.
    func ends(_ items: [Item]) -> RoomDayEnds {
        // The main light can stop before the rest do (N5).
        let ends = mainEnds, hours = items.filter { $0.isInUse && isOccupied($0.draft.start) == true && !Self.stopsEarly($0, items, ends: ends) }.compactMap(\.hours)
        func end(_ all: [TimeOfDay], _ usual: Int?, _ fallback: TimeOfDay) -> RoomDayEnds.End {
            let usual = usual.map(RoomDayUse.time), shared = Set(all).count == 1 ? all.first : nil
            return .init(time: shared ?? usual ?? fallback, isAutomations: shared != nil, usual: usual)
        }
        return RoomDayEnds(first: end(hours.map(\.from).filter(Self.isMorning), use?.first, RoomDayEnds.usualFirst),
                           last: end(hours.map(\.to).filter { !Self.isMorning($0) }, use?.last, RoomDayEnds.usualLast), isRead: use != nil, isByMotion: isMotionRoom)
    }

    /// From 4 AM, where its day starts, to noon.
    private static func isMorning(_ time: TimeOfDay) -> Bool { (RoomDayUse.Rule.dayStart..<BedroomDay.noon).contains(time.minutes) }
    private static func sinceStart(_ time: TimeOfDay) -> Int { (time.minutes - RoomDayUse.Rule.dayStart + 1440) % 1440 }

    /// What counts as dark there: the level something goes by already, or the usual one.
    var darkLimit: Double { knownDark(items)?.lux ?? templateLux }

    /// The lights that say whether the room was lit: not one that's another device's own.
    var mainLights: [SuggestionLight] {
        lights.filter { light in !room.lights.contains { !$0.roomLightByDefault && $0.channels.contains { light.channelIDs.contains($0.id) } } }
    }

    // MARK: By the light level, not sunset (S6)

    /// The automations that turn lights on after sunset, in a shared room with a light sensor.
    func goingBySunset(_ items: [Item], _ channels: Set<String>) -> Set<String> {
        guard isShared, vocabulary.readings.contains(where: { $0.kind == .lightLevel }) else { return [] }
        return Set(items.filter { item in
            item.isInUse && isOccupied(item.draft.start) == true && item.draft.conditions.contains(.dark(true)) && !item.draft.conditions.contains { if case .reading = $0 { true } else { false } }
                && !steps(item.draft, on: true, channels).isEmpty
        }.map(\.id))
    }

    static func insteadOfSunset(_ lux: Double) -> String {
        String(localized: "Below \(lux.formatted(.number.precision(.fractionLength(0)))) lux instead of after sunset")
    }

    static func bySunsetNow(isOne: Bool) -> String {
        isOne ? String(localized: "Now it waits for sunset, however dark the room is.") : String(localized: "Now they wait for sunset, however dark the room is.")
    }

    /// One this app made for the dark already: only what it goes by changes.
    func darkByLevel(_ item: Item, _ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        let channels = Set(lights.flatMap(\.channelIDs))
        guard let known = darkLevel(items),
              whyKept(item, for: .darkLights, channels) == nil else { return nil }
        var plan = plan(.darkLights, .someoneHere, tweak)
        let lux = tweak.lux ?? known.lux, text = lux.formatted(.number.precision(.fractionLength(0)))
        plan.lux = lux
        var draft = item.draft
        draft.conditions = draft.conditions.map { $0 == .dark(true) ? .reading(sensorID: known.sensor, above: false, value: lux, orEqual: known.orEqual && lux == known.lux) : $0 }
        plan.changes = [.init(id: item.id, name: item.name, kind: .edit, draft: draft)]
        plan.lines = [.init(mark: .changes, text: String(localized: "\(item.name) goes by the light level, not sunset"))]
        plan.basis = basis([item])
        plan.title = String(localized: "Turn On Lights When Dark")
        plan.closed = Self.insteadOfSunset(lux)
        let names = lights.filter { light in !steps(item.draft, on: true, Set(light.channelIDs)).isEmpty }.map(\.name), isOne = names.count == 1, who = Self.the(names)
        plan.say = [isOne ? String(localized: "\(who) comes on when someone comes in and it’s darker than \(text) lux.")
            : String(localized: "\(who) come on when someone comes in and it’s darker than \(text) lux."), Self.bySunsetNow(isOne: isOne)]
        return plan
    }

    /// A bedroom's lights that wait for sunset, by the light level instead (F3h, Y1 to Y4). Only that one
    /// condition changes, in place, as with the door (F3f, X5).
    func lightLevel(_ tweak: StandardTweak, _ items: [Item], dismissed: Bool) -> StandardPlan? {
        guard isBedroom, !lacks(.mainLights), vocabulary.readings.contains(where: { $0.kind == .lightLevel }), let known = darkLevel(items) else { return nil }
        let channels = Set(lights.flatMap(\.channelIDs))
        /// The light level one goes by beside sunset, and whether that's below it.
        func own(_ item: Item) -> (lux: Double, isDark: Bool)? {
            item.draft.conditions.lazy.compactMap { condition in
                guard case .reading(let id, let above, let lux, _) = condition, vocabulary.sensor(id)?.kind == .lightLevel else { return nil }
                return (lux, !above)
            }.first
        }
        let all = items.filter { item in
            item.isInUse && !item.now.allStarts.isEmpty && item.now.allStarts.allSatisfy { isOccupied($0) == true } && item.draft.conditions.contains(.dark(true))
                && !steps(item.draft, on: true, channels).isEmpty && own(item)?.isDark != false && choices.leftAlone.contains(StandardAsk.light.key(item.id)) == dismissed
        }
        var plan = plan(.lightLevel, .someoneHere, tweak), levels: Set<Double> = [], lit: Set<String> = [], hasMore: [String] = []
        let lux = tweak.lux ?? known.lux
        for item in all {
            if let why = whyStays(item) {
                plan.kept.append(.init(id: item.id, name: item.name, why: why))
                continue
            }
            let isIncluded = tweak.lights[item.id] ?? true
            plan.lights.append(.init(id: item.id, name: item.name, isIncluded: isIncluded, text: timelineName(item)))
            guard isIncluded else { continue }
            var draft = item.draft
            if let own = own(item) {
                draft.conditions.removeAll { $0 == .dark(true) }
                levels.insert(own.lux)
            } else {
                draft.conditions = draft.conditions.map { $0 == .dark(true) ? .reading(sensorID: known.sensor, above: false, value: lux, orEqual: known.orEqual && lux == known.lux) : $0 }
                levels.insert(lux)
                plan.lux = lux
            }
            lit.formUnion(steps(item.draft, on: true, channels).map(\.channelID))
            if !onlyTurnsLightsOn(item) { hasMore.append(timelineName(item)) }
            plan.changes.append(.init(id: item.id, name: item.name, kind: .edit, draft: draft))
            plan.lines.append(.init(mark: .changes, text: String(localized: "\(item.name) goes by the light level, not sunset")))
        }
        guard !plan.lights.isEmpty else { return nil }
        plan.basis = basis(all)
        plan.title = String(localized: "Turn On Lights When Dark")
        guard !plan.changes.isEmpty else {
            plan.say = [String(localized: "Lights can come on when it’s dark in the room, instead of after sunset. Choose the automations.")]
            return plan
        }
        let one = levels.count == 1 ? levels.first : nil
        plan.closed = one.map(Self.insteadOfSunset) ?? String(localized: "By the light level instead of after sunset")
        let names = lights.filter { !lit.isDisjoint(with: $0.channelIDs) }.map(\.name), isOne = names.count == 1, who = Self.the(names)
        let dark = one.map { String(localized: "it’s darker than \($0.formatted(.number.precision(.fractionLength(0)))) lux") } ?? String(localized: "the room is dark")
        plan.say = [isOne ? String(localized: "\(who) comes on when someone comes in and \(dark).") : String(localized: "\(who) come on when someone comes in and \(dark)."),
                    isOne ? String(localized: "It can come on in the day too when the room is dark, not only after sunset.")
                        : String(localized: "They can come on in the day too when the room is dark, not only after sunset.")]
        if !hasMore.isEmpty {
            // Said while the row is closed too, since its + makes it right away.
            plan.closed = plan.closed.map { String(localized: "\($0), for everything \(SuggestionText.list(hasMore)) does") }
            plan.notes = [String(localized: "Everything else \(SuggestionText.list(hasMore)) does goes by the light level too.")]
        }
        return plan
    }

    // MARK: Match the Hours to the Room (S7)

    /// Until one of the usual times has moved as far as is worth asking about.
    var isMatchDismissed: Bool {
        guard let last = choices.dismissedMatch, let usual = use?.usual, last.count == usual.count else { return false }
        return zip(last, usual).allSatisfy { abs($0 - $1) < Self.leastMove }
    }

    /// Hours that also hold these, never shorter. A start in the morning and an end after it can move.
    /// `start` and `end`: whether that one can.
    static func widened(_ hours: SuggestionHours, to room: SuggestionHours, start: Bool = true, end: Bool = true) -> SuggestionHours {
        var new = hours
        if start, isMorning(hours.from), isMorning(room.from), sinceStart(room.from) < sinceStart(hours.from) { new.from = room.from }
        if end, !isMorning(hours.to), !isMorning(room.to), sinceStart(room.to) > sinceStart(hours.to) { new.to = room.to }
        // Hours from midnight, or nearly all day, could come out shorter.
        return new.from != new.to && new.minutes.isSuperset(of: hours.minutes) ? new : hours
    }

    /// The same, but for where another one with the same devices takes over: only the outer ends of a
    /// day split in two can move, or both halves would run at once.
    private func widened(_ item: Item, _ now: SuggestionHours, to room: SuggestionHours, besides others: [Item]) -> SuggestionHours {
        let devices = Set(item.draft.steps.map(\.channelID))
        let sharing = others.filter { $0.id != item.id && !devices.isDisjoint(with: $0.draft.steps.map(\.channelID)) }.compactMap(\.hours)
        let takesOver = Self.stopsEarly(item, others, ends: mainEnds) || sharing.contains { $0.minutes.contains(now.to.minutes) || !Self.isMorning($0.to) && Self.sinceStart($0.to) > Self.sinceStart(now.to) }
        let handsOver = sharing.contains { $0.minutes.contains((now.from.minutes + 1439) % 1440) || Self.isMorning($0.from) && Self.sinceStart($0.from) < Self.sinceStart(now.from) }
        return Self.widened(now, to: room, start: !handsOver, end: !takesOver)
    }

    func matchHours(_ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        guard let use, let first = use.first, let last = use.last else { return nil }
        let usual = SuggestionHours(from: RoomDayUse.time(first), to: RoomDayUse.time(last)), hours = tweak.hours ?? usual
        let occupied = items.filter { $0.isInUse && isOccupied($0.draft.start) == true }, channels = Set(lights.flatMap(\.channelIDs))
        let lit = occupied.filter { !steps($0.draft, on: true, channels).isEmpty }
        // Someone came in outside every hour the lights come on, and it was dark (S4's record).
        let covered = lit.reduce(into: Set<Int>()) { $0.formUnion($1.hours?.minutes ?? SuggestionHours.allDay) }
        let missed = use.missed.filter { !covered.contains($0 % 1440) }
        guard !lit.isEmpty, missed.count >= RoomDayUse.Rule.leastMissed else { return nil }

        var plan = plan(.matchHours, .someoneHere, tweak), able: [Item] = []
        plan.hours = hours
        for item in occupied {
            // Those that would change, by the usual times or the ones picked.
            guard let now = item.hours, widened(item, now, to: usual, besides: occupied) != now || widened(item, now, to: hours, besides: occupied) != now else { continue }
            if let why = whyStays(item, now, at: now.from, lock: item.hoursLock) { plan.kept.append(.init(id: item.id, name: item.name, why: why)) } else { able.append(item) }
        }
        // Longer hours have to have helped at least once.
        let helped = lit.filter { item in able.contains { $0.id == item.id } }.reduce(into: Set<Int>()) { minutes, item in
            if let now = item.hours { minutes.formUnion(widened(item, now, to: usual, besides: occupied).minutes) }
        }
        guard missed.contains(where: { helped.contains($0 % 1440) }) else { return nil }
        var changed: [(name: String, was: SuggestionHours, new: SuggestionHours)] = []
        for item in able {
            guard let now = item.hours else { continue }
            let new = widened(item, now, to: hours, besides: occupied), isIncluded = tweak.lights[item.id] ?? true
            plan.lights.append(.init(id: item.id, name: item.name, isIncluded: isIncluded, text: String(localized: "\(timelineName(item)), \(SuggestionText.hours(new)), now \(SuggestionText.hours(now))")))
            guard isIncluded, new != now else { continue }
            var draft = item.draft
            draft.conditions = draft.conditions.map { $0.isHours ? .between(new.from, new.to) : $0 }
            plan.changes.append(.init(id: item.id, name: item.name, kind: .hours, draft: draft))
            plan.lines.append(.init(mark: .changes, text: String(localized: "\(item.name) runs \(SuggestionText.hours(new)), not \(SuggestionText.hours(now))")))
            changed.append((timelineName(item), now, new))
        }
        plan.basis = basis(occupied)
        plan.title = String(localized: "Match the Hours to the Room")
        let names = SuggestionText.list(changed.map(\.name)), isSame = Set(changed.map(\.new)).count == 1
        plan.closed = changed.isEmpty ? nil : isSame ? String(localized: "\(names), \(SuggestionText.hours(changed[0].new))") : String(localized: "Longer hours for \(names)")
        let what = if changed.isEmpty { String(localized: "Choose which automations run longer.") } else if isSame, Set(changed.map(\.was)).count == 1 {
            changed.count == 1 ? String(localized: "\(names) runs \(SuggestionText.hours(changed[0].new)) instead of \(SuggestionText.hours(changed[0].was)).")
                : String(localized: "\(names) run \(SuggestionText.hours(changed[0].new)) instead of \(SuggestionText.hours(changed[0].was)).")
        } else { String(localized: "\(names) run longer, to cover when the room is used.") }
        plan.say = [what, String(localized: "Over \(use.days) days, someone came into the dark room outside the hours \(missed.count) times, and the lights stayed off.")]
        if tweak.hours == nil { plan.notes = [String(localized: "These are the room’s usual first and last times, by the occupancy sensor.")] }
        return plan
    }
}
