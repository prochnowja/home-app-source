import Foundation

// F3g - Living Room Template, S8, and F3m - Turn On Lights at Sunset in Bedrooms: the row that turns a room's
// accent lights on around sunset for whoever is there already, or its main ones where it has no accents. Pure,
// like the day's other rows: `StandardSetMaker` writes it.

nonisolated extension StandardRoom {
    /// The automations that say how the lights come on: which levels, and what else has to hold.
    struct DuskSources {
        /// The accent lights' own, the one for the dark, and any other that turns the accents on as someone comes in.
        var accent: Item?
        var dark: Item?
        var other: Item?

        /// Where the accent lights come from: the first of them there is.
        var own: Item? { accent ?? dark ?? other }
        var all: [Item] { [accent, dark, other].compactMap(\.self) }
    }

    /// The lights that may come on at dusk: never a night light, nor one that belongs to another device (F3m, M7).
    private var duskLights: [SuggestionLight] { comeOnLights.filter { !isAnothersOwn($0) && vocabulary.target($0.id)?.hardware != .anothersOwn } }

    private func isAccent(_ light: SuggestionLight) -> Bool { role(of: light, isAutomated: true).role == .secondary }

    /// What a row that runs the accent lights' scene says of it.
    func sharedLine(_ owner: Item) -> String { String(localized: "It’s the same scene as \(timelineName(owner)), so a change to one changes both.") }

    func duskSources(_ items: [Item]) -> DuskSources {
        let accents = Set(duskLights.filter(isAccent).flatMap(\.channelIDs)), lit = items.filter { $0.isInUse && begins($0, true) }
        let accent = lit.first { $0.kind == .secondaryLights }
        // In a split room the dark one is the main lights' own.
        let dark = darkOne(items).flatMap { accent == nil || $0.kind == .darkLights ? $0 : nil }
        func count(_ item: Item) -> Int { steps(item.draft, on: true, accents).count }
        let other = accent != nil || dark != nil ? nil : lit.filter { count($0) > 0 }.min { (-count($0), $0.name, $0.id) < (-count($1), $1.name, $1.id) }
        return DuskSources(accent: accent, dark: dark, other: other)
    }

    func dusk(_ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        // Until the recording is read, nothing says when to check.
        guard hasDay, !lacks(.dusk), let use, let sensor = sensorID else { return nil }
        // Something that turns lights on around sunset does this already.
        guard !items.contains(where: { item in
            item.kind == .dusk || item.isInUse && !lit(item).isEmpty && item.now.allStarts.contains { if case .sun(.sunset, _) = $0 { true } else { false } }
        }) else { return nil }
        let sources = duskSources(items), all = duskLights, accents = all.filter(isAccent)
        if accents.isEmpty {
            // The main ones need the one for the dark, and a shared room's stop early without a TV to go by (N5).
            // With enough evenings recorded, they have to say that it helps there (S8; F3m, M2).
            guard let dark = sources.dark, !(isShared && Self.stopsEarly(dark, items, ends: mainEnds)), isBedroom || !use.saysEvenings || use.hasDarkEvenings else { return nil }
        } else {
            // What the accents wait for has to be something this can wait for too (F3m, M6).
            guard sources.own.map(canKeep) != false else { return nil }
        }

        // The accents, with the main ones to add; or without any the main ones, as the one for the dark has them.
        // A main light whose own automation waits for something this can't copy, such as a locked one, isn't offered (F3m, M6).
        let known = Set(sources.all.map(\.id)), held = Set(items.filter { $0.isInUse && begins($0, true) && !known.contains($0.id) && (!$0.now.limits.isEmpty || $0.draft.conditions.contains { !$0.isHours }) }.flatMap { steps($0.draft, on: true, Set(all.flatMap(\.channelIDs))).map(\.channelID) })
        var plan = plan(.dusk, .time, tweak), added: [AutomationDraft.Step] = [], hasMain = accents.isEmpty, hasAccent = false
        // The accent lights' own scene, while just its lights are picked (F3o, Q2).
        let owner = accents.isEmpty ? nil : sceneOwner(items), its = Set(owner?.draft.steps.map(\.channelID) ?? [])
        var isJustIts = true
        for light in accents + all.filter({ !isAccent($0) }) {
            let isAccent = isAccent(light), channels = Set(light.channelIDs), isInScene = !its.isDisjoint(with: channels)
            if !isAccent, choices.lightRoles[light.id] == .leftOut || !held.isDisjoint(with: channels) { continue }
            var own = sources.all.lazy.map { self.steps($0.draft, on: true, channels).map { Self.plain($0, on: true) } }.first { !$0.isEmpty } ?? []
            let isNew = own.isEmpty
            if isNew {
                if accents.isEmpty { continue }
                own = [usual(light, on: true, tweak)]
                plan.defaults.insert(light.id)
            }
            let isIncluded = tweak.lights[light.id] ?? (isAccent && (owner == nil || isInScene) || accents.isEmpty)
            if isIncluded != isInScene { isJustIts = false }
            if isIncluded {
                added += own
                if isAccent { hasAccent = true } else { hasMain = true }
            }
            plan.lights.append(.init(id: light.id, name: light.name, isIncluded: isIncluded,
                                     text: own.compactMap(\.level).first.map { String(localized: "\(light.name) at \($0)%") } ?? String(localized: "\(light.name) on"),
                                     level: isNew ? own.compactMap(\.level).first : nil))
        }
        guard !plan.lights.isEmpty else { return nil }

        // Accents can be on at any time. A main light is only for the dark, by the room's light level where there's
        // a sensor, and then all of them are (F3m, M3). At sunset, "after sunset" says nothing.
        let limit = !hasMain ? nil : sources.dark?.draft.conditions.first { if case .reading = $0 { true } else { false } }
            ?? vocabulary.readings.first { $0.kind == .lightLevel }.map { AutomationDraft.Condition.reading(sensorID: $0.id, above: false, value: darkLimit) }
        // How late it goes dark matters only to what waits for that (F3m, M4).
        let offset = tweak.sunsetOffset ?? edited(.dusk, .after) ?? (limit == nil ? 0 : use.duskOffset), bedtime = isBedroom ? night.bedtime?.time : nil
        // Even the earliest sunset is too late for a bedtime before it (F3m, M5).
        func isTooLate(_ offset: Int) -> Bool { bedtime.map { FanDay.since(BedroomDay.earliestSunset) + offset >= FanDay.since($0) } ?? false }
        guard !isTooLate(tweak.sunsetOffset == nil ? offset : 0) else { return nil }
        plan.sunsetOffset = offset
        if isTooLate(offset) { plan.problem = String(localized: "That’s after bedtime all year. Choose an earlier time.") }

        // The break and the door of the automation the accents come from, and those of the dark one with a main light
        // in it. The TV being off is only for a main light (F3m, M6).
        func isTV(_ condition: AutomationDraft.Condition) -> Bool { if case .television = condition { true } else { false } }
        let kept = ((accents.isEmpty ? nil : sources.own)?.draft.conditions ?? []).filter { $0.isKept && (hasMain || !isTV($0)) }
        let more = (hasMain ? sources.dark?.draft.conditions ?? [] : []).filter { $0.isKept && !kept.contains($0) }
        let share = isJustIts ? owner.flatMap(self.share) : nil
        new(.dusk, .sun(.sunset, offsetMinutes: offset), Self.between(bedtime == nil ? nil : day(items)) + [.someoneHere(sensorID: sensor)] + [limit].compactMap(\.self) + kept + more, share == nil ? added : owner?.draft.steps ?? [], &plan, share: share)
        plan.basis = basis(sources.all)
        plan.title = hasMain || !hasAccent ? String(localized: "Turn On Lights at Dusk") : String(localized: "Turn On Accent Lights at Dusk")

        let names = plan.lights.filter(\.isIncluded).map(\.name), who = Self.the(names), isOne = names.count == 1
        let what = names.count > 2 ? String(localized: "\(names.count) lights") : SuggestionText.list(names)
        plan.closed = names.isEmpty ? nil : offset == 0 ? String(localized: "\(what), if the room is occupied") : String(localized: "\(what), \(Self.afterSunset(offset)), if the room is occupied")
        var level = ""
        if case .reading(_, _, let lux, _)? = limit { level = String(localized: " and it’s darker than \(lux.formatted(.number.precision(.fractionLength(0)))) lux") }
        let when = offset == 0 ? String(localized: "At sunset") : String(localized: "\(offset) minutes after sunset")
        plan.say = names.isEmpty ? [String(localized: "Choose the lights under Devices.")]
            : [isOne ? String(localized: "\(when), \(who.inSentence) comes on if the room is occupied\(level).") : String(localized: "\(when), \(who.inSentence) come on if the room is occupied\(level).")]
        // Only what enough evenings say (F3m, M2).
        if use.saysEvenings, let evenings = use.evenings, evenings.unlit > 0 {
            plan.say.append(String(localized: "On \(evenings.unlit) of \(evenings.recorded) evenings someone was already here as it got dark, and the lights stayed off."))
            if limit != nil, offset == 0, evenings.bySunset < evenings.unlit { plan.say.append(String(localized: "On \(evenings.bySunset) of those it was dark enough by sunset for this to help.")) }
        }
        if share != nil, let owner {
            plan.say.append(sharedLine(owner))
            // Another device's own is in the scene, though this wouldn't turn it on by itself (Q11).
            let listed = Set(all.flatMap(\.channelIDs)), others = its.subtracting(listed).compactMap { vocabulary.target($0)?.name }.sorted()
            if !others.isEmpty {
                plan.warnings.append(others.count == 1 ? String(localized: "\(Self.the(others)) will come on at sunset too, since it’s in that scene.") : String(localized: "\(Self.the(others)) will come on at sunset too, since they’re in that scene."))
            }
        }
        if limit != nil {
            if hasAccent { plan.notes.append(String(localized: "Main lights go by the light level, so with one in it the accent lights do too.")) }
            plan.notes.append(String(localized: "It checks once. If the room is still brighter then, the lights stay off."))
        }
        if let bedtime { plan.notes.append(String(localized: "It ends at bedtime, \(SuggestionText.time(bedtime)). On days it would check later than that, nothing comes on.")) }
        if !(kept + more).isEmpty { plan.notes.append(String(localized: "It runs only if \(SuggestionText.list((kept + more).map(keptText))).")) }
        return plan
    }

    /// Whether everything it waits for can be read and kept, its hours and the light level apart.
    private func canKeep(_ item: Item) -> Bool {
        item.now.limits.isEmpty && item.draft.conditions.allSatisfy { condition in
            switch condition {
            case .between, .outside, .contact, .television: true
            // Dark, by a sensor or the sun, is for this to decide. Warm, or bright, isn't (F3m, M6).
            case .dark(let isDark): isDark
            case .reading(_, let above, _, _): !above && Self.isLightLevel(condition, vocabulary)
            case .days, .anyoneHome, .someoneHere, .vacant, .noMotion, .setInHome: false
            }
        }
    }

    /// "30 min after sunset".
    static func afterSunset(_ offset: Int) -> String { offset == 0 ? String(localized: "At sunset") : String(localized: "\(offset) min after sunset") }
}
