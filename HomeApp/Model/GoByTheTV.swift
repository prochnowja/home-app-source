import Foundation

// F3.21 - Main Lights Go by the TV: a room that was split before its TV was in Apple Home stops its main
// lights at a time. This row has them go by the TV instead, as a split with one does (F3g, N5). Pure, like
// the other rows: `StandardSetMaker` writes the one automation it changes. A bedroom's has a row of its own (B1
// to B7): its hours never stopped early, so only the condition goes in. The same in a shared room split without any
// TV, which gets one later (F3l, O6).

nonisolated extension StandardRoom {
    /// Every TV the room has in Apple Home, off (G5).
    private var televisionsOff: [AutomationDraft.Condition] { vocabulary.televisions.map { .television(id: $0.id, on: false) } }
    private var offText: String { vocabulary.televisions.count > 1 ? String(localized: "the TVs are off") : String(localized: "the TV is off") }

    /// "Only if the TV is off" into the main lights' automation, and the accent one's hours in place of its own.
    /// Nothing else in it changes, and the accent one isn't written.
    func goByTV(_ items: [Item], _ tweak: StandardTweak, dismissed: Bool) -> StandardPlan? {
        let televisions = televisionsOff
        let mains = items.filter { $0.kind == .darkLights && $0.isInUse }, accents = items.filter { $0.kind == .secondaryLights && $0.isInUse }
        guard !televisions.isEmpty, goesByTV, !lacks(.mainLights), mains.count == 1, accents.count == 1, let main = mains.first, let accent = accents.first,
              choices.leftAlone.contains(StandardAsk.tv.key(main.id)) == dismissed, !main.draft.conditions.contains(where: Self.isTelevision) else { return nil }
        // This app's to change, and the two halves of one split: the same sensor starts both.
        guard whyStays(main) == nil, [main, accent].allSatisfy({ $0.now.allStarts.count == 1 && $0.draft.conditions.count(where: \.isHours) <= 1 }),
              case .presence(let mine, true, _) = main.draft.start, case .presence(let its, true, _) = accent.draft.start, isSame(mine, its),
              let was = main.hours, was.isValid, accent.hours?.isValid != false, Self.stops(was, before: accent.hours, ends: mainEnds) else { return nil }

        var draft = main.draft
        draft.conditions = draft.conditions.compactMap { condition in condition.isHours ? accent.hours.map { .between($0.from, $0.to) } : condition } + televisions
        let before = Self.runs(main.draft.conditions), after = Self.runs(draft.conditions), added = after.subtracting(before), lost = before.subtracting(after)
        // Its own break can cover all there is to gain.
        guard !added.isEmpty else { return nil }

        var plan = plan(.goByTV, .someoneHere, tweak)
        plan.under = main.id
        // What dismissing it is kept by: it lists no lights.
        plan.waits = [main.id]
        plan.basis = basis([main, accent])
        plan.title = String(localized: "Go by the TV")
        let name = timelineName(main), end = SuggestionText.time(was.to)
        let names = main.draft.steps.filter { $0.turnsOn == true }.map { vocabulary.target($0.channelID)?.name ?? "" }.filter { !$0.isEmpty }
        let who = names.isEmpty ? name : Self.the(names), isOne = names.isEmpty ? main.draft.steps.count == 1 : names.count == 1
        let form = form(saving: draft, over: main)
        if let why = form == main.now.form ? whyApart(main, accent, draft, added) : String(localized: "Left as it is, because its break doesn’t fit the longer hours.") {
            plan.kept = [.init(id: main.id, name: main.name, why: why)]
            plan.closed = String(localized: "Left as it is")
            plan.problem = String(localized: "The main lights can’t take the accent lights’ hours.")
            plan.say = [isOne ? String(localized: "\(who) stops coming on at \(end), and could go by the TV instead.") : String(localized: "\(who) stop coming on at \(end), and could go by the TV instead.")]
            return plan
        }
        plan.changes = [.init(id: main.id, name: main.name, kind: .edit, draft: draft)]
        if !form.ids.isEmpty, let name = main.now.inTheWay { plan.problem = BreakNames.InTheWay(name: name).errorDescription }

        let isSeveral = televisions.count > 1, off = offText
        let hours = accent.hours.map { $0.from == was.from ? String(localized: "until \(SuggestionText.time($0.to))") : SuggestionText.hours($0) } ?? String(localized: "at any hour")
        // Said while the row is closed too, since its + makes it right away.
        plan.closed = String(localized: "\(name) only if \(off), \(hours)")
        let gains = Self.texts(added), first = draft.waitsForDark(vocabulary)
            ? (isOne ? String(localized: "\(who) comes on when it’s dark and \(off), \(hours).") : String(localized: "\(who) come on when it’s dark and \(off), \(hours)."))
            : isOne ? String(localized: "\(who) comes on when someone comes in and \(off), \(hours).") : String(localized: "\(who) come on when someone comes in and \(off), \(hours).")
        plan.say = [first, isOne ? String(localized: "Now it stops at \(end), so it will also come on from \(gains) while \(off).")
            : String(localized: "Now they stop at \(end), so they will also come on from \(gains) while \(off).")]
        if !lost.isEmpty { plan.say.append(isOne ? String(localized: "It no longer comes on from \(Self.texts(lost)).") : String(localized: "They no longer come on from \(Self.texts(lost)).")) }
        plan.notes = [isSeveral ? String(localized: "The TVs are checked only when someone comes in. Turning one on later leaves the light as it is.")
            : String(localized: "The TV is checked only when someone comes in. Turning it on later leaves the light as it is.")]
        // What else holds it, as it does now.
        let more = main.draft.conditions.filter { !$0.isHours && !Self.isLightLevel($0, vocabulary) }
        if !more.isEmpty { plan.notes.append(String(localized: "\(name) still runs only if \(SuggestionText.list(more.map(keptText))).")) }
        if let minutes = main.draft.turnOffAfterMinutes { plan.notes.append(String(localized: "\(name) still turns off after \(minutes) minutes.")) }

        plan.lines = [.init(mark: .adds, text: String(localized: "\(name): only if \(off)"))]
        if let new = accent.hours {
            if new.from != was.from { plan.lines.append(.init(mark: .changes, text: String(localized: "Starts at \(SuggestionText.time(new.from)), not \(SuggestionText.time(was.from))"))) }
            plan.lines.append(.init(mark: .removes, text: String(localized: "Takes out the \(end) end")))
        } else {
            plan.lines.append(.init(mark: .removes, text: String(localized: "Takes out the \(SuggestionText.time(was.from)) start and the \(end) end")))
        }
        return plan
    }

    /// Every minute of the day these let it run, its breaks taken out.
    static func runs(_ conditions: [AutomationDraft.Condition]) -> Set<Int> {
        conditions.reduce(SuggestionHours.minutes(conditions)) { left, condition in
            if case .outside(let from, let to) = condition { left.subtracting(AutomationChecks.minutes(from, to)) } else { left }
        }
    }

    static func texts(_ minutes: Set<Int>) -> String { SuggestionText.list(SuggestionHours.stretches(minutes).map { SuggestionText.hours($0) }) }

    /// Why the main lights can't take the accents' hours: something keeps the accents off, or turns them off,
    /// in those hours that wouldn't the main ones, or the row couldn't say when they'd come on.
    private func whyApart(_ main: Item, _ accent: Item, _ new: AutomationDraft, _ added: Set<Int>) -> String? {
        // A fan or a purifier never waits for a TV.
        if !onlyTurnsLightsOn(main) { return String(localized: "Left as it is, because it does more than turn on lights.") }
        // In the added hours it would turn that one off too.
        if main.draft.steps.contains(where: { $0.turnsOn != true }) { return String(localized: "Left as it is, because it also turns a light off.") }
        if main.draft.conditions.contains(where: { if case .setInHome = $0 { true } else { false } }) { return String(localized: "Left as it is, because it has a condition this app can’t read.") }
        if !main.now.limits.isEmpty { return String(localized: "Left as it is, because it has other conditions.") }
        if accent.draft.turnOffAfterMinutes != nil, accent.draft.turnOffAfterMinutes != main.draft.turnOffAfterMinutes {
            return String(localized: "Left as it is, because the accent lights’ automation has a Turn Off After.")
        }
        func days(_ draft: AutomationDraft) -> Set<Int>? { draft.conditions.lazy.compactMap { if case .days(let days) = $0 { days } else { nil } }.first }
        let mine = days(main.draft), its = days(accent.draft)
        if let its, !(mine ?? Set(1...7)).isSubset(of: its) { return String(localized: "Left as it is, because the accent lights run on other days.") }
        // After midnight it's another day, which the hours alone don't say.
        if mine != nil, SuggestionHours(new.conditions).map({ $0.from > $0.to && $0.to.minutes > 0 }) ?? true {
            return String(localized: "Left as it is, because it runs only on some days and the accent lights’ hours go past midnight.")
        }
        var isBreak = false
        let isOther = accent.draft.conditions.contains { condition in
            switch condition {
            case .between, .days: return false
            case .outside(let from, let to):
                if !AutomationChecks.minutes(from, to).isDisjoint(with: added) { isBreak = true }
                return false
            default: return !Self.isLightLevel(condition, vocabulary) && !new.conditions.contains(condition)
            }
        }
        if isBreak { return String(localized: "Left as it is, because the accent lights have a break then that it doesn’t.") }
        return isOther || !accent.now.limits.isEmpty ? String(localized: "Left as it is, because the accent lights’ automation has other conditions.") : nil
    }

    /// Whether a shared room's main lights have the hours a split without any TV gives them: the accents', or First to
    /// Last Occupied where those run at any hour. Taking the accents' would turn on every light at night (F3l, O6).
    private func keepsItsHours(_ main: Item, _ items: [Item]) -> Bool {
        let accents = items.filter { $0.kind == .secondaryLights && $0.isInUse }
        guard isShared, accents.count == 1, let accent = accents.first else { return false }
        return main.hours == accent.hours || accent.hours == nil && main.hours.map { !Self.stops($0, before: nil, ends: mainEnds) } == true
    }

    // MARK: In a bedroom (B1 to B6), and where the hours stay (F3l, O6)

    /// "Only if the TV is off" into the automation that turns a bedroom's lights on when it's dark, for all of them,
    /// or once they're split into the main lights' one. Its hours, breaks, door, light level and lights stay.
    func goByTVInBedroom(_ items: [Item], _ tweak: StandardTweak, dismissed: Bool) -> StandardPlan? {
        let televisions = televisionsOff, isSplit = hasSecondaryOne(items)
        // The room's own first, else the one with the most lights, as `darkOne` has it.
        let main = items.filter { item in
            item.isInUse && begins(item, true) && !lit(item).isEmpty && (isSplit ? item.kind == .darkLights : item.draft.waitsForDark(vocabulary))
        }.min { a, b in
            func rank(_ item: Item) -> (Int, Int, String, String) { (item.kind == .darkLights ? 0 : 1, -lit(item).count, item.name, item.id) }
            return rank(a) < rank(b)
        }
        guard !televisions.isEmpty, goesByTV, !lacks(.mainLights), let main, isBedroom || isSplit && keepsItsHours(main, items), choices.leftAlone.contains(StandardAsk.tv.key(main.id)) == dismissed,
              !main.draft.conditions.contains(where: Self.isTelevision), whyStays(main) == nil, main.now.allStarts.count == 1 else { return nil }
        var plan = plan(.goByTV, .someoneHere, tweak)
        plan.under = main.id
        plan.waits = [main.id]
        plan.basis = basis([main])
        plan.title = String(localized: "Go by the TV")
        let steps = lit(main), name = timelineName(main), mine = lights.filter { light in steps.contains { light.channelIDs.contains($0.channelID) } }
        let names = mine.map(\.name) + steps.filter { step in !mine.contains { $0.channelIDs.contains(step.channelID) } }.compactMap { vocabulary.target($0.channelID)?.name }
        let who = Self.the(names).inSentence

        // With the TV on the rest of what it does would stop too, such as the air.
        let why: String? = !onlyTurnsLightsOn(main) ? String(localized: "Left as it is, because it does more than turn on lights.")
            : main.draft.steps.contains { $0.turnsOn == false } ? String(localized: "Left as it is, because it also turns a light off.")
            : main.draft.steps.contains { $0.turnsOn == nil } ? String(localized: "Left as it is, because it does more than turn on lights.") : nil
        if let why {
            plan.kept = [.init(id: main.id, name: main.name, why: why)]
            plan.closed = String(localized: "Left as it is")
            plan.problem = String(localized: "\(name) can’t go by the TV as it is.")
            plan.say = [String(localized: "\(name) turns on \(who), whether or not the TV is on.")]
            return plan
        }
        var draft = main.draft
        draft.conditions += televisions
        // One that's two automations around a break stays two, each with the condition (B3).
        plan.changes = [.init(id: main.id, name: main.name, kind: .edit, draft: draft)]
        if !form(saving: draft, over: main).ids.isEmpty, let name = main.now.inTheWay { plan.problem = BreakNames.InTheWay(name: name).errorDescription }

        let still = stillComesOn(besides: main, unless: televisions), channels = Set(steps.map(\.channelID) + mine.flatMap(\.channelIDs))
        // Something else may turn these on, so only what this one does is said to stop.
        let isAlone = channels.isDisjoint(with: still.known + still.unsure.flatMap(\.on)), isSeveral = televisions.count > 1
        // Said while the row is closed too, since its + makes it right away.
        plan.closed = isAlone ? String(localized: "Only if \(offText): \(SuggestionText.list(names))") : String(localized: "\(name) only if \(offText): \(SuggestionText.list(names))")
        let isOn = isSeveral ? String(localized: "while a TV is on") : String(localized: "while the TV is on")
        let when = draft.waitsForDark(vocabulary) ? String(localized: "\(isOn), even when it’s dark") : isOn
        plan.say = [isAlone ? String(localized: "\(Self.the(names)) won’t come on when someone comes in \(when).") : String(localized: "\(name) won’t turn on \(who) when someone comes in \(when).")]
        if let rest = restText(still, besides: channels) { plan.say.append(rest) }
        plan.kept = still.unsure.compactMap { other in
            let shared = deviceNames(of: other.on.filter(channels.contains))
            return shared.isEmpty ? nil : .init(id: other.id, name: other.name, why: String(localized: "It turns on \(Self.the(shared).inSentence) too, and this app can’t see what starts it."))
        }
        let checked = switch (isSeveral, names.count == 1) {
        case (false, true): String(localized: "The TV is checked only when someone comes in. Turning it on later leaves the light as it is.")
        case (false, false): String(localized: "The TV is checked only when someone comes in. Turning it on later leaves the lights as they are.")
        case (true, true): String(localized: "The TVs are checked only when someone comes in. Turning one on later leaves the light as it is.")
        case (true, false): String(localized: "The TVs are checked only when someone comes in. Turning one on later leaves the lights as they are.")
        }
        plan.notes = [checked]
        plan.lines = [.init(mark: .adds, text: String(localized: "\(name): only if \(offText)"))]
        return plan
    }

    /// What else can come on in the room as someone comes in while a TV is on, by service.
    private struct StillOn {
        /// By an occupancy or motion sensor, whichever room's, or by one of those coming on.
        var known: [String] = []
        /// By an automation whose start this app can't see or read, which could be that.
        var unsure: [(id: String, name: String, on: [String])] = []
        /// Part of one can't be read, so nothing is said about the rest.
        var isBlind = false
    }

    /// `televisions`: one that has all of these to wait for doesn't run then either.
    private func stillComesOn(besides main: Item, unless televisions: [AutomationDraft.Condition]) -> StillOn {
        let own = Set(vocabulary.targets.map(\.id)).union(home.roomServiceIDs), sensors = Set(room.sensors.map(\.id)), listed = Set(room.automations.map(\.id))
        let all = home.automations.filter { ($0.isEnabled || $0.pausedUntil != nil) && $0.id != main.id && !televisions.allSatisfy($0.draft.conditions.contains) }
        var still = StillOn()
        // One the room lists and the home doesn't read, or the room can't.
        still.isBlind = room.automations.contains { automation in automation.isEnabled && (automation.draft == nil || !home.automations.contains { $0.id == automation.id }) }
        for automation in all {
            var comesIn = false, isHere = false, isUnsure = false
            for start in automation.allStarts {
                switch start {
                case .presence(let sensor, true, _): (comesIn, isHere) = (true, isHere || sensors.contains(sensor))
                case .unknown: isUnsure = true
                default: break
                }
            }
            guard comesIn || isUnsure else { continue }
            // What the room's own sensor does counts in any room.
            let on = automation.draft.steps.filter { $0.turnsOn == true && (isHere || own.contains($0.channelID)) }.map(\.channelID)
            if comesIn { still.known += on } else if !on.isEmpty { still.unsure.append((automation.id, automation.name, on)) }
            if isHere || listed.contains(automation.id), automation.hasUnread || automation.alsoSets.contains(where: { isHere || own.contains($0.serviceID) }) { still.isBlind = true }
        }
        // A light or a switch coming on can start another one.
        var isMore = true
        while isMore {
            isMore = false
            for automation in all where automation.allStarts.contains(where: { if case .power(let channel, true) = $0 { still.known.contains(channel) } else { false } }) {
                let on = automation.draft.steps.filter { $0.turnsOn == true && own.contains($0.channelID) && !still.known.contains($0.channelID) }.map(\.channelID)
                still.known += on
                if !on.isEmpty { isMore = true }
            }
        }
        return still
    }

    /// That nothing else comes on with the TV on, or no other light, or what still can: only what's certain (B5).
    private func restText(_ still: StillOn, besides channels: Set<String>) -> String? {
        func target(_ channel: String) -> AutomationVocabulary.Target? { vocabulary.target(channel) ?? home.vocabulary.target(channel) }
        let unsure = still.unsure.flatMap(\.on), all = still.known + unsure
        if still.isBlind || all.contains(where: { target($0) == nil }) { return nil }
        if all.isEmpty { return String(localized: "Nothing else comes on then either.") }
        if unsure.isEmpty { return String(localized: "Only \(Self.the(deviceNames(of: still.known)).inSentence) can still come on then.") }
        let isLight = all.contains { channel in !channels.contains(channel) && target(channel).map { ($0.shownAs ?? $0.kind) == .light } == true }
        return isLight ? nil : String(localized: "No other light comes on then either.")
    }

    /// Each device once, in the order the room has them.
    private func deviceNames(of channels: [String]) -> [String] {
        (vocabulary.targets + home.vocabulary.targets).filter { channels.contains($0.id) }.map(\.name).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}
