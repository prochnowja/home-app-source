import Foundation
import HomeKit

// F3o - One Accent Lights Scene per Room: HomeKit's side of `SharedScene`. Lights at Dusk is given the accent
// lights' scene, moved onto it, or given one of its own again. Vacant at Day Start is given Vacant's (F3.36). The shared scene's actions are never written here.

extension HomeKitStore {
    static var notShareable: String { String(localized: "The automation it shares a scene with, or that scene, changed. Look at it again.") }

    /// What starts it, as this app reads it.
    static func starts(of trigger: HMTrigger, in home: HMHome) -> [AutomationDraft.Start] {
        guard let trigger = trigger as? HMEventTrigger else { return [] }
        let starts = plan(of: trigger, room: home.accessories, ownedSets: []).events.compactMap { AutomationMapping.start($0, airQuality: []) }
        // Not with one this app can't read.
        return starts.count == trigger.events.count ? starts : []
    }

    /// The accent lights' automation, or Vacant (F3.36), and its scene, while the scene is still this app's and only that one runs it.
    func sceneOwner(_ share: SceneShare, in home: HMHome) -> (trigger: HMTrigger, set: HMActionSet)? {
        guard ownedActionSetIDs(in: home).contains(share.sceneID),
              let trigger = home.triggers.first(where: { $0.uniqueIdentifier.uuidString == share.ownerID }), trigger.actionSets.count == 1,
              let set = trigger.actionSets.first, set.uniqueIdentifier.uuidString == share.sceneID, set.actionSetType == HMActionSetTypeUserDefined else { return nil }
        return (trigger, set)
    }

    /// After a new one was made with the scene: its new name and the notes, or all of it away again.
    func finishSharing(_ result: AutomationSaveResult, _ share: SceneShare, _ owner: HMTrigger, _ set: HMActionSet, before: Set<String>, in home: HMHome) async -> AutomationSaveResult {
        guard case .saved(let id, _) = result else { return result }
        func made() -> HMTrigger? { home.triggers.first { $0.uniqueIdentifier.uuidString == id && $0.actionSets.contains(set) } }
        // HomeKit can say yes before the home shows it.
        for _ in 0..<12 where made() == nil { try? await Task.sleep(for: .milliseconds(250)) }
        guard let new = made() else { return result }
        if let name = share.newName {
            do { try await rename(set, to: name, in: home) } catch {
                let made = takeAway(new, set, before: before, in: home)
                for trigger in made { try? await home.removeTrigger(trigger) }
                return AutomationSaveText.notMade(error: error.localizedDescription, leftAutomation: home.triggers.first(where: made.contains)?.name, leftScene: nil)
            }
        }
        note([new] + laters(of: new, before: before, set, in: home), with: owner, set, leaving: [], in: home)
        Log.debug("automation saved with a shared scene")
        return .saved(triggerID: id, actionSetID: share.sceneID)
    }

    /// The later parts of a new one with a break.
    private func laters(of first: HMTrigger, before: Set<String>, _ set: HMActionSet, in home: HMHome) -> [HMTrigger] {
        takeAway(first, set, before: before, in: home).filter { $0 != first }
    }

    /// Both are this app's with the scene from now on, on every device.
    private func note(_ parts: [HMTrigger], with owner: HMTrigger, _ set: HMActionSet, leaving: [MadeKeeper.HomeSet], in home: HMHome) {
        let id = set.uniqueIdentifier.uuidString
        func made(_ trigger: HMTrigger) -> MadeKeeper.HomeSet? { madeSets(of: trigger).first { $0.id == id } }
        guard let first = parts.first.flatMap(made), let owners = made(owner) else { return }
        noteShared(first, with: owners, leaving: leaving.first)
        // The accents' own later parts have the scene by its name now too.
        let others = self.parts(of: owner.uniqueIdentifier.uuidString, in: home).dropFirst()
        noteLaters(Set((parts.dropFirst() + others).compactMap(made).map(\.names)), gone: Set(leaving.dropFirst().map(\.names)))
    }

    /// It has the scene `id` alone again, and shares none.
    private func noteOwn(_ parts: [HMTrigger], _ id: String, was: [MadeKeeper.HomeSet], ownerID: String, in home: HMHome) {
        guard let first = parts.first else { return }
        if let set = was.first { noteUnshared(set) }
        noteMade(madeSets(of: first).filter { $0.id == id })
        let others = self.parts(of: ownerID, in: home).dropFirst()
        noteLaters(Set((parts.dropFirst() + others).flatMap { madeSets(of: $0) }.map(\.names)), gone: Set(was.dropFirst().map(\.names)))
        recordedActionSets[id] = first.uniqueIdentifier.uuidString
    }

    /// Undo for a new one: only the automation goes, and the scene gets the name it had. If it's the only one
    /// left on the scene by now, that goes with it.
    func removeAutomation(triggerID: String, unsharing share: SceneShare) async -> AutomationRemoval {
        let removal = await removeAutomation(triggerID: triggerID, actionSetID: share.sceneID)
        guard case .removed = removal, let home, let name = share.newName, let set = home.actionSets.first(where: { $0.uniqueIdentifier.uuidString == share.sceneID }), set.name == name else { return removal }
        do { try await rename(set, to: share.name, in: home) } catch { Log.debug("shared scene keeps its new name: \(error.localizedDescription)") }
        rebuildAfterOwnChange()
        return removal
    }

    private func rename(_ set: HMActionSet, to name: String, in home: HMHome) async throws {
        guard set.name != name else { return }
        let old = set.name
        do { try await Self.firstFreeName(SceneNames.candidates(exactly: name, taken: Self.namesInUse(home).filter { $0 != old })) { try await set.updateName($0) } } catch {
            // HomeKit can say no and have done it.
            guard set.name != old else { throw error }
        }
    }

    private func parts(of triggerID: String, in home: HMHome) -> [HMTrigger] {
        forgetBreakPairs()
        return breakPairs(in: home).ids(of: triggerID).compactMap { id in home.triggers.first { $0.uniqueIdentifier.uuidString == id } }
    }

    /// Moves Lights at Dusk onto the accent lights' scene, every part of a break, and deletes the one it had last
    /// (Q3). The parts don't match between steps, so they're the ones read here, not asked for again.
    func shareScene(_ share: SceneShare, with triggerID: String) async -> AutomationSaveResult {
        guard let home else { return .missingHome }
        let parts = parts(of: triggerID, in: home)
        guard let first = parts.first, let old = first.actionSets.first, parts.allSatisfy({ $0.actionSets == [old] }),
              old.actionSetType == HMActionSetTypeUserDefined, ownedActionSetIDs(in: home).contains(old.uniqueIdentifier.uuidString),
              let (owner, set) = sceneOwner(share, in: home), set != old, !parts.contains(owner),
              SharedScene.isPair(Self.starts(of: first, in: home), Self.starts(of: owner, in: home)) else { return .failed(Self.notShareable) }
        let was = parts.compactMap { madeSets(of: $0).first }, sceneName = set.name
        let journal = SaveJournal()
        defer { forgetBreakPairs(); rebuildAfterOwnChange() }
        do {
            try await SceneSwap(
                parts: parts.map { swap($0, from: old, to: { set }) },
                rename: share.newName.map { name in
                    .init(isDone: { set.name != sceneName }, change: { try await self.rename(set, to: name, in: home) }, undo: { try await set.updateName(sceneName) })
                },
                remove: { try await home.removeActionSet(old) },
                isGone: { !home.actionSets.contains(old) },
                isFree: { !home.triggers.contains { $0.actionSets.contains(old) } },
                kept: { .init(actionSetID: share.sceneID, note: String(localized: "Its own scene can’t be seen back on it, so it keeps \(set.name).")) }
            ).run(in: journal)
        } catch {
            let result = await refused(journal, error)
            // HomeKit wouldn't give the old one back, so it's a shared one after all: noted, both can still be changed.
            if parts.allSatisfy({ $0.actionSets == [set] }) { note(parts, with: owner, set, leaving: [], in: home) }
            return result
        }
        note(parts, with: owner, set, leaving: was, in: home)
        Log.debug("automation moved to a shared scene")
        return .saved(triggerID: triggerID, actionSetID: share.sceneID)
    }

    /// Gives it a scene of its own again, with what that did, and the shared one its name (Undo).
    func unshareScene(_ share: SceneShare, from triggerID: String, draft: AutomationDraft, roomID: String) async -> AutomationSaveResult {
        guard let home, let room = home.rooms.first(where: { $0.uniqueIdentifier.uuidString == roomID }) else { return .missingHome }
        let parts = parts(of: triggerID, in: home)
        guard let first = parts.first, let set = first.actionSets.first, set.uniqueIdentifier.uuidString == share.sceneID, parts.allSatisfy({ $0.actionSets == [set] }),
              // Never the last one off it, which would leave the scene to nobody.
              sharedActionSets(in: home)[share.sceneID]?.contains(share.ownerID) == true, let name = draft.sceneName else { return .failed(Self.notShareable) }
        let plan = AutomationMapping.plan(for: draft, airQuality: Self.airQualityIDs(in: room.accessories), purifiers: Self.purifierIDs(in: room.accessories))
        let services = Dictionary(room.accessories.flatMap(\.services).map { ($0.uniqueIdentifier.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        guard let writes = Self.writeActions(plan.writes, services: services), !writes.isEmpty else { return .failed(String(localized: "A device it sets isn't in this room any more.")) }
        let was = parts.compactMap { madeSets(of: $0).first }, sceneName = set.name
        let candidates = SceneNames.candidates(exactly: name, taken: Self.namesInUse(home)), sets = Set(home.actionSets.map(\.uniqueIdentifier))
        var made: HMActionSet?
        /// HomeKit can say no and have made it.
        func own() -> HMActionSet? {
            made = made ?? home.actionSets.first { !sets.contains($0.uniqueIdentifier) && candidates.contains($0.name) }
            return made.flatMap { home.actionSets.contains($0) ? $0 : nil }
        }
        let journal = SaveJournal()
        defer { forgetBreakPairs(); rebuildAfterOwnChange() }
        do {
            try await SceneSwap(
                make: .init(isDone: { own() != nil }, change: { try await Self.firstFreeName(candidates) { made = try await home.addActionSet(named: $0) } },
                            undo: { if let own = made ?? own() { try await home.removeActionSet(own) } }),
                actions: writes.map { write in
                    (Self.label(String(localized: "set"), write.characteristic), {
                        guard let own = own() else { throw CocoaError(.featureUnsupported) }
                        try await own.addAction(Self.setAction(write.characteristic, to: write.value as NSCopying))
                    })
                },
                parts: parts.map { swap($0, from: set, to: own) },
                isFilled: { (own()?.actions.count ?? 0) >= writes.count },
                // Only while it still has the name it was given.
                rename: share.newName != nil && share.newName == sceneName ? .init(isDone: { set.name != sceneName }, change: { try await self.rename(set, to: share.name, in: home) },
                                                                                  undo: { try await set.updateName(sceneName) }) : nil,
                kept: { own().map { .init(actionSetID: $0.uniqueIdentifier.uuidString, note: String(localized: "The shared scene can’t be seen back on it, so it keeps \($0.name).")) } }
            ).run(in: journal)
        } catch {
            let result = await refused(journal, error)
            // It keeps its own then, and the other has the shared one to itself.
            if let own = own(), parts.allSatisfy({ $0.actionSets == [own] }) { noteOwn(parts, own.uniqueIdentifier.uuidString, was: was, ownerID: share.ownerID, in: home) }
            return result
        }
        guard let own = own() else { return .failed(Self.notShareable) }
        let id = own.uniqueIdentifier.uuidString
        noteOwn(parts, id, was: was, ownerID: share.ownerID, in: home)
        Log.debug("automation moved off a shared scene")
        return .saved(triggerID: triggerID, actionSetID: id)
    }

    private func refused(_ journal: SaveJournal, _ error: any Error) async -> AutomationSaveResult {
        let undone = await journal.rollBack()
        Log.debug("shared scene stopped at \(journal.failedStep ?? "?"); rolled back: \(undone)")
        return AutomationSaveText.refused(step: journal.failedStep ?? String(localized: "save it"), error: error.localizedDescription, rolledBack: undone, left: journal.left, kept: journal.kept)
    }

    /// One automation from a scene to another.
    private func swap(_ trigger: HMTrigger, from old: HMActionSet, to new: @escaping () -> HMActionSet?) -> SceneSwap.Part {
        SceneSwap.Part(
            add: { if let set = new() { try await trigger.addActionSet(set) } else { throw CocoaError(.featureUnsupported) } },
            takeBack: { if let set = new() { try await trigger.removeActionSet(set) } },
            takeOff: { try await trigger.removeActionSet(old) },
            putBack: { try await trigger.addActionSet(old) },
            runsNew: { new().map(trigger.actionSets.contains) ?? false },
            runsOld: { trigger.actionSets.contains(old) })
    }
}

private extension AutomationSaveResult {
    static var missingHome: AutomationSaveResult { .failed(String(localized: "The home isn’t ready yet. Try again in a moment.")) }
}

/// Moving an automation, with every part a break makes of it, from one scene to another, step by step. The new
/// scene is on all of them before the old one comes off any, so none is ever without one, and nothing is deleted
/// until the home shows that nothing runs it.
struct SceneSwap {
    typealias Step = SaveJournal.Change

    struct Part {
        var add: Step
        var takeBack: Step
        var takeOff: Step
        var putBack: Step
        /// As the home reads now.
        var runsNew: () -> Bool
        var runsOld: () -> Bool
    }

    struct Change {
        var isDone: () -> Bool
        var change: Step
        var undo: Step
    }

    /// The new scene and its actions, where it isn't there yet.
    var make: Change?
    var actions: [(label: String, add: Step)] = []
    var parts: [Part]
    /// The new scene shows all its actions.
    var isFilled: () -> Bool = { true }
    var rename: Change?
    /// Deletes the old scene, where it goes.
    var remove: Step?
    var isGone: () -> Bool = { false }
    var isFree: () -> Bool = { true }
    /// What stays, and why, when the old scene can't be seen back.
    var kept: () -> SaveJournal.Kept?
    /// HomeKit can say yes before the home shows it.
    var pause: () async -> Void = { try? await Task.sleep(for: .milliseconds(250)) }

    private func shows(_ check: () -> Bool) async throws {
        for _ in 0..<12 {
            if check() { return }
            await pause()
        }
        guard check() else { throw NotSeen() }
    }

    struct NotSeen: LocalizedError { var errorDescription: String? { String(localized: "HomeKit said yes, but the home doesn’t show it") } }

    func run(in journal: SaveJournal) async throws {
        /// The new scene stays with one that hasn't its old one back.
        func keeps(_ part: Part) -> SaveJournal.Kept? { part.runsNew() && !part.runsOld() ? kept() : nil }
        if let make {
            try await journal.run(String(localized: "make its scene again"), isDone: make.isDone, keeps: { parts.lazy.compactMap(keeps).first }, {
                try await make.change()
                do { try await shows(make.isDone) } catch {
                    try? await make.undo()
                    throw error
                }
            }, undo: make.undo)
            for action in actions { try await journal.run(action.label, action.add) {} }
            // Before the shared one comes off anything.
            try await journal.run(String(localized: "set everything it did")) { try await shows(isFilled) } undo: {}
        }
        for part in parts {
            try await journal.run(String(localized: "give it the scene"), isDone: part.runsNew, keeps: { keeps(part) }, {
                try await part.add()
                do { try await shows(part.runsNew) } catch {
                    // It could still turn up later.
                    try? await part.takeBack()
                    throw error
                }
            }, undo: part.takeBack)
        }
        for part in parts {
            try await journal.run(String(localized: "take off the scene it had"), isDone: { !part.runsOld() }, {
                try await part.takeOff()
                do { try await shows { !part.runsOld() } } catch {
                    try? await part.putBack()
                    throw error
                }
            }, undo: part.putBack)
        }
        if let rename { try await journal.run(String(localized: "rename the scene"), isDone: rename.isDone, rename.change, undo: rename.undo) }
        guard let remove else { return }
        // Nothing comes after it, so there's never one to make again.
        try await journal.run(String(localized: "delete the scene it had")) {
            guard isFree(), parts.allSatisfy({ $0.runsNew() }) else { throw NotSeen() }
            do { try await remove() } catch { if !isGone() { throw error } }
        } undo: {}
    }
}
