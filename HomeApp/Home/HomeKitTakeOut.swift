import Foundation
import HomeKit

// F3.19 - Close Shades in a Room's Day: a shade out of an automation that does other things too, in any
// room, and back into it (D3, D4). Unlike a save from the editor this never goes through steps: what stays
// is HomeKit's own actions, so also what no step here shows.

/// What has to hold before a shade is taken out of an automation, and what its scene has to do after.
/// Pure, so it can be tested without HomeKit.
nonisolated struct ActionsTakeOut: Equatable, Sendable {
    /// One action as HomeKit has it.
    struct Action: Hashable, Sendable {
        /// What it sets, and to what, in full. Nil for one that sets no device this app can see.
        var characteristicID: String?
        var value = ""
        var serviceID: String?
        /// A window covering's Target Position, and where it goes.
        var position: Int?
        /// It unlocks, opens or disarms something, which HomeKit can ask about before a copy of it runs.
        var isGuarded = false
    }

    enum Problem: Error, Equatable { case notThere, unread, guarded, nothingLeft, notOurs }

    /// What stays, in the order it's in.
    var rest: [Action]
    var out: [Action]
    /// The rest is copied to a scene of the app's own, since only the Home app can change its own (15f).
    var copies: Bool

    init(_ steps: [AutomationDraft.Step], from actions: [Action], isHomes: Bool, isOurs: Bool) throws(Problem) {
        let wanted = Dictionary(steps.map { ($0.channelID, $0.position) }, uniquingKeysWith: { first, _ in first })
        func isWanted(_ action: Action) -> Bool { action.serviceID.flatMap { wanted[$0] } != nil }
        let out = actions.filter(isWanted), rest = actions.filter { !isWanted($0) }
        (self.out, self.rest, copies) = (out, rest, isHomes)
        // Each of them once, at the position it was shown with, and nothing else on the shade.
        guard !steps.isEmpty, out.count == steps.count, out.allSatisfy({ action in action.position != nil && action.serviceID.flatMap { wanted[$0] } == action.position }) else { throw .notThere }
        guard !rest.isEmpty else { throw .nothingLeft }
        guard isHomes || isOurs else { throw .notOurs }
        guard isHomes else { return }
        guard rest.allSatisfy({ $0.characteristicID != nil }), Set(rest.map(\.characteristicID)).count == rest.count else { throw .unread }
        guard !rest.contains(where: \.isGuarded) else { throw .guarded }
    }

    /// Whether these are all of the rest and nothing more.
    func isRest(_ actions: [Action]) -> Bool { actions.count == rest.count && Set(actions) == Set(rest) }
}

extension ActionsTakeOut.Problem {
    var text: String {
        switch self {
        case .notThere: String(localized: "What it does with the shade changed since this was shown.")
        case .unread: String(localized: "It has an action this app can’t copy. Take the shade out of it in the Home app.")
        case .guarded: String(localized: "It has an action this app can’t be sure to copy. Take the shade out of it in the Home app.")
        case .nothingLeft: String(localized: "It does nothing else.")
        case .notOurs: String(localized: "Its actions are a scene this app didn’t make. Take the shade out of it in the Home app.")
        }
    }
}

extension HomeKitStore {
    func takeOut(_ steps: [AutomationDraft.Step], triggerID: String) async -> AutomationSaveResult {
        await changeShades(triggerID) { home, trigger, set, isOurs, journal in
            let old = set.actions.map { $0 }, take = try ActionsTakeOut(steps, from: old.map(Self.action), isHomes: set.actionSetType == HMActionSetTypeTriggerOwned, isOurs: isOurs)
            let writes = old.compactMap { $0 as? HMCharacteristicWriteAction<NSCopying> }
            guard !take.copies else { return try await self.copy(take, writes, from: set, of: trigger, in: home, journal: journal) }
            for write in writes where take.out.contains(Self.action(write)) {
                let characteristic = write.characteristic, value = write.targetValue
                try await journal.run(Self.label(String(localized: "remove"), characteristic), isDone: { !Self.has(set, characteristic) }) { try await set.removeAction(write) } undo: {
                    try await set.addAction(HMCharacteristicWriteAction(characteristic: characteristic, targetValue: value))
                }
            }
            try await journal.run(String(localized: "leave its other actions as they were")) {
                guard take.isRest(set.actions.map(Self.action)) else { throw CocoaError(.featureUnsupported) }
            } undo: {}
            return nil
        }
    }

    func putBack(_ steps: [AutomationDraft.Step], triggerID: String) async -> AutomationSaveResult {
        await changeShades(triggerID) { home, _, set, isOurs, journal in
            guard isOurs else { throw ActionsTakeOut.Problem.notOurs }
            let services = Dictionary(home.accessories.flatMap(\.services).map { ($0.uniqueIdentifier.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
            for step in steps {
                guard let position = step.position, let service = services[step.channelID], service.serviceType == HMServiceTypeWindowCovering,
                      let characteristic = Self.characteristic(HMCharacteristicTypeTargetPosition, in: service) else { throw ActionsTakeOut.Problem.notThere }
                // It never left, or someone set it again.
                if Self.has(set, characteristic) { continue }
                let action = try Self.setAction(characteristic, to: Self.fitted(position, to: characteristic) as NSCopying)
                try await journal.run(Self.label(String(localized: "set"), characteristic), isDone: { Self.has(set, characteristic) }) { try await set.addAction(action) } undo: {
                    try await set.removeAction(action)
                }
            }
            return nil
        }
    }

    /// A change to the one scene an automation runs, all of it or none. `change` gives the new scene's ID when
    /// the actions moved into one.
    private func changeShades(_ triggerID: String, _ change: (HMHome, HMTrigger, HMActionSet, _ isOurs: Bool, SaveJournal) async throws -> String?) async -> AutomationSaveResult {
        guard let home else { return .failed(String(localized: "The home isn’t ready yet. Try again in a moment.")) }
        forgetBreakPairs()
        guard let trigger = home.triggers.first(where: { $0.uniqueIdentifier.uuidString == triggerID }) else {
            return .failed(String(localized: "The automation is no longer in the home."))
        }
        guard breakPairs(in: home).groups[triggerID] == nil, trigger.actionSets.count == 1, let set = trigger.actionSets.first else {
            return .failed(String(localized: "It’s more than one scene or automation in HomeKit."))
        }
        let isOurs = set.actionSetType != HMActionSetTypeTriggerOwned && changeableActionSetIDs(in: home).contains(set.uniqueIdentifier.uuidString)
        let journal = SaveJournal(), result: AutomationSaveResult
        do {
            result = .saved(triggerID: triggerID, actionSetID: try await change(home, trigger, set, isOurs, journal))
        } catch let problem as ActionsTakeOut.Problem where journal.failedStep == nil {
            // Before anything was written, but for a shade put back before the one that can't be.
            result = await journal.rollBack() ? .failed(problem.text) : .partly(problem.text)
        } catch {
            let undone = await journal.rollBack()
            result = AutomationSaveText.refused(step: journal.failedStep ?? String(localized: "save it"), error: error.localizedDescription, rolledBack: undone, left: journal.left, kept: journal.kept)
        }
        if case .saved = result { Log.debug("shade taken out or put back") } else { Log.debug("shade not taken out or put back") }
        // The app's own from now on, as after a save.
        if let made = result.madeActionSet {
            noteMade(madeSets(in: home).filter { $0.id == made && $0.trigger == triggerID })
            recordedActionSets[made] = triggerID
        }
        rebuildAfterOwnChange()
        return result
    }

    /// Everything but the shade into a scene of the app's own, as HomeKit has it, and Home's off the automation
    /// last (`ActionsMove`). The copy is looked at before the automation runs it.
    private func copy(_ take: ActionsTakeOut, _ writes: [HMCharacteristicWriteAction<NSCopying>], from old: HMActionSet, of trigger: HMTrigger,
                      in home: HMHome, journal: SaveJournal) async throws -> String {
        var made: HMActionSet?
        let candidates = SceneNames.candidates(for: trigger.name, taken: Self.namesInUse(home))
        let sets = Set(home.actionSets.map(\.uniqueIdentifier)), homes = Self.contents(old)
        let copies = writes.filter { take.rest.contains(Self.action($0)) }.map { write in
            (label: Self.label(String(localized: "set"), write.characteristic), add: {
                guard let made else { throw CocoaError(.featureUnsupported) }
                try await made.addAction(Self.setAction(write.characteristic, to: write.targetValue))
            } as SaveJournal.Change)
        }
        let check = (label: String(localized: "copy all its other actions"), add: {
            guard let made, take.isRest(made.actions.map(Self.action)) else { throw CocoaError(.featureUnsupported) }
        } as SaveJournal.Change)
        try await ActionsMove(
            make: { try await Self.firstFreeName(candidates) { made = try await home.addActionSet(named: $0) } },
            remove: { if let made { try await home.removeActionSet(made) } },
            actions: copies + [check],
            attach: { if let made { try await trigger.addActionSet(made) } },
            detach: { if let made { try await trigger.removeActionSet(made) } },
            takeOffHomes: { try await trigger.removeActionSet(old) },
            putBackHomes: { try await trigger.addActionSet(old) },
            made: {
                // HomeKit can say no and have made it.
                made = made ?? home.actionSets.first { !sets.contains($0.uniqueIdentifier) && candidates.contains($0.name) }
                return made.flatMap { set in home.actionSets.contains { $0.uniqueIdentifier == set.uniqueIdentifier } ? (set.uniqueIdentifier.uuidString, set.name) : nil }
            },
            runsNew: { made.map { set in trigger.actionSets.contains { $0.uniqueIdentifier == set.uniqueIdentifier } } ?? false },
            runsHomes: { trigger.actionSets.first { $0.uniqueIdentifier == old.uniqueIdentifier }.map { Self.contents($0) == homes } ?? false }
        ).run(in: journal)
        guard let made else { throw CocoaError(.featureUnsupported) }
        return made.uniqueIdentifier.uuidString
    }

    private static func has(_ set: HMActionSet, _ characteristic: HMCharacteristic) -> Bool {
        set.actions.contains { ($0 as? HMCharacteristicWriteAction<NSCopying>)?.characteristic.uniqueIdentifier == characteristic.uniqueIdentifier }
    }

    private static func action(_ action: HMAction) -> ActionsTakeOut.Action {
        guard let write = action as? HMCharacteristicWriteAction<NSCopying>, let service = write.characteristic.service, service.accessory != nil else { return .init() }
        let characteristic = write.characteristic, number = number(write.targetValue)
        let isShade = service.serviceType == HMServiceTypeWindowCovering && characteristic.characteristicType == HMCharacteristicTypeTargetPosition
        return .init(characteristicID: characteristic.uniqueIdentifier.uuidString, value: value(write.targetValue), serviceID: service.uniqueIdentifier.uuidString,
                     position: isShade ? number.map { Int($0.rounded()) } : nil,
                     isGuarded: securing(write).map { $0.isSecured != true } ?? false)
    }
}
