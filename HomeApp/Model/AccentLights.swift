import Foundation

// F42 - Accent Lights: the row that moves a light which is now an accent out of a split room's main
// automation (A6), and what was named Secondary Lights before, shown as Accent Lights (A1). Pure, like the
// other rows: `StandardSetMaker` writes it, all or nothing.

nonisolated extension StandardRoom {
    /// The accents the main lights' automation turns on, into the one for the accents, each as it sets them now.
    func moveAccents(_ tweak: StandardTweak, _ items: [Item], dismissed: Bool) -> StandardPlan? {
        let mains = items.filter { $0.kind == .darkLights && $0.isInUse }, accents = items.filter { $0.kind == .secondaryLights && $0.isInUse }
        guard !lacks(.accentLights), mains.count == 1, accents.count == 1, let main = mains.first, let accent = accents.first else { return nil }
        // A night light has a row of its own (F3k, L3).
        let night = nightChannels
        let all = lights.filter { light in
            !steps(main.draft, on: true, Set(light.channelIDs)).isEmpty && night.isDisjoint(with: light.channelIDs) && role(of: light, isAutomated: true).role == .secondary
        }
        guard !all.isEmpty else { return nil }
        // Both have to be this app's to change, and read in full.
        guard whyStays(main, []) == nil, whyStays(accent, Set(accent.draft.steps.map(\.channelID))) == nil,
              // A warning couldn't name a condition this app can't read (A12).
              [main, accent].allSatisfy({ $0.now.allStarts.count == 1 && !$0.now.hasUnread && $0.now.limits.isEmpty && !$0.draft.conditions.contains { if case .setInHome = $0 { true } else { false } } }),
              case .presence(let mine, true, _) = main.draft.start, case .presence(let its, true, _) = accent.draft.start, isSame(mine, its) else { return nil }
        var plan = plan(.moveAccents, .someoneHere, tweak), found: [SuggestionLight] = []
        for light in all {
            // Undo couldn't put that back.
            if steps(main.draft, on: true, Set(light.channelIDs)).contains(where: { $0.other != nil }) {
                plan.kept.append(.init(id: light.id, name: light.name, why: String(localized: "Left as it is, because this app can’t move part of what it’s set to.")))
            } else if accent.draft.steps.contains(where: { light.channelIDs.contains($0.channelID) && $0.turnsOn != true }) {
                plan.kept.append(.init(id: light.id, name: light.name, why: String(localized: "Left as it is, because the accent lights’ automation turns it off.")))
            } else if choices.leftAlone.contains(StandardAsk.accent.key(light.id)) == dismissed { found.append(light) }
        }
        // The main ones have to keep a main light: another accent, a night light or anything else isn't one.
        guard !found.isEmpty, lights.contains(where: { light in
            !steps(main.draft, on: true, Set(light.channelIDs)).isEmpty && night.isDisjoint(with: light.channelIDs) && role(of: light, isAutomated: true).role == .main
        }) else { return nil }
        var moved: [(light: SuggestionLight, text: String)] = [], added: [String] = [], changed: [(name: String, now: Int?, was: Int?)] = [], keepsLevel = true
        for light in found {
            let isIncluded = tweak.lights[light.id] ?? true, was = steps(main.draft, on: true, Set(light.channelIDs)).compactMap(\.level).first
            // One that's in the other already is set as that one has it from then on.
            let there = steps(accent.draft, on: true, Set(light.channelIDs)), level = there.isEmpty ? was : there.compactMap(\.level).first
            let text = level.map { String(localized: "\(light.name) at \($0)%") } ?? String(localized: "\(light.name) on")
            plan.lights.append(.init(id: light.id, name: light.name, isIncluded: isIncluded, text: text))
            guard isIncluded else { continue }
            moved.append((light, text))
            if level != was { keepsLevel = false }
            let now = steps(main.draft, on: true, Set(light.channelIDs))
            if !there.isEmpty, !(there.count == now.count && there.allSatisfy(now.contains)) { changed.append((light.name, level, was)) }
        }
        if !moved.isEmpty {
            // Into the other one first, so no light is without an automation in between.
            var draft = accent.draft
            let new = moved.filter { light, _ in !draft.steps.contains { light.channelIDs.contains($0.channelID) } }
            draft.steps += new.flatMap { light, _ in steps(main.draft, on: true, Set(light.channelIDs)) }
            added = new.map(\.light.name)
            if !new.isEmpty {
                plan.changes = [.init(id: accent.id, name: accent.name, kind: .edit, draft: draft)]
                plan.lines = [.init(mark: .adds, text: String(localized: "Adds \(SuggestionText.list(new.map(\.text))) to \(accent.name)"))]
            }
            plan.changes += takingOut(moved.map(\.light.channelIDs), on: true, of: [main])
            plan.lines.append(.init(mark: .removes, text: String(localized: "Takes \(Self.the(moved.map(\.light.name)).inSentence) out of \(main.name)")))
        }
        plan.basis = basis([main, accent])

        let names = moved.map(\.light.name), shown = names.isEmpty ? found.map(\.name) : names, isOne = shown.count == 1, who = Self.the(shown)
        plan.title = Self.moveTitle(shown)
        guard !names.isEmpty else {
            plan.say = [String(localized: "Choose the lights under Devices.")]
            return plan
        }
        // Said while the row is closed too, since its + makes it right away.
        plan.closed = String(localized: "\(SuggestionText.list(moved.map(\.text))), out of \(timelineName(main))")
        // What kept it off before and won't any more: the main ones wait for the dark or the TV (F3g, N2).
        let isDark = accent.draft.waitsForDark(vocabulary), byDay = !isDark && main.draft.waitsForDark(vocabulary)
        let withTV = main.draft.conditions.contains(where: Self.isTelevision) && !accent.draft.conditions.contains(where: Self.isTelevision)
        let comes = isOne ? String(localized: "With the accent lights it comes on") : String(localized: "With the accent lights they come on")
        plan.warnings = warnings(main, accent, moved: names, new: added, levels: changed, items)
        let whenOn: String? = switch (byDay, withTV) {
        case (true, true): String(localized: "\(comes) by day too, and whether or not the TV is on.")
        case (true, false): String(localized: "\(comes) by day too, not only when it’s dark.")
        case (false, true): isDark ? String(localized: "\(comes) when it’s dark, whether or not the TV is on.") : String(localized: "\(comes) whether or not the TV is on.")
        // The warnings say it.
        case (false, false): !plan.warnings.isEmpty ? nil : isDark ? String(localized: "\(comes) when it’s dark too.") : String(localized: "\(comes) whenever someone comes in.")
        }
        plan.say = [isOne ? String(localized: "\(who) is an accent light, but it comes on with the main lights.") : String(localized: "\(who) are accent lights, but they come on with the main lights.")]
        if let whenOn { plan.say.append(whenOn) }
        if keepsLevel { plan.say.append(isOne ? String(localized: "It keeps its brightness.") : String(localized: "They keep their brightness.")) }
        return plan
    }

    private static func moveTitle(_ names: [String]) -> String {
        let what = names.count > 2 ? String(localized: "\(names.count) Lights") : SuggestionText.list(names)
        return String(localized: "Move \(what) to Accent Lights")
    }

    /// Every difference in when the light comes on or goes off, and in what it's set to, as what changes for it
    /// (A10, A11). Not that it comes on by day, or whether or not the TV is on: that's how the two kinds differ
    /// (F3g, N2), and the row says it.
    /// `new`: those of `moved` that the accents' automation doesn't turn on yet. One that's in both comes on
    /// with the accents already, so it only loses what the main one gave it.
    private func warnings(_ main: Item, _ accent: Item, moved: [String], new: [String], levels: [(name: String, now: Int?, was: Int?)], _ items: [Item]) -> [String] {
        var all: [String] = [], last: [String] = []
        func add(_ names: [String], _ rest: (String) -> String) {
            guard !names.isEmpty else { return }
            all.append(rest(names != last ? Self.the(names) : names.count == 1 ? String(localized: "It") : String(localized: "They")))
            last = names
        }
        let mine = main.draft.conditions, its = accent.draft.conditions
        if case .presence(let was, _, _) = main.draft.start, case .presence(let now, _, _) = accent.draft.start, was != now {
            switch (startsFromMotion(main), startsFromMotion(accent)) {
            case (false, true): add(moved) { String(localized: "\($0) will come on when the sensor sees motion, not when it detects someone in the room.") }
            case (true, false): add(moved) { String(localized: "\($0) will come on when the sensor detects someone in the room, not when it sees motion.") }
            default: add(moved) { String(localized: "\($0) will come on by another sensor.") }
            }
        }
        warnHours(main, accent, moved: moved, new: new, items, add)
        warnDark(mine, its, moved: moved, add)

        func days(_ conditions: [AutomationDraft.Condition]) -> Set<Int> { conditions.reduce(Set(1...7)) { if case .days(let days) = $1 { $0.intersection(days) } else { $0 } } }
        func names(_ days: Set<Int>) -> String { SuggestionText.list(days.sorted().map { Calendar.current.weekdaySymbols[$0 - 1] }) }
        let more = days(its).subtracting(days(mine)), fewer = days(mine).subtracting(days(its))
        if !more.isEmpty { add(new) { String(localized: "\($0) will also come on on \(names(more)).") } }
        if !fewer.isEmpty { add(moved) { String(localized: "\($0) won’t come on on \(names(fewer)) anymore.") } }

        func door(_ id: String) -> String { vocabulary.contact(id)?.name ?? String(localized: "the door") }
        func tv(_ id: String) -> String { vocabulary.televisions.count > 1 ? vocabulary.television(id)?.name ?? String(localized: "the TV") : String(localized: "the TV") }
        let goesByTV = its.contains(where: Self.isTelevision)
        for condition in mine where !its.contains(condition) && !Self.isLightLevel(condition, vocabulary) {
            switch condition {
            case .between, .outside, .days, .setInHome: break
            case .television(let id, false): if goesByTV { add(new) { String(localized: "\($0) will also come on while \(tv(id)) is on.") } }
            case .television(let id, true): add(new) { String(localized: "\($0) will also come on while \(tv(id)) is off.") }
            case .contact(let id, let open): add(new) { open ? String(localized: "\($0) will also come on while \(door(id)) is closed.") : String(localized: "\($0) will also come on while \(door(id)) is open.") }
            case .anyoneHome(let isHome): add(new) { isHome ? String(localized: "\($0) will also come on when no one is home.") : String(localized: "\($0) will also come on when someone is home.") }
            case .dark: add(new) { String(localized: "\($0) will also come on after sunset.") }
            case .reading, .someoneHere, .vacant, .noMotion: add(new) { String(localized: "\($0) will come on whether or not \(AutomationText.condition(condition, vocabulary)).") }
            }
        }
        for condition in its where !mine.contains(condition) && !Self.isLightLevel(condition, vocabulary) {
            switch condition {
            case .between, .outside, .days, .setInHome: break
            case .television(let id, let on): add(moved) { on ? String(localized: "\($0) won’t come on while \(tv(id)) is off anymore.") : String(localized: "\($0) won’t come on while \(tv(id)) is on anymore.") }
            case .contact(let id, let open): add(moved) { open ? String(localized: "\($0) won’t come on while \(door(id)) is closed anymore.") : String(localized: "\($0) won’t come on while \(door(id)) is open anymore.") }
            case .anyoneHome(let isHome): add(moved) { isHome ? String(localized: "\($0) won’t come on when no one is home anymore.") : String(localized: "\($0) won’t come on when someone is home anymore.") }
            case .dark: add(moved) { String(localized: "\($0) won’t come on after sunset anymore.") }
            case .reading, .someoneHere, .vacant, .noMotion: add(moved) { String(localized: "\($0) will come on only if \(AutomationText.condition(condition, vocabulary)).") }
            }
        }

        for (name, now, was) in levels {
            if let now, let was, now != was { add([name]) { String(localized: "\($0) will come on at \(now)%, not \(was)%.") } } else { add([name]) { String(localized: "\($0) will be set as \(accent.name) has it.") } }
        }
        switch (main.draft.turnOffAfterMinutes, accent.draft.turnOffAfterMinutes) {
        case (let was?, nil): add(moved) { String(localized: "\($0) won’t turn off after \(was) minutes anymore.") }
        case (nil, let now?): add(new) { String(localized: "\($0) will turn off after \(now) minutes.") }
        case (let was?, let now?) where was != now: add(moved) { String(localized: "\($0) will turn off after \(now) minutes, not \(was).") }
        default: break
        }
        return all
    }

    /// The hours and the breaks, by the minutes of the day each automation runs.
    private func warnHours(_ main: Item, _ accent: Item, moved: [String], new: [String], _ items: [Item], _ add: ([String], (String) -> String) -> Void) {
        let mine = main.draft.conditions, its = accent.draft.conditions
        let mainHours = SuggestionHours.minutes(mine), accentHours = SuggestionHours.minutes(its), mainRuns = Self.runs(mine), accentRuns = Self.runs(its)
        let isDark = accent.draft.waitsForDark(vocabulary), sun = its.lazy.compactMap { if case .dark(let dark) = $0 { dark } else { nil } }.first
        /// When in the added hours, for one that waits for the dark or for daylight.
        func then(_ hours: String) -> String { isDark ? String(localized: "\(hours) when it’s dark") : sun == false ? String(localized: "\(hours) in daylight") : hours }

        let gained = accentRuns.subtracting(mainHours), lost = mainRuns.subtracting(accentHours), gains = SuggestionHours.stretches(gained), losses = SuggestionHours.stretches(lost)
        let isOne = mine.count(where: \.isHours) == 1
        if !gained.isEmpty {
            if isOne, let hours = main.hours, accentRuns == SuggestionHours.allDay {
                let anyTime = switch sun {
                case true?: String(localized: "any time from sunset to sunrise")
                case false?: String(localized: "any time from sunrise to sunset")
                case nil: then(String(localized: "at any hour"))
                }
                add(new) { String(localized: "\($0) won’t stop at \(SuggestionText.time(hours.to)) anymore, and can come on \(anyTime).") }
            } else if isOne, let hours = main.hours, gains.count == 1, let gain = gains.first, gain.from == hours.to {
                add(new) { String(localized: "\($0) won’t stop at \(SuggestionText.time(gain.from)) anymore.") }
                add(new) { String(localized: "\($0) will come on until \(then(SuggestionText.time(gain.to))).") }
            } else {
                add(new) { String(localized: "\($0) will also come on from \(then(Self.texts(gained))).") }
            }
        }
        if !lost.isEmpty {
            if mainHours == SuggestionHours.allDay {
                add(moved) { String(localized: "\($0) will come on only from \(Self.texts(accentHours)).") }
            } else if isOne, let hours = main.hours, losses.count == 1, let loss = losses.first, loss.to == hours.to, loss.from != hours.from {
                add(moved) { String(localized: "\($0) will stop at \(SuggestionText.time(loss.from)), not \(SuggestionText.time(loss.to)).") }
            } else {
                add(moved) { String(localized: "\($0) won’t come on from \(Self.texts(lost)) anymore.") }
            }
        }

        /// The break's name, where all of it changes; else its minutes that do.
        func pause(_ condition: AutomationDraft.Condition, in minutes: Set<Int>) -> String? {
            guard case .outside(let from, let to) = condition else { return nil }
            let gap = StandardBreak(label: "", from: from, to: to, stops: []), all = AutomationChecks.minutes(from, to), changes = all.intersection(minutes), name = label(gap.id, items)
            if changes.isEmpty { return nil }
            if changes != all { return String(localized: "from \(Self.texts(changes))") }
            return name == StandardBreak.usualLabel ? String(localized: "during the \(SuggestionText.hours(gap.hours)) break") : String(localized: "during \(name)")
        }
        for condition in mine where !its.contains(condition) {
            if let pause = pause(condition, in: mainHours.intersection(accentRuns)) { add(new) { String(localized: "\($0) will also come on \(pause).") } }
        }
        for condition in its where !mine.contains(condition) {
            if let pause = pause(condition, in: accentHours.intersection(mainRuns)) { add(moved) { String(localized: "\($0) won’t come on \(pause) anymore.") } }
        }
    }

    /// How dark it has to be. Without a wait there it comes on by day too, which the row says.
    private func warnDark(_ mine: [AutomationDraft.Condition], _ its: [AutomationDraft.Condition], moved: [String], _ add: ([String], (String) -> String) -> Void) {
        let was = mine.filter { Self.isLightLevel($0, vocabulary) }, now = its.filter { Self.isLightLevel($0, vocabulary) }
        guard !now.isEmpty, !(was.allSatisfy(now.contains) && now.allSatisfy(was.contains)) else { return }
        guard !was.isEmpty else { return add(moved) { String(localized: "\($0) won’t come on by day anymore, only when it’s dark.") } }
        if was.count == 1, now.count == 1, case .reading(let sensor, _, let old, let oldEqual) = was[0], case .reading(sensor, _, let level, let equal) = now[0] {
            let from = Self.darkText(old, oldEqual), to = Self.darkText(level, equal)
            return level > old || level == old && equal
                ? add(moved) { String(localized: "\($0) will come on when it’s lighter too: \(to), not \(from).") }
                : add(moved) { String(localized: "\($0) will come on only when it’s darker: \(to), not \(from).") }
        }
        // The sun against a light level, or two sensors: neither is always the darker one.
        func text(_ conditions: [AutomationDraft.Condition]) -> String {
            SuggestionText.list(conditions.map { condition in
                guard case .reading(let id, _, let value, let orEqual) = condition else { return String(localized: "from sunset to sunrise") }
                let level = Self.darkText(value, orEqual)
                return vocabulary.readings.count { $0.kind == .lightLevel } > 1 ? String(localized: "\(level) on \(vocabulary.sensor(id)?.name ?? "")") : level
            })
        }
        add(moved) { String(localized: "\($0) will come on \(text(now)), not \(text(was)).") }
    }

    private static func darkText(_ lux: Double, _ orEqual: Bool) -> String {
        let level = lux.formatted(.number.precision(.fractionLength(0...1)))
        return orEqual ? String(localized: "at or below \(level) lux") : String(localized: "below \(level) lux")
    }
}

// MARK: What was named Secondary Lights (A1)

/// An automation or a scene made before keeps its name in Apple Home, and is shown as Accent Lights here. Only
/// what's shown goes through these: what's written, saved and matched keeps the real name.
nonisolated enum AccentNames {
    private static let old = "Secondary Lights", new = "Accent Lights"

    /// "Den - Secondary Lights When Occupied" or "Den Secondary Lights", with the number either may have.
    static func shown(_ name: String) -> String {
        guard name.contains(old) else { return name }
        return automations(name).replacing(#/ Secondary Lights(?= \d+$|$)/#, with: " \(new)")
    }

    /// The same names within a sentence about this room.
    static func shown(_ text: String, in room: String) -> String {
        guard text.contains(old) else { return text }
        return automations(text).replacing("\(room) \(old)", with: "\(room) \(new)")
    }

    private static func automations(_ text: String) -> String { text.replacing(" - \(old) When Occupied", with: " - \(new) When Occupied") }
}

nonisolated extension StandardPlan {
    /// Its texts with the names as they're shown. Its drafts keep the real ones.
    var withShownNames: StandardPlan {
        func shown(_ text: String) -> String { AccentNames.shown(text, in: roomName) }
        var plan = self
        (plan.title, plan.subtitle, plan.closed, plan.problem) = (shown(title), shown(subtitle), closed.map(shown), problem.map(shown))
        (plan.say, plan.notes) = (say.map(shown), notes.map(shown))
        plan.warnings = warnings.map(shown)
        for index in plan.lines.indices { plan.lines[index].text = shown(plan.lines[index].text) }
        for index in plan.changes.indices { plan.changes[index].name = shown(plan.changes[index].name) }
        for index in plan.lights.indices { (plan.lights[index].name, plan.lights[index].text) = (shown(plan.lights[index].name), shown(plan.lights[index].text)) }
        for index in plan.kept.indices { (plan.kept[index].name, plan.kept[index].why) = (shown(plan.kept[index].name), shown(plan.kept[index].why)) }
        return plan
    }
}

nonisolated extension Suggestion {
    /// Its card's texts, the same way.
    var withShownNames: Suggestion {
        func shown(_ text: String) -> String { AccentNames.shown(text, in: room) }
        var new = self
        (new.title, new.subtitle, new.why, new.cautions) = (shown(title), shown(subtitle), why.map(shown), cautions.map(shown))
        for index in new.changes.indices { (new.changes[index].name, new.changes[index].lines) = (shown(new.changes[index].name), new.changes[index].lines.map(shown)) }
        for index in new.checks.indices { new.checks[index].text = shown(new.checks[index].text) }
        for index in new.bars.indices { (new.bars[index].label, new.bars[index].spoken) = (shown(new.bars[index].label), shown(new.bars[index].spoken)) }
        // One that says to look in the Home app has the name it has there.
        if let outcome, !outcome.isCareful { new.outcome?.lines = outcome.lines.map(shown) }
        return new
    }
}
