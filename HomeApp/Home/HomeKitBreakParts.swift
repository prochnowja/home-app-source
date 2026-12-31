import Foundation
import HomeKit

// F3i - A Break as Two Automations: HomeKit's side of `BreakPairs` and `BreakPartsWriter`. The automations
// a break makes of one are read together here, and written, turned on or off and taken away together.

extension HomeKitStore {
    /// The home's automations with the ones a break divides put back together, read from HomeKit as it is now.
    func readBreakPairs(in home: HMHome) -> BreakPairs {
        let triggers = home.triggers
        guard triggers.contains(where: { $0.name.contains(BreakNames.joint) }) else { return BreakPairs() }
        let objects = home.accessories
        return BreakPairs(triggers.map { ($0.uniqueIdentifier.uuidString, $0.name) }) { id in
            triggers.first { $0.uniqueIdentifier.uuidString == id }.map { Self.pairTrigger($0, in: objects) }
        }
    }

    private static func pairTrigger(_ trigger: HMTrigger, in objects: [HMAccessory]) -> BreakPairs.Trigger {
        BreakPairs.Trigger(id: trigger.uniqueIdentifier.uuidString, name: trigger.name, isEvent: trigger is HMEventTrigger,
                           plan: plan(of: trigger, room: objects, ownedSets: []), scenes: trigger.actionSets.map(\.uniqueIdentifier.uuidString),
                           hasPlainScenes: trigger.actionSets.allSatisfy { $0.actionSetType == HMActionSetTypeUserDefined })
    }

    /// Whether two automations can run what it does (Z4): one scene, and not a set only Home may change.
    static func canPair(_ trigger: HMTrigger) -> Bool {
        trigger is HMEventTrigger && trigger.actionSets.count == 1 && trigger.actionSets[0].actionSetType == HMActionSetTypeUserDefined
    }

    /// What the notes about this app's scenes call this automation with the scenes it runs.
    func madeSets(of trigger: HMTrigger) -> [MadeKeeper.HomeSet] {
        trigger.actionSets.filter { $0.actionSetType == HMActionSetTypeUserDefined }.map {
            .init(id: $0.uniqueIdentifier.uuidString, trigger: trigger.uniqueIdentifier.uuidString, names: .init(automation: trigger.name, scene: $0.name))
        }
    }

    // MARK: Saving

    /// What a save writes, the same for each part but for its name and its hours.
    struct PartsSave {
        var room: [HMAccessory]
        var characteristics: [String: HMCharacteristic]
        /// The whole automation as asked, with its actions.
        var draft: AutomationDraft
        var plan: TriggerPlan
        /// The parts there are, the first's first; none for a new automation.
        var there: [HMTrigger]
        var form: BreakForm
        var purifiers: Set<String>
        var airQuality: Set<String>
    }

    /// The parts as they're written.
    struct PartsWrite {
        fileprivate var parts: [BreakPartsWriter.Part]
        fileprivate var wanted: [HomeKitParts.Wanted]
        fileprivate var removed: [HMTrigger]
        /// The first's own plan, for one that isn't there yet.
        var first: TriggerPlan { wanted[0].plan }
        var firstPredicate: NSPredicate? { wanted[0].predicate }
        /// One automation, and there's one: nothing here is needed.
        var isPlain: Bool { parts.count == 1 && removed.isEmpty }
    }

    /// The parts of an automation once it's saved, or nil when a condition it needs isn't there any more.
    /// Refused, before anything is written, while another automation has the name of a part (`InTheWay`): it may
    /// be left from a save that didn't finish, and it isn't this app's to take. Breaks that can't be read back
    /// for another reason stay in its conditions.
    func partsWrite(_ save: PartsSave, _ pairs: BreakPairs, in home: HMHome) throws -> PartsWrite? {
        let split = BreakSplit(save.draft.conditions) { save.form.labels[$0] != nil }
        let now = save.there.map { Self.plan(of: $0, room: save.room, ownedSets: []) }
        func hours(_ plan: TriggerPlan) -> SuggestionHours? { SuggestionHours(AutomationMapping.draft(from: plan, triggerID: nil).conditions) }
        let matches = BreakSplit.matching(split.windows, to: now.map(hours))
        let drafts = split.parts(of: save.draft)
        var parts: [BreakPartsWriter.Part] = [], wanted: [HomeKitParts.Wanted] = [], taken = Self.namesInUse(home) + [save.plan.name]
        for (index, draft) in drafts.enumerated() {
            let trigger = matches[index].map { save.there[$0] }, was = matches[index].map { now[$0] }
            var plan = AutomationMapping.plan(for: draft, airQuality: save.airQuality, purifiers: save.purifiers), names = [plan.name]
            if index > 0 {
                var others = taken
                if let own = trigger.flatMap({ others.firstIndex(of: $0.name) }) { others.remove(at: own) }
                names = BreakNames.candidates(save.plan.name, save.form.labels[split.gaps[index - 1].id] ?? BreakNames.plain, taken: others)
                guard let name = names.first else { return nil }
                taken.append(name)
                plan.name = name
            }
            // A new part keeps what was set in Home as the first has it.
            let conditions = was ?? now.first
            plan.predicates = BreakPairs.placed(plan.predicates, in: conditions?.predicates ?? [])
            let (predicate, ok) = Self.predicate(plan.predicates, characteristics: save.characteristics, original: ((trigger ?? save.there.first) as? HMEventTrigger)?.predicate)
            guard ok else { return nil }
            var part = BreakPartsWriter.Part(id: trigger?.uniqueIdentifier.uuidString, names: names, was: was.flatMap(hours), hours: split.windows[index])
            if let was {
                if plan.events != was.events { part.changes.insert(.start) }
                if plan.endEvents != was.endEvents { part.changes.insert(.ends) }
                if plan.weekdays != was.weekdays { part.changes.insert(.days) }
                if !BreakPairs.isSame(plan.predicates, was.predicates) { part.changes.insert(.conditions) }
            }
            parts.append(part)
            wanted.append(.init(plan: plan, predicate: predicate))
        }
        let write = PartsWrite(parts: parts, wanted: wanted, removed: save.there.indices.filter { !matches.contains($0) }.map { save.there[$0] })
        guard parts.count == 1 || isReadBack(write, save, in: home) else {
            let mine = Set(save.there.map(\.uniqueIdentifier)), others = home.triggers.filter { !mine.contains($0.uniqueIdentifier) }
            if let name = pairs.inTheWay(of: save.plan.name, among: others.map { ($0.uniqueIdentifier.uuidString, $0.name) }) { throw BreakNames.InTheWay(name: name) }
            var save = save
            save.form = .one
            return try partsWrite(save, pairs, in: home)
        }
        return write
    }

    /// Whether what's to be written reads as the one automation it is: not with another automation whose name
    /// says it's one of its parts, or a condition that can't be told from others.
    private func isReadBack(_ write: PartsWrite, _ save: PartsSave, in home: HMHome) -> Bool {
        let own = write.wanted.enumerated().map { index, wanted in
            BreakPairs.Trigger(id: "part \(index)", name: wanted.plan.name, plan: wanted.plan, scenes: ["its scene"])
        }
        let mine = Set(save.there.map(\.uniqueIdentifier)), others = home.triggers.filter { !mine.contains($0.uniqueIdentifier) }, objects = home.accessories
        let pairs = BreakPairs(own.map { ($0.id, $0.name) } + others.map { ($0.uniqueIdentifier.uuidString, $0.name) }) { id in
            own.first { $0.id == id } ?? others.first { $0.uniqueIdentifier.uuidString == id }.map { Self.pairTrigger($0, in: objects) }
        }
        return pairs.groups[own[0].id].map { Self.isAll($0, own.map(\.id), save.draft) } ?? false
    }

    private static func isAll(_ group: BreakPairs.Group, _ ids: [String], _ draft: AutomationDraft) -> Bool {
        func times(_ draft: AutomationDraft) -> [AutomationDraft.Condition] { draft.conditions.filter { $0.isHours || $0.isBreak } }
        let read = times(group.whole(draft)), asked = times(draft)
        return group.ids == ids && read.count == asked.count && asked.allSatisfy(read.contains)
    }

    /// Writes the parts of an automation there is, or gives a new one's `first` its others. `isOurs`: this app
    /// made the scene, so the later ones are noted as its own and not as made for someone's scene.
    func write(_ write: PartsWrite, _ save: PartsSave, first: HMTrigger, in home: HMHome, isOurs: Bool, enable: Bool,
               scene: @escaping (SaveJournal) async throws -> Void = { _ in }) async -> AutomationSaveResult {
        var write = write
        write.parts[0].id = first.uniqueIdentifier.uuidString
        let there = save.there.isEmpty ? [first] : save.there
        let ids = Set(there.map(\.uniqueIdentifier.uuidString)), wasOn = there.contains(where: \.isEnabled)
        let laters = there.dropFirst().map { (id: $0.uniqueIdentifier.uuidString, sets: madeSets(of: $0)) }
        let parts = HomeKitParts(self, home, there: there, wanted: write.wanted, parts: write.parts, characteristics: save.characteristics, room: save.room, isOurs: isOurs)
        parts.scene = scene
        parts.check = { [weak self, weak parts] in
            guard let self, let parts else { return false }
            let pairs = readBreakPairs(in: home), all = write.parts.indices.compactMap { write.parts[$0].id ?? parts.made($0) }
            guard all.count > 1 else { return pairs.ids(of: all.first ?? "") == all && home.triggers.count { ids.contains($0.uniqueIdentifier.uuidString) } == 1 }
            return pairs.groups[all[0]].map { Self.isAll($0, all, save.draft) } ?? false
        }
        let journal = SaveJournal()
        do {
            try await BreakPartsWriter(home: parts, parts: write.parts, removed: write.removed.map(\.uniqueIdentifier.uuidString), enable: enable, wasOn: wasOn).run(in: journal)
        } catch {
            let failed = journal.failedStep ?? String(localized: "save it"), undone = await journal.rollBack()
            for id in parts.attached where parts.name(of: id) == nil { forgetMade(id, []) }
            Log.debug("automation save stopped at \(failed); rolled back: \(undone)")
            return AutomationSaveText.refused(step: failed, error: error.localizedDescription, rolledBack: undone, left: journal.left, kept: journal.kept)
        }
        let after = Set(home.triggers.map(\.uniqueIdentifier.uuidString))
        for later in laters where !after.contains(later.id) { forgetMade(later.id, later.sets) }
        if isOurs {
            let now = write.parts.indices.dropFirst().compactMap { write.parts[$0].id ?? parts.made($0) }.compactMap { id in home.triggers.first { $0.uniqueIdentifier.uuidString == id } }
            noteLaters(Set(now.flatMap { madeSets(of: $0) }.map(\.names)), gone: Set(laters.flatMap(\.sets).map(\.names)))
        }
        return .saved(triggerID: first.uniqueIdentifier.uuidString)
    }

    // MARK: All of them at once

    /// Every part of an automation on or off, or none (Z7).
    func turnParts(_ triggers: [HMTrigger], on: Bool, in home: HMHome) async -> Bool {
        await BreakPartsWriter.turnAll(triggers.map(\.uniqueIdentifier.uuidString), on: on, in: HomeKitParts(self, home, there: triggers))
    }

    /// Takes away every part of an automation, never a scene. Nil when they're gone, else why not.
    func removeParts(_ triggers: [HMTrigger], in home: HMHome) async -> String? {
        let noted = triggers.map { (id: $0.uniqueIdentifier.uuidString, sets: madeSets(of: $0)) }
        let isOurs = triggers.first.map { trigger in trigger.actionSets.allSatisfy { isOurs($0, in: home) } } ?? false
        let why = await BreakPartsWriter.removeAll(noted.map(\.id), in: HomeKitParts(self, home, there: triggers, isOurs: isOurs))
        // HomeKit can say no and have done it. Later ones that were made again keep their names.
        if let first = triggers.first, !home.triggers.contains(first) { for part in noted { forgetMade(part.id, part.sets) } }
        return why
    }

    /// This app made it, though something else may run it too.
    func isOurs(_ set: HMActionSet, in home: HMHome) -> Bool {
        let id = set.uniqueIdentifier.uuidString
        return recordedActionSetIDs.contains(id) || changeableActionSetIDs(in: home).contains(id)
    }
}

/// The parts of one automation in HomeKit.
private final class HomeKitParts: BreakPartsHome {
    struct Wanted {
        var plan: TriggerPlan
        var predicate: NSPredicate?
    }

    /// One as it was, to put it back or make it again.
    private struct Old {
        var name: String
        var isOn: Bool
        var plan: TriggerPlan
        var events: [HMEvent]
        var endEvents: [HMEvent]
        var recurrences: [DateComponents]?
        var predicate: NSPredicate?
        var sets: [HMActionSet]
    }

    private let store: HomeKitStore
    private let home: HMHome
    private let wanted: [Wanted]
    private let parts: [BreakPartsWriter.Part]
    private let characteristics: [String: HMCharacteristic]
    private let room: [HMAccessory]
    private let isOurs: Bool
    private let old: [String: Old]
    private let before: Set<UUID>
    private var new: [Int: HMTrigger] = [:]
    private var again: [String: HMTrigger] = [:]
    /// The ones that were noted as made for someone's scene.
    private(set) var attached: [String] = []
    private let sets: [HMActionSet]
    var scene: (SaveJournal) async throws -> Void = { _ in }
    var check: () -> Bool = { true }

    init(_ store: HomeKitStore, _ home: HMHome, there: [HMTrigger], wanted: [Wanted] = [], parts: [BreakPartsWriter.Part] = [],
         characteristics: [String: HMCharacteristic] = [:], room: [HMAccessory] = [], isOurs: Bool = false) {
        (self.store, self.home, self.wanted, self.parts, self.characteristics, self.room, self.isOurs) = (store, home, wanted, parts, characteristics, room, isOurs)
        let objects = home.accessories
        old = Dictionary(there.map { trigger in
            let event = trigger as? HMEventTrigger
            return (trigger.uniqueIdentifier.uuidString, Old(name: trigger.name, isOn: trigger.isEnabled, plan: HomeKitStore.plan(of: trigger, room: objects, ownedSets: []),
                                                             events: event?.events ?? [], endEvents: event?.endEvents ?? [], recurrences: event?.recurrences,
                                                             predicate: event?.predicate, sets: trigger.actionSets))
        }) { first, _ in first }
        before = Set(home.triggers.map(\.uniqueIdentifier))
        sets = there.first?.actionSets ?? []
    }

    private func trigger(_ id: String) -> HMTrigger? { home.triggers.first { $0.uniqueIdentifier.uuidString == id } }
    private func found(_ id: String) throws -> HMTrigger {
        guard let trigger = trigger(id) else { throw CocoaError(.featureUnsupported) }
        return trigger
    }
    private func wanted(_ id: String) -> Wanted? { parts.firstIndex { $0.id == id }.map { wanted[$0] } }

    func name(of id: String) -> String? { trigger(id)?.name }
    func isOn(_ id: String) -> Bool { trigger(id)?.isEnabled ?? false }
    func rename(_ id: String, to names: [String]) async throws {
        let trigger = try found(id)
        try await HomeKitStore.firstFreeName(names) { try await trigger.updateName($0) }
    }

    func has(_ part: BreakPartsWriter.Piece, _ id: String) -> Bool {
        guard let trigger = trigger(id) as? HMEventTrigger, let wanted = wanted(id) else { return false }
        if part == .conditions { return trigger.predicate.map(HomeKitStore.canonical) == wanted.predicate.map(HomeKitStore.canonical) }
        let now = HomeKitStore.plan(of: trigger, room: room, ownedSets: [])
        return switch part {
        case .start: now.events == wanted.plan.events
        case .ends: now.endEvents == wanted.plan.endEvents
        case .days: now.weekdays == wanted.plan.weekdays
        case .conditions: false
        }
    }

    func set(_ part: BreakPartsWriter.Piece, _ id: String, back: Bool) async throws {
        guard let trigger = try found(id) as? HMEventTrigger, let old = old[id], let wanted = wanted(id) else { throw CocoaError(.featureUnsupported) }
        switch part {
        case .start: try await trigger.updateEvents(back ? old.events : events(wanted.plan.events, characteristics))
        case .ends: try await trigger.updateEndEvents(back ? old.endEvents : events(wanted.plan.endEvents, characteristics))
        case .days: try await trigger.updateRecurrences(back ? old.recurrences : Self.recurrences(wanted.plan))
        case .conditions: try await trigger.updatePredicate(back ? old.predicate : wanted.predicate)
        }
    }

    func turn(_ id: String, on: Bool) async throws { try await found(id).enable(on) }

    /// Each automation gets events of its own.
    private func events(_ plans: [TriggerPlan.Event], _ characteristics: [String: HMCharacteristic]) throws -> [HMEvent] {
        guard let events = HomeKitStore.events(plans, characteristics: characteristics) else { throw CocoaError(.featureUnsupported) }
        return events
    }

    private static func recurrences(_ plan: TriggerPlan) -> [DateComponents]? { plan.weekdays.map { $0.map { DateComponents(weekday: $0) } } }

    func make(_ part: Int) async throws {
        let wanted = wanted[part], ends = try events(wanted.plan.endEvents, characteristics)
        try await HomeKitStore.firstFreeName(parts[part].names) { name in
            let trigger = HMEventTrigger(name: name, events: try self.events(wanted.plan.events, self.characteristics), end: ends.isEmpty ? nil : ends,
                                         recurrences: Self.recurrences(wanted.plan), predicate: wanted.predicate)
            try await self.home.addTrigger(trigger)
            self.new[part] = trigger
        }
    }

    func giveScene(_ part: Int) async throws {
        guard let id = made(part), let trigger = trigger(id), !sets.isEmpty else { throw CocoaError(.featureUnsupported) }
        try await give(sets, to: trigger)
    }

    private func give(_ sets: [HMActionSet], to trigger: HMTrigger) async throws {
        for set in sets {
            // Before it runs it, so it's never read as this app's own (F3.14).
            if !isOurs {
                store.attachMade(trigger, to: set)
                attached.append(trigger.uniqueIdentifier.uuidString)
            }
            try await trigger.addActionSet(set)
        }
    }

    func made(_ part: Int) -> String? {
        let others = Set((new.filter { $0.key != part }.map(\.value) + again.map(\.value)).map(\.uniqueIdentifier))
        let trigger = new[part] ?? home.triggers.first { !before.contains($0.uniqueIdentifier) && !others.contains($0.uniqueIdentifier) && parts[part].names.contains($0.name) }
        return trigger.flatMap { trigger in home.triggers.contains { $0.uniqueIdentifier == trigger.uniqueIdentifier } ? trigger.uniqueIdentifier.uuidString : nil }
    }

    func remove(_ id: String) async throws { try await home.removeTrigger(found(id)) }

    func addAgain(_ id: String) async throws {
        guard let old = old[id] else { throw CocoaError(.featureUnsupported) }
        // Its start and end as this app reads them, which is how it knew it as a part.
        let all = Dictionary(home.accessories.flatMap(\.services).flatMap(\.characteristics).map { ($0.uniqueIdentifier.uuidString, $0) }) { first, _ in first }
        let ends = try events(old.plan.endEvents, all)
        let trigger = HMEventTrigger(name: old.name, events: try events(old.plan.events, all), end: ends.isEmpty ? nil : ends, recurrences: old.recurrences, predicate: old.predicate)
        again[id] = trigger
        try await home.addTrigger(trigger)
    }

    func giveSceneAgain(_ id: String) async throws {
        guard let old = old[id], let now = now(id), let trigger = trigger(now) else { throw CocoaError(.featureUnsupported) }
        try await give(old.sets, to: trigger)
    }

    func now(_ id: String) -> String? {
        trigger(id) != nil ? id : again[id].flatMap { trigger($0.uniqueIdentifier.uuidString) }?.uniqueIdentifier.uuidString
    }

    func writeScene(in journal: SaveJournal) async throws { try await scene(journal) }
    func minutes(_ id: String) -> Set<Int> {
        guard let trigger = trigger(id), !trigger.actionSets.isEmpty, sets.allSatisfy(trigger.actionSets.contains) else { return [] }
        let draft = AutomationMapping.draft(from: HomeKitStore.plan(of: trigger, room: home.accessories, ownedSets: []), triggerID: nil)
        return BreakPartsWriter.Part.minutes(SuggestionHours(draft.conditions))
    }

    func isWhole() -> Bool { check() }
}
