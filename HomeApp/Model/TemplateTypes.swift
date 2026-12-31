import Foundation

// F3.38, E8: the device types added to a template, as a suggestion in each room that has one. They go into the
// automation the part of the day has already, or the one a waiting row would make, and only without either one
// into one of their own. Never a second one for the same part.

nonisolated extension TemplatePart {
    /// How a device that was dismissed or left out there is kept; each part asks about it by itself.
    var ask: StandardAsk {
        switch self {
        case .occupied: .typeOccupied
        case .sunset: .typeSunset
        case .vacant: .typeVacant
        case .bedtime, .leaving: .typeBedtime
        }
    }

    /// The automation the room has for it.
    var kind: StandardKind {
        switch self {
        case .occupied: .occupied
        case .sunset: .dusk
        case .vacant: .vacant
        case .bedtime, .leaving: .lightsBedtime
        }
    }

    fileprivate var group: RoomAutomation.Group {
        switch self {
        case .occupied: .someoneHere
        case .vacant: .empty
        case .sunset, .bedtime, .leaving: .time
        }
    }
}

nonisolated extension StandardRoom {
    private struct Typed {
        var id: String
        var name: String
        var steps: [AutomationDraft.Step]
        var isPlug = false
        /// A light's, which can be picked on the row.
        var level: Int?
        var on: Bool { steps.first?.on == true }
    }

    /// The types' rows after the ones there are, or what they add to a waiting one. `dismissed`: those that were.
    func addTypes(to plans: inout [StandardPlan], _ tweaks: [StandardRow: StandardTweak], _ items: [Item], dismissed: Bool) {
        guard !templates.isUnedited, !isMotionRoom || isOutside else { return }
        for part in page.parts {
            let row = StandardRow.types(part)
            // One that would make the part's automation takes them along.
            if !dismissed, let index = plans.firstIndex(where: { $0.new != nil && $0.scene == nil && $0.row.setsUp == part.kind }) {
                let tweak = tweaks[plans[index].row] ?? StandardTweak(), set = Set(plans[index].lights.map(\.id) + (plans[index].new?.steps.map(\.channelID) ?? []))
                join(typed(part, items, tweak, dismissed: false).filter { device in !set.contains(device.id) && !device.steps.contains { set.contains($0.channelID) } }, part, tweak, items, &plans[index])
                continue
            }
            let tweak = dismissed ? StandardTweak() : tweaks[row] ?? StandardTweak(), devices = typed(part, items, tweak, dismissed: dismissed)
            guard !devices.isEmpty else { continue }
            guard let (item, isNew) = place(part, items) else { continue }
            // The lights at dusk would never be asked about once the part has one, so they come first, also while another
            // row holds theirs back or the recording isn't read yet.
            if isNew, !dismissed, part == .sunset, !isOutside, !lacks(.dusk), !choices.dismissed.contains(.dusk),
               use == nil || dusk(tweaks[.dusk] ?? StandardTweak(), items) != nil { continue }
            if let item, !dismissed {
                // Another row may change the same one first. The vacant one's says so by itself.
                guard !plans.contains(where: { ($0.row != .oneVacant || part == .vacant) && $0.mayChange(item.id) }) else { continue }
                if needsConverting(item) {
                    plans.append(move(item, items))
                    continue
                }
            }
            if let plan = typeRow(part, devices, into: isNew ? nil : item, tweak, items) { plans.append(plan) }
        }
    }

    // MARK: Which devices

    private func typed(_ part: TemplatePart, _ items: [Item], _ tweak: StandardTweak, dismissed: Bool) -> [Typed] {
        // Added, or one of the template's own that's turned on where it used to go off.
        let rules = page.types(in: part).filter(gains) + page.rules(in: part).filter { $0.values(on: page).contains(.turns) && !lacks($0) && edited($0, .turns) == 1 }
        guard !rules.isEmpty else { return [] }
        // Whatever the part does with one already is someone's choice.
        let set = Set(items.filter { $0.isInUse && starts($0, part) }.flatMap(\.draft.steps).map(\.channelID))
        return rules.flatMap { devices($0, tweak) }.filter { device in
            !device.steps.contains { set.contains($0.channelID) } && choices.leftAlone.contains(part.ask.key(device.id)) == dismissed
        }
    }

    private func devices(_ rule: TemplateRule, _ tweak: StandardTweak) -> [Typed] {
        let on = (edited(rule, .turns) ?? rule.usual(.turns, on: page)) == 1
        switch rule.device {
        case .light:
            return lights.filter { choices.lightRoles[$0.id] != .leftOut && !isAnothersOwn($0) }.map { light in
                let step = usual(light, on: on, tweak)
                return Typed(id: light.id, name: light.name, steps: [step], level: on ? step.level : nil)
            }
        case .fan:
            let speed = edited(rule, .speed) ?? rule.usual(.speed, on: page)
            return fans.map { fan in
                // To the nearest speed it has, never off.
                let target = vocabulary.target(fan.id), step = max(target?.levelStep ?? 1, 1)
                let level = rule == .fansOn && target?.hasLevel == true ? Int(min(max((Double(speed) / step).rounded(), 1) * step, 100)) : nil
                return Typed(id: fan.id, name: fan.name, steps: on ? [.init(channelID: fan.id, on: true, level: level)] : fan.services.map { .init(channelID: $0, on: false) })
            }
        case .humidifier: return targets(.humidifier).map { Typed(id: $0.id, name: $0.name, steps: [.init(channelID: $0.id, on: on)]) }
        // Only what the room shows as a plug: one shown as a light or a fan is that (F62).
        case .plug: return targets(.outlet).map { Typed(id: $0.id, name: $0.name, steps: [.init(channelID: $0.id, on: on)], isPlug: true) }
        case .purifier, .shade, .lock, .garage, .door, nil: return []
        }
    }

    private func starts(_ item: Item, _ part: TemplatePart) -> Bool {
        switch part {
        case .occupied: begins(item, true)
        case .vacant: begins(item, false)
        case .sunset: item.now.allStarts.contains { if case .sun(.sunset, _) = $0 { true } else { false } }
        case .bedtime, .leaving: item.now.allStarts.contains { if case .time(let time) = $0 { Self.isLockingUp(time) } else { false } }
        }
    }

    // MARK: Which automation

    /// The part's automation, or that it needs one. Nil where the one there is can't take them: one that's locked,
    /// paused, switched off or can't be read, or that shares the accent lights' scene, which would get them too.
    private func place(_ part: TemplatePart, _ items: [Item]) -> (item: Item?, isNew: Bool)? {
        switch part {
        case .occupied:
            guard sensorID != nil else { return nil }
            if let item = airOnes(items).first { return (item, false) }
            // One that sets more than lights as someone comes in is the part's own, though it can't take them: it's locked or paused.
            let lit = Set(lights.flatMap(\.channelIDs))
            guard !items.contains(where: { item in
                item.isInUse && item.kind != .secondaryLights && begins(item, true) && item.draft.conditions.allSatisfy { $0.isHours || $0.isBreak } && item.draft.steps.contains { !lit.contains($0.channelID) }
            }) else { return nil }
        case .vacant:
            guard let sensor = sensorID else { return nil }
            let all = items.filter { $0.isInUse && begins($0, false) }
            if let item = vacantOnes(items, sensor: sensor).first { return (item, false) }
            guard all.isEmpty else { return nil }
        case .sunset, .bedtime, .leaving:
            guard isOutside || sensorID != nil else { return nil }
            func canTake(_ item: Item) -> Bool { item.now.isEnabled && item.lock == .unlocked && item.now.sharedWith == nil && item.now.limits.isEmpty }
            if let item = items.first(where: { $0.kind == part.kind }) { return canTake(item) ? (item, false) : nil }
            // One made by hand, but for one that only moves shades or locks up.
            let moved = Set(vocabulary.targets.filter { $0.kind == .shade }.map(\.id))
            let own = items.filter { item in item.kind == nil && item.isInUse && starts(item, part) && item.now.securing.isEmpty && item.draft.steps.contains { !moved.contains($0.channelID) } }
            if let item = own.first(where: canTake) { return (item, false) }
            guard own.isEmpty else { return nil }
            // Before the earliest sunset nobody is up to turn them on for (F3m, M5).
            if part == .sunset, isBedroom, let bedtime = night.bedtime?.time, FanDay.since(BedroomDay.earliestSunset) >= FanDay.since(bedtime) { return nil }
        }
        return items.contains { $0.kind == part.kind } ? nil : (nil, true)
    }

    // MARK: The row

    private func include(_ devices: [Typed], _ part: TemplatePart, _ tweak: StandardTweak, _ plan: inout StandardPlan) -> [AutomationDraft.Step] {
        devices.reduce(into: []) { steps, device in
            // A plug can power anything, so it's only ever someone's choice.
            let isIncluded = tweak.lights[device.id] ?? !device.isPlug
            if isIncluded { steps += device.steps }
            if device.level != nil { plan.defaults.insert(device.id) }
            let text = !device.on ? String(localized: "\(device.name) off") : device.steps[0].level.map { String(localized: "\(device.name) at \($0)%") } ?? String(localized: "\(device.name) on")
            plan.lights.append(.init(id: device.id, name: device.name, isIncluded: isIncluded, text: text, level: device.level, part: part, isPlug: device.isPlug))
        }
    }

    private func join(_ devices: [Typed], _ part: TemplatePart, _ tweak: StandardTweak, _ items: [Item], _ plan: inout StandardPlan) {
        guard !devices.isEmpty else { return }
        let steps = include(devices, part, tweak, &plan)
        guard !steps.isEmpty, var draft = plan.new else { return }
        if let share = plan.share {
            // With more in it than the accent lights, it needs a scene of its own, with just the lights listed.
            let others = Set(devices.map(\.id)), listed = Set(plan.lights.filter { $0.isIncluded && !others.contains($0.id) }.map(\.id))
            let channels = listed.union(lights.filter { listed.contains($0.id) }.flatMap(\.channelIDs))
            draft.steps = draft.steps.filter { channels.contains($0.channelID) } + steps
            if let owner = items.first(where: { $0.id == share.ownerID }) { plan.say.removeAll { $0 == sharedLine(owner) } }
            (plan.share, plan.lines, plan.warnings) = (nil, plan.lines.filter { $0.mark != .adds && $0.mark != .changes }, [])
            new(part.kind, draft.start, draft.conditions, draft.steps, &plan)
        } else {
            draft.steps += steps
            plan.new = draft
        }
        let added = Set(devices.map(\.id)), what = SuggestionText.list(plan.lights.filter { added.contains($0.id) && $0.isIncluded }.map(\.text))
        plan.say.append(String(localized: "It also sets \(what)."))
        plan.closed = plan.closed.map { String(localized: "\($0), and sets \(what)") } ?? String(localized: "Also sets \(what)")
    }

    private func typeRow(_ part: TemplatePart, _ devices: [Typed], into item: Item?, _ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        var plan = plan(.types(part), part.group, tweak)
        let steps = include(devices, part, tweak, &plan), included = plan.lights.filter(\.isIncluded)
        var when = item?.hours
        if let item {
            if !steps.isEmpty {
                var draft = item.draft
                draft.steps += steps
                plan.changes = [.init(id: item.id, name: item.name, kind: .edit, draft: draft)]
                plan.lines = [.init(mark: .adds, text: String(localized: "Adds \(SuggestionText.list(included.map(\.text))) to \(item.name)"))]
            }
            plan.basis = basis([item])
        } else {
            plan.typeKind = part.kind
            plan.basis = basis(items.filter { $0.isInUse && starts($0, part) })
            switch part {
            case .occupied:
                guard let sensor = sensorID else { return nil }
                plan.hours = tweak.hours ?? day(items)
                if tweak.hours == nil { plan.notes.append(dayNote) }
                new(part.kind, .presence(sensorID: sensor, detected: true), Self.between(plan.hours), steps, &plan)
            case .vacant:
                guard let sensor = sensorID else { return nil }
                plan.hours = emptyHours(tweak, items)
                plan.problem = pastBedtime(plan.hours)
                plan.notes += emptyNote(tweak)
                new(part.kind, .presence(sensorID: sensor, detected: false), Self.between(plan.hours), steps, &plan)
            case .sunset:
                // Outdoors it's for the dark, whoever is there. Anywhere else for whoever is there already (F3g, S8).
                let someone = isOutside ? [] : sensorID.map { [AutomationDraft.Condition.someoneHere(sensorID: $0)] } ?? []
                let bedtime = isOutside || !isBedroom ? nil : night.bedtime
                new(part.kind, .sun(.sunset, offsetMinutes: 0), Self.between(bedtime == nil ? nil : day(items)) + someone, steps, &plan)
            case .bedtime, .leaving:
                // By the bedtime the locks go by (F3.32, L3).
                guard let bedtimes = lockBedtimes else { return nil }
                plan.bedtimes = bedtimes
                plan.bedroom = tweak.time == nil ? lockBedroom : nil
                plan.time = tweak.time ?? plan.bedroom?.time
                if let time = plan.time { new(part.kind, .time(time), [], steps, &plan) } else {
                    plan.problem = bedtimes.isEmpty ? String(localized: "Choose a time first.") : String(localized: "Choose a bedroom or a time first.")
                }
            }
            when = plan.hours
        }

        let shown = included.isEmpty ? plan.lights : included, isOn = devices.contains { $0.on }, isMixed = Set(devices.map(\.on)).count > 1
        let what = shown.count > 2 ? String(localized: "\(shown.count) Devices") : SuggestionText.list(shown.map(\.name))
        plan.title = switch part {
        case .occupied: isMixed ? String(localized: "Set \(what) When Occupied") : isOn ? String(localized: "Turn On \(what) When Occupied") : String(localized: "Turn Off \(what) When Occupied")
        case .vacant: isMixed ? String(localized: "Set \(what) When Vacant") : isOn ? String(localized: "Turn On \(what) When Vacant") : String(localized: "Turn Off \(what) When Vacant")
        case .sunset: isOn ? String(localized: "Turn On \(what) at Sunset") : String(localized: "Turn Off \(what) at Sunset")
        case .bedtime, .leaving: isOn ? String(localized: "Turn On \(what) at Bedtime") : String(localized: "Turn Off \(what) at Bedtime")
        }
        plan.closed = included.isEmpty ? nil : item == nil ? SuggestionText.list(included.map(\.text)) : plan.lines.first?.text
        let sets = SuggestionText.list(included.map(\.text))
        let say = switch part {
        case .occupied: String(localized: "When someone comes in, \(Self.hoursText(when)), it sets \(sets).")
        case .vacant: String(localized: "When the room is empty, \(Self.hoursText(when)), it sets \(sets).")
        // One that was there may have times and conditions of its own.
        case .sunset where item != nil, .bedtime where item != nil, .leaving where item != nil: String(localized: "When \(item?.name ?? "") runs, it also sets \(sets).")
        case .sunset: isOutside ? String(localized: "At sunset every day, it sets \(sets).") : String(localized: "At sunset, if the room is occupied, it sets \(sets).")
        case .bedtime, .leaving: plan.time.map { String(localized: "At \(SuggestionText.time($0)) every day, it sets \(sets).") } ?? String(localized: "At the time you choose, it sets \(sets).")
        }
        plan.say = [included.isEmpty ? String(localized: "Choose the devices under Devices.") : say]
        if devices.contains(where: \.isPlug) { plan.notes.append(String(localized: "A plug can power anything, so it’s added only if you choose it.")) }
        return plan
    }
}
