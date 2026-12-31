import Foundation

// F3.30 - Match the Template in Interior Rooms: which rooms those are, and the row that brings their lights to
// the values in `BedroomTemplate`. It only changes levels and light limits that are there already. Pure, like
// the other rows: `StandardSetMaker` writes it, all or nothing.

nonisolated extension StandardRoom {
    /// A room indoors that's no bedroom, without a TV to go by or a garage door (I1). A TV Apple Home doesn't have
    /// matters only where there's more than one light, since a single one can't be split by it.
    var isInterior: Bool {
        guard isShared || isMotionRoom, vocabulary.televisions.isEmpty, !room.fixtures.contains(where: { $0.kind == .garageDoor }) else { return false }
        return !hasOtherTV || mainLights.count == 1
    }

    // MARK: Switched off on purpose (I8)

    /// The lights that only a switched-off automation turned on as someone came in. It being off is a choice, so no
    /// row turns them on again. None in the other rooms, whose rows stay as they were (I2).
    func restingLights(_ items: [Item]) -> Set<String> {
        guard isInterior else { return [] }
        func on(_ isInUse: Bool) -> Set<String> { Set(items.filter { $0.isInUse == isInUse && begins($0, true) }.flatMap(\.draft.steps).filter { $0.turnsOn == true }.map(\.channelID)) }
        let off = on(false), now = on(true)
        return Set(lights.filter { !off.isDisjoint(with: $0.channelIDs) && now.isDisjoint(with: $0.channelIDs) }.map(\.id))
    }

    /// Its main lights are among those, and no other main light comes on by itself.
    func isMainResting(_ items: [Item]) -> Bool {
        let resting = restingLights(items)
        guard !resting.isEmpty else { return false }
        let mains = lights.filter { templateRole(of: $0, isAutomated: true).role == .main }
        return mains.contains { resting.contains($0.id) } && !mains.contains { light in
            items.contains { $0.isInUse && begins($0, true) && !steps($0.draft, on: true, Set(light.channelIDs)).isEmpty }
        }
    }

    // MARK: Match the Template (I3 to I9)

    func matchInterior(_ tweak: StandardTweak, _ items: [Item], dismissed: Bool) -> StandardPlan? {
        guard isInterior, !isSilent else { return nil }
        let fans = fanChannels, night = nightChannels
        /// The lights the template says something about: no night light, one that's left out or another device's own.
        func own(_ item: Item) -> [(light: SuggestionLight, dim: [AutomationDraft.Step])] {
            litLights(item.draft, fans).compactMap { lit in
                guard let light = lit.light, !isPart(light), night.isDisjoint(with: light.channelIDs), choices.lightRoles[light.id] != .leftOut, mayComeOn(light) else { return nil }
                return (light, lit.steps.filter { vocabulary.target($0.channelID)?.hasLevel == true })
            }
        }
        // Those for someone coming in, by any sensor of the room's, and the one at sunset (I3).
        let sensors = Set(room.sensors.filter { !$0.isCameras }.map(\.id)), used = items.filter { $0.isInUse && !own($0).isEmpty }
        let coming = used.filter { $0.now.allStarts.contains { if case .presence(let id, true, _) = $0 { sensors.contains(id) } else { false } } }
        let dusk = lacks(.dusk) ? nil : used.first { $0.kind == .dusk } ?? used.first { item in
            !coming.contains { $0.id == item.id } && item.now.allStarts.contains { if case .sun(.sunset, _) = $0 { true } else { false } }
        }
        let all = coming + [dusk].compactMap(\.self)
        guard !all.isEmpty else { return nil }

        var plan = plan(.matchTemplate, .someoneHere, tweak)
        /// What each one is from then on.
        var drafts: [String: AutomationDraft] = [:]
        /// Whether this can be changed there; one that can't is left as it is, with why. The one at dusk is locked only
        /// once someone locks it. A limit can change whoever made the scene, since what it does stays (I6).
        func canChange(_ item: Item, onlyLimit: Bool) -> Bool {
            var asked = item
            if item.kind == .dusk, choices.locks[item.id] != true {
                if item.lock == .locked { asked.lock = .unlocked }
                if item.hoursLock == .locked { asked.hoursLock = .unlocked }
            }
            guard let why = onlyLimit ? whyStays(asked) : whyStays(asked, Set(item.draft.steps.map(\.channelID))) else { return true }
            if !plan.kept.contains(where: { $0.id == item.id }) { plan.kept.append(.init(id: item.id, name: timelineName(item), why: why)) }
            return false
        }
        /// One difference, unless it was left on purpose (I10). Whether it's to be changed.
        func differs(_ id: String, _ name: String, _ text: String, level: Int? = nil, now: String? = nil) -> Bool {
            guard choices.leftAlone.contains(StandardAsk.template.key(id)) == dismissed else { return false }
            let isIncluded = tweak.lights[id] ?? true
            plan.lights.append(.init(id: id, name: name, isIncluded: isIncluded, text: text, level: level, now: now))
            return isIncluded
        }
        func isAlone(_ item: Item) -> Bool { !coming.contains { $0.id == item.now.sharedWith } }

        // How bright each light comes on, once for all that turn it on, and at dusk apart where that has a scene of its own (I4).
        for isDusk in [false, true] {
            var found: [(light: SuggestionLight, its: [(item: Item, dim: [AutomationDraft.Step])])] = []
            for item in isDusk ? [dusk].compactMap(\.self).filter(isAlone) : coming {
                for (light, dim) in own(item) where dim.contains(where: { !BedroomTemplate.isSame($0.level, templateLevel(for: light)) }) {
                    if let index = found.firstIndex(where: { $0.light.id == light.id }) { found[index].its.append((item, dim)) } else { found.append((light, [(item, dim)])) }
                }
            }
            for (light, its) in found {
                let its = its.filter { canChange($0.item, onlyLimit: false) }
                guard !its.isEmpty else { continue }
                let usual = templateLevel(for: light), id = (isDusk ? BedroomTemplate.Difference.dusk : .level).id(light.id), level = tweak.levels[id] ?? usual
                let levels = its.flatMap(\.dim).map(\.level).filter { !BedroomTemplate.isSame($0, usual) }
                let now = String(localized: "now \(SuggestionText.list((Set(levels.compactMap(\.self)).sorted().map { "\($0)%" }) + (levels.contains(nil) ? [String(localized: "on")] : [])))")
                let name = isDusk ? String(localized: "\(light.name) at dusk") : light.name
                guard differs(id, name, String(localized: "\(name) at \(level)%, \(now)"), level: level, now: now) else { continue }
                for (item, dim) in its {
                    var new = drafts[item.id] ?? item.draft
                    for index in new.steps.indices where dim.contains(where: { $0.channelID == new.steps[index].channelID }) { new.steps[index].level = level }
                    drafts[item.id] = new
                }
            }
        }

        // How dark it has to be, once for all that go by the same sensor. Never one where there's none (I5).
        var limits: [(sensor: String, its: [(item: Item, index: Int, lux: Double)])] = []
        for item in all {
            for (index, condition) in item.draft.conditions.enumerated() {
                guard case .reading(let sensor, false, let lux, _) = condition, vocabulary.sensor(sensor)?.kind == .lightLevel else { continue }
                if let known = limits.firstIndex(where: { $0.sensor == sensor }) { limits[known].its.append((item, index, lux)) } else { limits.append((sensor, [(item, index, lux)])) }
            }
        }
        func text(_ lux: Double) -> String { lux.formatted(.number.precision(.fractionLength(0))) }
        for (sensor, its) in lacks(.mainLights) ? [] : limits where its.contains(where: { !BedroomTemplate.isSame($0.lux, templateLux) }) {
            // One that can't change is said only where it differs.
            let its = its.filter { one in
                guard BedroomTemplate.isSame(one.lux, templateLux) else { return canChange(one.item, onlyLimit: true) }
                let kept = plan.kept
                defer { plan.kept = kept }
                return canChange(one.item, onlyLimit: true)
            }
            guard its.contains(where: { !BedroomTemplate.isSame($0.lux, templateLux) }) else { continue }
            let lux = tweak.lux ?? templateLux, now = Set(its.map(\.lux)).sorted().map(text)
            let values = now.enumerated().filter { $0.offset == 0 || now[$0.offset - 1] != $0.element }.map(\.element)
            guard differs(BedroomTemplate.Difference.lux.id(sensor), String(localized: "How dark"), String(localized: "Dark below \(text(lux)) lux, now \(SuggestionText.list(values))")) else { continue }
            plan.lux = lux
            for one in its where abs(one.lux - lux) >= 0.5 { drafts[one.item.id, default: one.item.draft].conditions[one.index] = .reading(sensorID: sensor, above: false, value: lux) }
        }
        guard !plan.lights.isEmpty else { return nil }

        // Two on one scene are asked for the same, so the second doesn't put back what the first changed.
        for item in all where drafts[item.id] != nil && drafts[item.id]?.steps == item.draft.steps {
            if let other = item.now.sharedWith.flatMap({ drafts[$0] }) { drafts[item.id]?.steps = other.steps }
        }
        plan.changes = all.compactMap { item in
            guard let draft = drafts[item.id], draft != item.draft else { return nil }
            return .init(id: item.id, name: item.name, kind: .edit, draft: draft)
        }
        plan.basis = basis(coming + [dusk].compactMap(\.self).filter { item in drafts[item.id] != nil || plan.lights.contains { $0.id.hasPrefix(BedroomTemplate.Difference.dusk.id("")) } })
        plan.title = String(localized: "Match the Template")
        plan.closed = plan.lights.count == 1 ? String(localized: "1 thing is different") : String(localized: "\(plan.lights.count) things are different")
        plan.say = [interiorText(Set(all.flatMap(own).filter { !$0.dim.isEmpty }.map { BedroomTemplate.isAccent(templateRole(of: $0.light, isAutomated: true).role) }), hasLimit: !limits.isEmpty && !lacks(.mainLights)),
                    String(localized: "These are different here. Everything else stays as it is.")]
        return plan
    }

    /// The template's values, for the lights and limits that come on by themselves here (I9). `areAccents`: whether there
    /// are accent lights among them, and main ones.
    private func interiorText(_ areAccents: Set<Bool>, hasLimit: Bool) -> String {
        let lux = templateLux.formatted(.number.precision(.fractionLength(0))), main = templateLevel(.main), accent = templateLevel(.secondary)
        return switch (areAccents.contains(false), areAccents.contains(true), hasLimit) {
        case (true, true, true): String(localized: "In this room, main lights come on at \(main)% when it’s darker than \(lux) lux, and accent lights at \(accent)%.")
        case (true, true, false): String(localized: "In this room, main lights come on at \(main)%, and accent lights at \(accent)%.")
        case (true, false, true): String(localized: "In this room, main lights come on at \(main)% when it’s darker than \(lux) lux.")
        case (true, false, false): String(localized: "In this room, main lights come on at \(main)%.")
        case (false, true, true): String(localized: "In this room, accent lights come on at \(accent)%, and dark is below \(lux) lux.")
        case (false, true, false): String(localized: "In this room, accent lights come on at \(accent)%.")
        case (false, false, _): String(localized: "In this room, dark is below \(lux) lux.")
        }
    }
}
