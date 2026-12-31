import Foundation

// F3f - Breaks and Doors in the Timeline: a labeled break in a bedroom's day, such as a nap, when some
// of its automations don't run (X7 to X12), and lights that come on only while the door is open (X5,
// X6). Pure: the plans are written by `StandardSetMaker`, like the other rows'.

/// A break in a bedroom's day. Whether it's on is what HomeKit has: an automation with these hours
/// left out, which is two there (F3i). What it's called, and one that's stopped, are kept on this device (X11).
nonisolated struct StandardBreak: Codable, Hashable, Sendable, Identifiable {
    var label: String
    var from: TimeOfDay
    var to: TimeOfDay
    /// The automations it stops, by ID.
    var stops: Set<String>

    /// Two breaks never overlap, so the hours tell them apart.
    var id: String { "\(from.minutes)-\(to.minutes)" }
    var condition: AutomationDraft.Condition { .outside(from, to) }
    var hours: SuggestionHours { SuggestionHours(from: from, to: to) }

    static var usualLabel: String { String(localized: "Break") }
    /// How long a new one is, in minutes, and what its times are rounded to.
    static let usualLength = 150, step = 15

    /// A new one from about this minute of the day: rounded, and kept inside `day` and clear of `others`
    /// as far as that goes. What still doesn't fit is said in the popover (X8).
    static func new(at minute: Int, day: SuggestionHours, besides others: [StandardBreak]) -> (from: TimeOfDay, to: TimeOfDay) {
        // A bedtime past midnight leaves the rest of the day until then.
        let end = day.to.minutes > day.from.minutes ? day.to.minutes : 1440 - step
        let rounded = Int((Double(minute) / Double(step)).rounded()) * step
        let first = max(min(rounded, end - step), day.from.minutes)
        let next = others.map(\.from.minutes).filter { $0 > first }.min() ?? end
        let last = max(min(first + usualLength, next, end), first + 1)
        return (time(first), time(last))
    }

    static func time(_ minute: Int) -> TimeOfDay { TimeOfDay(hour: minute / 60, minute: minute % 60) }
}

/// What a tap does to a break: `old` as it shows now, nil for a new one, and `new` as it will be, nil
/// for one that's deleted (X10).
nonisolated struct BreakEdit: Hashable, Sendable {
    var old: StandardBreak?
    var new: StandardBreak?
    /// Whether it's on after.
    var isOn = true
    /// Use Two Automations: nothing about it changes but how HomeKit has it (F3i, Z10).
    var usesTwo = false
}

nonisolated extension StandardRoom {
    /// A break as the timeline shows it.
    struct DayBreak: Equatable, Sendable, Identifiable {
        var value: StandardBreak
        var isOn: Bool
        /// "Lights don’t come on".
        var text: String
        var id: String { value.id }
    }

    /// An automation a break can stop, as its popover lists it (X7).
    struct BreakChoice: Equatable, Sendable, Identifiable {
        var id: String
        var name: String
        /// "When occupied".
        var when: String
        /// It turns lights on, so a new break stops it unless someone says otherwise.
        var turnsLightsOn: Bool
        /// Why this app can't put a break in it (X12).
        var why: String?
    }

    /// The ones whose hours can have a break: those that start as someone comes in or leaves, the one at dusk (F3m), and any
    /// that has one already.
    private func breakItems(_ items: [Item]) -> [Item] {
        items.filter { item in item.draft.conditions.contains(where: \.isBreak) || (item.isInUse && (item.kind == .dusk || item.now.allStarts.contains { isOccupied($0) != nil })) }
    }

    /// Every break of the day, the first first: those HomeKit has, by whoever set them, and those kept
    /// here that were stopped here.
    func breaks() -> [DayBreak] {
        guard isBedroom else { return [] }
        var on: [StandardBreak] = []
        for item in items {
            for case .outside(let from, let to) in item.draft.conditions {
                let new = StandardBreak(label: "", from: from, to: to, stops: [item.id])
                if let index = on.firstIndex(where: { $0.id == new.id }) { on[index].stops.insert(item.id) } else { on.append(new) }
            }
        }
        for index in on.indices { on[index].label = label(on[index].id, items) }
        let stopped = choices.breaks.filter { kept in choices.stoppedBreaks.contains(kept.id) && !on.contains { $0.id == kept.id } }
        return (on.map { DayBreak(value: $0, isOn: true, text: text($0)) } + stopped.map { DayBreak(value: $0, isOn: false, text: String(localized: "Stopped")) })
            .sorted { ($0.value.from.minutes, $0.value.to.minutes) < ($1.value.from.minutes, $1.value.to.minutes) }
    }

    /// What a break is called: as it was chosen here while its hours are the same, else as the automation
    /// after it is named (F3i, Z6).
    func label(_ id: String, _ items: [Item]) -> String {
        choices.breaks.first { $0.id == id }?.label ?? items.lazy.compactMap { $0.now.form.labels[id] }.first ?? StandardBreak.usualLabel
    }

    /// How an automation's breaks are kept once `draft` is saved over it, as `BreakForm.saving` has it.
    /// `item`: nil for a new one.
    func form(saving draft: AutomationDraft, over item: Item?, asked: BreakForm? = nil) -> BreakForm {
        let items = items
        return .saving(draft, over: item?.draft, now: item?.now.form ?? .one, asked: asked,
                       canPair: item.map { $0.now.canPair && !$0.now.hasHomeActions } ?? true, divides: isBedroom) { label($0, items) }
    }

    /// What stops during it.
    private func text(_ value: StandardBreak) -> String {
        let stopped = items.filter { value.stops.contains($0.id) }
        if !stopped.isEmpty, stopped.allSatisfy({ onlyTurnsLightsOn($0) }) { return String(localized: "Lights don’t come on") }
        return String(localized: "Stops \(SuggestionText.list(stopped.map { timelineName($0) }))")
    }

    /// `old`: the break they're about; nil for a new one.
    func breakChoices(for old: StandardBreak? = nil) -> [BreakChoice] {
        breakItems(items).map { item in
            let isOccupied = item.now.allStarts.compactMap { self.isOccupied($0) }
            let when = isOccupied.contains(true) ? String(localized: "When occupied") : isOccupied.contains(false) ? String(localized: "When vacant") : item.kind == .dusk ? String(localized: "At dusk") : String(localized: "Other")
            return BreakChoice(id: item.id, name: timelineName(item),
                               when: when, turnsLightsOn: (isOccupied.contains(true) || item.kind == .dusk) && !lit(item).isEmpty, why: whyNoBreak(item, has: old.map { item.draft.conditions.contains($0.condition) } ?? false))
        }
        .sorted { ($0.when == String(localized: "When occupied") ? 0 : 1, $0.name, $0.id) < ($1.when == String(localized: "When occupied") ? 0 : 1, $1.name, $1.id) }
    }

    /// Why a break can't go into one, or out of it. `has`: it's there already.
    private func whyNoBreak(_ item: Item, has: Bool) -> String? {
        switch item.hoursLock {
        case .fixed(let why): return why
        case .locked: return String(localized: "It’s locked.")
        case .unlocked: break
        }
        if alwaysMoves.contains(item.id) { return String(localized: "It was made in the Home app, and changing it here would move its actions into a scene.") }
        // Two automations can't run them, and nothing here says that they'd move (F3i, Z4).
        if !has, item.now.hasHomeActions { return String(localized: "It was made in the Home app, and a break needs its actions in a scene.") }
        if item.draft.conditions.count(where: \.isHours) > 1 { return String(localized: "It has more than one set of hours.") }
        return nil
    }

    /// Why a break can't be at these hours (X8). `old`: the one it takes the place of.
    func whyNotBreak(from: TimeOfDay, to: TimeOfDay, besides old: StandardBreak?) -> String? {
        guard from.isValid, to.isValid, from < to else { return String(localized: "It has to end after it starts, on the same day.") }
        if let day = wakingHours, !SuggestionHours(from: from, to: to).minutes.isSubset(of: day.minutes) {
            return String(localized: "It has to be within the room’s day, \(SuggestionText.hours(day)).")
        }
        if let other = breaks().first(where: { $0.id != old?.id && $0.value.from < to && from < $0.value.to }) {
            return String(localized: "It overlaps \(other.value.label), \(SuggestionText.hours(other.value.hours)).")
        }
        return nil
    }

    /// Everything a tap on a break changes. Its problem says why it can't be done.
    func breakPlan(_ edit: BreakEdit) -> StandardPlan? {
        guard isBedroom, edit.old != nil || edit.new != nil else { return nil }
        // It's gone, or was changed meanwhile.
        let shown = breaks().first { $0.value == edit.old }
        if edit.old != nil, shown == nil { return nil }
        var plan = StandardPlan(row: .dayBreak(edit), group: .someoneHere, roomID: room.id, roomName: room.name)
        plan.isBedrooms = true
        let items = items, old = edit.old?.condition, new = edit.new?.condition
        let stops = edit.isOn ? edit.new?.stops ?? [] : []
        // Its label and what it stops can change though the day's hours moved since.
        if let value = edit.new, value.id != edit.old?.id || (edit.isOn && shown?.isOn != true) { plan.problem = whyNotBreak(from: value.from, to: value.to, besides: edit.old) }
        var stopped = 0
        for item in items {
            let has = old.map(item.draft.conditions.contains) ?? false, wants = stops.contains(item.id)
            guard has || wants else { continue }
            if has, wants, old == new {
                stopped += 1
                // Only how HomeKit has it can still change, and only where it can.
                if let form = newForm(edit, of: item), whyNoBreak(item, has: false) == nil {
                    plan.changes.append(.init(id: item.id, name: item.name, kind: .edit, draft: item.draft, isOn: item.now.isEnabled, form: form))
                }
                continue
            }
            let name = timelineName(item)
            if let why = whyNoBreak(item, has: has) {
                // Nothing is changed by halves: one that has it and can't be changed holds up all of them.
                if has { plan.problem = plan.problem ?? String(localized: "\(name) has this break and can’t be changed here. \(why)") } else { plan.kept.append(.init(id: item.id, name: item.name, why: why)) }
                continue
            }
            var draft = item.draft
            if has { draft.conditions.removeAll { $0 == old } }
            if wants, let new {
                if !draft.conditions.contains(new) { draft.conditions.append(new) }
                stopped += 1
            }
            // One that's paused stays off until it plays again.
            var form = form(saving: draft, over: item)
            if let new = edit.new, form.labels[new.id] != nil { form.labels[new.id] = new.label }
            plan.changes.append(.init(id: item.id, name: item.name, kind: .edit, draft: draft, isOn: item.now.isEnabled, form: form))
        }
        // Refused by the save too; said before it here.
        if let name = plan.changes.lazy.filter({ $0.form?.ids.isEmpty == false }).compactMap({ change in items.first { $0.id == change.id }?.now.inTheWay }).first {
            plan.problem = plan.problem ?? BreakNames.InTheWay(name: name).errorDescription
        }
        if edit.usesTwo, plan.changes.isEmpty { plan.problem = String(localized: "None of its automations can be two.") }
        if edit.new?.stops.isEmpty == true || (edit.isOn && edit.new != nil && stopped == 0) { plan.problem = plan.problem ?? String(localized: "Choose at least one automation that stops.") }
        plan.basis = basis(items.filter { item in plan.changes.contains { $0.id == item.id } })
        plan.title = edit.new?.label ?? edit.old?.label ?? ""
        return plan.withShownNames
    }

    /// How an automation's breaks are kept when an edit leaves its hours alone: with the break's new label, or
    /// as two (F3i, Z10, Z11). Nil when that's how they are.
    private func newForm(_ edit: BreakEdit, of item: Item) -> BreakForm? {
        guard let old = edit.old, let new = edit.new else { return nil }
        var form = item.now.form
        if form.labels[new.id] == nil {
            guard edit.usesTwo else { return nil }
        } else {
            // A name says a label its own way, which is no reason to write it again.
            guard new.label != old.label, form.labels[new.id] != BreakNames.label(new.label) else { return nil }
        }
        form.labels[new.id] = new.label
        form = self.form(saving: item.draft, over: item, asked: form)
        return form.labels[new.id] == nil ? nil : form
    }

    /// Use Two Automations, for a break that's in one's conditions as it was before F3i; nil where nothing can
    /// be (Z10).
    func useTwo(_ value: DayBreak) -> BreakEdit? {
        let edit = BreakEdit(old: value.value, new: value.value, usesTwo: true)
        guard value.isOn, let plan = breakPlan(edit), plan.problem == nil, !plan.changes.isEmpty else { return nil }
        return edit
    }

    /// What's kept about it once HomeKit has it.
    static func keep(_ edit: BreakEdit, _ plan: StandardPlan, in choices: inout StandardRoomChoices) {
        choices.breaks.removeAll { $0.id == edit.old?.id || $0.id == edit.new?.id }
        for id in [edit.old?.id, edit.new?.id].compactMap(\.self) { choices.stoppedBreaks.remove(id) }
        guard var new = edit.new else { return }
        // Without those this app couldn't put it in.
        new.stops.subtract(plan.kept.map(\.id))
        choices.breaks.append(new)
        if !edit.isOn { choices.stoppedBreaks.insert(new.id) }
    }

    /// Lights that moved into an automation of their own: a stopped break that stops the one they were in
    /// stops theirs too when it plays again.
    static func follow(_ new: String, from old: Set<String>, in choices: inout StandardRoomChoices) {
        for index in choices.breaks.indices where !choices.breaks[index].stops.isDisjoint(with: old) { choices.breaks[index].stops.insert(new) }
    }

    // MARK: Keep Lights Off When the Door Is Shut (X5, X6)

    /// The steps that turn a light on, one that belongs to another device included.
    func lit(_ item: Item) -> [AutomationDraft.Step] { item.draft.steps.filter { $0.turnsOn == true && isLight($0) } }

    func isLight(_ step: AutomationDraft.Step) -> Bool {
        lights.contains { $0.channelIDs.contains(step.channelID) } || vocabulary.target(step.channelID).map { ($0.shownAs ?? $0.kind) == .light } == true
    }

    /// Whether lights are all it's about, and it turns some on.
    func onlyTurnsLightsOn(_ item: Item) -> Bool {
        !lit(item).isEmpty && item.draft.steps.allSatisfy(isLight) && item.now.alsoSets.isEmpty && item.now.securing.isEmpty && !item.now.hasUnread
    }

    /// Why a row that changes only when it runs leaves one as it is. Whoever made its scene (F3.14, A1).
    func whyStays(_ item: Item) -> String? {
        switch item.hoursLock {
        case .fixed(let why): String(localized: "Left as it is. \(why)")
        case .locked: String(localized: "Locked, so it’s left as it is.")
        case .unlocked: item.now.isEnabled ? nil : paused(item)
        }
    }

    func doorShut(_ tweak: StandardTweak, _ items: [Item], dismissed: Bool) -> StandardPlan? {
        // With two, nothing says which one is the way in.
        guard !lacks(.door), doors.count == 1, let door = doors.first else { return nil }
        let open = AutomationDraft.Condition.contact(sensorID: door.id, open: true)
        let all = items.filter { item in
            item.isInUse && (item.kind == .dusk || item.now.allStarts.contains { isOccupied($0) == true }) && !lit(item).isEmpty
                && !item.draft.conditions.contains { if case .contact(door.id, _) = $0 { true } else { false } }
                && choices.leftAlone.contains(StandardAsk.door.key(item.id)) == dismissed
        }
        var plan = StandardPlan(row: .doorShut, group: .someoneHere, roomID: room.id, roomName: room.name, tweak: tweak)
        plan.isBedrooms = true
        func name(_ item: Item) -> String { timelineName(item) }
        var waiting: [Item] = []
        for item in all {
            if let why = whyStays(item) {
                plan.kept.append(.init(id: item.id, name: item.name, why: why))
            } else if !onlyTurnsLightsOn(item) {
                // The air never stops because a door is shut.
                waiting.append(item)
                plan.waits.insert(item.id)
                plan.kept.append(.init(id: item.id, name: item.name, why: String(localized: "It waits until its lights have an automation of their own, with Turn On Lights When Dark. Until then the rest of what it does would stop too.")))
            } else {
                let isIncluded = tweak.lights[item.id] ?? true
                plan.lights.append(.init(id: item.id, name: item.name, isIncluded: isIncluded, text: name(item)))
                guard isIncluded else { continue }
                var draft = item.draft
                draft.conditions.append(open)
                plan.changes.append(.init(id: item.id, name: item.name, kind: .edit, draft: draft))
                plan.lines.append(.init(mark: .changes, text: String(localized: "\(item.name) runs only if \(door.name) is open")))
            }
        }
        guard !plan.lights.isEmpty || !waiting.isEmpty else { return nil }
        plan.basis = basis(all)
        plan.title = String(localized: "Keep Lights Off When the Door Is Shut")
        if plan.lights.isEmpty {
            plan.problem = String(localized: "Move its lights into an automation of their own first.")
            plan.closed = String(localized: "Waits until the lights have their own automation")
            plan.say = [String(localized: "The lights can come on only while \(door.name) is open.")]
        } else {
            let names = SuggestionText.list(plan.changes.compactMap { change in items.first { $0.id == change.id }.map(name) })
            plan.closed = names.isEmpty ? nil : String(localized: "Only if \(door.name) is open, in \(names)")
            let hasDusk = plan.changes.contains { change in items.contains { $0.id == change.id && $0.kind == .dusk } }
            plan.say = [hasDusk ? String(localized: "When someone comes in, and at dusk, the lights come on only while \(door.name) is open. While it’s shut they stay as they are.")
                : String(localized: "When someone comes in, the lights come on only while \(door.name) is open. While it’s shut they stay as they are.")]
        }
        return plan
    }

    /// A break or a door, after "only if".
    func keptText(_ condition: AutomationDraft.Condition) -> String {
        if case .outside(let from, let to) = condition { return String(localized: "it isn’t \(SuggestionText.hours(SuggestionHours(from: from, to: to)))") }
        return AutomationText.condition(condition, vocabulary)
    }
}
