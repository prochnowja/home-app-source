import Foundation

// F3.37 - Keep Lights On When the Door Is Shut: what the recording says about a bedroom's lights as its sensor
// read vacant behind a shut door (K9 to K12). Pure: the ranges come in, and only times and counts come out.
// Nothing is guessed: an event with a gap in any of its records isn't one, and a day with one doesn't count.

/// What a room's shut door is read with: its one door sensor, and the lights its Vacant turns off.
nonisolated struct ShutDoorRequest: Hashable, Sendable {
    var door: SuggestionDevice
    var lights: [SuggestionDevice]
    /// Vacant's own name, which the recorder's marks go by.
    var automation: String
}

nonisolated struct ShutDoorUse: Equatable, Sendable {
    enum Rule {
        /// How long after the room reads vacant a light that goes off counts, and how long one has to stay on, in seconds.
        static let offWithin = 60, leftOn = 10 * 60
        /// How many full days are counted, and how many of them have to be recorded to say anything.
        static let days = 7, leastDays = 5
        /// How many of the latest times the row lists.
        static let latest = 3
    }

    /// The lights went out on someone (K9).
    struct Out: Equatable, Sendable {
        /// When the room read vacant, in seconds since 1970, and how long until it read occupied again.
        var at: Int
        var after: Int
    }

    struct Counts: Equatable, Sendable {
        var out = 0
        var left = 0
    }

    /// Why there's nothing to count.
    enum Missing: Equatable, Sendable { case door, others }
    var missing: Missing?
    /// Those of the days that count, the oldest first.
    var outs: [Out] = []
    /// When a light was left on behind a shut door with nobody there (K10).
    var left: [Int] = []
    /// The full days with all three recorded, the oldest first.
    var days: [Range<Int>] = []
    /// The last 7 full days, recorded or not, and when today began.
    var week: Range<Int> = 0..<0
    /// When the door was open, in the last days a light's trips are from (F43). Nil where it isn't recorded.
    var open: [Range<Int>]?
    /// The day Vacant's conditions changed, by the recorder's one mark that fits (K12).
    var changed: Range<Int>?
    /// The home's own clock.
    var calendar = Calendar.current

    /// `lights`: nil unless every one of them is recorded. `marks`: Vacant's own, from the recorder.
    init(occupancy: UsageHistory.Occupancy?, door: RoomDayUse.Lights?, lights: [RoomDayUse.Lights]?, marks: [AutomationMark], now: Date, calendar: Calendar) {
        self.calendar = calendar
        let all = UsageDate.last(RoomDayUse.Rule.lookBack + 1, endingWith: now, calendar: calendar), today = all.last?.range.lowerBound ?? 0
        let full = all.dropLast().map(\.range)
        week = (full.suffix(Rule.days).first?.lowerBound ?? today)..<today
        guard let door else {
            missing = .door
            return
        }
        open = door.on.filter { $0.upperBound > week.lowerBound - 2 * 86400 }
        guard let occupancy, let lights, !lights.isEmpty else {
            missing = .others
            return
        }

        let known = UsageRanges.union(occupancy.empty + occupancy.occupied), records = [known, door.recorded] + lights.map(\.recorded)
        days = full.filter { day in records.allSatisfy { UsageRanges.subtract($0, from: day).allSatisfy { $0.count < RoomDayUse.Rule.stay } } }
        func isKnown(_ record: [Range<Int>], _ range: Range<Int>) -> Bool { record.contains { $0.lowerBound <= range.lowerBound && $0.upperBound >= range.upperBound } }
        let ends = Set(occupancy.occupied.map(\.upperBound)), starts = Set(occupancy.occupied.map(\.lowerBound))
        for empty in occupancy.empty {
            let at = empty.lowerBound
            // It was seen to turn vacant, with the door shut.
            guard ends.contains(at), days.contains(where: { $0.contains(at) }), isKnown(door.recorded, at..<at + 1), !door.on.contains(where: { $0.contains(at) }) else { continue }
            let back = starts.contains(empty.upperBound) ? empty.upperBound : nil, opened = door.on.first { $0.lowerBound > at }?.lowerBound
            /// The door and every light, until it ended (K11). The room itself reads vacant all that time.
            func isWhole(until end: Int) -> Bool { records.dropFirst().allSatisfy { isKnown($0, at..<end + 1) } }
            // Someone was there all along: it read occupied again, and the door hadn't opened.
            if let back, isWhole(until: back), opened.map({ $0 > back }) ?? true, lights.contains(where: { light in
                light.on.contains { $0.lowerBound < at && $0.upperBound >= at && $0.upperBound <= min(at + Rule.offWithin, back) }
            }) { outs.append(Out(at: at, after: back - at)) }
            // Nobody was: the door opened first.
            if let opened, opened <= empty.upperBound, isWhole(until: max(opened, at + Rule.leftOn)), empty.upperBound - at >= Rule.leftOn,
               lights.contains(where: { $0.on.contains { $0.lowerBound <= at && $0.upperBound >= at + Rule.leftOn } }) { left.append(at) }
        }

        // One that was made since has no days before, and with two changes there's no telling which one it was.
        let edits = marks.filter { $0.changed?.contains(.conditions) == true }
        if edits.count == 1, let edit = edits.first, !marks.contains(where: { $0.changed == nil && $0.at > edit.at - Rule.days * 86400 }) {
            changed = UsageDate(containing: Date(timeIntervalSince1970: TimeInterval(edit.at)), calendar: calendar).range
        }
    }

    /// For a sample.
    init() {}

    func counts(_ days: some Collection<Range<Int>>) -> Counts {
        func isIn(_ at: Int) -> Bool { days.contains { $0.contains(at) } }
        return Counts(out: outs.count { isIn($0.at) }, left: left.count(where: isIn))
    }

    private var recentDays: [Range<Int>] { days.filter { week.contains($0.lowerBound) } }

    /// The recorded ones of the last 7 full days; nil with too few to say anything.
    var recent: Counts? { missing == nil && recentDays.count >= Rule.leastDays ? counts(recentDays) : nil }

    /// Not all of them were recorded.
    var isShort: Bool { recentDays.count < Rule.days }

    /// "In the last 7 days", or how many of them were recorded, so the rest isn't said to be known.
    var span: String {
        isShort ? String(localized: "in the \(recentDays.count) recorded days of the last 7") : String(localized: "in the last 7 days")
    }

    /// The latest of those, the last first.
    var latest: [Out] { outs.filter { week.contains($0.at) }.suffix(Rule.latest).reversed() }

    /// "Tue 5:20 PM", by the home's clock.
    func text(_ at: Int) -> String {
        var style = Date.FormatStyle(timeZone: calendar.timeZone)
        style = style.weekday(.abbreviated).hour().minute()
        return Date(timeIntervalSince1970: TimeInterval(at)).formatted(style)
    }

    // MARK: Before and since (K12)

    enum Comparison: Equatable, Sendable {
        case known(before: Counts, since: Counts)
        /// Until 7 days after it are recorded: the first day that can be, if none is missed.
        case waiting(Date)
        case none
    }

    var comparison: Comparison {
        guard missing == nil, let changed else { return .none }
        // The day it changed is on neither side.
        let before = days.filter { $0.upperBound <= changed.lowerBound }.suffix(Rule.days), since = days.filter { $0.lowerBound >= changed.upperBound }.suffix(Rule.days)
        guard before.count == Rule.days else { return .none }
        if since.count == Rule.days { return .known(before: counts(before), since: counts(since)) }
        let today = Date(timeIntervalSince1970: TimeInterval(week.upperBound)), first = changed.upperBound > week.upperBound ? 1 : 0
        return calendar.date(byAdding: .day, value: Rule.days - since.count + first, to: today).map { .waiting($0) } ?? .none
    }
}

nonisolated extension AutomationDraft.Condition {
    /// Only while this door is open.
    func isOpen(_ door: String) -> Bool { self == .contact(sensorID: door, open: true) }
    var isOpenDoor: Bool { if case .contact(_, true) = self { true } else { false } }
    func isAbout(_ door: String) -> Bool { if case .contact(door, _) = self { true } else { false } }
}

nonisolated extension StandardRoom {
    // MARK: Which one is Vacant

    /// The bedroom's one door, and the one automation that turns its lights off as it empties, whether or not that
    /// waits for the door already (K3).
    private func vacantAndDoor(_ items: [Item]) -> (vacant: Item, door: AutomationVocabulary.Contact)? {
        // With two, nothing says which one is the way in.
        guard isBedroom, doors.count == 1, let door = doors.first else { return nil }
        let all = items.filter { $0.isInUse && begins($0, false) && !turnedOff($0).isEmpty }, named = all.filter { $0.kind == .vacant }
        let found = named.isEmpty ? all : named
        return found.count == 1 ? (found[0], door) : nil
    }

    /// The contact sensors that aren't shown as a Freezer or a Window (F3f, X5).
    static func doors(_ vocabulary: AutomationVocabulary, _ choices: RoomChoices) -> [AutomationVocabulary.Contact] {
        vocabulary.contacts.filter { ![.freezer, .window].contains(ContactLogic.kind($0.id, choices)) }
    }

    /// Vacant, once it waits for the door to be open.
    var waitsForDoor: String? {
        vacantAndDoor(items).flatMap { found in found.vacant.draft.conditions.contains { $0.isOpen(found.door.id) } ? found.vacant.id : nil }
    }

    /// The steps that turn a light off.
    private func turnedOff(_ item: Item) -> [AutomationDraft.Step] { item.draft.steps.filter { $0.turnsOn == false && isLight($0) } }

    var shutDoorRequest: ShutDoorRequest? {
        let items = items
        guard let (vacant, door) = vacantAndDoor(items) else { return nil }
        let off = Set(turnedOff(vacant).map(\.channelID))
        return ShutDoorRequest(door: SuggestionDevice(id: door.id, subject: .contact(door.id, lock: nil)),
                               lights: lights.filter { !off.isDisjoint(with: $0.channelIDs) }.map { SuggestionDevice(id: $0.id, subject: $0.subject) }, automation: vacant.now.name)
    }

    // MARK: The row (K1, K3 to K8)

    /// Vacant waits for the door to be open. It comes last, since it waits for every other row about Vacant.
    func vacantDoor(_ items: [Item], dismissed: Bool) -> StandardPlan? {
        guard templates.has(page, .vacantDoor), let (vacant, door) = vacantAndDoor(items), choices.leftAlone.contains(StandardAsk.vacantDoor.key(vacant.id)) == dismissed,
              !vacant.draft.conditions.contains(where: { $0.isAbout(door.id) }) else { return nil }
        // Only one this app can read all of, that nobody locked or paused, and that only the room emptying starts.
        guard whyStays(vacant) == nil, vacant.now.allStarts.count == 1, vacant.now.limits.isEmpty, vacant.now.alsoSets.isEmpty, vacant.now.securing.isEmpty, !vacant.now.hasUnread,
              !vacant.draft.conditions.contains(where: { if case .setInHome = $0 { true } else { false } }) else { return nil }
        var plan = plan(.vacantDoor, .empty, StandardTweak())
        plan.under = vacant.id
        plan.waits = [vacant.id]
        plan.door = .init(id: door.id, text: String(localized: "\(door.name) Open"), isIncluded: true)
        var draft = vacant.draft
        draft.conditions.append(.contact(sensorID: door.id, open: true))
        plan.changes = [.init(id: vacant.id, name: vacant.name, kind: .edit, draft: draft)]
        // Another one that turns lights off goes on doing that.
        for item in items where item.id != vacant.id && item.isInUse && begins(item, false) && !turnedOff(item).isEmpty && !item.draft.conditions.contains(where: { $0.isOpen(door.id) }) {
            plan.kept.append(.init(id: item.id, name: item.name, why: String(localized: "It turns lights off too, and still will with the door shut.")))
        }
        plan.basis = basis([vacant])
        plan.title = String(localized: "Keep Lights On When the Door Is Shut")

        let shut = use?.shutDoor, recent = shut?.recent
        if let shut, let recent, recent.out > 0 {
            plan.seen = .init(count: recent.out, span: shut.span, latest: shut.latest.map { .init(when: shut.text($0.at), after: String(localized: "Occupied again after \(UsageText.duration($0.after))")) })
            plan.closed = String(localized: "Lights went out on someone \(UsageText.times(recent.out)) \(shut.span)")
        } else {
            plan.closed = String(localized: "Only if \(door.name) is open")
            plan.say = [String(localized: "The sensor can read vacant while someone sits still or sleeps. This keeps the lights on while the door is shut.")]
            if use != nil { plan.say.append(shutDoorNote(shut, door.name) ?? String(localized: "No lights went out on someone \(shut?.span ?? "").")) }
        }
        var others: [String] = []
        for step in vacant.draft.steps where !isLight(step) {
            guard let name = vocabulary.target(step.channelID)?.name, !others.contains(name) else { continue }
            others.append(name)
        }
        // A condition is the whole automation's (K1).
        if !others.isEmpty { plan.notes.append(String(localized: "Everything else it does waits for the door too: \(SuggestionText.list(others)).")) }
        let left = recent?.left ?? 0, stays = String(localized: "If you leave and shut the door behind you, the lights stay on.")
        plan.notes.append(left == 0 ? stays : stays + " " + String(localized: "That happened \(UsageText.times(left)) \(shut?.span ?? "")."))
        return plan
    }

    /// Why the last 7 days can't be counted; nil where they can (K11).
    private func shutDoorNote(_ shut: ShutDoorUse?, _ door: String) -> String? {
        switch shut?.missing {
        case .door?: String(localized: "\(door) isn’t recorded, so how often that happens isn’t known.")
        case .others?: String(localized: "The room’s sensor or lights aren’t all recorded, so how often that happens isn’t known.")
        case nil: shut?.recent == nil ? String(localized: "Too little is recorded to say how often that happens.") : nil
        }
    }

    // MARK: Once it's added (K12)

    /// What the opened Vacant says while it waits for the door. Nil for any other, and until the recording is read.
    func shutDoorStory(_ id: String) -> ShutDoorStory? {
        guard let use, let (vacant, door) = vacantAndDoor(items), vacant.id == id, vacant.draft.conditions.contains(where: { $0.isOpen(door.id) }) else { return nil }
        if let note = shutDoorNote(use.shutDoor, door.name), use.shutDoor?.comparison.isKnown != true { return ShutDoorStory(note: note) }
        guard let shut = use.shutDoor else { return nil }
        switch shut.comparison {
        case .known(let before, let since): return ShutDoorStory(before: before, since: since)
        case .waiting(let day):
            var style = Date.FormatStyle(timeZone: shut.calendar.timeZone)
            style = style.month(.abbreviated).day()
            return ShutDoorStory(since: shut.recent, note: String(localized: "From \(day.formatted(style)) this can compare with the 7 days before it waited for the door."))
        case .none: return ShutDoorStory(since: shut.recent, note: shut.isShort ? String(localized: "Counted \(shut.span).") : nil)
        }
    }
}

nonisolated extension ShutDoorUse.Comparison {
    var isKnown: Bool { if case .known = self { true } else { false } }
}

/// The counts in the opened Vacant: with `before`, the 7 days before it changed and the last 7 since, else the last 7 days.
nonisolated struct ShutDoorStory: Equatable, Sendable {
    var before: ShutDoorUse.Counts?
    var since: ShutDoorUse.Counts?
    var note: String?
}
