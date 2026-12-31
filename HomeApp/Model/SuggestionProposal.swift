import Foundation

// P4 - Suggest Changes: what the model may propose (S8), read back from its answer and dropped
// where it isn't possible or changes nothing (S9).

/// One change to one automation or scene.
nonisolated enum SuggestionChange: Equatable, Codable, Sendable {
    /// What a light is set to.
    struct Setting: Equatable, Codable, Sendable {
        var light: String
        var on: Bool
        var level: Int?
    }

    /// Set these lights in an automation there is.
    case add(automation: String, [Setting])
    /// Run only between these times; nil for any hour.
    case hours(automation: String, SuggestionHours?)
    case new(start: AutomationDraft.Start, hours: SuggestionHours?, [Setting])
    case turnOn(automation: String)
    case scene(String, [Setting])

    var automationID: String? {
        switch self {
        case .add(let id, _), .hours(let id, _), .turnOn(let id): id
        case .new, .scene: nil
        }
    }

    /// The hours it asks for; nil for any hour, or when it's not about them.
    var hours: SuggestionHours? {
        switch self {
        case .hours(_, let hours), .new(_, let hours, _): hours
        case .add, .turnOn, .scene: nil
        }
    }

    var settings: [Setting] {
        switch self {
        case .add(_, let settings), .new(_, _, let settings), .scene(_, let settings): settings
        case .hours, .turnOn: []
        }
    }
}

/// What changes in one automation or scene, for one card (T0a). The model's sentence isn't here:
/// Why is worked out from the facts (T0b), and Copy has the whole answer.
nonisolated struct SuggestionProposal: Equatable, Sendable {
    var changes: [SuggestionChange]
    /// What code did with it that the card has to say (R11).
    var notes: [String] = []
    /// The automation whose missed hours a new one is for (R11).
    var fills: String?
}

/// The model's answer, as `SuggestionSchema` shapes it. Everything's optional: what's missing is
/// dropped with a word about why, rather than failing the whole answer.
nonisolated struct SuggestionAnswer: Decodable, Sendable {
    struct Item: Decodable, Sendable {
        var changes: [Change]?
    }

    struct Between: Decodable, Sendable {
        var fromHour: Int?, fromMinute: Int?, toHour: Int?, toMinute: Int?
    }

    struct Change: Decodable, Sendable {
        var kind: String?
        var automation: String?
        var scene: String?
        var power: String?
        var level: Int?
        var anyHour: Bool?
        var between: Between?
        var start: String?
        var hour: Int?, minute: Int?, offsetMinutes: Int?, waitMinutes: Int?
    }

    var suggestions: [Item]?
}

nonisolated enum SuggestionReader {
    static let limit = 3

    struct Result: Equatable, Sendable {
        var proposals: [SuggestionProposal] = []
        /// What was left out, each with why.
        var dropped: [String] = []
        /// What code made of the answer: halves put together, longer hours turned into a new
        /// automation (R10, R11).
        var changed: [String] = []
    }

    /// Why a change is left out.
    private enum Drop: Error {
        case impossible(String)
        /// It's already so. The rest of the suggestion still stands.
        case nothing(String, SuggestionChange)
    }

    static func read(_ json: String, _ facts: SuggestionFacts) throws -> Result {
        let answer = try JSONDecoder().decode(SuggestionAnswer.self, from: Data(json.utf8))
        var result = Result(), items: [SuggestionShaping.Item] = []
        for item in answer.suggestions ?? [] {
            // `all` also has what's already so: "off" that changes nothing still contradicts "on".
            var changes: [SuggestionChange] = [], all: [SuggestionChange] = [], isPossible = true, nothing: [String] = []
            for change in item.changes ?? [] {
                do throws(Drop) {
                    let read = try read(change, facts)
                    if !changes.contains(read) { changes.append(read) }
                    all.append(read)
                } catch {
                    switch error {
                    case .impossible(let why):
                        isPossible = false
                        result.dropped.append(why)
                    case .nothing(let why, let change):
                        nothing.append(why)
                        all.append(change)
                    }
                }
            }
            if isPossible, let why = contradiction(all, facts) {
                isPossible = false
                result.dropped.append(why)
            }
            result.dropped += nothing
            // One part that can't be done, or that undoes another, would leave the rest saying something else.
            guard isPossible else { continue }
            let useful = changes.filter { concerns($0, changes, facts) }
            for change in changes where !useful.contains(change) {
                result.dropped.append("A change to \(name(change, facts)), which doesn't set \(facts.light.name).")
            }
            guard !useful.isEmpty else { continue }
            items.append(.init(changes: useful, facts))
        }
        // The limit is on what the model suggests: one that takes two automations is two cards (T0a).
        var count = 0
        for proposals in SuggestionShaping.shape(items, facts, &result) {
            let new = proposals.filter { proposal in !result.proposals.contains { $0.changes == proposal.changes } }
            if new.isEmpty {
                result.dropped.append("The same suggestion twice.")
            } else if count == limit {
                result.dropped.append("A suggestion past the first \(limit).")
            } else {
                count += 1
                result.proposals += new
            }
        }
        return result
    }

    /// Hours, or turning one on, only matter for an automation that sets the light, or would.
    private static func concerns(_ change: SuggestionChange, _ all: [SuggestionChange], _ facts: SuggestionFacts) -> Bool {
        switch change {
        case .add, .new, .scene: true
        case .hours(let id, _), .turnOn(let id):
            facts.automations.first { $0.id == id }.map { facts.step($0.draft.steps) != nil } ?? false
                || all.contains { !$0.settings.isEmpty && places($0, facts).contains(id) }
        }
    }

    /// The automations and scenes a change sets the light in: a scene's in every automation that runs it too.
    static func places(_ change: SuggestionChange, _ facts: SuggestionFacts) -> Set<String> {
        switch change {
        case .add(let id, _): Set([id, (facts.automations + facts.runners).first { $0.id == id }?.sharedWith].compactMap(\.self))
        case .scene(let id, _): Set(facts.scenes.first { $0.id == id }?.runBy ?? []).union([id])
        case .hours, .new, .turnOn: []
        }
    }

    /// Why a suggestion's own parts can't all be: the light set two ways in one automation or
    /// scene, or by two new ones that start and run together, or two sets of hours for one automation.
    private static func contradiction(_ changes: [SuggestionChange], _ facts: SuggestionFacts) -> String? {
        for (index, one) in changes.enumerated() {
            for two in changes.dropFirst(index + 1) {
                switch (one, two) {
                case (.hours(let id, let a), .hours(let other, let b)) where id == other && a != b:
                    return "A suggestion with two different sets of hours for \(name(one, facts))."
                case (.new(let start, let a, let ours), .new(let other, let b, let theirs)) where start == other && differ(ours, theirs)
                    && !(a?.minutes ?? SuggestionHours.allDay).isDisjoint(with: b?.minutes ?? SuggestionHours.allDay):
                    return "A suggestion with two new automations that start together and set \(facts.light.name) two ways."
                default:
                    guard differ(one.settings, two.settings), let place = places(one, facts).intersection(places(two, facts)).sorted().first else { continue }
                    let name = (facts.automations + facts.runners).first { $0.id == place }?.name ?? facts.scenes.first { $0.id == place }?.name
                    return "A suggestion that sets \(facts.light.name) two ways in \(name ?? "one automation")."
                }
            }
        }
        return nil
    }

    private static func differ(_ ours: [SuggestionChange.Setting], _ theirs: [SuggestionChange.Setting]) -> Bool {
        ours.contains { mine in theirs.contains { $0.light == mine.light && $0 != mine } }
    }

    private static func name(_ change: SuggestionChange, _ facts: SuggestionFacts) -> String {
        facts.automations.first { $0.id == change.automationID }?.name ?? "an automation"
    }

    private static func read(_ change: SuggestionAnswer.Change, _ facts: SuggestionFacts) throws(Drop) -> SuggestionChange {
        switch change.kind {
        case "addLight":
            let automation = try automation(change.automation, facts), setting = try setting(change, facts)
            var add = SuggestionChange.add(automation: automation.id, [setting])
            // Its actions are a scene's, which can only be changed as that scene.
            if let locked = automation.draft.lockedScene {
                let runs = facts.scenes.filter { $0.runBy.contains(automation.id) }
                guard let scene = runs.first(where: { $0.name == locked }) ?? runs.first else {
                    throw .impossible("A light added to \(automation.name), whose actions are the scene \(locked).")
                }
                add = .scene(scene.id, [setting])
            }
            if isSame(facts.step(automation.draft.steps), setting) {
                throw .nothing("\(automation.name) already sets \(facts.light.name) that way.", add)
            }
            return add
        case "changeHours":
            let automation = try automation(change.automation, facts)
            if automation.draft.isTimer { throw .impossible("\(automation.name) runs at a set time, so it can't have hours.") }
            switch automation.draft.start {
            case .time: throw .impossible("\(automation.name) starts at a set time, so hours wouldn't change when it runs.")
            // Never where a suggestion's hours come from (F3b, R17).
            case .power: throw .impossible("\(automation.name) starts when a device turns on or off, so its hours stay as they are.")
            case .lastPersonLeaves: throw .impossible("\(automation.name) starts when the last person leaves home, at any hour, so its hours stay as they are.")
            case .presence, .sun, .reading, .button, .unknown: break
            }
            let hours = change.anyHour == true ? nil : try hours(change.between)
            if change.anyHour != true, hours == nil { throw .impossible("New hours for \(automation.name) with no times.") }
            if hours == automation.hours || (hours?.minutes ?? SuggestionHours.allDay) == (automation.hours?.minutes ?? SuggestionHours.allDay) {
                throw .nothing("\(automation.name) already has those hours.", .hours(automation: automation.id, hours))
            }
            return .hours(automation: automation.id, hours)
        case "newAutomation":
            let setting = try setting(change, facts), start = try start(change, facts)
            var hours = try hours(change.between)
            if case .time(let time) = start, let own = hours {
                guard own.minutes.contains(time.minutes) else {
                    throw .impossible("A new automation at \(time.fixed) that may only run between \(own.from.fixed) and \(own.to.fixed).")
                }
                // Hours around a set time say nothing more.
                hours = nil
            }
            let new = SuggestionChange.new(start: start, hours: hours, [setting])
            if let same = facts.automations.first(where: { covers($0, start, hours) && isSame(facts.step($0.draft.steps), setting) }) {
                throw .nothing("\(same.name) already does that.", new)
            }
            return new
        case "turnOnAutomation":
            let automation = try automation(change.automation, facts)
            let turnOn = SuggestionChange.turnOn(automation: automation.id)
            if automation.isEnabled { throw .nothing("\(automation.name) is already on.", turnOn) }
            if automation.pausedUntil != nil { throw .nothing("\(automation.name) is only paused, and comes back on by itself.", turnOn) }
            return turnOn
        case "addToScene":
            guard let scene = facts.scenes.first(where: { $0.name == change.scene }) else {
                throw .impossible("A scene that isn't there: \(change.scene ?? "no name").")
            }
            let setting = try setting(change, facts)
            let add = SuggestionChange.scene(scene.id, [setting])
            if isSame(facts.step(scene.steps), setting) { throw .nothing("\(scene.name) already sets \(facts.light.name) that way.", add) }
            return add
        default:
            throw .impossible("A kind of change there isn't: \(change.kind ?? "none").")
        }
    }

    /// Whether an automation there is already runs whenever a new one would: on, started by the
    /// same thing, at all its hours, and kept from it by nothing else but a break someone made (F3f, X13),
    /// or a door the room's own Vacant waits for to be open (F3.37, K14): another one would turn the lights off behind it.
    static func covers(_ automation: SuggestionFacts.Automation, _ start: AutomationDraft.Start, _ hours: SuggestionHours?) -> Bool {
        guard automation.isInUse, automation.isReadable, automation.starts.contains(start), automation.limits.isEmpty,
              automation.draft.turnOffAfterMinutes == nil,
              automation.draft.conditions.allSatisfy({ $0.isHours || $0.isBreak || automation.waitsForDoor == true && $0.isOpenDoor }) else { return false }
        let minutes = SuggestionHours.minutes(automation.draft.conditions)
        if case .time(let time) = start { return minutes.contains(time.minutes) }
        return minutes.isSuperset(of: hours?.minutes ?? SuggestionHours.allDay)
    }

    private static func automation(_ name: String?, _ facts: SuggestionFacts) throws(Drop) -> SuggestionFacts.Automation {
        guard let automation = facts.automations.first(where: { $0.name == name }) else {
            throw .impossible("An automation that isn't there: \(name ?? "no name").")
        }
        if let why = automation.whyLeftAlone { throw .impossible("A change to \(automation.name), which \(why).") }
        return automation
    }

    private static func setting(_ change: SuggestionAnswer.Change, _ facts: SuggestionFacts) throws(Drop) -> SuggestionChange.Setting {
        let light = facts.light
        switch change.power {
        // A level with off says nothing more than off.
        case "off": return .init(light: light.id, on: false, level: nil)
        case "on":
            if let level = change.level {
                guard light.hasLevel else { throw .impossible("A brightness for \(light.name), which only turns on and off.") }
                guard (1...100).contains(level) else { throw .impossible("A brightness of \(level)% for \(light.name).") }
            }
            return .init(light: light.id, on: true, level: change.level)
        default: throw .impossible("\(light.name) neither on nor off.")
        }
    }

    private static func hours(_ between: SuggestionAnswer.Between?) throws(Drop) -> SuggestionHours? {
        guard let between else { return nil }
        guard let from = between.fromHour, let to = between.toHour else { throw .impossible("Hours with a time missing.") }
        let hours = SuggestionHours(from: TimeOfDay(hour: from, minute: between.fromMinute ?? 0), to: TimeOfDay(hour: to, minute: between.toMinute ?? 0))
        guard hours.isValid else { throw .impossible("Hours that aren't two different times of day.") }
        return hours
    }

    private static func start(_ change: SuggestionAnswer.Change, _ facts: SuggestionFacts) throws(Drop) -> AutomationDraft.Start {
        if let wait = change.waitMinutes, wait > 0 { throw .impossible("A wait of \(wait) minutes, which HomeKit can't do.") }
        switch change.start {
        case "roomEmpties", "someoneDetected":
            guard let sensor = facts.sensorID else { throw .impossible("A start from a sensor this room doesn't have.") }
            return .presence(sensorID: sensor, detected: change.start == "someoneDetected")
        case "time":
            let time = TimeOfDay(hour: change.hour ?? -1, minute: change.minute ?? 0)
            guard time.isValid else { throw .impossible("A start that isn't a time of day.") }
            return .time(time)
        case "sunrise", "sunset":
            let offset = change.offsetMinutes ?? 0
            guard abs(offset) <= AutomationChecks.sunOffsetLimit else { throw .impossible("A start more than 4 hours from the sun.") }
            return .sun(change.start == "sunrise" ? .sunrise : .sunset, offsetMinutes: offset)
        default: throw .impossible("A new automation with no start.")
        }
    }

    static func isSame(_ step: AutomationDraft.Step?, _ setting: SuggestionChange.Setting) -> Bool {
        guard let step, let on = step.turnsOn else { return false }
        return on == setting.on && (!on || setting.level == nil || setting.level == step.level)
    }
}

nonisolated extension AutomationDraft.Step {
    /// Whether it turns its device on or off; nil when it leaves the power alone.
    var turnsOn: Bool? {
        if let on { return on }
        return level.map { $0 > 0 }
    }
}
