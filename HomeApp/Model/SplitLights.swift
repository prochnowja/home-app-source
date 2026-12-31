import Foundation

// F3g - Living Room Template, N2, N4 and N10: a room's one automation for its lights, made into one for
// the main lights and one for the accent ones, saved and named in the code as secondary. A bedroom's is in
// BedroomSplit (F3.28). Pure, like the other rows: `StandardSetMaker` writes it, all or nothing.

nonisolated extension StandardRoom {
    /// The main light stops then where there's a TV it can't go by (N5; F3l, O1).
    static let mainEnd = TimeOfDay(hour: 18, minute: 30)

    /// A TV here that Apple Home doesn't have, so nothing can go by it: only the media bridge knows it, or it's
    /// among the media without a power to read (F3l, O1).
    var hasOtherTV: Bool { vocabulary.televisions.isEmpty && (hasBridgeTV || room.media.contains { $0.kind == .television }) }
    var hasTV: Bool { !vocabulary.televisions.isEmpty || hasOtherTV }

    /// Its main and secondary lights have an automation each.
    var isSplit: Bool { StandardKind.isSplit(room.automations, in: room.name, known: choices.standard) }

    /// It has one for its secondary lights. In a bedroom only one in use counts: turned off, it takes no light (F3k, L11).
    func hasSecondaryOne(_ items: [Item]) -> Bool { items.contains { $0.kind == .secondaryLights && (!isBedroom || $0.isInUse) } }

    /// What a light is for here: someone's own choice, else the rule. Without `picks`, only the rule.
    func role(of light: SuggestionLight, isAutomated: Bool, picks: Bool = true) -> LightRole.Decision {
        // One behind a relay goes by its wall switch, which it's named for.
        LightRole.decide(hasColor: light.channelIDs.contains { hasColor($0) }, hardware: vocabulary.target(light.id)?.hardware, use: use?.lights[light.id], isAutomated: isAutomated, chosen: picks ? choices.lightRoles[light.id] : nil)
    }

    private func hasColor(_ channel: String) -> Bool {
        vocabulary.target(channel)?.color?.isAdjustable ?? false
    }

    /// The main one goes by the clock, not the TV, so its evening isn't stretched (N5). One that runs as long as
    /// the accents, or from First to Last Occupied, doesn't stop early (F3l, O6).
    /// `ends`: the times that mean it was split to stop early.
    static func stopsEarly(_ item: Item, _ items: [Item], ends: Set<TimeOfDay> = [mainEnd]) -> Bool {
        guard item.kind == .darkLights, let hours = item.hours, !item.draft.conditions.contains(where: isTelevision),
              // By the sun alone its hours were left as they were.
              item.draft.conditions.contains(where: { if case .reading(_, false, _, _) = $0 { true } else { false } }) else { return false }
        return items.contains { $0.kind == .secondaryLights && stops(hours, before: $0.hours, ends: ends) }
    }

    /// Whether the main lights stop within the accents' hours, which can go past midnight. Against any hour
    /// only the 6:30 PM one counts: any other is the room's Last Occupied, which can be earlier in the day (F3l, O3).
    static func stops(_ main: SuggestionHours, before accent: SuggestionHours?, ends: Set<TimeOfDay> = [mainEnd]) -> Bool {
        guard let accent else { return ends.contains(main.to) }
        func since(_ time: TimeOfDay) -> Int { (time.minutes - accent.from.minutes + 1440) % 1440 }
        return since(main.to) > 0 && since(main.to) < since(accent.to)
    }

    /// Dark by a light sensor or the sun; a temperature or humidity below a value isn't.
    static func isLightLevel(_ condition: AutomationDraft.Condition, _ vocabulary: AutomationVocabulary) -> Bool {
        if case .reading(let id, _, _, _) = condition, vocabulary.sensor(id)?.kind != .lightLevel { return false }
        return isDark(condition)
    }

    static func isTelevision(_ condition: AutomationDraft.Condition) -> Bool { if case .television = condition { true } else { false } }

    /// How dark it has to be, for one that didn't say (N2): as the room's main light goes by, else the
    /// usual level, or after sunset without a light sensor.
    static func darkCondition(_ room: RoomSnapshot, known: [String: StandardKind], _ vocabulary: AutomationVocabulary) -> AutomationDraft.Condition {
        room.automations.lazy.filter { StandardKind.of($0.id, $0.draft, in: room.name, known: known) == .darkLights }
            .flatMap { $0.draft?.conditions ?? [] }.first { isLightLevel($0, vocabulary) }
            ?? vocabulary.readings.first { $0.kind == .lightLevel }.map { .reading(sensorID: $0.id, above: false, value: usualLux) } ?? .dark(true)
    }

    /// The room's one automation that turns lights on as someone comes in, where that's all it does.
    private func oneForLights(_ items: [Item]) -> Item? {
        let channels = Set(lights.flatMap(\.channelIDs))
        let lit = items.filter { $0.isInUse && begins($0, true) && !steps($0.draft, on: true, channels).isEmpty }
        // One that goes by the TV already is left as it is: both new ones would go by something else.
        guard lit.count == 1, let item = lit.first, item.now.allStarts.count == 1, !item.draft.conditions.contains(where: Self.isTelevision), whyKept(item, for: .darkLights, channels) == nil,
              item.now.alsoSets.isEmpty, item.now.securing.isEmpty, !item.now.hasUnread,
              item.draft.steps.allSatisfy({ step in
                  step.turnsOn == true && (channels.contains(step.channelID) || vocabulary.target(step.channelID).map { ($0.shownAs ?? $0.kind) == .light } == true)
              }) else { return nil }
        return item
    }

    /// Another automation that runs as someone comes in, by a sensor the room's day doesn't go by, such as
    /// one for motion only, and what it turns on (N10).
    private func others(than item: Item, _ items: [Item]) -> [(item: Item, on: Set<String>)] {
        items.filter { other in
            other.id != item.id && other.isInUse && other.now.allStarts.contains { if case .presence(_, true, _) = $0 { true } else { false } }
        }.map { ($0, Set($0.draft.steps.filter { $0.turnsOn == true }.map(\.channelID))) }
    }

    func splitLights(_ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        if isBedroom { return splitBedroomLights(tweak, items) }
        // Main lights whose automation is switched off stay off (F3.30, I8).
        guard hasDay, !hasSecondaryOne(items), !isMainResting(items), !lacks(.mainLights), !lacks(.accentLights), let item = oneForLights(items),
              // Its scene would keep the main lights, and Lights at Dusk would turn those on instead (F3o).
              item.now.sharedWith == nil else { return nil }
        let others = others(than: item, items), own = Set(item.draft.steps.map(\.channelID))
        // Any Time would have both turn the same light on by day too.
        guard others.allSatisfy({ $0.on.isDisjoint(with: own) }) else { return nil }
        var plan = plan(.splitLights, .someoneHere, tweak)
        let inDark = tweak.secondaryInDark ?? accentsInDark
        plan.secondaryInDark = inDark
        // In neither one, and out of the one there is if it's in it (F3k, L8, L3).
        let night = nightChannels, resting = restingLights(items)
        var nightNames: [String] = []

        // Each light, what it's for and how it comes on.
        var steps: [LightRole: [AutomationDraft.Step]] = [:], reasons: [LightRole.Reason] = []
        // The same by the rule alone.
        var hasOwnMain = false, hasOwnSecondary = false
        // A white light that the few days there are say nothing about.
        var isUnsure = false
        func add(_ id: String, _ name: String, _ own: [AutomationDraft.Step], _ found: LightRole.Decision, isAutomated: Bool) {
            // One that comes on by itself now always goes into one of the two (N10).
            let role = isAutomated && found.role == .leftOut ? .secondary : found.role
            steps[role, default: []] += own
            if role == .main { reasons.append(found.reason) }
            plan.lights.append(.init(id: id, name: name, isIncluded: role != .leftOut,
                                     text: own.compactMap(\.level).first.map { String(localized: "\(name) at \($0)%") } ?? String(localized: "\(name) on"),
                                     role: role, why: found.reason.text, canLeaveOut: !isAutomated,
                                     level: isAutomated ? nil : own.compactMap(\.level).first))
        }
        for light in lights {
            var own = self.steps(item.draft, on: true, Set(light.channelIDs))
            let isAutomated = !own.isEmpty
            if !night.isDisjoint(with: light.channelIDs) {
                plan.kept.append(.init(id: "night \(light.id)", name: light.name, why: String(localized: "A night light, so it’s in neither one.")))
                if isAutomated { nightNames.append(light.name) }
                continue
            }
            // A humidifier's night light isn't one to turn on where nothing does (F3b, R9).
            if !isAutomated, isAnothersOwn(light) || resting.contains(light.id) { continue }
            // Nor is one that another turns on as someone comes in: that one keeps it.
            if !isAutomated, let other = others.first(where: { !$0.on.isDisjoint(with: light.channelIDs) }) {
                plan.kept.append(.init(id: "\(other.item.id) \(light.id)", name: light.name, why: String(localized: "\(other.item.name) turns it on already.")))
                continue
            }
            var found = role(of: light, isAutomated: isAutomated)
            switch role(of: light, isAutomated: isAutomated, picks: false).role {
            case .main: hasOwnMain = true
            case .secondary, .leftOut, .nightLight: if isAutomated { hasOwnSecondary = true }
            }
            if found.reason == .unknown, let use, use.days < LightRole.Rule.leastDays { isUnsure = true }
            // Color, or what it's in, says it isn't a main one, not that anyone wants it on (F42, A8).
            if !isAutomated, found.reason.isByKind, !LightRole.isUsed(use?.lights[light.id]) { found.role = .leftOut }
            if !isAutomated {
                own = [usual(light, on: true, tweak)]
                plan.defaults.insert(light.id)
            }
            add(light.id, light.name, own, found, isAutomated: isAutomated)
            // It could be someone coming in, which only Apple Home shows (N8).
            if !isAutomated, found.role != .leftOut, let unseen = items.first(where: { other in
                other.isInUse && other.draft.start == .unknown(AutomationMapping.unseenStart) && other.draft.steps.contains { $0.turnsOn == true && light.channelIDs.contains($0.channelID) }
            }) {
                plan.kept.append(.init(id: "\(unseen.id) \(light.id)", name: unseen.name, why: String(localized: "It turns on the \(light.name) too, and this app can’t see what starts it.")))
            }
        }
        // One that's another device's own comes along as an accent.
        for step in item.draft.steps where !lights.contains(where: { $0.channelIDs.contains(step.channelID) }) {
            if night.contains(step.channelID) {
                let name = vocabulary.target(step.channelID)?.name ?? ""
                plan.kept.append(.init(id: "night \(step.channelID)", name: name, why: String(localized: "A night light, so it’s in neither one.")))
                nightNames.append(name)
                continue
            }
            let chosen = choices.lightRoles[step.channelID]
            hasOwnSecondary = true
            add(step.channelID, vocabulary.target(step.channelID)?.name ?? "", [step], chosen.map { .init(role: $0, reason: .chosen) } ?? .init(role: .secondary, reason: .accent), isAutomated: true)
        }
        let mains = steps[.main] ?? [], seconds = steps[.secondary] ?? []
        // Someone who's moving lights about in the open row keeps it, and finds it again to move them back.
        // A kind picked in a light's popover (F41, U8) doesn't make one there's nothing to split in.
        // One that has only main lights has nothing to split (N4).
        let hasSecondary = plan.lights.contains { $0.role == .secondary && !$0.canLeaveOut }
        let isMoved = !tweak.roles.isEmpty || hasOwnMain && hasOwnSecondary && plan.lights.contains { choices.lightRoles[$0.id] != nil }
        // With too few days to tell which is the main one, it asks instead of leaving the row out.
        let isAsking = mains.isEmpty && hasSecondary && isUnsure
        guard !mains.isEmpty && hasSecondary || isMoved || isAsking else { return nil }

        // How dark: by the light sensor where there is one (S6), at the level it goes by already.
        let known = darkLevel(items)
        let dark: AutomationDraft.Condition
        if let known {
            let lux = tweak.lux ?? known.lux
            plan.lux = lux
            dark = .reading(sensorID: known.sensor, above: false, value: lux, orEqual: known.orEqual && lux == known.lux)
        } else { dark = .dark(true) }
        let rest = item.draft.conditions.filter { !$0.isHours && !Self.isLight($0) && !Self.isTelevision($0) }

        // The TV, or an earlier end where there's one it can't go by (F3l, O1). By the sun alone that would leave it
        // hardly any time.
        let televisions = (goesByTV ? vocabulary.televisions : []).map { AutomationDraft.Condition.television(id: $0.id, on: false) }
        // Without any TV the main ones run from First to Last Occupied where there are none, and the accents at any hour,
        // as now (F3l, O2, O3).
        let usesDay = !hasTV
        var hours = item.hours ?? (usesDay ? day(items) : nil)
        if hasOtherTV, known != nil, goesByTV, !lacks(.mainEnd) {
            let end = templateEnd
            let now = hours ?? SuggestionHours(from: TimeOfDay(hour: RoomDayUse.Rule.dayStart / 60, minute: 0), to: end)
            if hours == nil || now.from != end && now.minutes.contains(end.minutes) { hours = SuggestionHours(from: now.from, to: end) }
        }
        plan.hours = tweak.hours ?? hours
        plan.televisions = televisions.count

        // The new one goes first, so no light is without an automation in between (N10).
        new(.secondaryLights, item.draft.start, Self.between(item.hours) + (inDark ? [dark] : []) + rest, seconds, &plan)
        var draft = item.draft
        draft.steps = mains
        draft.conditions = Self.between(plan.hours) + [dark] + rest + televisions
        rename(&draft, item, to: .darkLights, &plan)
        if !nightNames.isEmpty {
            let who = Self.the(nightNames).inSentence
            plan.lines.append(.init(mark: .removes, text: nightNames.count == 1 ? String(localized: "Takes \(who) out, since it’s a night light") : String(localized: "Takes \(who) out, since they’re night lights")))
        }
        plan.changes = [.init(id: item.id, name: item.name, kind: .edit, draft: draft)]
        plan.basis = basis([item])

        plan.title = String(localized: "Split Main and Accent Lights")
        guard !mains.isEmpty, !seconds.isEmpty else {
            askForBoth(&plan, hasMain: !mains.isEmpty)
            if isAsking { plan.closed = String(localized: "Choose the room’s main light") }
            return plan
        }
        saySplit(&plan, by: draft.name, reasons)
        if !televisions.isEmpty {
            plan.notes = [String(localized: "The TV is checked only when someone comes in. Turning it on later leaves the light as it is.")]
        } else if hasOtherTV {
            if let end = plan.hours?.to, end != item.hours?.to {
                plan.notes = [String(localized: "This room has no TV in Apple Home, so after \(SuggestionText.time(end)) only the accent lights come on.")]
            }
        } else if let accents = plan.new {
            // When a visit gets only the accents, such as at night (F3l, O3).
            let only = Self.runs(accents.conditions).subtracting(Self.runs(draft.conditions))
            if !only.isEmpty { plan.notes = [String(localized: "From \(Self.texts(only)) only the accent lights come on.")] }
        }
        if usesDay, item.hours == nil, tweak.hours == nil { plan.notes.append(dayNote) }
        return plan
    }

    /// One of the two has no light yet, while someone's moving them about.
    func askForBoth(_ plan: inout StandardPlan, hasMain: Bool) {
        plan.problem = hasMain ? String(localized: "Make at least one light Accent.") : String(localized: "Make at least one light Main.")
        plan.say = [String(localized: "Tap Main or Accent beside a light to change what it’s for.")]
        (plan.lines, plan.new, plan.notes) = ([], nil, [])
    }

    /// When each of the two comes on, closed and open. `name`: the main lights' automation.
    func saySplit(_ plan: inout StandardPlan, by name: String, _ reasons: [LightRole.Reason]) {
        let mainNames = plan.lights.filter { $0.role == .main }.map(\.name), otherNames = plan.lights.filter { $0.role == .secondary }.map(\.name)
        let main = Self.the(mainNames), other = Self.the(otherNames), isOne = mainNames.count == 1, isOneOther = otherNames.count == 1
        let inDark = plan.secondaryInDark == true, hasTV = plan.televisions > 0
        plan.lines.append(.init(mark: .changes, text: String(localized: "\(name) turns on only \(main.inSentence)")))
        let first = isOne ? mainNames[0] : String(localized: "\(mainNames.count) lights"), second = isOneOther ? otherNames[0] : String(localized: "\(otherNames.count) others")
        plan.closed = inDark ? String(localized: "\(first) when it’s dark, \(second) too") : String(localized: "\(first) when it’s dark, \(second) any time")
        plan.say = [
            !hasTV ? (isOne ? String(localized: "\(main) comes on when it’s dark.") : String(localized: "\(main) come on when it’s dark."))
                : isOne ? String(localized: "\(main) comes on when it’s dark and the TV is off.") : String(localized: "\(main) come on when it’s dark and the TV is off."),
            inDark
                ? (!hasTV ? (isOneOther ? String(localized: "\(other) comes on when it’s dark too.") : String(localized: "\(other) come on when it’s dark too."))
                    : isOneOther ? String(localized: "\(other) comes on when it’s dark, TV or not.") : String(localized: "\(other) come on when it’s dark, TV or not."))
                : isOneOther ? String(localized: "\(other) comes on whenever someone comes in.") : String(localized: "\(other) come on whenever someone comes in."),
        ]
        if reasons.allSatisfy({ $0 == .usedInTheDark }) {
            plan.say.append(isOne ? String(localized: "\(main) is used here when it’s dark.") : String(localized: "\(main) are used here when it’s dark."))
        }
    }
}

nonisolated extension StandardKind {
    /// Whether the room has an automation for its secondary lights, and so one for its main ones.
    static func isSplit(_ automations: [RoomAutomation], in room: String, known: [String: StandardKind]) -> Bool {
        automations.contains { of($0.id, $0.draft, in: room, known: known) == .secondaryLights }
    }
}
