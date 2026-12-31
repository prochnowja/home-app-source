import Foundation

// P4 - Suggest Changes, round 2: what code drops from the answer because it would work against
// the goal (R6 to R9), and what it makes of the rest (R10, R11). It goes by the facts and the
// home as it would be, never by the prompt or the model's reason.

nonisolated enum SuggestionShaping {
    /// All about one automation, one scene or a new automation, "add the light" and "turn it on"
    /// together: one card (T0a).
    struct Part {
        var changes: [SuggestionChange]
        var note: String?
        /// The automation whose missed hours a new one is for (R11).
        var fills: String?
    }

    /// One suggestion of the model's, in the parts that each stand on their own.
    struct Item {
        var parts: [Part]

        init(changes: [SuggestionChange], _ facts: SuggestionFacts) {
            var parts = changes.filter { !$0.settings.isEmpty }.map { [$0] }
            for change in changes where change.settings.isEmpty {
                guard let id = change.automationID else { continue }
                if let index = parts.firstIndex(where: { part in
                    part.contains { $0.automationID == id || SuggestionReader.places($0, facts).contains(id) }
                }) { parts[index].append(change) } else { parts.append([change]) }
            }
            self.parts = parts.map { Part(changes: $0) }
        }
    }

    static func shape(_ items: [Item], _ facts: SuggestionFacts, _ result: inout SuggestionReader.Result) -> [[SuggestionProposal]] {
        var items = items
        for index in items.indices {
            var parts: [Part] = []
            for part in items[index].parts {
                if let why = Effect(part.changes, facts).drop {
                    result.dropped.append(why)
                } else if let split = split(part.changes, facts) {
                    parts += split.parts
                    result.dropped += split.dropped
                    result.changed += split.changed
                } else {
                    parts.append(part)
                }
            }
            items[index].parts = parts.compactMap { toStandard($0, facts, &result) }
        }
        joinStandard(&items, facts)
        // The same change in two suggestions is one, so what goes with it has one place to go.
        var seen: [[SuggestionChange]] = []
        for index in items.indices where !items[index].parts.isEmpty {
            let new = items[index].parts.filter { !seen.contains($0.changes) }
            seen += new.map(\.changes)
            guard new.count < items[index].parts.count else { continue }
            items[index].parts = new
            if new.isEmpty { result.dropped.append("The same suggestion twice.") }
        }
        pair(&items, facts, &result)
        return items.filter { !$0.parts.isEmpty }.map { item in
            item.parts.map { SuggestionProposal(changes: $0.changes, notes: [$0.note].compactMap(\.self), fills: $0.fills) }
        }
    }

    // MARK: What a part does

    /// What one part comes to, by the automations as they'd be after it.
    private struct Effect {
        let part: [SuggestionChange]
        let facts: SuggestionFacts
        /// The automations it changes, those that run a scene it changes included.
        let automations: [SuggestionPlan.After]
        let scenes: [SuggestionFacts.Scene]

        init(_ part: [SuggestionChange], _ facts: SuggestionFacts) {
            self.part = part
            self.facts = facts
            let ids = part.reduce(into: Set<String>()) { ids, change in
                if let id = change.automationID { ids.insert(id) }
                ids.formUnion(SuggestionReader.places(change, facts))
            }
            automations = SuggestionPlan(changes: part, facts: [facts]).after.filter { $0.id.map(ids.contains) ?? true }
            scenes = part.compactMap { change in if case .scene(let id, _) = change { facts.scenes.first { $0.id == id } } else { nil } }
        }

        private func turns(_ automation: SuggestionPlan.After, on: Bool) -> Bool { facts.step(automation.steps)?.turnsOn == on }

        /// Fewer hours than now, and nothing else.
        var isOnlyFewer: Bool {
            part.allSatisfy { if case .hours = $0 { true } else { false } } && automations.allSatisfy { $0.newMinutes?.isEmpty != false }
        }

        var turnsOn: Bool { !isOnlyFewer && (automations.contains { turns($0, on: true) } || part.contains { $0.settings.contains { $0.on } }) }

        /// It turns the light off whenever the room empties, in its hours, once the change is made.
        var turnsOffWhenEmpty: Bool {
            !isOnlyFewer && automations.contains { $0.isInUse && $0.isReadable && turns($0, on: false) && $0.starts.contains { $0.isEmpty(facts.roomSensorIDs) } }
        }

        /// What turns the light on when someone comes in, once the change is made, and never just
        /// because it's sunset or someone's elsewhere.
        var onWhenHere: [SuggestionPlan.After] {
            automations.filter { automation in
                automation.isInUse && automation.isReadable && turns(automation, on: true)
                    && automation.starts.contains { $0.isSomeoneHere(facts.roomSensorIDs) }
                    && automation.starts.allSatisfy { $0.isSomeoneHere(facts.roomSensorIDs) || $0.isButton }
            }
        }

        /// What it changes, by name.
        var name: String { scenes.first?.name ?? automations.first { $0.id != nil }?.name ?? "a new automation" }

        /// Why the part is left out; nil when it may stay.
        var drop: String? {
            guard !isOnlyFewer else { return nil }
            let light = facts.light.name, sensors = facts.roomSensorIDs
            // R6: on goes with someone coming in, off with the room emptying.
            if automations.contains(where: { turns($0, on: true) && $0.starts.contains { $0.isEmpty(sensors) } }) {
                return "Turning \(light) on with \(name), which runs when the room empties."
            }
            if automations.contains(where: { turns($0, on: false) && $0.starts.contains { $0.isSomeoneHere(sensors) } }) {
                return "Turning \(light) off with \(name), which runs when someone comes in."
            }
            // A night light never comes on for someone coming in, by whichever sensor (F3k, L3).
            if facts.isNightLight == true, automations.contains(where: { turns($0, on: true) && $0.starts.contains { if case .presence(_, true, _) = $0 { true } else { false } } }) {
                return "Turning \(light) on with \(name), which runs when someone comes in. It's a night light."
            }
            // R7: the opposite of what's there.
            for setting in part.flatMap(\.settings) {
                let ids = Set(automations.compactMap(\.id))
                let now = (facts.automations + facts.runners + facts.unread).filter { ids.contains($0.id) }.map(\.draft.steps) + scenes.map(\.steps)
                if now.contains(where: { facts.step($0)?.turnsOn == !setting.on }) {
                    return "Turning \(light) \(setting.on ? "on" : "off") with \(name), which already turns it \(setting.on ? "off" : "on")."
                }
            }
            // R9: nothing that opens the home up.
            if let open = (automations.flatMap(\.securing) + scenes.flatMap(\.securing)).first(where: { $0.isSecured != true }) {
                return "A change to \(name), which would also leave the home open: \(open.text)."
            }
            return nil
        }
    }

    // MARK: Longer hours (R11)

    private struct Split {
        var parts: [Part] = []
        var dropped: [String] = []
        var changed: [String] = []
    }

    /// Longer hours for an automation that starts when the room empties and sets more than lights:
    /// a new one for this light alone instead, at the hours that were missed. Nil for anything else.
    private static func split(_ part: [SuggestionChange], _ facts: SuggestionFacts) -> Split? {
        guard case .hours(let id, _)? = part.first(where: { if case .hours = $0 { true } else { false } }),
              let automation = facts.automations.first(where: { $0.id == id }),
              let start = automation.starts.first(where: { $0.isEmpty(facts.roomSensorIDs) }),
              let after = Effect(part, facts).automations.first(where: { $0.id == id }), after.newMinutes?.isEmpty == false,
              let others = others(automation, facts) else { return nil }
        var split = Split()
        let rest = part.filter { if case .hours = $0 { false } else { true } }
        if !rest.isEmpty { split.parts.append(Part(changes: rest)) }
        // Left off, it misses its own hours too: a new one for the others wouldn't be the answer.
        guard after.isInUse else {
            split.dropped.append("Longer hours for \(automation.name), which is turned off.")
            return split
        }
        let hours = missedHours(automation, facts)
        guard !hours.isEmpty else {
            split.dropped.append("Longer hours for \(automation.name), which also sets \(others): "
                + (automation.followsSun ? "its hours follow the sun, so what they missed isn't known." : "\(facts.light.name) wasn't left on by day outside them."))
            return split
        }
        let setting = SuggestionChange.Setting(light: facts.light.id, on: false)
        for hours in hours {
            let span = "\(hours.from.fixed) to \(hours.to.fixed)"
            if let same = facts.automations.first(where: { SuggestionReader.covers($0, start, hours) && SuggestionReader.isSame(facts.step($0.draft.steps), setting) }) {
                split.dropped.append("Turning \(facts.light.name) off from \(span): \(same.name) already does that.")
                continue
            }
            split.parts.append(Part(changes: [.new(start: start, hours: hours, [setting])],
                                    note: String(localized: "\(automation.name)’s own hours stay as they are, because it also sets \(others)."), fills: id))
            split.changed.append("Longer hours for \(automation.name) became a new automation for \(facts.light.name) alone, \(span), "
                + "because \(automation.name) also sets \(others).")
        }
        return split
    }

    /// What it sets besides lights, by name, the first few; nil when it's only lights.
    private static func others(_ automation: SuggestionFacts.Automation, _ facts: SuggestionFacts) -> String? {
        var names: [String] = []
        for step in automation.draft.steps where facts.step([step]) == nil {
            let target = facts.vocabulary.target(step.channelID)
            if target?.shown != .light { names.append(target?.name ?? String(localized: "another device")) }
        }
        names += automation.securing.map(\.name) + automation.alsoSets.map { String($0.text.prefix { $0 != ":" }) }
        if automation.hasUnread { names.append(String(localized: "something this app can’t read")) }
        var seen: Set<String> = []
        names = names.filter { seen.insert($0).inserted }
        guard !names.isEmpty else { return nil }
        return SuggestionText.list(names.count > 3 ? names.prefix(2) + [String(localized: "\(names.count - 2) more")] : names)
    }

    /// The daytime hours the light was left on outside this automation's, and outside those of any
    /// other that turns it off already: from the first time, on the hour, to where its own begin,
    /// or from where they end to the last time, on the hour. Never between 10 PM and 6 AM.
    static func missedHours(_ automation: SuggestionFacts.Automation, _ facts: SuggestionFacts) -> [SuggestionHours] {
        guard !automation.followsSun, facts.cause.isCounted, let hours = automation.hours else { return [] }
        let own = SuggestionHours.minutes(automation.draft.conditions)
        let covered = facts.cause.offs.reduce(into: own) { $0.formUnion(SuggestionHours.minutes($1.draft.conditions)) }
        let starts = facts.missed(outside: covered).map { facts.use.minute($0.range.lowerBound) }
        // The parts of the day it doesn't run.
        var gaps: [Range<Int>] = []
        for minute in SuggestionNight.to.minutes..<SuggestionNight.from.minutes where !own.contains(minute) {
            if let last = gaps.last, last.upperBound == minute { gaps[gaps.count - 1] = last.lowerBound..<minute + 1 } else { gaps.append(minute..<minute + 1) }
        }
        return gaps.compactMap { gap in
            let inside = starts.filter(gap.contains)
            guard let first = inside.min(), let last = inside.max() else { return nil }
            let before = max(gap.lowerBound, first / 60 * 60)..<gap.upperBound
            // Past the last one, so a start right on the hour is in it.
            let after = gap.lowerBound..<min(gap.upperBound, (last / 60 + 1) * 60)
            let missed = switch (gap.upperBound == hours.from.minutes, gap.lowerBound == hours.to.minutes) {
            case (true, false): before
            case (false, true): after
            // Between its end and its next start, whichever is shorter.
            default: before.count <= after.count ? before : after
            }
            func time(_ minute: Int) -> TimeOfDay { TimeOfDay(hour: minute / 60 % 24, minute: minute % 60) }
            return SuggestionHours(from: time(missed.lowerBound), to: time(missed.upperBound))
        }
    }

    // MARK: The room's one automation (W2a, H10)

    /// What would be a second automation with the same start as Turn Off Lights or Turn On Lights
    /// goes to that one: longer hours for a light that's in it, else the light added. Its hours
    /// never reach past an automation that turns its lights on in the evening.
    private static func toStandard(_ part: Part, _ facts: SuggestionFacts, _ result: inout SuggestionReader.Result) -> Part? {
        func detected(_ starts: [AutomationDraft.Start]) -> Bool? {
            for case .presence(let sensor, let detected, _) in starts where facts.roomSensorIDs.contains(sensor) { return detected }
            return nil
        }
        func standard(_ on: Bool?) -> SuggestionFacts.Automation? {
            // The secondary lights' own, never the main ones' (F3k, L11).
            on.flatMap { on in facts.automations.first { $0.standard == (on && facts.isSecondary == true ? .secondaryLights : .lights(on: on)) } }
        }
        let light = facts.light.name

        // Its own hours.
        if let index = part.changes.firstIndex(where: { if case .hours = $0 { true } else { false } }), case .hours(let id, let hours) = part.changes[index],
           let own = facts.automations.first(where: { $0.id == id }), own.standard != nil {
            let limited = limit(hours, own)
            guard limited != hours else { return part }
            var part = part
            if limited == own.hours {
                part.changes.remove(at: index)
                result.dropped.append("Longer hours for \(own.name), past when an automation turns its lights on in the evening.")
                return part.changes.isEmpty ? nil : part
            }
            part.changes[index] = .hours(automation: id, limited)
            result.changed.append("The hours for \(own.name) end when an automation turns its lights on in the evening.")
            return part
        }

        // Another automation with its start.
        let wanted: (setting: SuggestionChange.Setting, hours: SuggestionHours?, on: Bool, name: String)? = part.changes.lazy.compactMap { change in
            switch change {
            case .new(let start, let hours, let settings):
                guard let setting = settings.first, let on = detected([start]) else { return nil }
                return (setting, hours, on, "A new automation")
            case .add(let id, let settings):
                guard let other = facts.automations.first(where: { $0.id == id }), other.standard == nil, let setting = settings.first, let on = detected(other.starts) else { return nil }
                return (setting, other.hours, on, "Adding \(light) to \(other.name)")
            case .hours, .turnOn, .scene: return nil
            }
        }.first
        guard let wanted, let own = standard(wanted.on) else { return part }
        guard wanted.setting.on == wanted.on else {
            result.dropped.append("\(wanted.name) that sets \(light) against \(own.name).")
            return nil
        }
        guard own.whyLeftAlone == nil, own.isInUse, own.isEditable, own.draft.lockedScene == nil else {
            result.dropped.append("\(wanted.name) for \(light): \(own.name) is the room's one for that, and it's \(own.whyLeftAlone == nil ? "off or can't be changed here" : "locked").")
            return nil
        }
        guard facts.step(own.draft.steps) != nil else {
            result.changed.append("\(wanted.name) for \(light) became adding it to \(own.name), the room's one automation for that.")
            return Part(changes: [.add(automation: own.id, [wanted.setting])])
        }
        let hours = limit(SuggestionHours.covering(own.hours, wanted.hours), own)
        guard hours != own.hours else {
            result.dropped.append("\(wanted.name) for \(light): \(own.name) already does that, at the hours it can.")
            return nil
        }
        result.changed.append("\(wanted.name) for \(light) became longer hours for \(own.name), the room's one automation for that.")
        return Part(changes: [.hours(automation: own.id, hours)])
    }

    /// These hours, ending at the first evening time they'd newly reach past. Its own when that
    /// would leave out some it has now.
    static func limit(_ hours: SuggestionHours?, _ own: SuggestionFacts.Automation) -> SuggestionHours? {
        let all = hours?.minutes ?? SuggestionHours.allDay, now = own.hours?.minutes ?? SuggestionHours.allDay
        let from = (hours ?? own.hours)?.from ?? TimeOfDay(hour: 0, minute: 0)
        func after(_ time: TimeOfDay) -> Int { (time.minutes - from.minutes + 1440) % 1440 }
        guard let first = (own.evenings ?? []).filter({ all.contains($0.minutes) && !now.contains($0.minutes) }).min(by: { after($0) < after($1) }) else { return hours }
        let limited = SuggestionHours(from: from, to: first)
        return limited.isValid && limited.minutes.isSuperset(of: all.intersection(now)) ? limited : own.hours
    }

    /// Two that came to the same standard automation are one: the longest hours, and the light once.
    private static func joinStandard(_ items: inout [Item], _ facts: SuggestionFacts) {
        for own in facts.automations where own.standard != nil {
            var place: (item: Int, part: Int)?, hours: SuggestionHours?, isAdded = false
            for index in items.indices {
                var parts: [Part] = []
                for part in items[index].parts {
                    if part.changes.count == 1, case .hours(own.id, let new) = part.changes[0] {
                        guard let place else {
                            (place, hours) = ((index, parts.count), new)
                            parts.append(part)
                            continue
                        }
                        hours = limit(SuggestionHours.covering(hours, new), own)
                        let joined = Part(changes: [.hours(automation: own.id, hours)])
                        if place.item == index { parts[place.part] = joined } else { items[place.item].parts[place.part] = joined }
                    } else if part.changes.count == 1, case .add(own.id, _) = part.changes[0] {
                        if !isAdded { parts.append(part) }
                        isAdded = true
                    } else {
                        parts.append(part)
                    }
                }
                items[index].parts = parts
            }
        }
    }

    // MARK: Off and back on (R8, R10)

    /// Turning it on is kept only as the other half of turning it off: once, where nothing turns
    /// it on now or off as the room empties (T10). It's a card of its own, after the off one (T0a).
    private static func pair(_ items: inout [Item], _ facts: SuggestionFacts, _ result: inout SuggestionReader.Result) {
        let light = facts.light.name
        struct Candidate {
            var item: Int
            var part: Part
            var effect: Effect
            /// How many minutes of the day it turns the light on in, and what else has to hold.
            var minutes: Int
            var conditions: Int
        }
        func isOff(_ item: Item) -> Bool { item.parts.contains { Effect($0.changes, facts).turnsOffWhenEmpty } }
        let isAdded = items.contains(where: isOff)
        var candidates: [Candidate] = []
        for index in items.indices {
            var rest: [Part] = []
            for part in items[index].parts {
                let effect = Effect(part.changes, facts)
                guard effect.turnsOn else {
                    rest.append(part)
                    continue
                }
                let turning = "Turning \(light) on with \(effect.name)"
                if let now = facts.cause.turnsOn.first {
                    result.dropped.append("\(turning): \(now) turns it on already.")
                } else if let off = facts.cause.offs.first {
                    // Turned off already, even in only some hours: people turn it on themselves (T10).
                    result.dropped.append("\(turning): \(off.name) turns it off already when the room empties, so it’s turned on by hand.")
                } else if !isAdded {
                    result.dropped.append("\(turning): by itself that only adds time on.")
                } else if let best = effect.onWhenHere.max(by: { $0.minutes.count < $1.minutes.count }) {
                    let conditions = best.conditions.count { !$0.isHours && !$0.isBreak }
                    candidates.append(Candidate(item: index, part: part, effect: effect, minutes: best.minutes.count,
                                                conditions: conditions + best.limits.count + (best.turnOffAfter == nil ? 0 : 1)))
                } else {
                    result.dropped.append("\(turning), which doesn't run only when someone comes in.")
                }
            }
            items[index].parts = rest
        }
        guard let best = candidates.indices.min(by: { a, b in
            (-candidates[a].minutes, candidates[a].conditions, a) < (-candidates[b].minutes, candidates[b].conditions, b)
        }) else { return }
        let kept = candidates[best]
        for index in candidates.indices where index != best {
            result.dropped.append("Turning \(light) on with \(candidates[index].effect.name) too: \(kept.effect.name) does it at more hours or on fewer conditions.")
        }
        // Beside the off card it goes with, so the limit takes both or neither.
        guard let target = isOff(items[kept.item]) ? kept.item : items.firstIndex(where: isOff) else { return }
        items[target].parts.append(kept.part)
    }
}
