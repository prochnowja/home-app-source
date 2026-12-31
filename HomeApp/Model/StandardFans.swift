import Foundation

// W3 - Fans Off When Empty: the rows for a room's fans. Code decides them all (K3), from the times
// the last run found (`StandardRoomChoices.fans`) and the home as it is now (K16).

/// What there is to go by for a room's fans, once for all its rows.
nonisolated struct FanLook: Sendable {
    /// When the night starts, in minutes after 6 AM; nil while there's no telling, and no fan row.
    var end: Int?
    /// By fan: the times nothing takes care of.
    var left: [String: FanLeftOn] = [:]
    /// By fan: why its times can't be counted (K6).
    var unclear: [String: String] = [:]

    func isLeftOn(_ fan: String) -> Bool { left[fan]?.isEnough == true }
}

nonisolated extension StandardRoom {
    // MARK: The times that count (K4 to K6)

    func fanLook(_ items: [Item]) -> FanLook {
        var look = FanLook(end: night.start)
        guard let end = look.end else { return look }
        for fan in fans {
            guard let use = choices.fans[fan.id], use.isLongEnough else { continue }
            if let why = unclear(fan) {
                look.unclear[fan.id] = why
                continue
            }
            // What turns it on in the evening means it to run from then on.
            let cut = eveningOn(Set(fan.channelIDs), before: end).map { FanDay.since($0.time) } ?? end
            let offs = home.automations.filter { isUsed($0) && startsAsEmpty($0) && turnsOff($0, fan) }
            look.left[fan.id] = use.leftOn(before: cut) { time in offs.contains { runs($0, at: time) } }
        }
        return look
    }

    private func isUsed(_ automation: HomeAutomations.Automation) -> Bool { automation.isEnabled || automation.pausedUntil != nil }

    private func turnsOff(_ automation: HomeAutomations.Automation, _ fan: SuggestionFan) -> Bool {
        !steps(automation.draft, on: false, Set(fan.channelIDs)).isEmpty
    }

    /// Whether one of its starts is the room emptying, by any of its sensors.
    private func startsAsEmpty(_ automation: HomeAutomations.Automation) -> Bool {
        let sensors = Set(room.sensors.filter { $0.kind.isPresence }.map(\.id))
        return automation.allStarts.contains { if case .presence(let id, false, _) = $0 { sensors.contains(id) } else { false } }
    }

    private func runs(_ automation: HomeAutomations.Automation, at time: FanUse.Time) -> Bool {
        guard SuggestionHours.minutes(automation.draft.conditions).contains(time.minute) else { return false }
        return automation.draft.conditions.allSatisfy { if case .days(let days) = $0 { days.contains(time.weekday) } else { true } }
    }

    /// Why there's no telling when an automation in use turns this fan off as the room empties.
    private func unclear(_ fan: SuggestionFan) -> String? {
        for automation in home.automations where isUsed(automation) {
            let empties = startsAsEmpty(automation), off = turnsOff(automation, fan)
            if empties && automation.hasUnread && !off || off && !automation.hasStart {
                return String(localized: "Part of \(automation.name) can’t be read, so there’s no telling when it turns it off.")
            }
            guard empties, off else { continue }
            for condition in automation.draft.conditions {
                switch condition {
                case .between, .days, .outside: continue
                case .dark: return String(localized: "\(automation.name) turns it off by the sun, so the times it does can’t be counted.")
                case .reading, .anyoneHome, .contact, .someoneHere, .vacant, .noMotion, .television, .setInHome: return String(localized: "\(automation.name) turns it off only under other conditions, so the times it does can’t be counted.")
                }
            }
            if !automation.limits.isEmpty { return String(localized: "\(automation.name) turns it off only some of the time, so the times it does can’t be counted.") }
        }
        return nil
    }

    private typealias EveningOn = (automation: HomeAutomations.Automation, time: TimeOfDay)

    /// Every automation at a set time from 5 PM on that turns one of these on, the first first.
    private func eveningsOn(_ channels: Set<String>) -> [EveningOn] {
        home.automations.filter { isUsed($0) && !steps($0.draft, on: true, channels).isEmpty }
            .flatMap { automation in
                automation.allStarts.compactMap { begin -> EveningOn? in
                    guard case .time(let time) = begin, RoomBedtime.isPossible(time.minutes) else { return nil }
                    return (automation, time)
                }
            }
            .sorted { (FanDay.since($0.time), $0.automation.name) < (FanDay.since($1.time), $1.automation.name) }
    }

    /// The first of those before the night (K10).
    private func eveningOn(_ channels: Set<String>, before end: Int, after start: Int = -1) -> EveningOn? {
        eveningsOn(channels).first { FanDay.since($0.time) > start && FanDay.since($0.time) < end }
    }

    /// The one these hours have to end at, since it turns one of these fans on within them (K10, K14).
    private func eveningOn(_ channels: Set<String>, within hours: SuggestionHours?, before end: Int) -> EveningOn? {
        guard let hours, let evening = eveningOn(channels, before: end, after: FanDay.since(hours.from)), hours.minutes.contains(evening.time.minutes) else { return nil }
        return evening
    }

    // MARK: Turn Off Fans (K7 to K11)

    func fansOff(_ tweak: StandardTweak, _ items: [Item], _ look: FanLook) -> StandardPlan? {
        guard turnsFansOff, let end = look.end, let sensor = sensorID, !items.contains(where: { $0.kind == .fansOff }) else { return nil }
        // One that can't be counted has no row, and stays where it is (K6).
        let fans = fans.filter { look.unclear[$0.id] == nil }, left = fans.filter { look.isLeftOn($0.id) }
        guard !left.isEmpty else { return nil }
        let all = Set(fans.flatMap(\.channelIDs)), source = source(for: .fansOff, sensor: sensor, all, items)
        var plan = StandardPlan(row: .fansOff, group: .empty, roomID: room.id, roomName: room.name, tweak: tweak)
        plan.isFound = true

        // Those left on, and those the automations it takes from turn off now (K9).
        let taken = source.items.flatMap { steps($0.draft, on: false, all) }.map(\.channelID)
        var added: [AutomationDraft.Step] = []
        for fan in fans {
            var own = fan.services
            for id in taken where fan.channelIDs.contains(id) && !own.contains(id) { own.append(id) }
            let isLeftOn = look.isLeftOn(fan.id), isTaken = taken.contains { fan.channelIDs.contains($0) }
            let isIncluded = tweak.lights[fan.id] ?? (isLeftOn || isTaken)
            if isIncluded { added += own.map { .init(channelID: $0, on: false) } }
            plan.lights.append(.init(id: fan.id, name: fan.name, isIncluded: isIncluded, text: String(localized: "\(fan.name) off"), isLeftOn: isLeftOn))
        }
        let included = fans.filter { fan in plan.lights.contains { $0.id == fan.id && $0.isIncluded } }

        // Its hours (K10, K20).
        let missed = left.compactMap { look.left[$0.id]?.hours }, names = source.items.map(\.name)
        let times = (missed.map(\.lowerBound).min() ?? 0)..<min(missed.map(\.upperBound).max() ?? end, end)
        var hours = source.items.isEmpty ? FanDay.hours(times) : widened(source.hours, by: times, before: end, ran: source.items.map(\.hours))
        if source.items.isEmpty {
            plan.notes.append(String(localized: "The hours are the ones it was left on in."))
        } else if hours == nil {
            plan.notes.append(String(localized: "It runs at any hour, as \(SuggestionText.list(source.items.filter { $0.hours == nil }.map(\.name))) does now."))
        } else if hours == source.hours {
            plan.notes.append(names.count == 1 ? String(localized: "The hours are the ones \(names[0]) has now.")
                : String(localized: "The hours go from the earliest start to the latest end of \(SuggestionText.list(names))."))
        } else {
            plan.notes.append(String(localized: "The hours are the ones \(SuggestionText.list(names)) has now, changed to take in the times it was left on."))
        }
        var cut: HomeAutomations.Automation?
        if let now = hours, let evening = eveningOn(Set(included.flatMap(\.channelIDs)), within: now, before: end) {
            hours = SuggestionHours(from: now.from, to: evening.time)
            cut = evening.automation
            plan.notes.append(String(localized: "They end at \(SuggestionText.time(evening.time)), when \(evening.automation.name) turns a fan on."))
        }
        if let own = tweak.hours {
            hours = own
            plan.notes = []
        }
        plan.hours = hours
        plan.problem = pastBedtime(hours)

        plan.new = AutomationDraft(name: StandardKind.fansOff.name(in: room.name), start: .presence(sensorID: sensor, detected: false),
                                   conditions: hours.map { [.between($0.from, $0.to)] } ?? [], steps: added)
        plan.changes = takingOut(included.map(\.channelIDs), on: false, of: source.items)
        plan.kept = source.kept
        plan.basis = basis(source.read)
        if let cut { plan.basis[cut.id] = SuggestionReading(cut) }

        plan.title = String(localized: "Turn Off Fans When Empty")
        let counted = included.filter { look.isLeftOn($0.id) }
        plan.say = included.isEmpty ? [String(localized: "This gives the room one automation that turns its fans off when it’s empty. Choose the fans under What Changes.")]
            : [Self.leftOn(counted.map { ($0.name, look.left[$0.id] ?? FanLeftOn()) }), comingBack(included)].filter { !$0.isEmpty }
        let allowed = FanDay.minutes(hours), shorter = counted.flatMap { look.left[$0.id]?.shorter ?? [] }.count(where: allowed.contains)
        if shorter > 0 {
            plan.say.append(shorter == 1 ? String(localized: "1 shorter trip out of the room would have turned it off too.") : String(localized: "\(shorter) shorter trips out of the room would have turned it off too."))
        }
        plan.say += bedtimeEnd(hours)
        plan.subtitle = "\(SuggestionText.list(included.map(\.name))), \(SuggestionText.hours(hours))"
        return plan
    }

    /// These hours with these times taken in. After a set bedtime nothing runs, whatever did before;
    /// without one, what ran at night already still does, and never more of the night than one of
    /// `ran` did, the hours of each automation it's about (K10, K20).
    private func widened(_ hours: SuggestionHours?, by times: Range<Int>, before end: Int, ran: [SuggestionHours?]) -> SuggestionHours? {
        if night.bedtime != nil {
            let all = FanDay.minutes(hours).filter { $0 < end }.union(times)
            return FanDay.hours((all.min() ?? 0)..<((all.max() ?? end - 1) + 1))
        }
        let old = ran.reduce(into: Set<Int>()) { $0.formUnion(FanDay.minutes($1)) }, new = joined(hours, times)
        guard FanDay.minutes(new).contains(where: { $0 >= end && !old.contains($0) }) else { return new }
        // Joined up they'd run through a night none of them did, so only by day.
        let day = old.filter { $0 < end }.union(times)
        return FanDay.hours((day.min() ?? 0)..<((day.max() ?? end - 1) + 1))
    }

    /// The hours that hold both; nil for any hour.
    private func joined(_ hours: SuggestionHours?, _ times: Range<Int>) -> SuggestionHours? {
        guard let hours else { return nil }
        let from = FanDay.since(hours.from), to = FanDay.since(hours.to) == 0 ? 1440 : FanDay.since(hours.to)
        // Hours that go on past 6 AM.
        guard from < to else { return SuggestionHours.covering(hours, FanDay.hours(times)) }
        let all = min(from, times.lowerBound)..<max(to, times.upperBound)
        return all.count == 1440 ? nil : FanDay.hours(all)
    }

    /// Why these hours can't be used: some of them are after bedtime (K20). Whoever picked them.
    func pastBedtime(_ hours: SuggestionHours?) -> String? {
        guard let bedtime = night.bedtime, hours?.isValid != false, !endsByBedtime(hours) else { return nil }
        return String(localized: "Bedtime is \(SuggestionText.time(bedtime.time)), so it can only run between \(SuggestionText.time(FanDay.time(0))) and then.")
    }

    /// Whether nothing runs from bedtime until 6 AM.
    private func endsByBedtime(_ hours: SuggestionHours?) -> Bool {
        guard let bedtime = night.bedtime else { return true }
        let end = FanDay.since(bedtime.time)
        return FanDay.minutes(hours).allSatisfy { $0 < end }
    }

    /// "Ends at 8:10 PM, the bedtime from its automation." (K20)
    private func bedtimeEnd(_ hours: SuggestionHours?) -> [String] {
        guard let bedtime = night.bedtime, hours?.to == bedtime.time else { return [] }
        return [String(localized: "Ends at \(SuggestionText.time(bedtime.time)), \(bedtime.phrase).")]
    }

    /// "The Ceiling Fan was left on 4 times in the last week, 3 h in all." (K8)
    static func leftOn(_ fans: [(name: String, left: FanLeftOn)]) -> String {
        fans.map { String(localized: "\(the([$0.name])) was left on \($0.left.text).") }.joined(separator: " ")
    }

    /// Whether anything turns them on again as someone comes in (K8).
    private func comingBack(_ fans: [SuggestionFan]) -> String {
        let sensors = Set(room.sensors.filter { $0.kind.isPresence }.map(\.id)), channels = Set(fans.flatMap(\.channelIDs))
        let back = home.automations.filter { automation in
            isUsed(automation) && !steps(automation.draft, on: true, channels).isEmpty
                && automation.allStarts.contains { if case .presence(let id, true, _) = $0 { sensors.contains(id) } else { false } }
        }
        guard back.isEmpty else { return "" }
        return fans.count == 1 ? String(localized: "Nothing turns it back on when someone returns.") : String(localized: "Nothing turns them back on when someone returns.")
    }

    // MARK: Once there is one (K14, K22)

    /// The room's Turn Off Fans, when this app may change it.
    private func openFansOff(_ items: [Item]) -> Item? {
        items.first { $0.kind == .fansOff && $0.lock == .unlocked && $0.now.isEnabled && !needsConverting($0) && isOccupied($0.draft.start) == false }
    }

    /// Whether more may go in: not while it could run after bedtime, or bedtime isn't known (K20, K21).
    func canGrow(_ item: Item) -> Bool { night.start != nil && endsByBedtime(item.hours) }

    /// The automation that turns these on in the evening within this one's hours, if there is one:
    /// going into it, they'd be turned off again (K10, K14).
    func turnsOn(_ channels: [String], within item: Item) -> HomeAutomations.Automation? {
        let runs = FanDay.minutes(item.hours)
        return eveningsOn(Set(channels)).first { runs.contains(FanDay.since($0.time)) }?.automation
    }

    /// The fans Turn Off Fans turns off.
    private func fansOff(by item: Item) -> [SuggestionFan] { fans.filter { !steps(item.draft, on: false, Set($0.channelIDs)).isEmpty } }

    /// Longer hours wait for a fan that could be added first (K14).
    private func isAdding(_ items: [Item], _ look: FanLook) -> Bool {
        fansToAdd(items, look).contains { !choices.dismissedDevices.contains(Self.key($0.id, on: false)) }
    }

    /// The fans left on that Turn Off Fans doesn't turn off.
    func fansToAdd(_ items: [Item], _ look: FanLook) -> [Newcomer] {
        guard turnsFansOff, let item = openFansOff(items), canGrow(item) else { return [] }
        return fans.filter { fan in look.isLeftOn(fan.id) && steps(item.draft, on: false, Set(fan.channelIDs)).isEmpty && turnsOn(fan.channelIDs, within: item) == nil }
            .map { Newcomer(id: $0.id, name: $0.name, channels: $0.channelIDs, target: vocabulary.target($0.id), leftOn: look.left[$0.id]) }
    }

    /// A fan the room's own Turn Off Fans row is about, shown or dismissed (K15).
    func isInFansOff(_ device: Newcomer, _ items: [Item], _ look: FanLook) -> Bool {
        guard device.light == nil, !items.contains(where: { $0.kind == .fansOff }) else { return false }
        return fans.contains { look.isLeftOn($0.id) && !Set($0.channelIDs).isDisjoint(with: device.channels) }
    }

    /// The row under Turn Off Fans for its hours: ending at bedtime first (K22), else longer while
    /// no fan is waiting to be added (K14).
    func fanHours(_ tweaks: [StandardRow: StandardTweak], _ items: [Item], _ look: FanLook, dismissed: Bool) -> [StandardPlan] {
        guard let item = openFansOff(items), let end = look.end else { return [] }
        let bedtime = night.bedtime
        if let bedtime, !endsByBedtime(item.hours) {
            let key = "bedtime/\(item.id)/\(bedtime.time.fixed)"
            guard choices.dismissedHours.contains(key) == dismissed else { return [] }
            let kept = FanDay.minutes(item.hours).filter { $0 < end }
            let new = FanDay.hours((kept.min() ?? 0)..<((kept.max() ?? end - 1) + 1))
            return [hoursRow(.fansBedtime(item.id), item, new, tweaks, key, title: String(localized: "End Turn Off Fans at Bedtime")) { hours in
                [String(localized: "It runs \(SuggestionText.hours(item.hours)), and bedtime is \(SuggestionText.time(bedtime.time))."),
                 String(localized: "It would run \(SuggestionText.hours(hours)) instead, so it can’t turn a fan off on someone asleep.")] + bedtimeEnd(hours)
            }]
        }
        let key = "longer/\(item.id)"
        guard canGrow(item), choices.dismissedHours.contains(key) == dismissed, let now = item.hours, !isAdding(items, look) else { return [] }
        let missed = fansOff(by: item).filter { look.isLeftOn($0.id) }, starts = missed.flatMap { look.left[$0.id]?.starts ?? [] }
        let times = missed.compactMap { look.left[$0.id]?.hours }
        guard let first = times.map(\.lowerBound).min(), let last = times.map(\.upperBound).max(),
              var new = widened(now, by: first..<min(last, end), before: end, ran: [now]) else { return [] }
        // As for a new one, they end when any of its fans is turned on, left on or not.
        if let evening = eveningOn(Set(fansOff(by: item).flatMap(\.channelIDs)), within: new, before: end) { new.to = evening.time }
        // Longer only counts when it takes in a time that was missed.
        let ran = FanDay.minutes(now), runs = FanDay.minutes(new)
        guard starts.contains(where: { runs.contains($0) && !ran.contains($0) }) else { return [] }
        return [hoursRow(.fansLonger(item.id), item, new, tweaks, key, title: String(localized: "Longer Hours for Turn Off Fans")) { hours in
            [Self.leftOn(missed.map { ($0.name, look.left[$0.id] ?? FanLeftOn()) }),
             String(localized: "Turn Off Fans runs \(SuggestionText.hours(now)). It would run \(SuggestionText.hours(hours)) instead.")] + bedtimeEnd(hours)
        }]
    }

    private func hoursRow(_ row: StandardRow, _ item: Item, _ new: SuggestionHours, _ tweaks: [StandardRow: StandardTweak], _ key: String, title: String,
                          say: (SuggestionHours) -> [String]) -> StandardPlan {
        let tweak = tweaks[row] ?? StandardTweak(), hours = tweak.hours ?? new
        var plan = StandardPlan(row: row, group: .empty, under: item.id, roomID: room.id, roomName: room.name, tweak: tweak)
        plan.title = title
        plan.say = say(hours)
        plan.hours = hours
        plan.problem = pastBedtime(hours)
        plan.hoursKey = key
        plan.isFound = true
        plan.subtitle = SuggestionText.hours(hours)
        if hours != item.hours {
            var draft = item.draft
            draft.conditions = [.between(hours.from, hours.to)] + draft.conditions.filter { if case .between = $0 { false } else { true } }
            plan.changes = [.init(id: item.id, name: item.name, kind: .hours, draft: draft)]
        }
        plan.basis = basis([item])
        return plan
    }

    // MARK: What a run says about each fan (K6, K17, K21)

    struct FanFinding: Identifiable, Equatable, Sendable {
        var id: String
        var name: String
        /// "Left on 4 times in the last week, 3 h in all."
        var found: String
        /// Why it has no row; nil when it has one.
        var why: String?
        /// It only wasn't left on enough, so the page has it in one line with the others.
        var isQuiet = false
    }

    /// `missing`: why some have no usage to go by.
    func fanFindings(missing: [String: String] = [:]) -> [FanFinding] {
        let items = items, look = fanLook(items), rows = rows().filter(\.isFound), fansOff = items.first { $0.kind == .fansOff }
        return fans.map { fan in
            var finding = FanFinding(id: fan.id, name: fan.name, found: "")
            guard let use = choices.fans[fan.id], missing[fan.id] == nil else {
                finding.why = missing[fan.id] ?? String(localized: "It hasn’t been checked.")
                return finding
            }
            guard use.isLongEnough else {
                finding.why = String(localized: "Less than a day of it is recorded, too little to go by.")
                return finding
            }
            let left = look.left[fan.id]
            if let left {
                finding.found = left.starts.isEmpty ? String(localized: "Not left on by day for 10 minutes or more in the last week.") : String(localized: "Left on \(left.text).")
            }
            let isInRow = rows.contains { row in
                switch row.row {
                case .fansOff, .add: row.lights.contains { $0.id == fan.id && $0.isLeftOn }
                case .fansLonger, .fansBedtime: fansOff.map { !steps($0.draft, on: false, Set(fan.channelIDs)).isEmpty } ?? false
                case .convert, .lightsOff, .lightsOn, .goodMorning, .darkLights, .quietPurifier, .oneVacant, .startDay, .matchHours, .dusk, .closeShade, .lightsLeftOn, .vacantAtStart, .splitLights, .moveLights, .purifierAuto, .nightHumidifier, .doorShut, .vacantDoor, .lightLevel, .nightLights, .moveAccents, .goByTV, .oneScene, .matchTemplate, .sceneTime, .lockUp, .lockTime, .dayBreak, .types: false
                }
            }
            finding.why = isInRow ? nil : whyNoRow(fan, left, look, items, fansOff)
            finding.isQuiet = !isInRow && left?.isEnough == false
            return finding
        }
    }

    private func whyNoRow(_ fan: SuggestionFan, _ left: FanLeftOn?, _ look: FanLook, _ items: [Item], _ fansOff: Item?) -> String {
        switch night {
        case .unknown: return String(localized: "The room’s bedtime hasn’t been read yet.")
        case .unset(let scene): return Self.setBedtime(scene)
        case .usual, .bedtime: break
        }
        if let why = look.unclear[fan.id] { return why }
        guard left?.isEnough == true else { return String(localized: "Not left on often or long enough to suggest anything.") }
        // A bedroom has one automation for everything as it empties (F3a, T10).
        if hasDay {
            return items.first { $0.isInUse && isOccupied($0.draft.start) == false && !steps($0.draft, on: false, Set(fan.channelIDs)).isEmpty }
                .map { String(localized: "\($0.name) turns it off, at the hours it runs.") } ?? String(localized: "Add it to the automation that runs when the room is empty.")
        }
        guard let fansOff else {
            // Its row waits, or was dismissed.
            if choices.dismissed.contains(.fansOff) { return String(localized: "Turn Off Fans When Empty was dismissed.") }
            let convert = Self.groups(room.automations).first { Self.isOccupied($0.group) == false }?.automations.compactMap { listed in items.first { $0.id == listed.id } }
                .first { $0.lock == .unlocked && canConvert($0) }
            return convert.map { String(localized: "\($0.name) has to be converted to a scene first.") } ?? String(localized: "There’s nothing this app can change for it.")
        }
        if !fansOff.now.isEnabled { return String(localized: "Turn Off Fans is off or paused.") }
        if fansOff.lock.isLocked { return String(localized: "Turn Off Fans is locked.") }
        if needsConverting(fansOff) { return String(localized: "\(fansOff.name) has to be converted to a scene first.") }
        if !canGrow(fansOff) { return String(localized: "Turn Off Fans has to end at bedtime first.") }
        let isIn = !steps(fansOff.draft, on: false, Set(fan.channelIDs)).isEmpty, runs = FanDay.minutes(fansOff.hours)
        if !isIn, let on = turnsOn(fan.channelIDs, within: fansOff) {
            return String(localized: "\(on.name) turns it on in the evening while Turn Off Fans runs, so it isn’t added.")
        }
        // Nothing else can keep it on within its hours.
        if isIn, left?.starts.allSatisfy(runs.contains) == true { return String(localized: "It was left on only on days Turn Off Fans doesn’t run.") }
        if isIn, let end = look.end, !isAdding(items, look), fanHours([:], items, look, dismissed: true).isEmpty,
           let evening = eveningOn(Set(self.fansOff(by: fansOff).flatMap(\.channelIDs)), before: end) {
            return String(localized: "\(evening.automation.name) turns a fan on at \(SuggestionText.time(evening.time)), so Turn Off Fans can’t run longer.")
        }
        return String(localized: "Its suggestion was dismissed, or another one comes first.")
    }

    /// Why a room with a tagged scene has no fan rows (K21).
    static func setBedtime(_ scene: String?) -> String {
        scene.map { String(localized: "\($0) has no bedtime yet. Set one on its page, beside Bedtime Scene.") }
            ?? String(localized: "The room’s bedtime scene isn’t there any more. Choose it again on a scene’s page.")
    }
}
