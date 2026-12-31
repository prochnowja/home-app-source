import Foundation

// F3.28, B2 to B6 - Split Main and Accent Lights in a bedroom: every automation that turns its lights on as someone
// comes in, one or several, into one for the main lights and one for the accent ones, at the template's values. A
// shared room's is in SplitLights. Pure, like the other rows: `StandardSetMaker` writes it, all or nothing.

nonisolated extension StandardRoom {
    /// What else has to hold, its hours, the light level, the TV being off and a door apart (B3).
    private func others(_ draft: AutomationDraft) -> [AutomationDraft.Condition] {
        draft.conditions.filter { !$0.isHours && !Self.isLightLevel($0, vocabulary) && !Self.isOffOrDoor($0) }
    }

    private static func isOffOrDoor(_ condition: AutomationDraft.Condition) -> Bool {
        switch condition {
        case .television(_, false), .contact: true
        default: false
        }
    }

    private static func isDoor(_ condition: AutomationDraft.Condition) -> Bool { if case .contact = condition { true } else { false } }

    private static func isAlike(_ a: [AutomationDraft.Condition], _ b: [AutomationDraft.Condition]) -> Bool { a.allSatisfy(b.contains) && b.allSatisfy(a.contains) }

    /// From the earliest start to the latest end, within wake-up to bedtime where something says when that is. Any
    /// hour for one is the room's day (B5). The row then ends them at bedtime (B18).
    private func splitHours(_ taken: [Item], _ items: [Item]) -> SuggestionHours? {
        let hours = taken.map(\.hours), known = hours.compactMap(\.self)
        guard known.count == hours.count, let first = known.first else { return day(items) }
        let isPlain = known.allSatisfy { $0.from < $0.to }
        let all = isPlain ? SuggestionHours(from: known.map(\.from).min() ?? first.from, to: known.map(\.to).max() ?? first.to) : known.dropFirst().reduce(first) { SuggestionHours.covering($0, $1) }
        guard let all else { return day(items) }
        // One that's only what its automations or this app start from says nothing they don't.
        guard [.goodMorning, .runs].contains(wakeUp(items).source), let day = day(items), day.isValid else { return all }
        let within = SuggestionHours.stretches(all.minutes.intersection(day.minutes))
        return all.minutes.isSubset(of: day.minutes) ? all : within.count == 1 ? within[0] : day
    }

    func splitBedroomLights(_ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        guard isBedroom, !hasSecondaryOne(items), !lacks(.mainLights), !lacks(.accentLights) else { return nil }
        let fans = fanChannels, night = nightChannels
        func lit(_ item: Item) -> [LitLight] { litLights(item.draft, fans) }
        func turnsFanOn(_ item: Item) -> Bool { item.draft.steps.contains { $0.turnsOn == true && fans.contains($0.channelID) } }
        let coming = items.filter { $0.isInUse && begins($0, true) && (!lit($0).isEmpty || turnsFanOn($0)) }

        // The one that becomes the main lights', by its name or by how much it does, and those that go into it (B2).
        let able = coming.filter { whyNotJoined($0, fans) == nil }
        func rank(_ item: Item) -> (Int, Int, String, String) { (item.kind == .darkLights ? 0 : 1, -item.draft.steps.count, item.name, item.id) }
        guard let base = able.filter({ !lit($0).isEmpty }).min(by: { rank($0) < rank($1) }) else { return nil }
        let taken = [base] + able.filter { $0.id != base.id && !lit($0).isEmpty && isBySame($0, base) }
        // With the fan out, these have nothing left (B4).
        let fanOnly = able.filter { lit($0).isEmpty && isBySame($0, base) }
        let left = coming.filter { item in !taken.contains { $0.id == item.id } && !fanOnly.contains { $0.id == item.id } }
        // Its scene would keep the main lights, and Lights at Dusk would turn those on instead (F3o).
        guard taken.allSatisfy({ $0.now.sharedWith == nil }), taken.allSatisfy({ Self.isAlike(others($0.draft), others(base.draft)) }),
              // Split already, whatever they're called: Match the Template is for that. Someone who's moving lights about keeps the row.
              !tweak.roles.isEmpty || !ownLights(items, byName: false).isSplit else { return nil }
        // Another automation that runs as someone comes in, by a sensor the room's day doesn't go by (N10).
        let elsewhere = items.filter { other in
            !coming.contains { $0.id == other.id } && other.isInUse && other.now.allStarts.contains { if case .presence(_, true, _) = $0 { true } else { false } } && !lit(other).isEmpty
        }
        let mine = Set(taken.flatMap(\.draft.steps).filter { $0.turnsOn == true && !fans.contains($0.channelID) }.map(\.channelID))
        guard elsewhere.allSatisfy({ mine.isDisjoint(with: $0.draft.steps.filter { $0.turnsOn == true }.map(\.channelID)) }) else { return nil }

        // One for daylight or while the TV is on isn't one for the dark, or for the TV being off.
        guard !taken.flatMap(\.draft.conditions).contains(where: { condition in
            switch condition {
            case .television(_, true), .dark(false): true
            case .reading(let id, true, _, _): vocabulary.sensor(id)?.kind == .lightLevel
            default: false
            }
        }) else { return nil }

        // What each waits for. The main lights get all of it, the accents all but the TV (B3).
        let waits = taken.map { $0.draft.conditions.filter(Self.isOffOrDoor) }
        var hold = (goesByTV ? vocabulary.televisions : []).map { AutomationDraft.Condition.television(id: $0.id, on: false) }
        for condition in waits.flatMap(\.self) where !hold.contains(condition) { hold.append(condition) }
        let doors = hold.filter(Self.isDoor), televisions = hold.filter(Self.isTelevision)
        // One while a door is open and one while it's shut can't be one.
        guard !doors.contains(where: { if case .contact(let id, let open) = $0 { doors.contains(.contact(sensorID: id, open: !open)) } else { false } }) else { return nil }

        var plan = plan(.splitLights, .someoneHere, tweak)
        let inDark = tweak.secondaryInDark ?? accentsInDark
        plan.secondaryInDark = inDark
        plan.kept = left.map { .init(id: $0.id, name: timelineName($0), why: whyNotJoined($0, fans) ?? String(localized: "Another sensor starts it.")) }

        // Each light, what it's for and how it comes on.
        var steps: [LightRole: [AutomationDraft.Step]] = [:], reasons: [LightRole.Reason] = [], nightNames: [String] = [], byDay: [String] = []
        // The same by the rule alone.
        var hasOwnMain = false, hasOwnSecondary = false
        /// As it's turned on now, by the first of them that does.
        func now(_ id: String) -> [AutomationDraft.Step] { taken.lazy.flatMap(lit).first { $0.id == id }?.steps ?? [] }
        func add(_ id: String, _ name: String, _ own: [AutomationDraft.Step], _ found: LightRole.Decision, isAutomated: Bool) {
            // One that comes on by itself now always goes into one of the two.
            let role = isAutomated && found.role == .leftOut ? .secondary : found.role
            let usual = templateLevel(role == .leftOut && found.reason.isByKind ? .secondary : role), was = own.compactMap(\.level).first
            var own = own, level: Int?
            for index in own.indices where isAutomated ? vocabulary.target(own[index].channelID)?.hasLevel == true : own[index].level != nil {
                own[index].level = tweak.levels[id] ?? usual
                level = own[index].level
            }
            // "Lamps at 50%, now 70%" (B5).
            let before: String? = !isAutomated || level == nil || level == was ? nil : was.map { String(localized: "now \($0)%") } ?? String(localized: "now on")
            steps[role, default: []] += own
            if role == .main { reasons.append(found.reason) }
            if role == .secondary, isAutomated, !inDark, taken.filter({ item in lit(item).contains { $0.id == id } }).allSatisfy({ $0.draft.waitsForDark(vocabulary) }) { byDay.append(name) }
            let text = level.map { String(localized: "\(name) at \($0)%") } ?? String(localized: "\(name) on")
            plan.lights.append(.init(id: id, name: name, isIncluded: role != .leftOut, text: before.map { "\(text), \($0)" } ?? text, role: role, why: found.reason.text, canLeaveOut: !isAutomated,
                                     level: level, now: before))
        }
        func keepsItsOwn(_ id: String, _ name: String, _ isAutomated: Bool) -> Bool {
            guard let other = left.first(where: { item in lit(item).contains { $0.id == id } }) else { return false }
            if isAutomated { plan.kept.append(.init(id: "\(other.id) \(id)", name: name, why: String(localized: "In neither one, since \(timelineName(other)) turns it on and stays as it is."))) }
            return true
        }
        for light in lights where fans.isDisjoint(with: light.channelIDs) {
            let own = now(light.id), isAutomated = !own.isEmpty
            if !night.isDisjoint(with: light.channelIDs) {
                // In neither one, and out of those there are (F3k, L8, L3).
                plan.kept.append(.init(id: "night \(light.id)", name: light.name, why: String(localized: "A night light, so it’s in neither one.")))
                if isAutomated { nightNames.append(light.name) }
                continue
            }
            // One that an automation that stays turns on is that one's, whose reason is said above.
            if keepsItsOwn(light.id, light.name, isAutomated) { continue }
            // A humidifier's night light isn't one to turn on where nothing does (F3b, R9).
            if !isAutomated, isPart(light), choices.lightRoles[light.id] == nil { continue }
            if !isAutomated, let other = elsewhere.first(where: { item in lit(item).contains { $0.id == light.id } }) {
                plan.kept.append(.init(id: "\(other.id) \(light.id)", name: light.name, why: String(localized: "\(other.name) turns it on already.")))
                continue
            }
            var found = templateRole(of: light, isAutomated: isAutomated)
            switch templateRole(of: light, isAutomated: isAutomated, picks: false).role {
            case .main: hasOwnMain = true
            case .secondary, .leftOut, .nightLight: if isAutomated { hasOwnSecondary = true }
            }
            // Color, or what it's in, says it isn't a main one, not that anyone wants it on (F42, A8).
            if !isAutomated, found.reason.isByKind, !LightRole.isUsed(use?.lights[light.id]) { found.role = .leftOut }
            if !isAutomated { plan.defaults.insert(light.id) }
            add(light.id, light.name, isAutomated ? own.map { Self.plain($0, on: true) } : [usual(light, on: true, tweak)], found, isAutomated: isAutomated)
            // It could be someone coming in, which only Apple Home shows (N8).
            if !isAutomated, found.role != .leftOut, let unseen = items.first(where: { other in
                other.isInUse && other.draft.start == .unknown(AutomationMapping.unseenStart) && other.draft.steps.contains { $0.turnsOn == true && light.channelIDs.contains($0.channelID) }
            }) {
                plan.kept.append(.init(id: "\(unseen.id) \(light.id)", name: unseen.name, why: String(localized: "It turns on the \(light.name) too, and this app can’t see what starts it.")))
            }
        }
        // One that's another device's own comes along as an accent.
        for other in taken.flatMap(lit) where other.light == nil && !plan.lights.contains(where: { $0.id == other.id }) {
            if night.contains(other.id) {
                if !nightNames.contains(other.name) {
                    plan.kept.append(.init(id: "night \(other.id)", name: other.name, why: String(localized: "A night light, so it’s in neither one.")))
                    nightNames.append(other.name)
                }
                continue
            }
            if keepsItsOwn(other.id, other.name, true) { continue }
            hasOwnSecondary = true
            add(other.id, other.name, other.steps.map { Self.plain($0, on: true) }, choices.lightRoles[other.id].map { .init(role: $0, reason: .chosen) } ?? .init(role: .secondary, reason: .accent), isAutomated: true)
        }
        let mains = steps[.main] ?? [], seconds = steps[.secondary] ?? []
        // One that has only main lights has nothing to split (N4), nor does a kind picked in a light's popover make one.
        let hasSecondary = plan.lights.contains { $0.role == .secondary && !$0.canLeaveOut }
        let isMoved = !tweak.roles.isEmpty || hasOwnMain && hasOwnSecondary && plan.lights.contains { choices.lightRoles[$0.id] != nil }
        guard !mains.isEmpty && hasSecondary || isMoved else { return nil }

        // Dark is by the light sensor where there is one, else by the sun.
        let sensor = knownDark(items)?.sensor ?? vocabulary.readings.first { $0.kind == .lightLevel }?.id
        plan.lux = sensor == nil ? nil : tweak.lux ?? templateLux
        let dark: AutomationDraft.Condition = if let sensor, let lux = plan.lux { .reading(sensorID: sensor, above: false, value: lux) } else { .dark(true) }
        let rest = others(base.draft)
        plan.hours = tweak.hours ?? untilBedtime(splitHours(taken, items))
        plan.televisions = televisions.count

        // The new one goes first, so no light is without an automation in between (N10).
        new(.secondaryLights, base.draft.start, Self.between(plan.hours) + (inDark ? [dark] : []) + rest + doors, seconds, &plan)
        var draft = base.draft
        draft.steps = mains
        draft.conditions = Self.between(plan.hours) + [dark] + rest + doors + televisions
        rename(&draft, base, to: .darkLights, &plan)
        if !nightNames.isEmpty {
            let who = Self.the(nightNames).inSentence
            plan.lines.append(.init(mark: .removes, text: nightNames.count == 1 ? String(localized: "Takes \(who) out, since it’s a night light") : String(localized: "Takes \(who) out, since they’re night lights")))
        }
        let fanNames = (taken + fanOnly).flatMap(\.draft.steps).filter { $0.turnsOn == true && fans.contains($0.channelID) }.map { fanDevice($0.channelID).name }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        if !fanNames.isEmpty {
            let who = Self.the(fanNames).inSentence
            plan.lines.append(.init(mark: .removes, text: fanNames.count == 1 ? String(localized: "Takes \(who) out, so it no longer comes on by itself") : String(localized: "Takes \(who) out, so they no longer come on by themselves")))
        }
        // Each half runs around a break as two in HomeKit, whatever the one there is does (F3k, L10).
        let breaks = plan.new.map { form(saving: $0, over: nil) } ?? .one, form = breaks.ids.isEmpty ? nil : form(saving: draft, over: base, asked: breaks)
        let off = taken.dropFirst() + fanOnly
        plan.changes = [.init(id: base.id, name: base.name, kind: .edit, draft: draft, form: form)] + off.map { .init(id: $0.id, name: $0.name, kind: .turnOff, draft: $0.draft, isOn: false) }
        plan.basis = basis(coming + elsewhere)
        if let form, !form.ids.isEmpty, let name = base.now.inTheWay { plan.problem = BreakNames.InTheWay(name: name).errorDescription }

        plan.title = String(localized: "Split Main and Accent Lights")
        guard !mains.isEmpty, !seconds.isEmpty else {
            askForBoth(&plan, hasMain: !mains.isEmpty)
            return plan
        }
        saySplit(&plan, by: draft.name, reasons)
        plan.lines += taken.dropFirst().map { .init(mark: .removes, text: String(localized: "Turns off \($0.name), whose lights are in these two")) }
            + fanOnly.map { .init(mark: .removes, text: String(localized: "Turns off \($0.name), which has nothing left to do")) }
        // Before Add, since the accents have no light limit (B5).
        if !byDay.isEmpty {
            let who = Self.the(byDay)
            plan.warnings.append(String(localized: "\(who) will now come on by day too, not only when it’s dark."))
        }
        if waits.contains(where: { !Self.isAlike($0, waits[0]) }) {
            plan.notes.append(String(localized: "The automations wait for different things now. The main lights will come on only if \(SuggestionText.list(hold.map(keptText)))."))
            if !doors.isEmpty { plan.notes.append(String(localized: "The accent lights will come on only if \(SuggestionText.list(doors.map(keptText))).")) }
        }
        if !televisions.isEmpty { plan.notes.append(String(localized: "The TV is checked only when someone comes in. Turning it on later leaves the light as it is.")) }
        if taken.contains(where: { $0.hours == nil }), tweak.hours == nil { plan.notes.append(dayNote) } else if tweak.hours == nil { plan.notes += bedtimeNote(plan.hours, from: taken.map(\.hours)) }
        if let form {
            let names = SuggestionText.list(breaks.labels.values.sorted()), count = breaks.ids.count + form.ids.count + 2
            plan.notes.append(String(localized: "Both stop for \(names), so there will be \(count) automations in HomeKit. This app shows them as two."))
        }
        return plan
    }
}
