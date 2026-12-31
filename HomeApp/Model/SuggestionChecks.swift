import Foundation

// P4 - Suggest Changes: what a suggestion would really do, worked out by code from the facts (S10).
// The home as it would be after the change is made up here and looked at; nothing is written.

/// One thing the checks found: a line in Copy (T3a).
nonisolated struct SuggestionCheck: Codable, Equatable, Sendable, Identifiable {
    /// False for what to think about first.
    var isGood: Bool
    var text: String
    var id: String { text }
}

/// A suggestion before it's a card: what changes in one automation or scene (T0a), and the lights
/// it's for. Several lights after they were joined (S1a).
nonisolated struct SuggestionPlan: Equatable, Sendable {
    var changes: [SuggestionChange]
    var facts: [SuggestionFacts]
    /// What code did with it that the card has to say (R11).
    var notes: [String] = []
    /// The automation whose missed hours a new one is for (R11).
    var fills: String?
    /// 1, 2 when a run made several that differ only by their hours; 0 for one of its own.
    var twin = 0

    var lights: [SuggestionLight] { facts.map(\.light) }
    var vocabulary: AutomationVocabulary { facts[0].vocabulary }

    /// Every light's automations, each once.
    var automations: [SuggestionFacts.Automation] {
        var seen: Set<String> = []
        return facts.flatMap(\.automations).filter { seen.insert($0.id).inserted }
    }

    /// With the ones that only run one of the scenes, and those that couldn't be read.
    private var everyAutomation: [SuggestionFacts.Automation] {
        var seen: Set<String> = []
        return (automations + facts.flatMap(\.runners) + facts.flatMap(\.unread)).filter { seen.insert($0.id).inserted }
    }

    /// The sensors that tell whether someone's in the room.
    var roomSensorIDs: Set<String> { facts.reduce(into: []) { $0.formUnion($1.roomSensorIDs) } }

    func automation(_ id: String?) -> SuggestionFacts.Automation? { automations.first { $0.id == id } }
    func scene(_ id: String) -> SuggestionFacts.Scene? { facts.lazy.flatMap(\.scenes).first { $0.id == id } }
    func light(_ id: String) -> SuggestionLight? { lights.first { $0.id == id } }

    // MARK: Joining (S1a)

    /// Suggestions that make the same kind of change to the same automation for different lights,
    /// as one, in the order they came.
    static func joined(_ plans: [SuggestionPlan]) -> [[SuggestionPlan]] {
        var groups: [[SuggestionPlan]] = []
        for plan in plans {
            if let index = groups.firstIndex(where: { group in
                group[0].keys == plan.keys && !group.contains { $0.lights.contains { plan.light($0.id) != nil } }
            }) {
                groups[index].append(plan)
            } else {
                groups.append([plan])
            }
        }
        return groups
    }

    static func merge(_ plans: [SuggestionPlan]) -> SuggestionPlan {
        plans.dropFirst().reduce(plans[0]) { whole, plan in
            SuggestionPlan(changes: whole.changes.map { change in
                guard let theirs = plan.changes.first(where: { key($0) == key(change) }) else { return change }
                return switch (change, theirs) {
                case (.add(let id, let mine), .add(_, let others)): .add(automation: id, mine + others)
                case (.new(let start, let hours, let mine), .new(_, _, let others)): .new(start: start, hours: hours, mine + others)
                case (.scene(let id, let mine), .scene(_, let others)): .scene(id, mine + others)
                // Hours that do for both lights; the checks look at what they come to.
                case (.hours(let id, let mine), .hours(_, let others)): .hours(automation: id, SuggestionHours.covering(mine, others))
                default: change
                }
            }, facts: whole.facts + plan.facts, notes: whole.notes + plan.notes.filter { !whole.notes.contains($0) },
                fills: whole.fills ?? plan.fills)
        }
    }

    /// What makes two changes the same kind to the same automation; a new one is the same when it
    /// starts and runs at the same times.
    private enum Key: Hashable {
        case add(String, on: Bool), hours(String), new(String, SuggestionHours?, on: Bool), turnOn(String), scene(String, on: Bool)
    }

    private var keys: Set<Key> { Set(changes.map(Self.key)) }

    private static func key(_ change: SuggestionChange) -> Key {
        let on = change.settings.first?.on ?? false
        return switch change {
        case .add(let id, _): .add(id, on: on)
        case .hours(let id, _): .hours(id)
        case .new(let start, let hours, _): .new("\(start)", hours, on: on)
        case .turnOn(let id): .turnOn(id)
        case .scene(let id, _): .scene(id, on: on)
        }
    }

    // MARK: The home after it

    struct After: Equatable, Sendable {
        var id: String?
        var name: String
        /// On, or paused here and back on by itself.
        var isInUse: Bool
        var isPaused = false
        var isReadable = true
        var starts: [AutomationDraft.Start]
        var conditions: [AutomationDraft.Condition]
        /// What Home keeps it to besides its conditions.
        var limits: [String] = []
        /// What it sets, by service, and what else, by name.
        var steps: [AutomationDraft.Step]
        var alsoSets: [HomeAutomations.Other] = []
        var securing: [HomeAutomations.Securing] = []
        /// Parts this app can't read.
        var hasUnread = false
        var turnOffAfter: Int?
        /// The minutes it didn't run in before; nil when its hours aren't changed.
        var newMinutes: Set<Int>?
        var isTurnedOn = false
        var isChanged = false

        var minutes: Set<Int> { SuggestionHours.minutes(conditions) }

        func turns(_ light: SuggestionLight, on: Bool) -> Bool { steps.contains { light.channelIDs.contains($0.channelID) && $0.turnsOn == on } }

        /// Whether it can start between 10 PM and 6 AM without anyone pressing anything. One that
        /// follows the sun can, in part of the year.
        var runsOvernight: Bool {
            starts.contains { start in
                switch start {
                case .button: false
                case .time(let time): SuggestionNight.minutes.contains(time.minutes)
                case .sun, .presence, .reading, .power, .lastPersonLeaves, .unknown: !minutes.isDisjoint(with: SuggestionNight.minutes)
                }
            }
        }
    }

    /// The lights it would turn on as someone comes in, or off as the room empties: what tells
    /// which cards go together (T0c).
    func turned(on: Bool) -> Set<String> {
        let changed = after.filter { $0.isChanged && $0.newMinutes?.isEmpty != true }, sensors = roomSensorIDs
        return Set(lights.filter { light in
            changed.contains { automation in
                automation.turns(light, on: on) && automation.starts.contains { on ? $0.isSomeoneHere(sensors) : $0.isEmpty(sensors) }
            }
        }.map(\.id))
    }

    /// The other automation that runs its scene (F3o).
    private func partner(of id: String) -> SuggestionFacts.Automation? {
        everyAutomation.first { $0.id == id }?.sharedWith.flatMap { other in everyAutomation.first { $0.id == other } }
    }

    var after: [After] {
        var all = everyAutomation.map { automation in
            After(id: automation.id, name: automation.name, isInUse: automation.isInUse, isPaused: !automation.isEnabled && automation.isInUse,
                  isReadable: automation.isReadable, starts: automation.starts, conditions: automation.draft.conditions, limits: automation.limits,
                  steps: automation.draft.steps, alsoSets: automation.alsoSets,
                  securing: automation.securing, hasUnread: automation.hasUnread,
                  turnOffAfter: automation.draft.turnOffAfterMinutes)
        }
        func set(_ settings: [SuggestionChange.Setting], in steps: inout [AutomationDraft.Step]) {
            for setting in settings {
                guard let light = light(setting.light) else { continue }
                steps.removeAll { light.channelIDs.contains($0.channelID) }
                steps.append(.init(channelID: light.id, on: setting.on, level: setting.level))
            }
        }
        /// The automations that run a scene it changes.
        var throughScene: Set<String> = []
        for change in changes {
            switch change {
            case .new(let start, let hours, let settings):
                var new = After(id: nil, name: SuggestionText.newName(self, start, settings), isInUse: true, starts: [start],
                                conditions: hours.map { [.between($0.from, $0.to)] } ?? [], steps: [], isChanged: true)
                set(settings, in: &new.steps)
                all.append(new)
            case .scene(let id, let settings):
                let runBy = Set(scene(id)?.runBy ?? [])
                for index in all.indices where all[index].id.map(runBy.contains) == true { set(settings, in: &all[index].steps) }
                throughScene.formUnion(runBy)
            case .add(let id, _), .hours(let id, _), .turnOn(let id):
                guard let index = all.firstIndex(where: { $0.id == id }) else { continue }
                all[index].isChanged = true
                switch change {
                case .add(_, let settings):
                    set(settings, in: &all[index].steps)
                    if let other = partner(of: id), let index = all.firstIndex(where: { $0.id == other.id }) {
                        set(settings, in: &all[index].steps)
                        throughScene.insert(other.id)
                    }
                case .hours(_, let hours):
                    let before = all[index].minutes
                    all[index].conditions.removeAll { if case .between = $0 { true } else { false } }
                    if let hours { all[index].conditions.append(.between(hours.from, hours.to)) }
                    all[index].newMinutes = all[index].minutes.subtracting(before)
                case .turnOn:
                    all[index].isInUse = true
                    all[index].isTurnedOn = true
                case .new, .scene: break
                }
            }
        }
        // One that's off isn't changed by its scene in any way that shows; the scene still works by hand.
        for index in all.indices where all[index].isInUse && all[index].id.map(throughScene.contains) == true { all[index].isChanged = true }
        return all
    }
}

nonisolated extension SuggestionPlan {
    /// The name of an automation in use that turns this light off as the room empties.
    func turnsOffNow(_ light: SuggestionLight) -> String? {
        let sensors = roomSensorIDs
        return automations.first { automation in
            automation.isInUse && automation.isReadable && automation.starts.contains { $0.isEmpty(sensors) }
                && automation.draft.steps.contains { light.channelIDs.contains($0.channelID) && $0.turnsOn == false }
        }?.name
    }

    /// What else one of its automations sets: this room's devices by name, each lock and door
    /// wherever it is, and how many elsewhere (R2).
    func others(_ automation: After) -> [String] {
        let own = Set(lights.flatMap(\.channelIDs)), here = facts.reduce(into: Set<String>()) { $0.formUnion($1.roomChannels) }
        let steps = automation.steps.filter { !own.contains($0.channelID) && $0.secured == nil }, elsewhere = SuggestionFacts.elsewhere(steps, automation.alsoSets, here: here)
        return steps.filter { here.contains($0.channelID) }.map { AutomationText.step($0, vocabulary) }
            + automation.alsoSets.filter { here.contains($0.serviceID) }.map(\.text) + automation.securing.map(\.text)
            + (elsewhere > 0 ? [SuggestionFacts.devicesElsewhere(elsewhere)] : [])
    }

    /// What there is to know before making it, behind the card's warning symbol (T3a): the same
    /// start and end, a light that comes on while someone may be asleep, and what else an automation does once it's on.
    /// Turning lights off overnight isn't one.
    var cautions: [String] {
        var cautions: [String] = []
        let isSameTime = changes.contains { $0.hours?.isValid == false }
        if isSameTime { cautions.append(String(localized: "Start and end are the same time. Pick a later end.")) }
        let changed = after.filter(\.isChanged), own = Set(lights.flatMap(\.channelIDs))
        let isOnOvernight = changed.contains { automation in
            guard automation.runsOvernight else { return false }
            // New hours, or turning it on, go for everything it does; a light added to it only for that light.
            let isWhole = automation.isTurnedOn || automation.newMinutes != nil
            return automation.steps.contains { step in
                step.turnsOn == true && (own.contains(step.channelID) || isWhole && vocabulary.target(step.channelID)?.shown == .light)
            }
        }
        if isOnOvernight, !isSameTime { cautions.append(String(localized: "Someone may be asleep between \(SuggestionText.nightHours).")) }
        for case .add(let id, _) in changes {
            if let other = partner(of: id) { cautions.append(String(localized: "\(other.name) runs the same scene, so it changes too.")) }
        }
        for automation in changed where automation.isTurnedOn {
            let all = others(automation) + (automation.hasUnread ? [String(localized: "something this app can’t read")] : [])
            if !all.isEmpty { cautions.append(String(localized: "Turned on, \(automation.name) also sets: \(SuggestionText.list(all)).")) }
        }
        return cautions
    }
}

nonisolated enum SuggestionChecks {
    static func lines(_ plan: SuggestionPlan) -> [SuggestionCheck] {
        let after = plan.after, changed = after.filter(\.isChanged), sensors = plan.roomSensorIDs
        func turns(_ automation: SuggestionPlan.After, _ light: SuggestionLight, on: Bool) -> Bool { automation.turns(light, on: on) }
        // The lights it turns off, by an automation or a scene it changes.
        let off = plan.lights.filter { light in
            changed.contains { turns($0, light, on: false) }
                || plan.changes.contains { if case .scene(_, let settings) = $0 { settings.contains { $0.light == light.id && !$0.on } } else { false } }
        }
        // Those in use that may do more than this app can see.
        let unread = after.filter { $0.isInUse && (!$0.isReadable || $0.hasUnread) }
        var lines: [SuggestionCheck] = []
        func add(_ isGood: Bool, _ text: String) {
            if !lines.contains(where: { $0.text == text }) { lines.append(SuggestionCheck(isGood: isGood, text: text)) }
        }
        func good(_ text: String) { add(true, text) }
        func warn(_ text: String) { add(false, text) }

        // 1. Back on once it's off: for sure only by one that starts whenever someone comes in.
        let backOn = off.map { light in after.filter { $0.isInUse && $0.isReadable && turns($0, light, on: true) } }
        func isSure(_ automation: SuggestionPlan.After) -> Bool {
            automation.starts.contains { $0.isSomeoneHere(sensors) } && SuggestionText.limits(automation, plan.vocabulary).isEmpty
        }
        var said: [[SuggestionPlan.After]] = []
        for automations in backOn where !said.contains(automations) {
            said.append(automations)
            let names = SuggestionText.list(zip(off, backOn).filter { $1 == automations }.map(\.0.name))
            if let sure = automations.first(where: isSure) {
                good(String(localized: "\(sure.name) turns \(names) back on, \(SuggestionText.when(sure, plan.vocabulary))."))
            } else if let only = automations.first, automations.count == 1 {
                warn(String(localized: "Only \(only.name) turns \(names) back on, \(SuggestionText.when(only, plan.vocabulary))."))
            } else if !automations.isEmpty {
                let each = automations.map { "\($0.name), \(SuggestionText.when($0, plan.vocabulary))" }.joined(separator: "; ")
                warn(String(localized: "Only these turn \(names) back on: \(each)."))
            } else {
                warn(unread.isEmpty ? String(localized: "Nothing turns \(names) back on. You’d do it by hand.")
                    : String(localized: "Nothing this app can read turns \(names) back on."))
            }
        }

        // 2. What else runs in the new hours, or at all once it's on.
        for automation in changed where automation.isTurnedOn || automation.newMinutes != nil {
            let name = automation.name
            guard automation.isTurnedOn || automation.newMinutes?.isEmpty == false else {
                good(String(localized: "\(name) runs at fewer hours than now."))
                continue
            }
            let others = plan.others(automation)
            // Locking and closing are fine (R9).
            let isOnlySecuring = !automation.securing.isEmpty && others.count == automation.securing.count && automation.securing.allSatisfy { $0.isSecured == true }
            if isOnlySecuring, !automation.hasUnread {
                good(automation.isTurnedOn ? String(localized: "Turned on, \(name) also sets: \(SuggestionText.list(others)).")
                    : String(localized: "In its new hours \(name) also sets: \(SuggestionText.list(others))."))
                continue
            }
            let all = SuggestionText.list(others + (automation.hasUnread ? [String(localized: "something this app can’t read")] : []))
            switch (automation.isTurnedOn, others.isEmpty, automation.hasUnread) {
            case (false, true, false): good(String(localized: "\(name) does nothing else in its new hours."))
            case (true, true, false): good(String(localized: "Turned on, \(name) does nothing else."))
            case (false, true, true): warn(String(localized: "In its new hours \(name) also does something this app can’t read."))
            case (true, true, true): warn(String(localized: "Turned on, \(name) also does something this app can’t read."))
            case (false, false, _): warn(String(localized: "In its new hours \(name) also sets: \(all)."))
            case (true, false, _): warn(String(localized: "Turned on, \(name) also sets: \(all)."))
            }
        }

        // What it already locks and closes, where only the light is added (R9).
        func already(_ name: String, _ securing: [HomeAutomations.Securing]) {
            guard !securing.isEmpty else { return }
            add(securing.allSatisfy { $0.isSecured == true }, String(localized: "\(name) already sets: \(SuggestionText.list(securing.map(\.text)))."))
        }
        for automation in changed where !automation.isTurnedOn && automation.newMinutes == nil { already(automation.name, automation.securing) }
        for case .scene(let id, _) in plan.changes { if let scene = plan.scene(id) { already(scene.name, scene.securing) } }

        for automation in changed {
            // 3. Off with someone asleep.
            if off.contains(where: { turns(automation, $0, on: false) }) {
                switch night(automation) {
                case .no: good(String(localized: "\(automation.name) doesn’t turn anything off between \(SuggestionText.nightHours)."))
                case .yes(let text): warn(text)
                case .byHand: break
                }
            }
            let turnsOn = plan.lights.filter { turns(automation, $0, on: true) }, turnsOff = plan.lights.filter { turns(automation, $0, on: false) }
            // Turn Off After ends it, whichever way it went.
            if let minutes = automation.turnOffAfter {
                if !turnsOn.isEmpty {
                    warn(String(localized: "\(automation.name) turns \(SuggestionText.list(turnsOn.map(\.name))) off again after \(minutes) min, even with someone there."))
                }
                if !turnsOff.isEmpty {
                    warn(String(localized: "\(automation.name) has Turn Off After, so \(minutes) min later \(SuggestionText.list(turnsOff.map(\.name))) may go back to how it was."))
                }
            }
            if !turnsOn.isEmpty, automation.starts.contains(where: { $0.isEmpty(sensors) }) {
                warn(String(localized: "\(automation.name) turns \(SuggestionText.list(turnsOn.map(\.name))) on when the room empties, with no one there."))
            }
        }

        // 4. Another one that does the opposite.
        var opposed: Set<String> = []
        for automation in changed {
            for light in plan.lights {
                guard let on = automation.steps.first(where: { light.channelIDs.contains($0.channelID) })?.turnsOn else { continue }
                for other in after where other != automation && other.isInUse && other.isReadable && turns(other, light, on: !on) {
                    let together = AutomationChecks.excludeEachOther(automation.conditions, other.conditions) ? nil : Together(automation.starts, other.starts, sensors)
                    // Turning on whether or not anyone's there undoes one that turns off an empty room's lights.
                    let ignores = !on && automation.starts.contains { $0.isEmpty(sensors) } && other.starts.contains { $0.ignoresPeople(sensors) }
                    guard together != nil || ignores, opposed.insert("\(other.name) \(light.id)").inserted else { continue }
                    // What it does is the opposite of `on`.
                    let does = on ? String(localized: "\(other.name) turns \(light.name) off") : String(localized: "\(other.name) turns \(light.name) on")
                    switch together {
                    case .same: warn(String(localized: "\(does) at the same time."))
                    case .later(let minutes): warn(minutes > 0 ? String(localized: "\(does) \(minutes) min later.") : String(localized: "\(does) \(-minutes) min earlier."))
                    case .related: warn(String(localized: "\(does) \(SuggestionText.when(other, plan.vocabulary))."))
                    case nil: warn(String(localized: "\(does) \(SuggestionText.when(other, plan.vocabulary)), even with no one in the room."))
                    }
                }
            }
        }
        if opposed.isEmpty, changed.contains(where: { automation in plan.lights.contains { turns(automation, $0, on: true) || turns(automation, $0, on: false) } }) {
            if unread.isEmpty {
                good(String(localized: "No automation that’s on works against it."))
            } else {
                let names = unread.count > 2 ? String(localized: "\(unread.count) automations") : SuggestionText.list(unread.map(\.name))
                warn(String(localized: "No automation this app can read works against it, but it couldn’t read all of \(names)."))
            }
        }

        // Off and left off, it would change nothing.
        for automation in changed where !automation.isInUse {
            warn(String(localized: "\(automation.name) is turned off, so this does nothing until it’s on."))
        }
        for automation in changed where automation.isPaused {
            warn(String(localized: "\(automation.name) is paused, so this does nothing until it’s back on."))
        }
        return lines
    }

    /// How near two automations' starts are: the same moment, minutes apart, or the same kind of
    /// thing at a moment that can't be compared (another of the room's sensors, another reading).
    enum Together: Equatable {
        case same, related
        /// The second one, after the first; before it when negative.
        case later(Int)

        /// The nearest of any two of their starts; nil when they have nothing to do with each other.
        init?(_ ours: [AutomationDraft.Start], _ theirs: [AutomationDraft.Start], _ sensors: Set<String>) {
            let all = ours.flatMap { one in theirs.compactMap { Self.pair(one, $0, sensors) } }
            func rank(_ pair: Together) -> Int {
                switch pair {
                case .same: 0
                case .later(let minutes): abs(minutes)
                case .related: .max
                }
            }
            guard let nearest = all.min(by: { rank($0) < rank($1) }) else { return nil }
            self = nearest
        }

        private static func pair(_ one: AutomationDraft.Start, _ two: AutomationDraft.Start, _ sensors: Set<String>) -> Together? {
            func apart(_ minutes: Int) -> Together? { minutes == 0 ? .same : abs(minutes) <= 30 ? .later(minutes) : nil }
            switch (one, two) {
            case (.presence(let a, let here, _), .presence(let b, let there, _)):
                guard here == there else { return nil }
                return a == b ? .same : sensors.isSuperset(of: [a, b]) ? .related : nil
            // Across midnight too: 23:50 and 00:10 are 20 minutes apart.
            case (.time(let a), .time(let b)): return apart((b.minutes - a.minutes + 1440 + 720) % 1440 - 720)
            case (.sun(let a, let before), .sun(let b, let after)): return a == b ? apart(after - before) : nil
            case (.button, .button): return one == two ? .same : nil
            case (.reading(let a, let above, let x), .reading(let b, let below, let y)):
                return a == b && above == below ? (x == y ? .same : .related) : nil
            default: return nil
            }
        }
    }

    private enum Night { case no, byHand, yes(String) }

    /// By whichever of its starts is the worst.
    private static func night(_ automation: SuggestionPlan.After) -> Night {
        var worst = Night.byHand
        for start in automation.starts {
            switch night(automation, start) {
            case .yes(let text): return .yes(text)
            case .no: worst = .no
            case .byHand: break
            }
        }
        return worst
    }

    private static func night(_ automation: SuggestionPlan.After, _ start: AutomationDraft.Start) -> Night {
        let name = automation.name, isKeptToDay = automation.minutes.isDisjoint(with: SuggestionNight.minutes)
        switch start {
        case .button: return .byHand
        case .time(let time):
            return SuggestionNight.minutes.contains(time.minutes)
                ? .yes(String(localized: "\(name) turns off at \(SuggestionText.time(time)), even with someone asleep there.")) : .no
        case .sun:
            return isKeptToDay ? .no : .yes(String(localized: "\(name) follows the sun, so part of the year it can turn off with someone asleep there."))
        case .presence, .reading, .power, .lastPersonLeaves, .unknown:
            return isKeptToDay ? .no
                : .yes(String(localized: "It could turn off with someone asleep there: \(name) runs between \(SuggestionText.nightHours), when lying still can read as an empty room."))
        }
    }
}
