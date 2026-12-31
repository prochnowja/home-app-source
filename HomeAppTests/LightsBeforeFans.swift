import Foundation
@testable import HomeApp

// Turn Off Lights and Turn On Lights as the app worked them out before its fans (W3), word for word
// from ae3772c, so a test can hold today's plans up against them. Don't bring it up to date with the
// app: when the lights' rules change on purpose, this and its test go.

nonisolated extension StandardRoom {
    private static func isLightBefore(_ condition: AutomationDraft.Condition) -> Bool {
        switch condition {
        case .dark, .reading: true
        case .between, .anyoneHome, .days, .outside, .contact, .someoneHere, .vacant, .noMotion, .television, .setInHome: false
        }
    }

    private struct SourceBefore {
        /// Those it takes lights from, the longest hours first.
        var items: [Item] = []
        var kept: [StandardPlan.Kept] = []
        /// Everything read to decide.
        var read: [Item] = []
        var hours: SuggestionHours?
        var light: [AutomationDraft.Condition] = []
    }

    /// Why one that turns lights on or off with the same sensor is left as it is; nil when they
    /// can be taken out of it (G15, G21, G27).
    private func whyKeptBefore(_ item: Item, on: Bool, _ channels: Set<String>) -> String? {
        if case .fixed(let why) = item.lock { return String(localized: "Left as it is, so it also changes these lights. \(why)") }
        if item.lock.isLocked { return String(localized: "Locked, so it also changes these lights.") }
        if !item.now.isEnabled { return paused(item) }
        let conditions = item.draft.conditions
        let isPlain = conditions.allSatisfy { condition in
            switch condition {
            case .between: true
            case .dark(let dark): on && dark
            case .reading(let id, let above, _, _): on && !above && vocabulary.sensor(id)?.kind == .lightLevel
            case .anyoneHome, .days, .outside, .contact, .someoneHere, .vacant, .noMotion, .television, .setInHome: false
            }
        }
        guard isPlain, conditions.count(where: { !Self.isLightBefore($0) }) <= 1, item.now.limits.isEmpty else {
            return String(localized: "Left as it is, because it has other conditions.")
        }
        if item.draft.turnOffAfterMinutes != nil { return String(localized: "Left as it is, because it has a Turn Off After.") }
        if steps(item.draft, on: on, channels).contains(where: { $0.other != nil }) {
            return String(localized: "Left as it is, because it sets something on a light that this app can’t move.")
        }
        return nil
    }

    private func sourceBefore(on: Bool, sensor: String, _ channels: Set<String>, _ items: [Item]) -> SourceBefore {
        var source = SourceBefore()
        source.read = items.filter { item in
            guard item.kind != (on ? .lightsOn : .lightsOff), item.isInUse, case .presence(sensor, on, _) = item.draft.start else { return false }
            return !steps(item.draft, on: on, channels).isEmpty
        }
        var rest: [Item] = []
        for item in source.read {
            if let why = whyKeptBefore(item, on: on, channels) { source.kept.append(.init(id: item.id, name: item.name, why: why)) } else { rest.append(item) }
        }
        func length(_ item: Item) -> Int { item.hours?.minutes.count ?? SuggestionHours.allDay.count }
        rest.sort { (-length($0), $0.name, $0.id) < (-length($1), $1.name, $1.id) }
        guard let longest = rest.first else { return source }
        rest.removeFirst()
        source.items = [longest]
        source.hours = longest.hours
        source.light = longest.draft.conditions.filter(Self.isLightBefore)
        /// Why it can't join the ones there are, its hours apart.
        func differs(_ item: Item) -> String? {
            let light = item.draft.conditions.filter(Self.isLightBefore)
            if !light.isEmpty, !source.light.isEmpty, !(light.allSatisfy(source.light.contains) && source.light.allSatisfy(light.contains)) {
                return String(localized: "Left as it is, because it goes by a different light level.")
            }
            let mine = steps(item.draft, on: on, channels).map { Self.plain($0, on: on) }
            let theirs = source.items.flatMap { steps($0.draft, on: on, channels) }.map { Self.plain($0, on: on) }
            return mine.contains { step in theirs.contains { $0.channelID == step.channelID && $0 != step } }
                ? String(localized: "Left as it is, because it turns these lights on differently.") : nil
        }
        while let index = rest.firstIndex(where: { Self.meet($0.hours, source.hours) && differs($0) == nil }) {
            let item = rest.remove(at: index)
            source.hours = SuggestionHours.covering(source.hours, item.hours)
            if source.light.isEmpty { source.light = item.draft.conditions.filter(Self.isLightBefore) }
            source.items.append(item)
        }
        source.kept += rest.map { .init(id: $0.id, name: $0.name, why: differs($0) ?? String(localized: "Left as it is, because it runs at other hours.")) }
        return source
    }

    func lightsBefore(on: Bool, _ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        let kind = StandardKind.lights(on: on)
        guard !lights.isEmpty, let sensor = sensorID, !items.contains(where: { $0.kind == kind }) else { return nil }
        let source = sourceBefore(on: on, sensor: sensor, Set(lights.flatMap(\.channelIDs)), items)
        var plan = StandardPlan(row: on ? .lightsOn : .lightsOff, group: on ? .someoneHere : .empty, roomID: room.id, roomName: room.name, tweak: tweak)

        // The lights (G17, G19): as those it takes from set them, else off, or on as a new step is.
        var taken: [String: AutomationDraft.Step] = [:]
        for item in source.items {
            for step in steps(item.draft, on: on, Set(lights.flatMap(\.channelIDs))) where taken[step.channelID] == nil { taken[step.channelID] = Self.plain(step, on: on) }
        }
        var added: [AutomationDraft.Step] = []
        for light in lights {
            var own = light.channelIDs.compactMap { taken[$0] }
            let isTaken = !own.isEmpty, isIncluded = tweak.lights[light.id] ?? isTaken
            if !isTaken {
                own = [usual(light, on: on, tweak)]
                plan.defaults.formUnion([light.id])
            }
            if isIncluded { added += own }
            let level = own.compactMap(\.level).first
            plan.lights.append(.init(id: light.id, name: light.name, isIncluded: isIncluded,
                                     text: !on ? String(localized: "\(light.name) off") : level.map { String(localized: "\(light.name) at \($0)%") } ?? String(localized: "\(light.name) on"),
                                     level: isTaken ? nil : level))
        }
        let included = lights.filter { light in plan.lights.contains { $0.id == light.id && $0.isIncluded } }

        // Its hours (G16).
        let names = source.items.map(\.name)
        var hours = source.items.isEmpty ? Self.usualHours : source.hours, cut: Item?
        if source.items.isEmpty {
            plan.notes.append(String(localized: "Nothing does this now, so these hours are only a start."))
        } else if hours == nil {
            plan.notes.append(String(localized: "It runs at any hour, as \(SuggestionText.list(source.items.filter { $0.hours == nil }.map(\.name).isEmpty ? names : source.items.filter { $0.hours == nil }.map(\.name))) does now."))
        } else {
            plan.notes.append(names.count == 1 ? String(localized: "The hours are the ones \(names[0]) has now.")
                : String(localized: "The hours go from the earliest start to the latest end of \(SuggestionText.list(names))."))
        }
        if !on, let now = hours {
            let theirs = Set(included.flatMap(\.channelIDs))
            func time(_ item: Item) -> TimeOfDay? { if case .time(let time) = item.draft.start { time } else { nil } }
            cut = items.filter { item in
                guard item.isInUse, let time = time(item), time.minutes >= Self.evening, time != now.from, now.minutes.contains(time.minutes) else { return false }
                return !steps(item.draft, on: true, theirs).isEmpty
            }.min { a, b in
                func after(_ item: Item) -> Int { ((time(item)?.minutes ?? 0) - now.from.minutes + 1440) % 1440 }
                return after(a) < after(b)
            }
            if let cut, let time = time(cut) {
                hours = SuggestionHours(from: now.from, to: time)
                plan.notes.append(String(localized: "They end at \(SuggestionText.time(time)), when \(cut.name) turns lights on."))
            }
        }
        if let own = tweak.hours {
            hours = own
            plan.notes = []
        }
        plan.hours = hours

        // The new automation, on after dark for lights coming on (G20).
        let light: [AutomationDraft.Condition] = !on ? [] : source.light.isEmpty ? [.dark(true)] : source.light
        if on, source.items.contains(where: { $0.draft.conditions.allSatisfy { !Self.isLightBefore($0) } }) {
            plan.notes.append(String(localized: "The lights no longer come on in daylight."))
        }
        plan.new = AutomationDraft(name: kind.name(in: room.name), start: .presence(sensorID: sensor, detected: on),
                                   conditions: (hours.map { [.between($0.from, $0.to)] } ?? []) + light, steps: added)

        // What it takes them out of (G15, G18).
        let channels = Set(included.flatMap(\.channelIDs))
        var emptied: [StandardPlan.Change] = []
        for item in source.items {
            let out = steps(item.draft, on: on, channels)
            guard !out.isEmpty else { continue }
            var draft = item.draft
            draft.steps.removeAll { out.contains($0) }
            guard !draft.steps.isEmpty else {
                emptied.append(.init(id: item.id, name: item.name, kind: .turnOff, draft: item.draft, isOn: false))
                continue
            }
            let count = included.count { light in out.contains { light.channelIDs.contains($0.channelID) } }
            plan.changes.append(.init(id: item.id, name: item.name, kind: .takeOut(count: count), draft: draft))
        }
        plan.changes += emptied
        plan.kept = source.kept
        plan.basis = basis(source.read + [cut].compactMap(\.self))
        (plan.title, plan.say) = wordsBefore(on: on, plan, source.items, light)
        return plan
    }

    private func wordsBefore(on: Bool, _ plan: StandardPlan, _ from: [Item], _ light: [AutomationDraft.Condition]) -> (String, [String]) {
        let names = plan.lights.filter(\.isIncluded).map(\.name), who = Self.the(names), isOne = names.count == 1
        guard on else {
            let title = from.count > 1 ? String(localized: "Turn Off Lights in One Automation") : String(localized: "Turn Off Lights When Empty")
            let hours = plan.hours.map { SuggestionText.hours($0) } ?? String(localized: "at any hour")
            if names.isEmpty { return (title, [String(localized: "This gives the room one automation that turns its lights off when it’s empty. Choose the lights under What Changes.")]) }
            return (title, [isOne ? String(localized: "\(who) turns off when it’s empty, \(hours).") : String(localized: "\(who) turn off when it’s empty, \(hours).")])
        }
        let isSunset = light.contains(.dark(true))
        let title = isSunset ? String(localized: "Turn On Lights After Sunset") : String(localized: "Turn On Lights When Dark")
        let dark = isSunset ? String(localized: "after sunset") : String(localized: "when it’s dark")
        let when = plan.hours.map { "\(dark), \(SuggestionText.hours($0))" } ?? dark
        if names.isEmpty { return (title, [String(localized: "This gives the room one automation that turns its lights on when someone comes in \(when). Choose the lights under What Changes.")]) }
        let bright = from.count { $0.draft.conditions.allSatisfy { !Self.isLightBefore($0) } }
        guard bright > 0 else {
            return (title, [isOne ? String(localized: "\(who) comes on \(when), in an automation of its own.") : String(localized: "\(who) come on \(when), in an automation of their own.")])
        }
        let now = isOne ? String(localized: "Now it comes on in daylight too.")
            : bright == from.count ? String(localized: "Now they come on in daylight too.") : String(localized: "Now some come on in daylight too.")
        return (title, [isOne ? String(localized: "\(who) comes on only \(when).") : String(localized: "\(who) come on only \(when)."), now])
    }
}
