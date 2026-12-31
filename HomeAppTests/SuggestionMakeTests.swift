import Foundation
import SwiftData
import Testing
@testable import HomeApp

/// A made-up home that takes writes as HomeKit does: each save is several steps through the app's
/// own `SaveJournal`, any of which can be refused, and so can putting them back.
@MainActor @Observable
final class WritableHomeStore: HomeStore {
    var access: HomeAccess = .ready
    var room: RoomSnapshot?
    var triggerIDs: Set<String>? { Set(automations.map(\.id)) }
    var automationNames: [String: String]? { Dictionary(uniqueKeysWithValues: automations.map { ($0.id, $0.name) }) }

    private(set) var automations: [HomeAutomations.Automation] = []
    @ObservationIgnored private(set) var saves: [(draft: AutomationDraft, enable: Bool)] = []
    @ObservationIgnored private(set) var removals = 0
    /// The scenes there are besides, which nothing may change (F3a).
    @ObservationIgnored var scenes: [HomeAutomations.Scene] = []
    @ObservationIgnored private(set) var ranScenes: [String] = []
    /// The step HomeKit refuses.
    @ObservationIgnored var refuses: String?
    /// Only in this save, counting from 1; nil for every one (W2a).
    @ObservationIgnored var refusesOn: Int?
    /// A scene's name HomeKit has already, so it gets the next one (W2a).
    @ObservationIgnored var takenScene: String?
    /// How a level comes back after a save (W2a).
    @ObservationIgnored var rounds: ((Int) -> Int)?
    /// It says no, but the step went through.
    @ObservationIgnored var appliesRefused = false
    /// Nor does it take back what it took.
    @ObservationIgnored var keepsSteps = false
    @ObservationIgnored var refusesRemoval = false
    @ObservationIgnored var leavesScene = false
    /// The ones made in the Home app: a save of their actions moves them into a scene.
    @ObservationIgnored var homeMade: Set<String> = []
    /// Ones two automations can't run, such as Good Night (F3i).
    @ObservationIgnored var cannotPair: Set<String> = []
    /// By ID, another automation that has the name of one of its parts.
    @ObservationIgnored var inTheWay: [String: String] = [:]
    /// It's a bedroom with a timeline, for a save that doesn't say how breaks are kept.
    @ObservationIgnored var isBedroom = true
    /// The sets this app made, by ID, and the automation each is on.
    @ObservationIgnored var sets: [String: String?] = [:]
    /// The home can't be read once something was saved.
    @ObservationIgnored var goesDark = false
    /// What someone else does while a save runs.
    @ObservationIgnored var meanwhile: ((WritableHomeStore) -> Void)?
    /// And once its steps are in, before the home is read again.
    @ObservationIgnored var atTheEnd: ((WritableHomeStore) -> Void)?
    /// The home's other rooms, which the room's own list leaves out of an automation (F3.19).
    @ObservationIgnored var otherRooms: [RoomSnapshot] = []
    /// Taking a shade out loses something else too, though HomeKit says it worked.
    @ObservationIgnored var losesOther = false
    @ObservationIgnored private(set) var taken: [(id: String, isOut: Bool, steps: [AutomationDraft.Step])] = []

    init(_ automations: [HomeAutomations.Automation], room: RoomSnapshot = SuggestionDen.room()) {
        self.room = room
        set(automations)
    }

    func set(_ new: [HomeAutomations.Automation]) {
        automations = new
        guard let room else { return }
        let vocabulary = AutomationVocabulary(room: room)
        self.room?.automations = new.map {
            var draft = $0.draft
            if !otherRooms.isEmpty {
                draft.steps.removeAll { vocabulary.target($0.channelID) == nil }
                draft.changesOtherRooms = draft.steps.count != $0.draft.steps.count
            }
            var listed = SampleHomeStore.automation(draft, enabled: $0.isEnabled, in: vocabulary)
            listed.form = $0.form
            listed.sharedWith = partner(of: $0.id)
            return listed
        }
    }

    func edit(_ id: String, _ change: (inout HomeAutomations.Automation) -> Void) {
        var all = automations
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        change(&all[index])
        all[index].name = all[index].draft.name
        all[index].starts = []
        // A break that's changed in the Home app is no pair's any more.
        let gaps = BreakSplit(all[index].draft.conditions).gaps.map(\.id)
        all[index].form.labels = all[index].form.labels.filter { gaps.contains($0.key) }
        // The other one of a shared scene does what it does now (F3o).
        if let other = partner(of: id).flatMap({ other in all.firstIndex { $0.id == other } }) {
            (all[other].draft.steps, all[other].draft.sceneName) = (all[index].draft.steps, all[index].draft.sceneName)
        }
        set(all)
    }

    // MARK: One scene for two (F3o)

    /// The scene of each that has another's; any other whose actions have a scene's name has one of its own.
    @ObservationIgnored private(set) var sceneIDs: [String: String] = [:]
    /// What HomeKit was asked for about shared scenes.
    @ObservationIgnored private(set) var shares: [String] = []
    /// It says it worked, and nothing happened.
    @ObservationIgnored var ignoresShares = false

    func sceneID(of automation: HomeAutomations.Automation) -> String? {
        guard automation.draft.sceneName != nil, automation.draft.lockedScene == nil, !homeMade.contains(automation.id) else { return nil }
        return sceneIDs[automation.id] ?? "scene-\(automation.id)"
    }
    func partner(of id: String) -> String? {
        guard let scene = self[id].flatMap(sceneID) else { return nil }
        return automations.first { $0.id != id && sceneID(of: $0) == scene }?.id
    }

    private func change(_ label: String, _ change: () -> Void) async -> AutomationSaveResult? {
        shares.append(label)
        await Task.yield()
        meanwhile?(self)
        if ignoresShares { return nil }
        let isRefused = refuses == label
        if !isRefused || appliesRefused { change() }
        atTheEnd?(self)
        return isRefused ? AutomationSaveText.refused(step: label, error: "Not allowed", rolledBack: !appliesRefused) : nil
    }

    func saveAutomation(_ draft: AutomationDraft, sharing share: SceneShare, form: BreakForm?) async -> AutomationSaveResult {
        let result = await saveAutomation(draft, enable: true, form: form)
        guard case .saved(let id, _) = result else { return result }
        sets["set-\(id)"] = nil
        sceneIDs[id] = share.sceneID
        shares.append("new")
        edit(id) { $0.draft.sceneName = share.nameAfter }
        return .saved(triggerID: id, actionSetID: share.sceneID)
    }

    func removeAutomation(triggerID: String, unsharing share: SceneShare) async -> AutomationRemoval {
        let removal = await removeAutomation(triggerID: triggerID, actionSetID: share.sceneID)
        guard case .removed = removal else { return removal }
        sceneIDs[triggerID] = nil
        edit(share.ownerID) { $0.draft.sceneName = share.name }
        return removal
    }

    func shareScene(_ share: SceneShare, with triggerID: String) async -> AutomationSaveResult {
        await change("share") {
            guard let owner = self[share.ownerID] else { return }
            edit(triggerID) { ($0.draft.steps, $0.draft.sceneName) = (owner.draft.steps, share.nameAfter) }
            sceneIDs[triggerID] = share.sceneID
            edit(triggerID) { _ in }
        } ?? .saved(triggerID: triggerID, actionSetID: share.sceneID)
    }

    func unshareScene(_ share: SceneShare, from triggerID: String, draft: AutomationDraft) async -> AutomationSaveResult {
        await change("unshare") {
            sceneIDs[triggerID] = nil
            edit(triggerID) { ($0.draft.steps, $0.draft.sceneName) = (draft.steps, draft.sceneName) }
            edit(share.ownerID) { $0.draft.sceneName = share.name }
        } ?? .saved(triggerID: triggerID, actionSetID: "scene-\(triggerID)")
    }

    subscript(id: String) -> HomeAutomations.Automation? { automations.first { $0.id == id } }

    func homeAutomations() -> HomeAutomations? {
        guard let room, !(goesDark && !saves.isEmpty) else { return nil }
        var home = SuggestionDen.home(automations.map { automation in
            var automation = automation
            automation.hasHomeActions = homeMade.contains(automation.id)
            automation.canPair = !cannotPair.contains(automation.id)
            automation.inTheWay = inTheWay[automation.id]
            automation.sceneID = sceneID(of: automation)
            automation.sharedWith = partner(of: automation.id)
            return automation
        }, room: room)
        if !otherRooms.isEmpty { home.vocabulary = .home(around: room, rooms: otherRooms) }
        home.scenes += scenes
        for one in automations { if let id = sceneID(of: one), let other = partner(of: one.id), one.id < other { home.scenes.append(.init(id: id, name: one.draft.sceneName ?? "", steps: one.draft.steps, runBy: [one.id, other])) } }
        // One no automation runs is listed as any other scene.
        home.scenes += sets.filter { $0.value == nil }.keys.sorted().map { .init(id: $0, name: "Actions \($0)", steps: []) }
        return home
    }

    /// As HomeKit's does: only for one made in Home, and only when its actions are written.
    func movesActions(saving draft: AutomationDraft) -> Bool {
        guard let id = draft.triggerID, let now = self[id] else { return false }
        return homeMade.contains(id) && now.draft.steps != draft.steps
    }

    struct Refused: LocalizedError { var errorDescription: String? { "Not allowed" } }

    func saveAutomation(_ draft: AutomationDraft, enable: Bool) async -> AutomationSaveResult { await saveAutomation(draft, enable: enable, form: nil) }

    func saveAutomation(_ draft: AutomationDraft, enable: Bool, form asked: BreakForm?) async -> AutomationSaveResult {
        saves.append((draft, enable))
        let journal = SaveJournal(), id = draft.triggerID ?? "made-\(saves.count)", isNew = draft.triggerID == nil, setID = "set-\(id)"
        // Only what's different from when the save began is written.
        // A name for its scene moves them too, whatever they are (W2a).
        let form = BreakForm.saving(draft, over: self[id]?.draft, now: self[id]?.form ?? .one, asked: asked, canPair: !homeMade.contains(id) && !cannotPair.contains(id), divides: isBedroom) { _ in nil }
        if !form.ids.isEmpty, let name = inTheWay[id] { return .failed(BreakNames.InTheWay(name: name).localizedDescription) }
        let start = self[id], moves = movesActions(saving: draft) || homeMade.contains(id) && draft.sceneName != nil
        // As `ActionSetOwnership.unappliedChange` has it: the actions of a scene this app didn't make stay.
        if let start, let scene = start.draft.lockedScene, start.draft.steps != draft.steps || draft.sceneName != nil { return .failed("Its actions are the scene \(scene)") }
        let isRefusing = refusesOn == nil || refusesOn == saves.count
        await Task.yield()
        meanwhile?(self)
        func step(_ label: String, _ change: @escaping () -> Void, undo: @escaping () -> Void) async throws {
            try await journal.run(label) {
                if refuses == label, isRefusing, !appliesRefused { throw Refused() }
                change()
                if refuses == label, isRefusing { throw Refused() }
            } undo: {
                if self.keepsSteps { throw Refused() }
                undo()
            }
        }
        func change(_ label: String, _ change: @escaping (inout HomeAutomations.Automation) -> Void) async throws {
            let old = self[id]
            try await step(label) { self.edit(id, change) } undo: { if let old { self.edit(id) { $0 = old } } }
        }
        do {
            if isNew || moves { try await step("make a scene") { self.sets[setID] = .some(nil) } undo: { self.sets[setID] = nil } }
            if isNew {
                var new = draft
                (new.triggerID, new.steps) = (id, [])
                try await step("make it") { self.set(self.automations + [SuggestionDen.automation(new, on: false, form: form)]) } undo: {
                    self.set(self.automations.filter { $0.id != id })
                }
            } else if start?.draft.conditions != draft.conditions || start?.form != form {
                try await change("change its conditions") { ($0.draft.conditions, $0.form) = (draft.conditions, form) }
            }
            if !isNew, start?.draft.start != draft.start { try await change("change its start") { $0.draft.start = draft.start } }
            if !isNew, start?.draft.name != draft.name { try await change("rename it") { $0.draft.name = draft.name } }
            if isNew || moves || start?.draft.steps != draft.steps {
                try await change("change its actions") { automation in
                    automation.draft.steps = draft.steps
                    if let rounds = self.rounds { for index in draft.steps.indices { automation.draft.steps[index].level = draft.steps[index].level.map(rounds) } }
                }
                if isNew || moves { sets[setID] = .some(id) }
                if moves, let scene = draft.sceneName { edit(id) { $0.draft.sceneName = scene == takenScene ? "\(scene) 2" : scene } }
            }
            if (start?.isEnabled ?? false) != enable { try await change("turn it on") { $0.isEnabled = enable } }
            homeMade.remove(moves ? id : "")
            atTheEnd?(self)
            return .saved(triggerID: id, actionSetID: isNew || moves ? setID : nil)
        } catch {
            let undone = await journal.rollBack()
            guard isNew else { return AutomationSaveText.refused(step: journal.failedStep ?? "", error: "Not allowed", rolledBack: undone, left: journal.left) }
            return AutomationSaveText.notMade(error: "Not allowed", leftAutomation: self[id]?.name, leftScene: sets[setID] == nil ? nil : "Actions \(setID)")
        }
    }

    /// A shade out of an automation, or back in, counted with the saves for `refusesOn` (F3.19).
    func takeOut(_ steps: [AutomationDraft.Step], triggerID: String) async -> AutomationSaveResult {
        await changeShades(triggerID, isOut: true, steps) { draft in draft.steps.removeAll { steps.map(\.channelID).contains($0.channelID) } }
    }

    func putBack(_ steps: [AutomationDraft.Step], triggerID: String) async -> AutomationSaveResult {
        guard !homeMade.contains(triggerID) else { return .failed("Not the app's") }
        return await changeShades(triggerID, isOut: false, steps) { draft in draft.steps += steps.filter { step in !draft.steps.contains { $0.channelID == step.channelID } } }
    }

    private func changeShades(_ id: String, isOut: Bool, _ steps: [AutomationDraft.Step], _ change: @escaping (inout AutomationDraft) -> Void) async -> AutomationSaveResult {
        guard let old = self[id] else { return .failed("It isn't there") }
        taken.append((id, isOut, steps))
        saves.append((old.draft, old.isEnabled))
        await Task.yield()
        meanwhile?(self)
        let label = isOut ? "take it out" : "put it back"
        let isRefusing = refuses == label && (refusesOn == nil || refusesOn == saves.count)
        if isRefusing, !appliesRefused { return AutomationSaveText.refused(step: label, error: "Not allowed", rolledBack: true) }
        let moves = homeMade.contains(id), setID = "set-\(id)"
        edit(id) { automation in
            change(&automation.draft)
            if isOut, self.losesOther { automation.draft.steps.removeLast() }
            if moves { automation.draft.sceneName = "\(old.name) Actions" }
        }
        if moves {
            homeMade.remove(id)
            sets[setID] = .some(id)
        }
        if isRefusing { return AutomationSaveText.refused(step: label, error: "Not allowed", rolledBack: false) }
        atTheEnd?(self)
        return .saved(triggerID: id, actionSetID: moves ? setID : nil)
    }

    /// Only a set it's told about, or knows, is the app's to delete. It's told, as after a relaunch.
    func removeAutomation(triggerID: String, actionSetID: String?) async -> AutomationRemoval {
        removals += 1
        await Task.yield()
        guard self[triggerID] != nil else { return .missing }
        if refusesRemoval, !appliesRefused { return .failed("Not allowed") }
        let mine = sets.filter { $0.value == triggerID }.keys
        let removable = ActionSetOwnership.removable(mine.map { ($0, false) }, recorded: Set([actionSetID].compactMap(\.self)),
                                                     triggersPerSet: Dictionary(mine.map { ($0, 1) }, uniquingKeysWith: +))
        set(automations.filter { $0.id != triggerID })
        for id in mine { sets[id] = .some(nil) }
        if refusesRemoval { return .failed("Not allowed") }
        if leavesScene { return .removed(leftScene: mine.first.map { "Actions \($0)" }) }
        for id in removable { sets[id] = nil }
        return .removed(leftScene: nil)
    }

    /// One that runs a scene there is (F3a): only a trigger is made, and the scene isn't the app's.
    func saveAutomation(_ draft: AutomationDraft, running sceneID: String) async -> AutomationSaveResult {
        saves.append((draft, true))
        await Task.yield()
        guard let scene = scenes.first(where: { $0.id == sceneID }) else { return .failed("No scene") }
        if refuses != nil { return .failed("Not allowed") }
        var new = draft
        (new.triggerID, new.steps, new.lockedScene) = ("made-\(saves.count)", scene.steps, scene.name)
        set(automations + [SuggestionDen.automation(new)])
        ranScenes.append(sceneID)
        atTheEnd?(self)
        return .saved(triggerID: "made-\(saves.count)", actionSetID: nil)
    }

    func removeAutomationOnly(triggerID: String) async -> AutomationRemoval {
        removals += 1
        await Task.yield()
        guard self[triggerID] != nil else { return .missing }
        if refusesRemoval, !appliesRefused { return .failed("Not allowed") }
        set(automations.filter { $0.id != triggerID })
        if refusesRemoval { return .failed("Not allowed") }
        return .removed(leftScene: nil)
    }

    func write(_ writes: [ChannelWrite]) async -> [String] { Issue.record("wrote to a device"); return [] }
    func run(_ scene: RoomScene) async -> Bool { Issue.record("ran a scene"); return false }
    func setEnabled(_ on: Bool, triggerID: String) async -> TriggerUpdate { Issue.record("turned one on or off"); return .failed }
    func exportAccessoryList() throws -> URL { throw CocoaError(.featureUnsupported) }
    func refresh() {}
}

/// Round 3 of P4: one change per card (T0), tweaking it (T1 to T3) and making it (T4 to T9).
@MainActor
struct SuggestionMakeTests {
    private typealias Den = SuggestionDen

    /// Turns on the purifier when someone comes in, 8 AM to 9 PM.
    private static let arrive = AutomationDraft(triggerID: "in", name: "Den Arrive", start: .presence(sensorID: Den.sensor, detected: true),
                                                conditions: [.between(TimeOfDay(hour: 8, minute: 0), TimeOfDay(hour: 21, minute: 0))],
                                                steps: [.init(channelID: Den.purifier, on: true, level: 25)])
    private static let both = [Den.automation(Den.emptyDen), Den.automation(arrive)]

    /// What this app has stored, for `make` and `undo`.
    private let pauses = [AutomationPauses(triggers: ["paused": .distantFuture])]

    private func off(_ light: String = Den.shelf) -> SuggestionChange { .add(automation: "empty", [.init(light: light, on: false)]) }
    private func on(_ light: String = Den.shelf) -> SuggestionChange { .add(automation: "in", [.init(light: light, on: true, level: 40)]) }
    private func early(_ lights: String...) -> SuggestionChange {
        .new(start: Den.emptyDen.start, hours: Den.hours(6, 8), lights.map { .init(light: $0, on: false) })
    }

    /// A home, and the cards a run would make for these changes, each about its lights.
    private func setUp(_ plans: [(String, SuggestionChange)], home automations: [HomeAutomations.Automation] = Self.both,
                       hasHomeActions: Bool = false, file: URL? = nil) throws -> (WritableHomeStore, SuggestionStore) {
        let home = WritableHomeStore(automations), kept = SuggestionStore(file: file)
        if hasHomeActions { home.homeMade = Set(automations.map(\.id)) }
        let read = try #require(home.homeAutomations()).marking(pauses)
        let cards = Suggestion.make(try plans.map { light, change in SuggestionPlan(changes: [change], facts: [try Den.facts(light, home: read)]) },
                                    records: [:], roomID: Den.roomID, room: "Den", date: .now)
        kept.replace(plans.map(\.0), in: Den.roomID, isRoom: true, with: cards)
        return (home, kept)
    }

    private func make(_ card: Suggestion, _ kept: SuggestionStore, _ home: WritableHomeStore) async { await kept.make(card.id, in: home, role: .setup, pauses: { self.pauses }) { _, _ in } }
    private func undo(_ card: Suggestion, _ kept: SuggestionStore, _ home: WritableHomeStore) async { await kept.undo(card.id, in: home, role: .setup, pauses: { self.pauses }) { _, _ in } }

    // MARK: Two linked cards (T0, T12)

    @Test func offAndOnAreTwoLinkedCards() async throws {
        let (home, kept) = try setUp([(Den.shelf, off()), (Den.shelf, on())])
        #expect(kept.suggestions.map(\.automationID) == ["empty", "in"] && kept.suggestions.allSatisfy { $0.changes.count == 1 })
        #expect(kept.suggestions.map(\.title) == ["Turn Off Shelf Light When Vacant", "Turn On Shelf Light When Occupied"])
        let (out, back) = (kept.suggestions[0], kept.suggestions[1])
        #expect(out.why == ["It was on in the empty room for 16 h 20 min, in 48 h of recording.", "No automation turns it off then.",
                            "Den Arrive has a suggestion to turn it back on."])
        #expect(back.why == ["Nothing turns this light on today.", "If Empty Den starts turning it off, this brings it back."])
        #expect(out.partnerID == back.id && out.partnerLine == 2 && back.partnerID == out.id && back.partnerLine == 1)
        // Neither says anything about the other's automation in its strip, or totals on the on card (T0b).
        #expect(out.bars.map(\.label) == ["Empty Den runs"] && back.bars.map(\.label) == ["Den Arrive runs"])

        await make(out, kept, home)
        #expect(kept[out.id]?.outcome?.state == .made && home.saves.count == 1)
        #expect(kept[back.id]?.why == ["Empty Den now turns this light off, and nothing turns it back on."])
        #expect(kept.waiting(in: Den.roomID, role: .setup).map(\.id) == [back.id])
        // The app's own change doesn't stop the other card.
        await make(back, kept, home)
        #expect(kept[back.id]?.outcome?.state == .made && home["in"]?.draft.steps.last == .init(channelID: Den.shelf, on: true, level: 40))
        // Nor does its Undo, which only takes back that card's change.
        await undo(out, kept, home)
        #expect(kept[out.id]?.isOpen == true && home["empty"]?.draft == Den.emptyDen && home["in"]?.draft.steps.count == 2)
        await undo(back, kept, home)
        #expect(kept[back.id]?.why == back.why && home["in"]?.draft == Self.arrive)
        // And both can be made again.
        await make(back, kept, home)
        #expect(kept[back.id]?.outcome?.state == .made)
    }

    @Test func notNowOnTheOffCardTakesBoth() throws {
        let (_, kept) = try setUp([(Den.shelf, off()), (Den.shelf, on())])
        kept.dismiss(kept.suggestions[0].id)
        #expect(kept.suggestions.isEmpty)
        // The other way round, the off card stays, and no longer mentions it.
        let (_, other) = try setUp([(Den.shelf, off()), (Den.shelf, on())])
        other.dismiss(other.suggestions[1].id)
        #expect(other.suggestions.map(\.automationID) == ["empty"] && other.suggestions[0].why.count == 2 && other.suggestions[0].partnerID == nil)
    }

    /// An on card joined for two lights loses only the one nothing turns off any more.
    @Test func notNowOnOneOffLeavesTheOtherLightsOn() throws {
        let (_, kept) = try setUp([(Den.shelf, off()), (Den.shelf, on()), ("spot", early("spot")), ("spot", .add(automation: "in", [.init(light: "spot", on: true)]))])
        let joined = try #require(kept.suggestions.first { $0.lights.count == 2 })
        #expect(joined.title == "Turn On Shelf Light and Spot When Occupied")
        kept.tweak(joined.id) { $0.set(70, for: Den.shelf) }
        kept.dismiss(try #require(kept.suggestions.first { $0.turnsOff == ["spot"] }).id)
        let rest = try #require(kept.suggestions.first { $0.automationID == "in" })
        #expect(kept.suggestions.count == 2 && rest.lights.map(\.id) == [Den.shelf] && rest.draft?.changes.first?.settings.first?.level == 70)
    }

    @Test func doneLeavesTheOtherCard() async throws {
        let (home, kept) = try setUp([(Den.shelf, off()), (Den.shelf, on())])
        let ids = kept.suggestions.map(\.id)
        kept.finish(ids[0])
        #expect(kept.suggestions.count == 2)
        await make(kept.suggestions[0], kept, home)
        kept.finish(ids[0])
        #expect(kept.suggestions.map(\.id) == [ids[1]] && kept.suggestions[0].why == ["Empty Den now turns this light off, and nothing turns it back on."])
    }

    // MARK: The strip (T0b)

    @Test func eachKindOfCardShowsItsOwnLines() throws {
        func bars(_ light: String, _ change: SuggestionChange) throws -> [String] {
            try setUp([(light, change)]).1.suggestions[0].bars.map { "\($0.label) \($0.pieces.map { "\($0.lowerBound / 60)-\($0.upperBound / 60)" }.joined(separator: ","))\($0.isNew ? " new" : "")" }
        }
        #expect(try bars(Den.shelf, off()) == ["Empty Den runs 8-21"])
        // Nothing turns the shelf light off, so there's nothing it fills in for.
        #expect(try bars(Den.shelf, early(Den.shelf)) == ["Shelf Light Off When Empty would run 6-8 new"])
        #expect(try bars(Den.lamp, early(Den.lamp)) == ["Floor Lamp Off When Empty would run 6-8 new", "Empty Den runs 8-21"])
        // On isn't filling in for what turns it off.
        #expect(try bars(Den.lamp, .new(start: Self.arrive.start, hours: Den.hours(6, 8), [.init(light: Den.lamp, on: true)]))
            == ["Floor Lamp On When Someone Comes In would run 6-8 new"])
        #expect(try bars(Den.shelf, .new(start: .time(TimeOfDay(hour: 9, minute: 0)), hours: nil, [.init(light: Den.shelf, on: false)])).isEmpty)
    }

    @Test func onlyItsOwnLineMoves() throws {
        let (_, kept) = try setUp([(Den.lamp, early(Den.lamp))]), id = kept.suggestions[0].id, why = kept.suggestions[0].why
        kept.tweak(id) { $0.set(Den.hours(5, 10)) }
        #expect(kept[id]?.bars.map(\.pieces) == [[300..<600], [480..<1260]] && kept[id]?.why == why)
    }

    // MARK: Tweaking (T1 to T3)

    @Test(arguments: [0, 1]) func eachLightCanBeLeftOut(_ index: Int) async throws {
        let (home, kept) = try setUp([(Den.shelf, off()), ("spot", off("spot"))]), card = try #require(kept.suggestions.first)
        #expect(kept.suggestions.count == 1 && card.draft?.hasSquares == true && card.draft?.leftOut.isEmpty == true)
        let out = card.lights[index], stays = card.lights[1 - index]
        kept.tweak(card.id) { $0.include(out.id, false) }
        let tweaked = try #require(kept[card.id])
        #expect(tweaked.title == "Turn Off \(stays.name) When Vacant" && tweaked.why[0].hasPrefix("It was on in the empty room"))
        #expect(tweaked.changes[0].marks.map(\.isIncluded) == [index != 0, index != 1] && tweaked.copyText.contains("- \(out.name) off (left out)"))
        await make(card, kept, home)
        #expect(home["empty"]?.draft.steps.map(\.channelID) == [Den.lamp, Den.purifier, stays.id] && kept[card.id]?.outcome?.lines == ["Empty Den changed: \(stays.name) off."])
    }

    /// The full title, and nothing to make.
    @Test func withEveryLightLeftOutItCantBeMade() async throws {
        let (home, kept) = try setUp([(Den.shelf, off()), ("spot", off("spot"))]), card = kept.suggestions[0]
        for light in card.lights { kept.tweak(card.id) { $0.include(light.id, false) } }
        #expect(kept[card.id]?.title == card.title && kept[card.id]?.draft?.isReady == false && kept[card.id]?.draft?.whyNotReady != nil)
        await make(card, kept, home)
        #expect(home.saves.isEmpty)
        // One light has no square to turn off.
        let (_, one) = try setUp([(Den.shelf, off())])
        one.tweak(one.suggestions[0].id) { $0.include(Den.shelf, false) }
        #expect(one.suggestions[0].draft?.hasSquares == false && one.suggestions[0].draft?.isReady == true)
    }

    @Test func tweakedHoursAndLevelReachTheWrite() async throws {
        let (home, kept) = try setUp([(Den.shelf, on()), ("spot", early("spot"))])
        let level = kept.suggestions[0], hours = kept.suggestions[1]
        #expect(level.changes[0].marks[0].chip == .level(40) && hours.changes[0].marks[0].chip == .hours(Den.hours(6, 8)))
        #expect(level.draft?.makeTitle == "Make Change" && hours.draft?.makeTitle == "Add Automation")
        kept.tweak(level.id) { $0.set(65, for: Den.shelf) }
        // Into the night is up to whoever tweaks it.
        kept.tweak(hours.id) { $0.set(Den.hours(5, 9)) }
        await make(level, kept, home)
        await make(hours, kept, home)
        #expect(home["in"]?.draft.steps == Self.arrive.steps + [.init(channelID: Den.shelf, on: true, level: 65)])
        #expect(home["in"]?.draft.conditions == Self.arrive.conditions && home["in"]?.draft.start == Self.arrive.start)
        let new = try #require(home.automations.last)
        #expect(new.draft.conditions == [.between(TimeOfDay(hour: 5, minute: 0), TimeOfDay(hour: 9, minute: 0))] && new.draft.start == Den.emptyDen.start)
        #expect(new.isEnabled && new.name == "Spot Off When Empty" && new.draft.steps == [.init(channelID: "spot", on: false)])
        #expect(kept[hours.id]?.outcome?.lines == ["Spot Off When Empty was added, and it’s on."])
    }

    @Test func theSameStartAndEndCantBeMade() async throws {
        let (home, kept) = try setUp([("spot", early("spot"))]), card = kept.suggestions[0]
        kept.tweak(card.id) { $0.set(Den.hours(8, 8)) }
        #expect(kept[card.id]?.draft?.isReady == false && kept[card.id]?.cautions == ["Start and end are the same time. Pick a later end."])
        await make(card, kept, home)
        #expect(home.saves.isEmpty)
        // Nor what it does already.
        let lights = AutomationDraft(triggerID: "empty", name: "Empty Den", start: Den.emptyDen.start, conditions: Den.emptyDen.conditions,
                                     steps: [.init(channelID: Den.lamp, on: false)])
        let (same, other) = try setUp([(Den.lamp, .hours(automation: "empty", Den.hours(6, 21)))], home: [Den.automation(lights)])
        other.tweak(other.suggestions[0].id) { $0.set(Den.hours(8, 21)) }
        #expect(other.suggestions[0].draft?.isReady == false)
        other.tweak(other.suggestions[0].id) { $0.set(Den.hours(7, 21)) }
        await make(other.suggestions[0], other, same)
        #expect(SuggestionHours(same["empty"]?.draft.conditions ?? []) == Den.hours(7, 21) && same["empty"]?.draft.steps == lights.steps)
    }

    @Test func tweaksAreKeptUntilTheLightIsRunAgain() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), file = folder.appending(path: "suggestions.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        let (_, kept) = try setUp([(Den.shelf, early(Den.shelf))], file: file), id = kept.suggestions[0].id
        kept.tweak(id) { $0.set(Den.hours(5, 9)) }
        #expect(SuggestionStore(file: file)[id]?.draft?.changes.first?.hours == Den.hours(5, 9))
        kept.replace([Den.shelf], in: Den.roomID, isRoom: false, with: [])
        #expect(SuggestionStore(file: file).suggestions.isEmpty)
    }

    /// Closed in the middle of a write: what came of it isn't known, and it says so.
    @Test func aWriteTheAppDidntFinishIsSaid() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), file = folder.appending(path: "suggestions.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        let (_, kept) = try setUp([(Den.shelf, off())], file: file), id = kept.suggestions[0].id
        kept.settle(id, SuggestionOutcome(state: .making, lines: []))
        let outcome = SuggestionStore(file: file)[id]?.outcome
        #expect(outcome?.state == .left && outcome?.lines == ["The app closed before this finished. Check Empty Den in the Home app."])
    }

    // MARK: What to know first (T3a)

    @Test func theWarningSymbolSaysEachReason() throws {
        func cautions(_ light: String, _ change: SuggestionChange, _ home: [HomeAutomations.Automation] = Self.both, moved: Bool = false) throws -> [String] {
            try setUp([(light, change)], home: home, hasHomeActions: moved).1.suggestions[0].cautions.map(\.plain)
        }
        let asleep = "Someone may be asleep between 10 PM and 6 AM."
        // Nothing to know, and turning off overnight isn't something to know.
        #expect(try cautions(Den.shelf, off()).isEmpty && cautions(Den.shelf, on()).isEmpty)
        #expect(try cautions("spot", .new(start: Den.emptyDen.start, hours: Den.hours(20, 7), [.init(light: "spot", on: false)])).isEmpty)
        #expect(try cautions("spot", .new(start: Self.arrive.start, hours: Den.hours(20, 7), [.init(light: "spot", on: true)])) == [asleep])
        #expect(try cautions("spot", .new(start: Self.arrive.start, hours: nil, [.init(light: "spot", on: true)])) == [asleep])
        #expect(try cautions("spot", .new(start: .time(TimeOfDay(hour: 23, minute: 0)), hours: nil, [.init(light: "spot", on: true)])) == [asleep])
        // New hours go by everything the automation would do in them.
        var lights = Den.emptyDen
        lights.steps = [.init(channelID: Den.lamp, on: false)]
        #expect(try cautions(Den.lamp, .hours(automation: "empty", Den.hours(8, 23)), [Den.automation(lights)]).isEmpty)
        lights.steps.append(.init(channelID: "spot", on: true))
        #expect(try cautions(Den.lamp, .hours(automation: "empty", Den.hours(8, 23)), [Den.automation(lights)]) == [asleep])
        #expect(try cautions(Den.lamp, .hours(automation: "empty", Den.hours(7, 21)), [Den.automation(lights)]).isEmpty)
        // A Home-made one's actions would move into a scene (T7), but not for new hours alone.
        let scene = "Empty Den was made in the Home app. Changing it moves its actions into a scene of their own."
        #expect(try cautions(Den.shelf, off(), moved: true) == [scene])
        #expect(try cautions(Den.lamp, .hours(automation: "empty", Den.hours(7, 21)), moved: true).isEmpty)
        // Turned on, it does the rest of what it does; with several reasons, each is there.
        var night = Self.arrive
        night.conditions = []
        night.steps.append(.init(channelID: Den.lamp, on: true, level: 30))
        let several = try cautions(Den.lamp, .turnOn(automation: "in"), [Den.automation(night, on: false)])
        #expect(several.count == 2 && several[0] == asleep && several[1].hasPrefix("Turned on, Den Arrive also sets: ") && several[1].contains("Den Purifier"))
    }

    // MARK: Making it (T4 to T8)

    @Test(arguments: [AppRole.everyday, .kid]) func onlySetupWrites(_ role: AppRole) async throws {
        let (home, kept) = try setUp([(Den.shelf, off())]), id = kept.suggestions[0].id
        await kept.make(id, in: home, role: role, pauses: { [] }) { _, _ in }
        #expect(home.saves.isEmpty && kept[id]?.outcome == nil)
        await make(kept.suggestions[0], kept, home)
        await kept.undo(id, in: home, role: role, pauses: { [] }) { _, _ in }
        #expect(home.saves.count == 1 && kept[id]?.outcome?.state == .made)
    }

    /// A double tap, or another card's button, while one is being written.
    @Test func oneWriteAtATime() async throws {
        let (home, kept) = try setUp([(Den.shelf, off()), (Den.shelf, on())]), cards = kept.suggestions
        async let first: Void = make(cards[0], kept, home)
        async let again: Void = make(cards[0], kept, home)
        async let other: Void = make(cards[1], kept, home)
        _ = await (first, again, other)
        #expect(home.saves.count == 1 && kept.writing == nil && kept.suggestions.count { $0.outcome?.state == .made } == 1)
        // Made, it isn't made twice.
        let made = try #require(kept.suggestions.first { $0.outcome?.state == .made })
        await make(made, kept, home)
        #expect(home.saves.count == 1)
    }

    /// Someone can't take the card away, tweak it or run over it in the middle.
    @Test func aCardBeingWrittenStays() async throws {
        let (home, kept) = try setUp([(Den.shelf, off())]), id = kept.suggestions[0].id
        home.meanwhile = { _ in
            // Nor pause or stop its automation.
            #expect(kept.writingAutomation == "empty" && kept.isBusy)
            kept.dismiss(id)
            kept.tweak(id) { $0.set(Den.hours(1, 2)) }
            kept.replace([Den.shelf], in: Den.roomID, isRoom: true, with: [])
        }
        await make(kept.suggestions[0], kept, home)
        #expect(kept[id]?.outcome?.state == .made && kept.writingAutomation == nil && !kept.isBusy)
    }

    /// The editor's Save and a card's button take the same turn.
    @Test func theEditorAndACardDontWriteAtOnce() async throws {
        let container = HomeData.container(inMemory: true)
        defer { withExtendedLifetime(container) {} }
        let (home, kept) = try setUp([(Den.shelf, off())]), id = kept.suggestions[0].id, builder = AutomationBuilder(writer: SampleAutomationWriter())
        let vocabulary = AutomationVocabulary(room: try #require(home.room))
        var draft = Self.arrive
        draft.steps[0].level = 50
        func save() async { await builder.save(enable: true, store: home, vocabulary: vocabulary, choice: .onDevice, context: container.mainContext, suggestions: kept) }
        builder.show(draft, prompt: "", modelLine: nil)
        #expect(kept.begin(id))
        await save()
        #expect(home.saves.isEmpty && builder.draft == draft && !builder.saving)
        kept.end()
        // The other way round.
        home.meanwhile = { _ in #expect(kept.isBusy && !kept.begin(id)) }
        await save()
        #expect(home.saves.count == 1 && home["in"]?.draft == draft && !kept.isBusy)
        #expect(kept.beginEditorSave())
        await make(kept.suggestions[0], kept, home)
        #expect(home.saves.count == 1 && kept[id]?.outcome == nil)
        kept.endEditorSave()
    }

    /// Nor does the editor say nothing changed unless that's how the home reads.
    @Test(arguments: [false, true]) func theEditorSaysNothingChangedOnlyWhenThatsSo(_ wentThrough: Bool) async throws {
        let container = HomeData.container(inMemory: true)
        defer { withExtendedLifetime(container) {} }
        let home = WritableHomeStore(Self.both), builder = AutomationBuilder(writer: SampleAutomationWriter())
        var draft = Self.arrive
        draft.steps[0].level = 50
        (home.refuses, home.appliesRefused) = ("change its actions", wentThrough)
        builder.show(draft, prompt: "", modelLine: nil)
        await builder.save(enable: true, store: home, vocabulary: AutomationVocabulary(room: try #require(home.room)), choice: .onDevice, context: container.mainContext)
        #expect(builder.saveFailure == "HomeKit wouldn't change its actions (Not allowed). " + (wentThrough ? "Check this automation in the Home app." : "Nothing was changed."))
    }

    /// Someone's own change in the middle of a save is said, and still stops the other card (T6).
    @Test(arguments: ["condition", "color", "power"]) func someoneElsesChangeDuringASaveIsNotTakenForOurs(_ what: String) async throws {
        // Two runs, one light each: two cards about the same automation.
        let (home, kept) = try setUp([(Den.shelf, on())])
        kept.replace([Den.lamp], in: Den.roomID, isRoom: false, with:
            try setUp([(Den.lamp, .add(automation: "in", [.init(light: Den.lamp, on: true, level: 30)]))]).1.suggestions)
        try #require(kept.suggestions.map(\.automationID) == ["in", "in"])
        home.atTheEnd = { home in
            home.edit("in") { automation in
                switch what {
                case "condition": automation.draft.conditions.append(.dark(true))
                case "power": automation.isEnabled = false
                // Even on the very light this save was about.
                default: automation.draft.steps[1].color = .white(kelvin: 2700)
                }
            }
        }
        let (first, second) = (kept.suggestions[0], kept.suggestions[1])
        await make(first, kept, home)
        home.atTheEnd = nil
        #expect(kept[first.id]?.outcome?.state == .left && kept[first.id]?.outcome?.lines.first?.hasPrefix("HomeKit saved Den Arrive, but not just as asked. Now ") == true)
        let saves = home.saves.count
        await make(second, kept, home)
        #expect(home.saves.count == saves && kept[second.id]?.outcome?.lines == ["Den Arrive was changed since this was suggested. Run Suggest Changes again."])
    }

    /// Off only because it's paused: the on card still says it turns the light off.
    @Test func aPausedAutomationIsReadAsPaused() async throws {
        var empty = Den.emptyDen
        empty.triggerID = "paused"
        let (home, kept) = try setUp([(Den.shelf, .add(automation: "paused", [.init(light: Den.shelf, on: false)])), (Den.shelf, on())],
                                     home: [Den.automation(empty, on: false), Den.automation(Self.arrive)])
        let out = kept.suggestions[0], back = kept.suggestions[1]
        await make(out, kept, home)
        #expect(kept[out.id]?.outcome?.state == .made && home["paused"]?.isEnabled == false)
        #expect(kept[back.id]?.why == ["Empty Den now turns this light off, and nothing turns it back on."])
        await undo(out, kept, home)
        #expect(kept[out.id]?.outcome == nil && kept[out.id]?.why == out.why && kept[back.id]?.why == back.why)
    }

    /// Another one for the same light gets a name of its own, by what the home had at the run.
    @Test func aNewOnesNameIsntTaken() async throws {
        var first = Den.emptyDen, second = Den.emptyDen
        (first.triggerID, first.name) = ("first", "Spot off when empty")
        (second.triggerID, second.name) = ("second", "Spot Off When Empty 3")
        let (home, kept) = try setUp([("spot", early("spot")), ("spot", .new(start: Den.emptyDen.start, hours: Den.hours(21, 23), [.init(light: "spot", on: false)]))],
                                     home: Self.both + [Den.automation(first), Den.automation(second)])
        #expect(kept.suggestions.map(\.changes[0].name) == ["Spot Off When Empty 2", "Spot Off When Empty 4"])
        for card in kept.suggestions { await make(card, kept, home) }
        #expect(kept.suggestions.allSatisfy { $0.outcome?.state == .made } && home.automations.suffix(2).map(\.name) == ["Spot Off When Empty 2", "Spot Off When Empty 4"])
        #expect(kept.suggestions.map { $0.draft?.name } == ["Spot Off When Empty 2", "Spot Off When Empty 4"])
    }

    @Test(arguments: ["start", "hours", "conditions", "actions", "power", "name", "gone", "other actions", "locks", "unread", "shared", "turn off after", "set in Home"]) func oneChangedSinceTheRunIsLeftAlone(_ what: String) async throws {
        let (home, kept) = try setUp([(Den.shelf, off())]), id = kept.suggestions[0].id
        home.edit("empty") { automation in
            switch what {
            case "start": automation.draft.start = .presence(sensorID: Den.sensor, detected: true)
            case "hours": automation.draft.conditions = [.between(TimeOfDay(hour: 9, minute: 0), TimeOfDay(hour: 21, minute: 0))]
            case "conditions": automation.draft.conditions.append(.dark(true))
            case "actions": automation.draft.steps[1].level = 50
            case "power": automation.isEnabled = false
            case "name": automation.draft.name = "Den Empty"
            case "other actions": automation.alsoSets = [.init(serviceID: "heat", text: "Heater: Target Temperature 20")]
            case "locks": automation.securing = [.init(name: "Side Door", kind: .lock, isSecured: false)]
            case "unread": automation.hasUnread = true
            case "shared": automation.draft.lockedScene = "Leaving"
            case "turn off after": automation.draft.turnOffAfterMinutes = 30
            case "set in Home": automation.draft.conditions.append(.setInHome(index: 1, fingerprint: "sunset"))
            default: break
            }
        }
        if what == "gone" { home.set(home.automations.filter { $0.id != "empty" }) }
        let before = home.automations
        await make(kept.suggestions[0], kept, home)
        #expect(home.saves.isEmpty && home.automations == before && kept[id]?.outcome?.state == .unchanged)
        #expect(kept[id]?.outcome?.lines.first?.hasSuffix("Run Suggest Changes again.") == true && kept[id]?.isOpen == true)
    }

    /// A condition only Home can show, changed in place.
    @Test func aConditionSetInHomeIsCompared() async throws {
        var draft = Den.emptyDen
        draft.conditions.append(.setInHome(index: 1, fingerprint: "sunset"))
        let (home, kept) = try setUp([(Den.shelf, off())], home: [Den.automation(draft)]), before = home.automations
        home.edit("empty") { $0.draft.conditions[1] = .setInHome(index: 1, fingerprint: "sunrise") }
        await make(kept.suggestions[0], kept, home)
        #expect(home.saves.isEmpty && kept.suggestions[0].outcome?.state == .unchanged)
        home.set(before)
        await make(kept.suggestions[0], kept, home)
        #expect(kept.suggestions[0].outcome?.state == .made)
    }

    /// The room's list hasn't caught up with the home: a save would start from what it has.
    @Test func aRoomThatsBehindIsntWrittenFrom() async throws {
        let (home, kept) = try setUp([(Den.shelf, off())]), current = home.room
        home.room?.automations[0].draft?.steps.removeLast()
        await make(kept.suggestions[0], kept, home)
        #expect(home.saves.isEmpty && kept.suggestions[0].outcome?.state == .unchanged)
        home.room = current
        await make(kept.suggestions[0], kept, home)
        #expect(home.saves.count == 1)
        home.room?.automations[0].draft?.steps.removeLast()
        await undo(kept.suggestions[0], kept, home)
        #expect(home.saves.count == 1 && kept.suggestions[0].outcome?.state == .made)
    }

    /// What's only read in another order isn't a change.
    @Test func theSameInAnotherOrderIsTheSame() async throws {
        let (home, kept) = try setUp([(Den.shelf, off())])
        home.edit("empty") { $0.draft.steps.reverse() }
        await make(kept.suggestions[0], kept, home)
        #expect(kept.suggestions[0].outcome?.state == .made)
    }

    /// A new automation is several steps; whichever is refused, the ones before it are taken back.
    @Test(arguments: ["make a scene", "make it", "change its actions", "turn it on"]) func aRefusedStepTakesANewOneAway(_ step: String) async throws {
        let (home, kept) = try setUp([("spot", early("spot"))]), id = kept.suggestions[0].id
        home.refuses = step
        await make(kept.suggestions[0], kept, home)
        #expect(home.saves.count == 1 && home.automations == Self.both && home.sets.isEmpty && kept[id]?.outcome?.state == .unchanged && kept[id]?.isOpen == true)
        #expect(kept[id]?.outcome?.lines == ["HomeKit didn't save it: Not allowed"])
        home.refuses = nil
        await make(kept.suggestions[0], kept, home)
        #expect(kept[id]?.outcome?.state == .made)
    }

    /// As are the steps in one there already is.
    @Test(arguments: ["change its conditions", "change its actions", "turn it on"]) func aRefusedStepPutsTheRestBack(_ step: String) async throws {
        var lights = Den.emptyDen
        lights.steps = [.init(channelID: Den.lamp, on: false)]
        let home = WritableHomeStore([Den.automation(lights, on: false)]), kept = SuggestionStore(file: nil), before = home.automations
        let facts = try [Den.shelf, "spot"].map { try Den.facts($0, home: try #require(home.homeAutomations())) }
        kept.replace([Den.shelf], in: Den.roomID, isRoom: true, with: Suggestion.make(
            [SuggestionPlan(changes: [.hours(automation: "empty", Den.hours(6, 21)), .add(automation: "empty", [.init(light: Den.shelf, on: false)]),
                                      .turnOn(automation: "empty")], facts: [facts[0]])],
            records: [:], roomID: Den.roomID, room: "Den", date: .now))
        let id = kept.suggestions[0].id
        home.refuses = step
        await make(kept.suggestions[0], kept, home)
        #expect(home.saves.count == 1 && home.automations == before && kept[id]?.outcome?.state == .unchanged && kept[id]?.isOpen == true)
        #expect(kept[id]?.outcome?.lines == ["HomeKit wouldn't \(step) (Not allowed). Nothing was changed."])
        home.refuses = nil
        await make(kept.suggestions[0], kept, home)
        #expect(kept[id]?.outcome?.state == .made && home["empty"]?.isEnabled == true && home["empty"]?.draft.steps.count == 2)
    }

    @Test func whatCouldntBePutBackIsSaidExactly() async throws {
        // Hours took, turning it on didn't, and the hours wouldn't go back.
        var lights = Den.emptyDen
        lights.steps = [.init(channelID: Den.lamp, on: false)]
        let home = WritableHomeStore([Den.automation(lights, on: false)]), kept = SuggestionStore(file: nil)
        let facts = try Den.facts(Den.lamp, home: try #require(home.homeAutomations()))
        kept.replace([Den.lamp], in: Den.roomID, isRoom: true, with: Suggestion.make(
            [SuggestionPlan(changes: [.hours(automation: "empty", Den.hours(6, 21)), .turnOn(automation: "empty")], facts: [facts])],
            records: [:], roomID: Den.roomID, room: "Den", date: .now))
        let id = kept.suggestions[0].id
        (home.refuses, home.keepsSteps) = ("turn it on", true)
        await make(kept.suggestions[0], kept, home)
        #expect(kept[id]?.outcome?.state == .left && kept[id]?.isOpen == false)
        #expect(kept[id]?.outcome?.lines.map(\.plain) == [
            "HomeKit wouldn't turn it on (Not allowed), and wouldn't take these back: change its conditions. Check this automation in the Home app.",
            "Left changed in Empty Den: it runs from 6 AM to 9 PM."])
        #expect(kept[id]?.copyText.contains("RESULT") == true)

        // A new one that couldn't be taken away again.
        let (other, news) = try setUp([("spot", early("spot"))])
        (other.refuses, other.keepsSteps) = ("change its actions", true)
        await make(news.suggestions[0], news, other)
        #expect(news.suggestions[0].outcome?.state == .left && news.suggestions[0].outcome?.lines == [
            "HomeKit didn't save it (Not allowed), and these stayed in the home: the automation Spot Off When Empty, the scene Actions set-made-1. Remove them in the Home app.",
            "Spot Off When Empty is in the home, unfinished. Remove it in the Home app."])
    }

    /// Never "changed" or "put back" when that can't be seen.
    @Test func whatCantBeReadBackIsSaid() async throws {
        for refuses in [nil, "change its actions"] {
            let (home, kept) = try setUp([(Den.shelf, off())])
            (home.goesDark, home.refuses) = (true, refuses)
            await make(kept.suggestions[0], kept, home)
            #expect(kept.suggestions[0].outcome?.state == .left && kept.suggestions[0].outcome?.isCareful == true && kept.suggestions[0].outcome?.undo == nil)
            #expect(kept.suggestions[0].outcome?.lines == (refuses == nil ? ["HomeKit said it saved Empty Den, but it can’t be read back. Check it in the Home app."]
                : ["HomeKit wouldn't change its actions (Not allowed).", "The home can’t be read again to check. Look at Empty Den in the Home app."]))
        }
        // Someone else changed it in the middle of the save: that's said too.
        let (home, kept) = try setUp([(Den.shelf, off())])
        home.meanwhile = { $0.edit("empty") { $0.draft.conditions.append(.dark(true)) } }
        home.refuses = "change its actions"
        await make(kept.suggestions[0], kept, home)
        #expect(kept.suggestions[0].outcome?.state == .left)
        #expect(kept.suggestions[0].outcome?.lines == ["HomeKit wouldn't change its actions (Not allowed).", "Left changed in Empty Den: its other conditions are different."])
    }

    /// HomeKit says no, and did it anyway: "Nothing was changed." isn't said, here or for Undo.
    @Test func aRefusalThatWentThroughIsntCalledUnchanged() async throws {
        let (home, kept) = try setUp([(Den.shelf, off())])
        (home.refuses, home.appliesRefused) = ("change its actions", true)
        await make(kept.suggestions[0], kept, home)
        #expect(kept.suggestions[0].outcome?.state == .left)
        #expect(kept.suggestions[0].outcome?.lines == ["HomeKit wouldn't change its actions (Not allowed).", "Left changed in Empty Den: it sets Shelf Light off."])

        let (other, news) = try setUp([(Den.shelf, off())])
        await make(news.suggestions[0], news, other)
        (other.refuses, other.appliesRefused) = ("change its actions", true)
        await undo(news.suggestions[0], news, other)
        #expect(news.suggestions[0].outcome?.state == .left)
        #expect(news.suggestions[0].outcome?.lines == ["Undo didn’t finish. HomeKit wouldn't change its actions (Not allowed).", "Check Empty Den in the Home app."])

        // Nor when the home can't be read again.
        let (dark, unread) = try setUp([(Den.shelf, off())])
        (dark.refuses, dark.goesDark) = ("change its actions", true)
        await make(unread.suggestions[0], unread, dark)
        #expect(unread.suggestions[0].outcome?.lines == ["HomeKit wouldn't change its actions (Not allowed).",
                                                          "The home can’t be read again to check. Look at Empty Den in the Home app."])
    }

    @Test func theSceneAHomeMadeOneMovesToIsSaidBeforeAndAfter() async throws {
        let (home, kept) = try setUp([(Den.shelf, off())]), id = kept.suggestions[0].id
        var recorded: [String] = []
        // The card didn't know, so the first tap only says so.
        home.homeMade = ["empty"]
        // Where the room has Convert rows, only those convert one (W2a, H11).
        await kept.make(id, in: home, role: .setup, pauses: { [] }) { _, _ in }
        #expect(home.saves.isEmpty && home.homeMade == ["empty"] && kept[id]?.outcome?.lines.first?.contains("Convert it to a scene first") == true)
        for index in home.room?.sensors.indices ?? 0..<0 where home.room?.sensors[index].kind == .occupancy { home.room?.sensors[index].kind = .motion }
        await kept.make(id, in: home, role: .setup, pauses: { [] }) { recorded.append("\($0) \($1)") }
        #expect(home.saves.isEmpty && kept[id]?.outcome?.state == .unchanged && kept[id]?.cautions.count == 1)
        await kept.make(id, in: home, role: .setup, pauses: { [] }) { recorded.append("\($0) \($1)") }
        #expect(recorded == ["empty set-empty"] && kept[id]?.outcome?.state == .made && kept[id]?.outcome?.lines.last == "Its actions are in a scene of their own now.")
        #expect(home.homeMade.isEmpty)
        await undo(kept.suggestions[0], kept, home)
        #expect(home["empty"]?.draft == Den.emptyDen && kept[id]?.isOpen == true)
        #expect(kept[id]?.outcome?.lines == ["Empty Den does what it did before. Its actions stay in a scene of their own."])
    }

    /// T8: a scene, one whose actions are a scene, or one the app's saving won't take.
    @Test func whatHasToBeChangedInHomeSaysSo() async throws {
        var shared = Den.emptyDen, elsewhere = Den.emptyDen
        shared.lockedScene = "Leaving"
        elsewhere.steps.append(.init(channelID: "elsewhere", on: false))
        for (change, automations) in [(.scene("leaving", [.init(light: Den.shelf, on: false)]), Self.both), (off(), [Den.automation(shared)]),
                                      (off(), [Den.automation(elsewhere)])] as [(SuggestionChange, [HomeAutomations.Automation])] {
            let (home, kept) = try setUp([(Den.shelf, change)], home: automations)
            #expect(kept.suggestions[0].draft?.cannot?.hasSuffix("Change it in the Home app.") == true && kept.suggestions[0].draft?.opensInEditor == false && kept.suggestions[0].cautions.isEmpty)
            await make(kept.suggestions[0], kept, home)
            #expect(home.saves.isEmpty)
        }
    }

    // MARK: Quick Add (W3, A1 to A6)

    private func add(_ card: Suggestion, _ kept: SuggestionStore, _ home: WritableHomeStore, role: AppRole = .setup) async {
        await kept.add(card.id, in: home, role: role, pauses: { self.pauses }) { _, _ in }
    }

    /// Add on the folded row does what the card's button does, tweaks included, with its Undo.
    @Test(arguments: ["off", "on", "new", "hours"]) func addDoesWhatTheButtonDoes(_ what: String) async throws {
        var lights = Den.emptyDen
        lights.steps = [.init(channelID: Den.lamp, on: false)]
        func start() throws -> (WritableHomeStore, SuggestionStore) {
            switch what {
            case "off": try setUp([(Den.shelf, off()), ("spot", off("spot"))])
            case "on": try setUp([(Den.shelf, on())])
            case "new": try setUp([("spot", early("spot"))])
            default: try setUp([(Den.lamp, .hours(automation: "empty", Den.hours(7, 21)))], home: [Den.automation(lights)])
            }
        }
        let (home, kept) = try start(), (other, button) = try start(), id = kept.suggestions[0].id
        for (store, id) in [(kept, id), (button, button.suggestions[0].id)] {
            store.tweak(id) { draft in
                switch what {
                case "off": draft.include("spot", false)
                case "on": draft.set(65, for: Den.shelf)
                case "new": draft.set(Den.hours(5, 9))
                default: draft.set(Den.hours(6, 21))
                }
            }
        }
        let before = home.automations
        #expect(kept[id]?.addsNow(in: home) == true)
        await add(kept.suggestions[0], kept, home)
        await make(button.suggestions[0], button, other)
        #expect(home.saves.count == 1 && home.saves.map(\.draft) == other.saves.map(\.draft) && home.saves.map(\.enable) == other.saves.map(\.enable))
        #expect(kept[id]?.isPlainlyMade == true && kept[id]?.outcome?.lines == button.suggestions[0].outcome?.lines && kept.opened == nil)
        await undo(kept.suggestions[0], kept, home)
        #expect(home.automations.map(\.draft) == before.map(\.draft) && kept[id]?.isOpen == true)
    }

    /// The first tap opens the card and never writes (A3), however often it's tapped.
    @Test(arguments: ["caution", "scene", "locked scene", "elsewhere", "nothing included", "hours", "moves", "would move"])
    func addOpensWhatHasToBeSeenFirst(_ what: String) async throws {
        var shared = Den.emptyDen, elsewhere = Den.emptyDen
        shared.lockedScene = "Leaving"
        elsewhere.steps.append(.init(channelID: "elsewhere", on: false))
        let (home, kept) = switch what {
        case "caution": try setUp([("spot", .new(start: Self.arrive.start, hours: Den.hours(20, 7), [.init(light: "spot", on: true)]))])
        case "scene": try setUp([(Den.shelf, .scene("leaving", [.init(light: Den.shelf, on: false)]))])
        case "locked scene": try setUp([(Den.shelf, off())], home: [Den.automation(shared)])
        case "elsewhere": try setUp([(Den.shelf, off())], home: [Den.automation(elsewhere)])
        case "nothing included": try setUp([(Den.shelf, off()), ("spot", off("spot"))])
        case "hours": try setUp([("spot", early("spot"))])
        case "moves": try setUp([(Den.shelf, off())], hasHomeActions: true)
        default: try setUp([(Den.shelf, off())])
        }
        let card = kept.suggestions[0]
        switch what {
        case "nothing included": for light in card.lights { kept.tweak(card.id) { $0.include(light.id, false) } }
        case "hours": kept.tweak(card.id) { $0.set(Den.hours(8, 8)) }
        case "would move":
            // Found out only after the run.
            #expect(card.addsNow(in: home))
            home.homeMade = ["empty"]
        default: break
        }
        let before = kept[card.id]
        #expect(before?.addsNow(in: home) == false)
        for _ in 1...2 { await add(card, kept, home) }
        #expect(home.saves.isEmpty && home.removals == 0 && kept[card.id] == before && kept.opened == card.id && !kept.isBusy)
    }

    @Test func aDoubleTapOnAddWritesOnce() async throws {
        let (home, kept) = try setUp([(Den.shelf, off()), (Den.shelf, on())]), cards = kept.suggestions
        home.meanwhile = { _ in #expect(kept.isBusy && kept.opened == nil) }
        async let first: Void = add(cards[0], kept, home)
        async let again: Void = add(cards[0], kept, home)
        async let other: Void = add(cards[1], kept, home)
        _ = await (first, again, other)
        #expect(home.saves.count == 1 && kept.opened == nil && kept.suggestions.count { $0.outcome?.state == .made } == 1)
    }

    @Test(arguments: [AppRole.everyday, .kid]) func onlySetupAdds(_ role: AppRole) async throws {
        let (home, kept) = try setUp([(Den.shelf, off())])
        await add(kept.suggestions[0], kept, home, role: role)
        #expect(home.saves.isEmpty && kept.opened == nil && kept.suggestions[0].outcome == nil)
    }

    /// Refused, or changed since: the card opens on what it says, as after its own button.
    @Test(arguments: [false, true]) func aRefusedAddOpensOnWhatItSays(_ isStale: Bool) async throws {
        let (home, kept) = try setUp([(Den.shelf, off())]), id = kept.suggestions[0].id
        if isStale { home.edit("empty") { $0.draft.steps.removeLast() } } else { home.refuses = "change its actions" }
        let before = home.automations.map(\.draft)
        await add(kept.suggestions[0], kept, home)
        #expect(home.saves.count == (isStale ? 0 : 1) && home.automations.map(\.draft) == before)
        #expect(kept[id]?.outcome?.state == .unchanged && kept[id]?.outcome?.lines.isEmpty == false && kept.opened == id)
    }

    // MARK: Undo (T9)

    @Test func undoTakesAwayANewAutomation() async throws {
        let (home, kept) = try setUp([("spot", early("spot"))]), id = kept.suggestions[0].id, before = kept.suggestions[0]
        await make(before, kept, home)
        #expect(home.automations.count == 3)
        await undo(before, kept, home)
        #expect(home.sets.isEmpty && home.automations == Self.both && home.removals == 1 && kept[id]?.outcome == nil && kept[id]?.changes == before.changes)

        // HomeKit won't: it's still made, and says so.
        await make(before, kept, home)
        home.refusesRemoval = true
        await undo(before, kept, home)
        #expect(home.automations.count == 3 && kept[id]?.outcome?.state == .made && kept[id]?.outcome?.lines.last == "HomeKit wouldn’t undo it (Not allowed).")
        (home.refusesRemoval, home.leavesScene) = (false, true)
        await undo(before, kept, home)
        let stayed = "Spot Off When Empty was removed, but its scene Actions set-made-2 stayed. Remove it in the Home app."
        #expect(home.automations.count == 2 && kept[id]?.outcome?.lines == [stayed])

        // Gone though HomeKit said no: its scene is still there, and is mentioned.
        let (other, news) = try setUp([("spot", early("spot"))])
        await make(news.suggestions[0], news, other)
        (other.refusesRemoval, other.appliesRefused) = (true, true)
        await undo(news.suggestions[0], news, other)
        #expect(other.automations.count == 2 && news.suggestions[0].outcome?.lines == [stayed.replacing("made-2", with: "made-1")])
    }

    @Test func undoPutsBackActionsAndHours() async throws {
        var lights = Den.emptyDen
        lights.conditions.insert(.dark(false), at: 0)
        lights.steps = [.init(channelID: Den.lamp, on: false)]
        let (home, kept) = try setUp([(Den.lamp, .hours(automation: "empty", Den.hours(6, 21)))], home: [Den.automation(lights)])
        await make(kept.suggestions[0], kept, home)
        #expect(home["empty"]?.draft.conditions == [.dark(false), .between(TimeOfDay(hour: 6, minute: 0), TimeOfDay(hour: 21, minute: 0))])
        // Refused, with everything back: it's still made.
        home.refuses = "change its conditions"
        await undo(kept.suggestions[0], kept, home)
        #expect(kept.suggestions[0].outcome?.state == .made && kept.suggestions[0].outcome?.lines.last?.hasPrefix("Undo didn’t work.") == true)
        home.refuses = nil
        await undo(kept.suggestions[0], kept, home)
        #expect(home["empty"]?.draft == lights && kept.suggestions[0].outcome == nil && kept.suggestions[0].isOpen)
    }

    /// Other hours made one with a break two (F3i, Z10), and Undo makes it one again.
    @Test func undoPutsBackHowABreakIsKept() async throws {
        var lights = Den.emptyDen
        lights.conditions += [.outside(TimeOfDay(hour: 12, minute: 30), TimeOfDay(hour: 15, minute: 0))]
        lights.steps = [.init(channelID: Den.lamp, on: false)]
        let (home, kept) = try setUp([(Den.lamp, .hours(automation: "empty", Den.hours(6, 21)))], home: [Den.automation(lights)])
        await make(kept.suggestions[0], kept, home)
        #expect(home["empty"]?.form.ids == ["750-900"] && kept.suggestions[0].outcome?.undo?.form == .one)
        // It's kept across launches.
        let undo = try #require(kept.suggestions[0].outcome?.undo)
        #expect(try JSONDecoder().decode(SuggestionOutcome.Undo.self, from: JSONEncoder().encode(undo)) == undo)
        // HomeKit keeps it as two: it says so.
        home.atTheEnd = { $0.edit("empty") { $0.form = BreakForm(labels: ["750-900": "Nap"]) } }
        await self.undo(kept.suggestions[0], kept, home)
        #expect(kept.suggestions[0].outcome?.state == .left && kept.suggestions[0].outcome?.lines.contains { $0.contains("as two automations in HomeKit") } == true)
        let (other, news) = try setUp([(Den.lamp, .hours(automation: "empty", Den.hours(6, 21)))], home: [Den.automation(lights)])
        await make(news.suggestions[0], news, other)
        await self.undo(news.suggestions[0], news, other)
        #expect(other["empty"]?.draft == lights && other["empty"]?.form == .one && news.suggestions[0].outcome == nil)
        // One that was two already stays so.
        let (pair, later) = try setUp([(Den.lamp, .hours(automation: "empty", Den.hours(6, 21)))], home: [Den.automation(lights, form: BreakForm(labels: ["750-900": "Nap"]))])
        await make(later.suggestions[0], later, pair)
        #expect(later.suggestions[0].outcome?.undo != nil && later.suggestions[0].outcome?.undo?.form == nil)
        await self.undo(later.suggestions[0], later, pair)
        #expect(pair["empty"]?.form.labels == ["750-900": "Nap"] && later.suggestions[0].outcome == nil)
    }

    @Test(arguments: [false, true]) func undoLeavesWhatSomeoneChangedSince(_ isNew: Bool) async throws {
        let (home, kept) = try setUp(isNew ? [("spot", early("spot"))] : [(Den.shelf, off())])
        await make(kept.suggestions[0], kept, home)
        let id = try #require(kept.suggestions[0].outcome?.undo?.triggerID)
        home.edit(id) { $0.draft.conditions = [] }
        let now = home.automations, saves = home.saves.count
        await undo(kept.suggestions[0], kept, home)
        #expect(home.automations == now && home.saves.count == saves && home.removals == 0)
        #expect(kept.suggestions[0].outcome?.lines.last?.hasSuffix("was changed since, so Undo did nothing.") == true)
    }

    @Test func theNextRunTakesAwayWhatWasMade() async throws {
        let (home, kept) = try setUp([(Den.shelf, off()), ("spot", off("spot"))])
        await make(kept.suggestions[0], kept, home)
        kept.replace([Den.lamp], in: Den.roomID, isRoom: false, with: [])
        #expect(kept.suggestions.count == 1)
        kept.replace([Den.shelf], in: Den.roomID, isRoom: false, with: [])
        #expect(kept.suggestions.isEmpty)
    }

    // MARK: The launch arguments

    @Test(arguments: SampleSuggestions.CardState.allCases) func theSampleCardsStates(_ state: SampleSuggestions.CardState) async throws {
        let bedroom = SampleHomeStore(), kept = SuggestionStore(file: nil)
        let library = UsageLibrary(keys: SampleUsage.keys) { now, days in SampleUsage.snapshot(now: now, offline: false, days: days) }
        await SampleSuggestions.seed(kept, bedroom: bedroom, library: library, choices: RoomChoices())
        let card = try #require(kept.suggestions.first)
        await SampleSuggestions.show(state, card.id, kept, bedroom)
        let now = try #require(kept[card.id])
        switch state {
        case .tweaked: #expect(now.draft != card.draft && now.isOpen && now.outcome == nil)
        case .failed: #expect(now.outcome?.state == .unchanged && now.outcome?.lines.first?.contains("Nothing was changed.") == true, "\(String(describing: now.outcome))")
        case .made: #expect(now.outcome?.state == .made && now.outcome?.undo != nil, "\(String(describing: now.outcome))")
        }
    }
}
