import Foundation

// F3.32 - Lock Up at Night, F3.33 - Lock Up When Everyone Leaves: the rows that lock a room's locks and
// close its garage doors, at the bedtime and as the last person leaves. Pure, like the other rows:
// `StandardSetMaker` writes them. Nothing here can unlock or open anything (L2).

/// One of the four automations a room can have for its locks and garage doors.
nonisolated enum LockUp: String, CaseIterable, Hashable, Sendable {
    case lockNight, garageNight, lockLeaving, garageLeaving

    var isGarage: Bool { self == .garageNight || self == .garageLeaving }
    /// As the last person leaves, rather than at a time.
    var isLeaving: Bool { self == .lockLeaving || self == .garageLeaving }

    /// What it does to each, which is all there is.
    var secured: AutomationDraft.Step.Secured { isGarage ? .closed : .locked }

    var kind: StandardKind {
        switch self {
        case .lockNight: .lockNight
        case .garageNight: .garageNight
        case .lockLeaving: .lockLeaving
        case .garageLeaving: .garageLeaving
        }
    }

    /// Its rule in the whole home's template (F3.38, E10).
    var rule: TemplateRule {
        switch self {
        case .lockNight: .lockNight
        case .garageNight: .garageNight
        case .lockLeaving: .lockLeaving
        case .garageLeaving: .garageLeaving
        }
    }

    var title: String {
        switch self {
        case .lockNight: String(localized: "Lock Up at Night")
        case .garageNight: String(localized: "Close Garage at Night")
        case .lockLeaving: String(localized: "Lock Up When Everyone Leaves")
        case .garageLeaving: String(localized: "Close Garage When Everyone Leaves")
        }
    }

    /// Whether an automation does this: it locks or closes something, at a time or the sun, or as the last
    /// person leaves.
    func isDone(by draft: AutomationDraft) -> Bool {
        guard draft.steps.contains(where: { $0.secured == secured }) else { return false }
        return switch draft.start {
        case .lastPersonLeaves: isLeaving
        case .time, .sun: !isLeaving
        case .presence, .button, .reading, .power, .unknown: false
        }
    }
}

/// A room with a bedtime, and when it is (L3).
nonisolated struct LockBedtime: Equatable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var time: TimeOfDay

    /// "The Bedroom’s", "Guest’s Room’s".
    var whose: String { "\(StandardRoom.the([name]))’s" }

    /// Every room's that has one, by name. Nil until the bedtime scenes are read, when nobody knows.
    static func all(_ rooms: [RoomSnapshot], in home: HomeAutomations, _ bedtimes: UsageBedtimes?) -> [LockBedtime]? {
        guard bedtimes != nil else { return nil }
        return rooms.compactMap { room in RoomNight.of(room, in: home, bedtimes).bedtime.map { LockBedtime(id: room.id, name: room.name, time: $0.time) } }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }
}

/// The bedtime an automation got its time from, kept with it, so a changed bedtime can be offered (L4).
nonisolated struct LockTime: Codable, Equatable, Sendable {
    /// The bedroom, by its room's ID.
    var room: String
    var time: TimeOfDay
}

nonisolated extension StandardRoom {
    /// A lock or garage door this app can lock or close.
    struct Lockable: Equatable, Sendable {
        var id: String
        var name: String
        var isGarage: Bool
    }

    /// The room's own. `hidden`: those hidden from its card, which no row is about, as with a hidden shade.
    /// `shared`: those another room shows too (F53), so hiding one here doesn't end its rows there.
    static func locks(_ room: RoomSnapshot, hidden: Set<String> = [], shared: Set<String> = []) -> [Lockable] {
        room.fixtures.compactMap { fixture in
            guard fixture.writable, Device.Kind(securing: fixture.kind) != nil, !hidden.contains(fixture.id) || shared.contains(fixture.id) else { return nil }
            return Lockable(id: fixture.id, name: fixture.name, isGarage: fixture.kind == .garageDoor)
        }
    }

    /// Whether its ••• menu has Reset Suggestions (F3.31, N1): where there can be rows, so also with only a lock or a
    /// garage door, its own or another room's that it shows too (F3.32, W4; F53).
    static func canHaveAnswers(_ room: RoomSnapshot, sharing: [String: Set<String>] = [:], templates: RoomTemplates = .init()) -> Bool {
        hasOutsideTypes(room, templates) || sensesPeople(room) || !locks(room).isEmpty || !sharing.isEmpty
    }

    /// The evening and the night, for whether a door is locked at night already: 5 PM to 4 AM (L6).
    static func isLockingUp(_ time: TimeOfDay) -> Bool { time.minutes >= evening || time.minutes <= 4 * 60 }

    /// Where a row without a time starts from, once someone picks one.
    static let usualLockUp = TimeOfDay(hour: 22, minute: 0)

    /// The rows for the locks and garage doors, or the dismissed ones.
    func lockRows(_ tweaks: [StandardRow: StandardTweak], dismissed: Bool) -> [StandardPlan] {
        guard !locks.isEmpty else { return [] }
        let items = items
        return LockUp.allCases.compactMap { up -> StandardPlan? in
            guard choices.dismissed.contains(up.kind) == dismissed, templates.has(.home, up.rule) else { return nil }
            return lockUp(up, dismissed ? StandardTweak() : tweaks[.lockUp(up)] ?? StandardTweak(), items)
        } + lockTimes(items, dismissed: dismissed)
    }

    /// The bedroom whose bedtime it goes by (L3): the chosen one while it has a bedtime, or the only one.
    var lockBedroom: LockBedtime? {
        let all = lockBedtimes ?? []
        return all.first { $0.id == chosenBedroom } ?? (all.count == 1 ? all.first : nil)
    }

    private func lockUp(_ up: LockUp, _ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        // One the app made is there, whatever became of it since.
        guard !items.contains(where: { $0.kind == up.kind }), up.isLeaving || lockBedtimes != nil else { return nil }
        let left = locks.filter { $0.isGarage == up.isGarage && !isCovered($0, up) }
        guard !left.isEmpty else { return nil }

        var plan = StandardPlan(row: .lockUp(up), group: up.isLeaving ? .other : .time, roomID: room.id, roomName: room.name, tweak: tweak)
        plan.title = up.title
        plan.closed = SuggestionText.list(left.map(\.name))
        plan.locks = left.map(\.id)
        let steps = left.map { AutomationDraft.Step(channelID: $0.id, secured: up.secured) }, who = Self.the(left.map(\.name)), isSeveral = left.count > 1
        if up.isLeaving {
            plan.say = [Self.leaving(who, up, isSeveral: isSeveral)] + others(left, up)
                + [String(localized: "This goes by the people who share their location with your Apple home. Someone else could still be inside.")]
            new(up.kind, .lastPersonLeaves, [], steps, &plan)
            return plan
        }
        plan.bedtimes = lockBedtimes ?? []
        plan.bedroom = tweak.time == nil ? lockBedroom : nil
        plan.time = tweak.time ?? plan.bedroom?.time
        plan.say = [Self.nightly(who, up, at: plan.time, isSeveral: isSeveral)]
        guard let time = plan.time else {
            plan.problem = plan.bedtimes.isEmpty ? String(localized: "Choose a time first.") : String(localized: "Choose a bedroom or a time first.")
            return plan
        }
        // A time picked by hand has no bedroom, so it's never followed up (L4).
        plan.link = plan.bedroom.map { LockTime(room: $0.id, time: $0.time) }
        new(up.kind, .time(time), [], steps, &plan)
        return plan
    }

    private static func nightly(_ who: String, _ up: LockUp, at time: TimeOfDay?, isSeveral: Bool) -> String {
        guard let when = time.map({ SuggestionText.time($0) }) else {
            return switch (up.isGarage, isSeveral) {
            case (false, false): String(localized: "\(who) locks every day at the time you choose, whoever is home.")
            case (false, true): String(localized: "\(who) lock every day at the time you choose, whoever is home.")
            case (true, false): String(localized: "\(who) closes every day at the time you choose, whoever is home.")
            case (true, true): String(localized: "\(who) close every day at the time you choose, whoever is home.")
            }
        }
        return switch (up.isGarage, isSeveral) {
        case (false, false): String(localized: "\(who) locks at \(when) every day, whoever is home.")
        case (false, true): String(localized: "\(who) lock at \(when) every day, whoever is home.")
        case (true, false): String(localized: "\(who) closes at \(when) every day, whoever is home.")
        case (true, true): String(localized: "\(who) close at \(when) every day, whoever is home.")
        }
    }

    private static func leaving(_ who: String, _ up: LockUp, isSeveral: Bool) -> String {
        switch (up.isGarage, isSeveral) {
        case (false, false): String(localized: "\(who) locks when the last person leaves home.")
        case (false, true): String(localized: "\(who) lock when the last person leaves home.")
        case (true, false): String(localized: "\(who) closes when the last person leaves home.")
        case (true, true): String(localized: "\(who) close when the last person leaves home.")
        }
    }

    // MARK: Already covered (L6, E3)

    /// Whether an automation in use, from any room, does this for the lock already: every day and with
    /// nothing else that has to hold. A scene that's run by hand isn't one.
    private func isCovered(_ lock: Lockable, _ up: LockUp) -> Bool {
        home.automations.contains { automation in
            guard automation.isEnabled || automation.pausedUntil != nil, automation.hasStart, automation.draft.conditions.isEmpty, automation.limits.isEmpty,
                  automation.draft.turnOffAfterMinutes == nil,
                  automation.draft.steps.contains(where: { $0.channelID == lock.id && $0.secured == up.secured }),
                  // Unlocked by one of its scenes and locked by another, there's no telling.
                  !automation.securing.contains(where: { $0.serviceID == lock.id && $0.isSecured != true }) else { return false }
            return automation.allStarts.contains { start in
                switch start {
                case .time(let time): !up.isLeaving && Self.isLockingUp(time)
                case .lastPersonLeaves: up.isLeaving
                case .presence, .sun, .button, .reading, .power, .unknown: false
                }
            }
        }
    }

    /// Those that start as the last person leaves and don't count: one that's off, and one that unlocks or
    /// opens it (E3). They're only named, and stay as they are (E4).
    private func others(_ locks: [Lockable], _ up: LockUp) -> [String] {
        let ids = Set(locks.map(\.id))
        return home.automations.filter { $0.allStarts.contains(.lastPersonLeaves) }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }.compactMap { automation in
            let isOff = !automation.isEnabled && automation.pausedUntil == nil
            if automation.securing.contains(where: { $0.serviceID.map(ids.contains) == true && $0.isSecured == false }) {
                return switch (up.isGarage, isOff) {
                case (false, false): String(localized: "\(automation.name) unlocks it then.")
                case (true, false): String(localized: "\(automation.name) opens it then.")
                case (false, true): String(localized: "\(automation.name) unlocks it then, but it’s turned off.")
                case (true, true): String(localized: "\(automation.name) opens it then, but it’s turned off.")
                }
            }
            guard isOff, automation.draft.steps.contains(where: { ids.contains($0.channelID) && $0.secured == up.secured }) else { return nil }
            return String(localized: "\(automation.name) does this too, but it’s turned off.")
        }
    }

    // MARK: A changed bedtime (L4)

    /// One for each automation that still has the time its bedtime gave it, while that bedtime is another now. A paused
    /// one is left alone like the other hours rows' are, since saving it would turn it back on; it's asked about once it's on.
    private func lockTimes(_ items: [Item], dismissed: Bool) -> [StandardPlan] {
        items.compactMap { item -> StandardPlan? in
            guard let up = item.kind?.lockUp, !up.isLeaving, templates.has(.home, up.rule), item.now.isEnabled, let link = choices.lockTimes[item.id], item.draft.start == .time(link.time),
                  choices.locks[item.id] != true, let bedtime = lockBedtimes?.first(where: { $0.id == link.room }), bedtime.time != link.time else { return nil }
            if case .fixed = item.hoursLock { return nil }
            let key = "lock/\(item.id)/\(bedtime.time.minutes)"
            guard choices.dismissedHours.contains(key) == dismissed else { return nil }
            var plan = StandardPlan(row: .lockTime(item.id), group: .time, roomID: room.id, roomName: room.name)
            let when = SuggestionText.time(bedtime.time), before = SuggestionText.time(link.time)
            plan.title = up.isGarage ? String(localized: "Close Garage at \(when)") : String(localized: "Lock Up at \(when)")
            plan.closed = String(localized: "\(bedtime.whose) new bedtime")
            plan.say = [String(localized: "\(bedtime.whose) bedtime is \(when) now. \(item.kind?.shortName ?? item.name) still runs at \(before).")]
            (plan.time, plan.hoursKey, plan.link) = (bedtime.time, key, LockTime(room: link.room, time: bedtime.time))
            plan.locks = item.draft.steps.filter { $0.secured != nil }.map(\.channelID)
            var draft = item.draft
            draft.start = .time(bedtime.time)
            plan.changes = [.init(id: item.id, name: item.name, kind: .time, draft: draft)]
            plan.basis = basis([item])
            return plan
        }
    }
}

nonisolated extension BedroomDay {
    /// With a place at its time for each row that locks up at one, waiting or what it came to (W2). Without a
    /// time, which it asks for, it's at the end of the line.
    func placing(locks: [(id: String, time: TimeOfDay?)]) -> BedroomDay {
        locks.reduce(self) { day, lock in
            let stop = Stop(part: .lock(lock.id), time: lock.time)
            guard !day.stops.contains(where: { $0.part == stop.part }) else { return day }
            if lock.time != nil { return day.inserting(stop) }
            var day = day
            day.stops.insert(stop, at: day.stops.firstIndex { $0.section != .line } ?? day.stops.count)
            return day
        }
    }

    /// With the automations for another room's lock that this one shows too (F53, S5).
    func adding(_ automations: [RoomAutomation]) -> BedroomDay {
        guard !automations.isEmpty else { return self }
        var day = self
        for automation in automations {
            let place: (part: Part, time: TimeOfDay?) = switch automation.draft?.start {
            case .time(let time)? where time.isValid: (.at(time.minutes), time)
            case .sun(let event, let offset)?:
                if let sun = stops.first(where: { $0.part == .sun(event) })?.time {
                    offset == 0 ? (.sun(event), sun) : (.at((sun.minutes + offset + 1440) % 1440), StandardBreak.time((sun.minutes + offset + 1440) % 1440))
                } else { (.other, nil) }
            case .lastPersonLeaves?: (.devices, nil)
            default: (.other, nil)
            }
            if let index = day.stops.firstIndex(where: { $0.part == place.part }) { day.stops[index].automations.append(automation) } else {
                day.stops.append(Stop(part: place.part, time: place.time, automations: [automation]))
            }
        }
        day.sort()
        return day
    }
}

nonisolated extension StandardPlan {
    /// Whether it's a row about one of these locks.
    func isAbout(_ locks: Set<String>) -> Bool { row.isForLocks && !locks.isDisjoint(with: self.locks) }
    /// The same as a plan's own, for what one came to (F53).
    static func listID(_ row: StandardRow, in room: String) -> String { "\(room)/\(row)" }

    /// The line on a folded lock row. On a timeline its place says when, so only a room without one has the
    /// time there too: "Entry Lock, 9:30 PM" (F3.32, W3).
    func lockDetail(isOnTimeline: Bool) -> String? {
        guard case .lockUp(let up) = row, !up.isLeaving, !isOnTimeline, let closed, let time else { return closed }
        return "\(closed), \(SuggestionText.time(time))"
    }
}
