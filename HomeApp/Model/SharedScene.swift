import Foundation

// F3o - One Accent Lights Scene per Room: Lights at Dusk runs the accent lights' own scene, so a level is
// changed in one place. Which two may share, the row that makes them, and what it says. Pure:
// `StandardSetMaker` writes it, and `HomeKitSharedScene` is HomeKit's side. Vacant and its Vacant at Day Start
// share one the same way (F3.36): see `VacantAtStart`.

/// The scene one automation takes over from another, and what it's called from then on.
nonisolated struct SceneShare: Equatable, Sendable {
    var sceneID: String
    /// The accent lights' automation, or Vacant (F3.36), which has it now.
    var ownerID: String
    /// What it's called now.
    var name: String
    /// Its new name, where it still has the one this app gave it before (Q9).
    var newName: String?

    var nameAfter: String { newName ?? name }
}

nonisolated enum SharedScene {
    /// Whether two automations with these starts can share a scene: a room's accent lights and its Lights at Dusk,
    /// one for someone coming in, the other at sunset, or in the evening where it was moved to a set time; or its
    /// Vacant and Vacant at Day Start, one for the room emptying, the other at a time (F3.36, V2). That both are
    /// noted as this app's with the scene is for `MadeKeeper` to say.
    static func isPair(_ a: [AutomationDraft.Start], _ b: [AutomationDraft.Start]) -> Bool {
        func comesIn(_ starts: [AutomationDraft.Start]) -> Bool { if starts.count == 1, case .presence(_, true, _) = starts[0] { true } else { false } }
        func empties(_ starts: [AutomationDraft.Start]) -> Bool { if starts.count == 1, case .presence(_, false, _) = starts[0] { true } else { false } }
        func isTimed(_ starts: [AutomationDraft.Start]) -> Bool { if starts.count == 1, case .time = starts[0] { true } else { false } }
        func isDusk(_ starts: [AutomationDraft.Start]) -> Bool {
            guard starts.count == 1 else { return false }
            return switch starts[0] {
            case .sun(.sunset, _): true
            case .time(let time): time.minutes >= BedroomDay.noon
            default: false
            }
        }
        return comesIn(a) && isDusk(b) || comesIn(b) && isDusk(a) || empties(a) && isTimed(b) || empties(b) && isTimed(a)
    }

    /// Why one of the two can't get this start: Vacant and its Vacant at Day Start would stop being a pair, and
    /// neither could be changed here any more (F3.36, V2). The accents' two are as they were. `other`: the one it shares with.
    static func whyNoStart(_ new: AutomationDraft.Start, was: [AutomationDraft.Start], other: [AutomationDraft.Start]) -> String? {
        func empties(_ starts: [AutomationDraft.Start]) -> Bool { starts.contains { if case .presence(_, false, _) = $0 { true } else { false } } }
        guard empties(was) || empties(other), isPair(was, other), !isPair([new], other) else { return nil }
        return empties(was) ? String(localized: "Vacant at Day Start runs the same scene, so this has to start when the room is vacant.")
            : String(localized: "It runs the same scene as Vacant, so it has to start at a time.")
    }

    /// What an open row calls the other of the two: `part` is what the open one is for, `other` what the other is, where that's known.
    static func partnerName(of part: RoomPart?, _ other: StandardKind?) -> String {
        switch part {
        // "Everything" would sound like every automation (F3.36, V10).
        case .vacantAtStart: String(localized: "Vacant")
        case .vacant: (other ?? .vacantAtStart).shortName
        // In a room with only accents that's the one for the dark.
        case .dusk: (other ?? .secondaryLights).shortName
        default: (other ?? .dusk).shortName
        }
    }

    /// The automations a refused save made: its first, and any later part of it. One that ran the scene before
    /// the save, as the accent lights' does, is never among them.
    /// The scene goes too only when the save made it.
    static func madeBySave(first: String, _ triggers: [(id: String, runsScene: Bool)], before: Set<String>) -> Set<String> {
        Set(triggers.filter { $0.id == first || $0.runsScene && !before.contains($0.id) }.map(\.id))
    }
}

nonisolated extension StandardRoom {
    /// The accent lights' automation whose scene Lights at Dusk can run too (Q10), or in a room with only accents
    /// the one for the dark. It does nothing but turn on this room's lights, in a scene this app made.
    func sceneOwner(_ items: [Item]) -> Item? {
        let accents = items.filter { $0.kind == .secondaryLights }
        guard let owner = accents.isEmpty && hasOnlyAccents ? one(items.filter { $0.kind == .darkLights }) : one(accents) else { return nil }
        guard owner.lock == .unlocked, isPlain(owner), let start = owner.now.allStarts.first, isOccupied(start) == true else { return nil }
        return owner
    }

    private func one(_ items: [Item]) -> Item? { items.count == 1 ? items.first : nil }

    /// It's another device's own, such as a humidifier's night light.
    private func belongsToAnother(_ light: SuggestionLight) -> Bool { isAnothersOwn(light) || vocabulary.target(light.id)?.hardware == .anothersOwn }

    /// None of its lights that come on is a main one.
    private var hasOnlyAccents: Bool {
        let own = comeOnLights.filter { !belongsToAnother($0) }
        return !own.isEmpty && own.allSatisfy { role(of: $0, isAutomated: true).role == .secondary }
    }

    /// It only turns on accents, or another device's own light (Q11), in a scene that's this app's; it's on, and read in full.
    private func isPlain(_ item: Item) -> Bool {
        let night = nightChannels
        return item.now.isEnabled && item.now.sceneID != nil && item.now.sharedWith == nil && !item.now.hasHomeActions && item.now.allStarts.count == 1
            && item.draft.sceneName != nil && item.draft.lockedScene == nil && !item.draft.changesOtherRooms && item.draft.unsupported.isEmpty
            && item.now.alsoSets.isEmpty && item.now.securing.isEmpty && !item.now.hasUnread && item.now.limits.isEmpty
            && !item.draft.conditions.contains { if case .setInHome = $0 { true } else { false } }
            && !item.draft.steps.isEmpty && item.draft.steps.allSatisfy { step in
                guard step.turnsOn == true, step.other == nil, !night.contains(step.channelID), let light = lights.first(where: { $0.channelIDs.contains(step.channelID) }) else { return false }
                return belongsToAnother(light) || role(of: light, isAutomated: true).role == .secondary
            }
    }

    /// How that one's scene would be shared.
    func share(_ owner: Item) -> SceneShare? {
        guard let id = owner.now.sceneID, let name = owner.draft.sceneName else { return nil }
        let isOld = name.replacing(#/ \d+$/#, with: "") == "\(room.name) Secondary Lights"
        return SceneShare(sceneID: id, ownerID: owner.id, name: name, newName: isOld ? StandardKind.secondaryLights.sceneName(in: room.name).map(freeSceneName) : nil)
    }

    /// What the row says of a scene that gets its new name.
    func renameLine(_ share: SceneShare) -> StandardPlan.Line? {
        share.newName.map { .init(mark: .changes, text: String(localized: "Renames the accent lights’ scene to \($0)")) }
    }

    // MARK: Use One Accent Lights Scene (Q3, Q4)

    func oneScene(_ tweak: StandardTweak, _ items: [Item], dismissed: Bool) -> StandardPlan? {
        guard hasDay, !lacks(.dusk), let owner = sceneOwner(items), let dusk = one(items.filter { $0.kind == .dusk }), choices.locks[dusk.id] != true, isPlain(dusk),
              let share = share(owner), share.sceneID != dusk.now.sceneID, let old = dusk.draft.sceneName,
              choices.leftAlone.contains(StandardAsk.oneScene.key(dusk.id)) == dismissed else { return nil }
        if case .fixed = dusk.lock { return nil }
        var plan = plan(.oneScene, .time, tweak), draft = dusk.draft
        plan.under = dusk.id
        plan.waits = [dusk.id]
        plan.share = share
        (draft.steps, draft.sceneName) = (owner.draft.steps, share.nameAfter)
        plan.changes = [.init(id: dusk.id, name: dusk.name, kind: .share, draft: draft)]
        plan.basis = basis([owner, dusk])
        let its = timelineName(owner), name = timelineName(dusk)
        plan.title = String(localized: "Use One Accent Lights Scene")
        plan.closed = String(localized: "\(name) and \(its) share a scene")
        plan.warnings = differences(dusk.draft.steps, owner.draft.steps)
        plan.say = [String(localized: "\(name) runs the same scene as \(its), so a light’s level is changed in one place. When each one runs stays the same.")]
        if plan.warnings.isEmpty { plan.say.append(String(localized: "The lights come on as they do now.")) }
        plan.lines = [.init(mark: .changes, text: String(localized: "\(name) runs the scene \(share.nameAfter)")), renameLine(share),
                      .init(mark: .removes, text: String(localized: "Deletes the scene \(old)"))].compactMap(\.self)
        return plan
    }

    /// What's different at sunset once it runs that scene, light by light.
    private func differences(_ was: [AutomationDraft.Step], _ now: [AutomationDraft.Step]) -> [String] {
        func name(_ id: String) -> String { Self.the([vocabulary.target(id)?.name ?? String(localized: "a light")]) }
        var all: [String] = []
        for step in now {
            let who = name(step.channelID)
            guard let old = was.first(where: { $0.channelID == step.channelID }) else {
                all.append(String(localized: "\(who) will also come on at sunset."))
                continue
            }
            if step.level != old.level {
                if let level = step.level, let before = old.level { all.append(String(localized: "\(who) will come on at \(level)% at sunset, not \(before)%.")) } else if let level = step.level {
                    all.append(String(localized: "\(who) will come on at \(level)% at sunset."))
                } else { all.append(String(localized: "\(who) will come on at sunset at the brightness it had last.")) }
            }
            if step.color != old.color { all.append(String(localized: "\(who) will come on in another color at sunset.")) }
        }
        for step in was where !now.contains(where: { $0.channelID == step.channelID }) { all.append(String(localized: "\(name(step.channelID)) will no longer come on at sunset.")) }
        return all
    }

    // MARK: What follows (Q6)

    /// Says which other automation a row's new actions reach, since it runs the same scene.
    func sayingWhoFollows(_ plan: StandardPlan) -> StandardPlan {
        let items = items
        var plan = plan
        for change in plan.changes {
            switch change.kind {
            case .add, .edit, .takeOut: break
            case .turnOff:
                // Said once, by the one it follows.
                if let item = items.first(where: { $0.id == change.id }), item.kind != .dusk, item.kind != .vacantAtStart, let other = items.first(where: { $0.id == item.now.sharedWith }), plan.changes.contains(where: { $0.id == other.id && $0.kind == .turnOff }) {
                    plan.say.append(String(localized: "\(timelineName(other)) runs the same scene, so it’s turned off too."))
                }
                continue
            case .move, .hours, .time, .takeShade, .share: continue
            }
            guard let item = items.first(where: { $0.id == change.id }), item.draft.steps != change.draft.steps,
                  let other = items.first(where: { $0.id == item.now.sharedWith }) else { continue }
            plan.say.append(String(localized: "\(timelineName(other)) runs the same scene, so it changes too."))
        }
        return plan
    }
}
