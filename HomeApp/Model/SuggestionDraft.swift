import Foundation

// P4 - Suggest Changes: a suggestion as it's tweaked and made (T0a to T9). `SuggestionDraft` is what
// its card is worked out from, `SuggestionReading` how an automation is compared with what it was,
// and `SuggestionOutcome` what came of making it. Nothing here writes to the home.

/// One automation's change, as it stands on its card, and the facts to check it by.
nonisolated struct SuggestionDraft: Codable, Equatable, Sendable {
    /// All about one automation or scene (T0a), for all its lights, as tweaked.
    var changes: [SuggestionChange]
    /// As the run suggested it.
    var suggested: [SuggestionChange]
    /// The lights whose squares are off (T1). All of them start out included.
    var leftOut: Set<String> = []
    var facts: [SuggestionFacts]
    var notes: [String]
    var fills: String?
    var twin: Int
    /// What a run knew and got, for the end of Copy (S16).
    var record: String
    /// HomeKit was asked just before writing, and making it would move the automation's actions
    /// into a scene, though the run couldn't tell (T7).
    var movesActions = false

    init(_ plan: SuggestionPlan, record: String) {
        changes = plan.changes
        suggested = plan.changes
        facts = plan.facts
        notes = plan.notes
        fills = plan.fills
        twin = plan.twin
        self.record = record
    }

    // MARK: What's included

    /// Each light can be left out (T0e): there are several, and each has a line of its own. New
    /// hours are the automation's, whichever light they're for.
    var hasSquares: Bool { facts.count > 1 && changes.contains { !$0.settings.isEmpty } }

    var included: [SuggestionLight] { facts.map(\.light).filter { !leftOut.contains($0.id) } }

    var wholePlan: SuggestionPlan { SuggestionPlan(changes: changes, facts: facts, notes: notes, fills: fills, twin: twin) }
    /// As the run suggested it, which is what Why is about.
    var suggestedPlan: SuggestionPlan { filtered(suggested) }
    /// The same, with every light it was about.
    var wholeSuggestion: SuggestionPlan { SuggestionPlan(changes: suggested, facts: facts, notes: notes, fills: fills, twin: twin) }
    /// What would be made now. With every light left out it's still about them all.
    var plan: SuggestionPlan { filtered(changes) }

    private func filtered(_ changes: [SuggestionChange]) -> SuggestionPlan {
        guard !included.isEmpty else { return SuggestionPlan(changes: changes, facts: facts, notes: notes, fills: fills, twin: twin) }
        func kept(_ settings: [SuggestionChange.Setting]) -> [SuggestionChange.Setting] { settings.filter { !leftOut.contains($0.light) } }
        return SuggestionPlan(changes: changes.map { $0.settingLights(kept) }, facts: facts.filter { !leftOut.contains($0.light.id) }, notes: notes, fills: fills, twin: twin)
    }

    var automationID: String? { changes.lazy.compactMap(\.automationID).first }
    /// The automation it changes, as the run read it, or as this app left it since.
    var automation: SuggestionFacts.Automation? { wholePlan.automation(automationID) }
    var isNew: Bool { changes.contains { if case .new = $0 { true } else { false } } }
    var isOnlyTurnedOn: Bool { changes.allSatisfy { if case .turnOn = $0 { true } else { false } } }

    /// What it's called: the automation, the scene, or what a new one would be.
    var name: String { SuggestionText.changes(plan).first?.name ?? "" }

    // MARK: Whether it can be made

    /// Why it can't be made here (T8), whatever is tweaked; nil when it can.
    var cannot: String? {
        if changes.contains(where: \.isScene) { return String(localized: "This changes a scene. Change it in the Home app.") }
        guard !isNew else { return nil }
        guard let automation else { return String(localized: "Change it in the Home app.") }
        if let scene = automation.draft.lockedScene { return String(localized: "Its actions are the scene \(scene). Change it in the Home app.") }
        return automation.isEditable ? nil : String(localized: "This automation has parts this app can’t change. Change it in the Home app.")
    }

    /// Whether the button is on: a light is included, start and end differ, and it still changes something.
    var isReady: Bool { cannot == nil && !included.isEmpty && !changes.contains { $0.hours?.isValid == false } && changesSomething }

    /// Open in Editor is only for what could be saved there: not a scene's, or one that has to be
    /// changed in Home (T8).
    var opensInEditor: Bool { cannot == nil && !included.isEmpty }

    /// Why the button is off, for VoiceOver.
    var whyNotReady: String? {
        guard !isReady, cannot == nil else { return nil }
        if included.isEmpty { return String(localized: "Include a light first") }
        if changes.contains(where: { $0.hours?.isValid == false }) { return String(localized: "Start and end are the same time") }
        return String(localized: "The automation does this already")
    }

    /// False once it's tweaked into what the automation does already.
    private var changesSomething: Bool {
        guard let automation else { return isNew }
        let plan = plan
        return plan.changes.contains { change in
            switch change {
            case .hours(_, let hours): hours != automation.hours
            case .add(_, let settings):
                settings.contains { setting in
                    guard let light = plan.light(setting.light) else { return false }
                    return !SuggestionReader.isSame(automation.draft.steps.first { light.channelIDs.contains($0.channelID) }, setting)
                }
            case .turnOn: !automation.isEnabled
            case .new, .scene: true
            }
        }
    }

    /// Making it would move a Home-made automation's actions into a scene (T7).
    var isMoving: Bool {
        !isNew && (movesActions || automation?.hasHomeActions == true && changes.contains { if case .add = $0 { true } else { false } })
    }

    /// What the card's warning symbol says (T3a). Nothing when there's no tap to warn about.
    var cautions: [String] {
        guard cannot == nil else { return [] }
        return plan.cautions + (isMoving ? [String(localized: "\(name) was made in the Home app. Changing it moves its actions into a scene of their own.")] : [])
    }

    var makeTitle: String { isNew ? String(localized: "Add Automation") : String(localized: "Make Change") }

    // MARK: Tweaks (T1, T2)

    mutating func include(_ light: String, _ isIncluded: Bool) {
        guard hasSquares, facts.contains(where: { $0.light.id == light }) else { return }
        if isIncluded { leftOut.remove(light) } else { leftOut.insert(light) }
    }

    /// Only hours the change has: a change at any hour stays so.
    mutating func set(_ hours: SuggestionHours) {
        changes = changes.map { change in
            switch change {
            case .hours(let id, _?): .hours(automation: id, hours)
            case .new(let start, _?, let settings): .new(start: start, hours: hours, settings)
            default: change
            }
        }
    }

    mutating func set(_ level: Int, for light: String) {
        changes = changes.map { change in
            change.settingLights { settings in
                settings.map { setting in
                    guard setting.light == light, setting.on, setting.level != nil else { return setting }
                    return .init(light: light, on: true, level: min(max(level, 1), 100))
                }
            }
        }
    }

    /// One light's own card, with what was tweaked on `whole`, the joined card it was part of.
    func tweaked(as whole: SuggestionDraft) -> SuggestionDraft {
        var draft = self
        // Hours for both lights may be longer than this one's: only a tweak counts.
        if let hours = whole.changes.lazy.compactMap(\.hours).first, hours != whole.suggested.lazy.compactMap(\.hours).first { draft.set(hours) }
        for setting in whole.changes.flatMap(\.settings) { if let level = setting.level { draft.set(level, for: setting.light) } }
        return draft
    }

    // MARK: As an automation

    /// The parts of an automation this change is about. Everything else in it stays as it is.
    var parts: SuggestionParts {
        let plan = plan, settings = plan.changes.flatMap(\.settings)
        return SuggestionParts(channelIDs: Set(settings.compactMap { plan.light($0.light) }.flatMap(\.channelIDs)),
                               hours: changes.contains { if case .hours = $0 { true } else { false } },
                               power: changes.contains { if case .turnOn = $0 { true } else { false } })
    }

    /// The automation with the change in it, for the saving or the editor there is. `now`: the
    /// automation as the room reads it, for one there already is.
    func automation(from now: AutomationDraft?) -> AutomationDraft? {
        let plan = plan
        var draft: AutomationDraft
        if case .new(let start, let hours, _)? = plan.changes.first {
            draft = AutomationDraft(name: name, start: start, conditions: hours.map { [.between($0.from, $0.to)] } ?? [])
        } else if let now {
            draft = now
        } else {
            return nil
        }
        for change in plan.changes {
            if case .hours(_, let hours) = change { draft.conditions = SuggestionParts.setting(hours, in: draft.conditions) }
            for setting in change.settings {
                guard let light = plan.light(setting.light) else { return nil }
                // Its own step keeps what else it sets there; a relay's becomes the light's.
                var step = draft.steps.first { $0.channelID == light.id } ?? .init(channelID: light.id)
                (step.on, step.level) = (setting.on, setting.on ? setting.level : nil)
                if !setting.on { step.color = nil }
                draft.steps = SuggestionParts.setting([step], for: Set(light.channelIDs), in: draft.steps)
            }
        }
        return draft
    }

    /// A new one is on once it's made; one there already is stays on or off, unless that's the change.
    func isOn(now: Bool) -> Bool { isNew || now || changes.contains { if case .turnOn = $0 { true } else { false } } }

    /// Whether `now` does what was asked for: how a make knows it took.
    func isMade(in now: SuggestionReading) -> Bool {
        let plan = plan
        return plan.changes.allSatisfy { change in
            let isSet = change.settings.allSatisfy { setting in
                guard let light = plan.light(setting.light),
                      let step = now.steps.first(where: { light.channelIDs.contains($0.channelID) }) else { return false }
                // HomeKit may round a level to what the light can do.
                return step.turnsOn == setting.on && (setting.level.map { abs($0 - (step.level ?? -100)) <= 2 } ?? true)
            }
            return switch change {
            case .add, .scene: isSet
            case .hours(_, let hours): now.hours == hours
            case .turnOn: now.isEnabled
            case .new(let start, let hours, _): isSet && now.hours == hours && now.starts == [start] && now.isEnabled
            }
        }
    }

    /// Whether what was asked for is all that's different from `old`, or all a new one does.
    /// Anything else is someone's own change, made while this was saved.
    func isJustThis(_ now: HomeAutomations.Automation, from old: HomeAutomations.Automation?) -> Bool {
        let reading = SuggestionReading(now), settings = plan.changes.flatMap(\.settings)
        guard isMade(in: reading) else { return false }
        guard let old else {
            return reading.steps.count == settings.count && reading.conditions.count == (reading.hours == nil ? 0 : 1) && reading.turnOffAfter == nil
                && reading.alsoSets.isEmpty && reading.securing.isEmpty && !reading.hasUnread && reading.unsupported.isEmpty
        }
        guard let draft = automation(from: old.draft) else { return false }
        var wanted = old
        wanted.draft = draft
        wanted.isEnabled = isOn(now: old.isEnabled)
        // The level as HomeKit rounded it, which `isMade` has looked at.
        for setting in settings where setting.level != nil {
            guard let light = plan.light(setting.light), let index = wanted.draft.steps.firstIndex(where: { light.channelIDs.contains($0.channelID) }),
                  let step = reading.steps.first(where: { light.channelIDs.contains($0.channelID) }) else { continue }
            wanted.draft.steps[index].level = step.level
        }
        return SuggestionReading(wanted) == reading
    }
}

nonisolated extension SuggestionChange {
    /// With its lights' settings changed.
    func settingLights(_ change: ([Setting]) -> [Setting]) -> SuggestionChange {
        switch self {
        case .add(let id, let settings): .add(automation: id, change(settings))
        case .new(let start, let hours, let settings): .new(start: start, hours: hours, change(settings))
        case .scene(let id, let settings): .scene(id, change(settings))
        case .hours, .turnOn: self
        }
    }
}

/// What one change touches in an automation: some lights, its hours, or whether it's on. Undo puts
/// back only these, and anything else that's different is someone else's.
nonisolated struct SuggestionParts: Codable, Equatable, Sendable {
    var channelIDs: Set<String> = []
    var hours = false
    var power = false

    static func setting(_ hours: SuggestionHours?, in conditions: [AutomationDraft.Condition]) -> [AutomationDraft.Condition] {
        func isHours(_ condition: AutomationDraft.Condition) -> Bool { if case .between = condition { true } else { false } }
        let index = conditions.firstIndex(where: isHours) ?? conditions.count
        var rest = conditions.filter { !isHours($0) }
        if let hours { rest.insert(.between(hours.from, hours.to), at: min(index, rest.count)) }
        return rest
    }

    /// With all the hours `before` had, in place of these.
    private static func puttingBackHours(_ conditions: [AutomationDraft.Condition], from before: [AutomationDraft.Condition]) -> [AutomationDraft.Condition] {
        let hours = before.filter { if case .between = $0 { true } else { false } }
        var rest = setting(nil, in: conditions)
        rest.insert(contentsOf: hours, at: min(before.firstIndex { hours.contains($0) } ?? 0, rest.count))
        return rest
    }

    /// These steps in place of whatever sets the same devices, where that was.
    static func setting(_ new: [AutomationDraft.Step], for channelIDs: Set<String>, in steps: [AutomationDraft.Step]) -> [AutomationDraft.Step] {
        let index = steps.firstIndex { channelIDs.contains($0.channelID) } ?? steps.count
        var rest = steps.filter { !channelIDs.contains($0.channelID) }
        rest.insert(contentsOf: new, at: min(index, rest.count))
        return rest
    }

    /// `now` with these parts as they were in `before`.
    func putBack(_ now: AutomationDraft, from before: AutomationDraft) -> AutomationDraft {
        var draft = now
        if hours { draft.conditions = Self.puttingBackHours(now.conditions, from: before.conditions) }
        if !channelIDs.isEmpty {
            draft.steps = Self.setting(before.steps.filter { channelIDs.contains($0.channelID) }, for: channelIDs, in: now.steps)
        }
        return draft
    }

    func putBack(_ now: HomeAutomations.Automation, from before: HomeAutomations.Automation) -> HomeAutomations.Automation {
        var automation = now
        automation.draft = putBack(now.draft, from: before.draft)
        if power { automation.isEnabled = before.isEnabled }
        return automation
    }
}

/// An automation as it can be compared (T6, T9): what starts it, its hours and conditions, what it
/// does and whether it's on. Leaves out what's only told apart by the order it was read in.
nonisolated struct SuggestionReading: Codable, Equatable, Sendable {
    var name: String
    var isEnabled: Bool
    var hasStart: Bool
    var starts: [AutomationDraft.Start]
    var conditions: [AutomationDraft.Condition]
    var steps: [AutomationDraft.Step]
    var turnOffAfter: Int?
    var limits: [String]
    var alsoSets: [HomeAutomations.Other]
    var securing: [HomeAutomations.Securing]
    var hasUnread: Bool
    var unsupported: [String]
    var lockedScene: String?

    var hours: SuggestionHours? { SuggestionHours(conditions) }

    /// Whether the room's list, which a save starts from, reads this automation as the home does
    /// now. The room keeps a condition on another room's sensor as it is, so those are only counted.
    static func isCurrent(_ listed: RoomAutomation, _ now: HomeAutomations.Automation) -> Bool {
        guard let draft = listed.draft, listed.isEnabled == now.isEnabled else { return false }
        var room = now
        room.draft = draft
        let mine = SuggestionReading(room), theirs = SuggestionReading(now)
        return mine.steps == theirs.steps && mine.hours == theirs.hours && mine.conditions.count == theirs.conditions.count
            && mine.turnOffAfter == theirs.turnOffAfter
    }

    /// The same for one that acts in other rooms too, by what it does with these services, the room's own.
    static func isCurrent(_ listed: RoomAutomation, _ now: HomeAutomations.Automation, in services: Set<String>) -> Bool {
        var listed = listed, now = now
        listed.draft?.steps.removeAll { !services.contains($0.channelID) }
        now.draft.steps.removeAll { !services.contains($0.channelID) }
        return isCurrent(listed, now)
    }

    init(_ automation: SuggestionFacts.Automation) {
        self.init(automation.draft, isEnabled: automation.isEnabled, hasStart: automation.isReadable, starts: automation.starts, limits: automation.limits,
                  alsoSets: automation.alsoSets, securing: automation.securing, hasUnread: automation.hasUnread)
    }

    init(_ automation: HomeAutomations.Automation) {
        self.init(automation.draft, isEnabled: automation.isEnabled, hasStart: automation.hasStart, starts: automation.allStarts, limits: automation.limits,
                  alsoSets: automation.alsoSets, securing: automation.securing, hasUnread: automation.hasUnread)
    }

    /// iCloud can say that this app made its scene between two looks (F3.14), and then it isn't a locked one
    /// any more. Nothing about the automation changed, so it's read as it was `before`.
    init(_ automation: HomeAutomations.Automation, like before: SuggestionReading?) {
        self.init(automation)
        if lockedScene == nil, let scene = before?.lockedScene, automation.draft.sceneName == scene { lockedScene = scene }
    }

    private init(_ draft: AutomationDraft, isEnabled: Bool, hasStart: Bool, starts: [AutomationDraft.Start], limits: [String],
                 alsoSets: [HomeAutomations.Other], securing: [HomeAutomations.Securing], hasUnread: Bool) {
        // HomeKit gives an automation's actions in no order, and what one device is set to is joined up.
        func sorted(_ text: String) -> String { text.components(separatedBy: ", ").sorted().joined(separator: ", ") }
        // The facts number a name that repeats; the draft has it as it is.
        name = draft.name
        self.isEnabled = isEnabled
        self.hasStart = hasStart
        self.starts = starts.sorted { "\($0)" < "\($1)" }
        // A condition set in Home is known by what it says, not by where it stands.
        conditions = draft.conditions.map { condition in
            if case .setInHome(_, let fingerprint) = condition { .setInHome(index: 0, fingerprint: fingerprint) } else { condition }
        }.sorted { Self.key($0) < Self.key($1) }
        steps = draft.steps.map { step in
            var step = step
            step.other = step.other.map(sorted)
            return step
        }.sorted { $0.channelID < $1.channelID }
        turnOffAfter = draft.turnOffAfterMinutes
        self.limits = limits.sorted()
        self.alsoSets = alsoSets.map { .init(serviceID: $0.serviceID, text: sorted($0.text)) }.sorted { ($0.serviceID, $0.text) < ($1.serviceID, $1.text) }
        self.securing = securing.sorted { $0.text < $1.text }
        self.hasUnread = hasUnread
        unsupported = draft.unsupported.map(sorted).sorted()
        lockedScene = draft.lockedScene
    }

    /// A set of days prints in any order.
    private static func key(_ condition: AutomationDraft.Condition) -> String {
        if case .days(let days) = condition { "days \(days.sorted())" } else { "\(condition)" }
    }

    /// What's different in it now from `before`, in words, for a change that stayed (T5).
    func differences(from before: SuggestionReading, _ vocabulary: AutomationVocabulary) -> [String] {
        var parts: [String] = []
        if name != before.name { parts.append(String(localized: "it’s named \(name)")) }
        if starts != before.starts || hasStart != before.hasStart { parts.append(String(localized: "what starts it is different")) }
        if hours != before.hours {
            parts.append(hours.map { String(localized: "it runs from \(SuggestionText.hours($0))") } ?? String(localized: "it runs at any hour"))
        }
        func others(_ reading: SuggestionReading) -> [AutomationDraft.Condition] { reading.conditions.filter { if case .between = $0 { false } else { true } } }
        if others(self) != others(before) || limits != before.limits { parts.append(String(localized: "its other conditions are different")) }
        for step in steps where !before.steps.contains(step) { parts.append(String(localized: "it sets \(AutomationText.step(step, vocabulary))")) }
        for step in before.steps where !steps.contains(where: { $0.channelID == step.channelID }) {
            parts.append(String(localized: "it no longer sets \(vocabulary.target(step.channelID)?.name ?? String(localized: "one of its devices"))"))
        }
        if turnOffAfter != before.turnOffAfter { parts.append(String(localized: "its Turn Off After is different")) }
        if alsoSets != before.alsoSets || securing != before.securing || hasUnread != before.hasUnread || unsupported != before.unsupported
            || lockedScene != before.lockedScene { parts.append(String(localized: "some of its other actions are different")) }
        if isEnabled != before.isEnabled { parts.append(isEnabled ? String(localized: "it’s turned on") : String(localized: "it’s turned off")) }
        return parts
    }
}

/// What came of Make Change or Add Automation, kept with the card until Done, Undo or the next run (T9).
nonisolated struct SuggestionOutcome: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        /// Writing now. Found in the file, the app closed in the middle of it.
        case making
        case made
        /// Nothing in the home is different, so it can be made.
        case unchanged
        /// Something may be different that shouldn't be. The lines say what.
        case left
    }

    /// How to take it back.
    struct Undo: Codable, Equatable, Sendable {
        var triggerID: String
        /// Undo removes a new one, and puts these parts back in one there already was.
        var isNew: Bool
        var parts: SuggestionParts
        /// What the room read before the change, and whether it was on. Nil for a new one.
        var before: AutomationDraft?
        var wasOn = false
        /// How it read then, to know it's back.
        var reading: SuggestionReading?
        /// The actions the app made for it, to go with a new one.
        var actionSetID: String?
        /// As it was left. If it reads differently, someone changed it since.
        var after: SuggestionReading
        /// Making it moved its actions into a scene (T7), which stays.
        var madeScene = false
        /// How its breaks were kept, when the change made that different (F3i): it goes back too.
        var form: BreakForm?
    }

    var state: State
    /// "Changed", or what went wrong.
    var lines: [String]
    /// Gone wrong, or something to look at.
    var isCareful = false
    var undo: Undo?

    var title: String {
        switch state {
        case .making: String(localized: "Saving")
        case .made: String(localized: "Changed")
        case .unchanged: isCareful ? String(localized: "Not Changed") : String(localized: "Undone")
        case .left: String(localized: "Needs a Look")
        }
    }

    /// Made or left changed: no longer waiting for anyone to decide (T9).
    var isSettled: Bool { state != .unchanged }
}
