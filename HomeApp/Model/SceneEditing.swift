import Foundation

// 29 - Scene Editor: a scene as the room's editor reads it, what a save changes, and how that's
// written and taken back. Plain values, so all of it is tested without HomeKit; `HomeKitScenes`
// is the thin part that talks to it.

/// A scene as the editor opens it.
nonisolated struct SceneReading: Equatable, Sendable {
    /// Something the scene sets that the editor doesn't change: in another room, or on a device
    /// without a step (a lock, a thermostat).
    struct Kept: Equatable, Sendable {
        var serviceID: String
        var name: String
        /// The other room it's in; nil for this one.
        var room: String?
    }

    var id: String
    var name: String
    /// One of Apple Home's four, which keeps its name and can't be deleted.
    var isBuiltIn = false
    /// This room's devices with a step.
    var steps: [AutomationDraft.Step] = []
    var kept: [Kept] = []
    /// It has an action that sets no device, such as a Shortcut, so it's only shown.
    var isReadOnly = false
    /// The automations that run it, by name.
    var runBy: [String] = []

    /// "Entry Lock, Thermostat and Counter Light in Kitchen", each once; nil for none.
    static func keptText(_ kept: [Kept]) -> String? {
        var seen: Set<String> = []
        let names = kept
            .sorted { ($0.room ?? "", $0.name) < ($1.room ?? "", $1.name) }
            .map { item in item.room.map { String(localized: "\(item.name) in \($0)") } ?? item.name }
            .filter { seen.insert($0).inserted }
        return names.isEmpty ? nil : names.formatted(.list(type: .and))
    }
}

/// What a save asks for. Only the devices whose steps differ from `original` are written.
nonisolated struct SceneSave: Equatable, Sendable {
    /// Nil makes a new scene.
    var sceneID: String?
    var name: String
    /// Someone typed another name for it. Without that, one it was given elsewhere since stays.
    var renames = false
    /// The steps as the editor read them.
    var original: [AutomationDraft.Step] = []
    var steps: [AutomationDraft.Step]

    /// The devices it changes, adds or takes out.
    var changed: Set<String> {
        func byID(_ steps: [AutomationDraft.Step]) -> [String: AutomationDraft.Step] {
            Dictionary(steps.map { ($0.channelID, $0) }, uniquingKeysWith: { first, _ in first })
        }
        let before = byID(original), after = byID(steps)
        return Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
    }

    /// The steps to write, as an automation's Do: a purifier that's on at a speed is its speed alone (17b).
    func writes(purifiers: Set<String>) -> [TriggerPlan.Write] {
        let changed = changed
        let draft = AutomationDraft(name: name, start: .unknown(""), steps: steps.filter { changed.contains($0.channelID) })
        return AutomationMapping.plan(for: draft, purifiers: purifiers).writes
    }
}

nonisolated enum SceneSaveResult: Equatable, Sendable {
    case saved(id: String)
    /// The name can't be used; the text says why. Nothing changed.
    case badName(String)
    /// Not saved, and the home is as it was.
    case failed(String)
    /// Not saved, and some of it stayed; the text says what.
    case partly(String)
}

/// One action of a scene that sets a device.
nonisolated struct SceneAction: Equatable, Sendable {
    /// The characteristic's UUID.
    var id: String
    var serviceID: String
    /// What a step shows it as; nil for a value no step has.
    var field: TriggerPlan.Field?
    /// Nil for one that isn't a number.
    var value: Double?
    /// "Lamp's Brightness", for a refusal.
    var label: String
}

/// One value a save sets.
nonisolated struct SceneWrite: Equatable, Sendable {
    var id: String
    var value: Double
    var label: String
}

nonisolated enum SceneChanges {
    /// What to do to the scene's actions. Actions on a device whose step didn't change, on one
    /// without a step and in other rooms are never in it (A7, A9). A device taken out goes with
    /// everything the scene set on it.
    /// `keptColor`: the devices with a color no step can show, kept until a step picks one (15f).
    static func ops(_ actions: [SceneAction], save: SceneSave, writes: [SceneWrite], keptColor: Set<String> = []) -> [ActionChanges.Op] {
        let changed = save.changed
        let picked = Set(save.steps.filter { $0.color != nil }.map(\.channelID))
        let existing = actions.filter { changed.contains($0.serviceID) }.map { action in
            let step = save.steps.first { $0.channelID == action.serviceID }
            let isKeptColor = [.hue, .saturation, .kelvin].contains(action.field)
                && keptColor.contains(action.serviceID) && !picked.contains(action.serviceID)
            // Taken out and added again, it starts over, without what it also set.
            let startsOver = step?.other == nil && save.original.first { $0.channelID == action.serviceID }?.other != nil
            return ActionChanges.Existing(id: action.id, value: action.value,
                                          managed: startsOver || action.field != nil && !isKeptColor, serviceSet: step != nil)
        }
        let ops = ActionChanges.ops(existing: existing, wanted: Dictionary(writes.map { ($0.id, $0.value) }, uniquingKeysWith: { first, _ in first }))
        // What's new first and what goes last, so the scene is never empty on the way.
        func order(_ op: ActionChanges.Op) -> Int {
            switch op {
            case .add: 0
            case .replace: 1
            case .remove: 2
            }
        }
        return ops.enumerated().sorted { (order($0.element), $0.offset) < (order($1.element), $1.offset) }.map(\.element)
    }
}

/// A scene in the home, for a save to change: HomeKit's, or a made-up one in the tests. What it
/// has is read again at each look.
protocol EditableScene: AnyObject {
    var id: String { get }
    var name: String { get }
    var actions: [SceneAction] { get }
    /// Everything in it, any other kind of action included, to tell whether it's as it was.
    var contents: [String] { get }
    func rename(_ name: String) async throws
    func add(_ write: SceneWrite) async throws
    /// Takes out the action on this characteristic with this value, and does nothing when there's none.
    func remove(_ action: SceneAction) async throws
    /// Adds the scene's own action again, as it was when it was taken out.
    func putBack(_ id: String) async throws
}

/// The home a new scene is made in.
protocol SceneHome: AnyObject {
    func make(_ name: String) async throws -> any EditableScene
    /// Whether the home has a scene with that name that it didn't have before. HomeKit can say no and
    /// have made it, but it can also be someone else's, so it's never changed or deleted.
    var hasNewNamesake: Bool { get }
    func contains(_ scene: any EditableScene) -> Bool
    func delete(_ scene: any EditableScene) async throws
}

/// HomeKit said yes, and it isn't there.
nonisolated struct SceneNotChanged: LocalizedError {
    var errorDescription: String? { String(localized: "it said yes, but it didn’t show in time") }
}

/// Writes a save, each step journaled, and takes all of it back when one is refused (A7).
enum SceneSaver {
    typealias Pause = (Duration) async -> Void

    /// How long to look for a change HomeKit said yes to: its own objects can show it a moment late.
    /// 3 seconds in all, and only while it isn't there.
    static let looks: [Duration] = [.milliseconds(100), .milliseconds(200), .milliseconds(400), .milliseconds(800), .milliseconds(1500)]
    static let sleep: Pause = { try? await Task.sleep(for: $0) }

    /// Whether it's so, now or within those looks.
    private static func shows(_ pause: Pause, _ isSo: () -> Bool) async -> Bool {
        for wait in looks {
            if isSo() { return true }
            await pause(wait)
        }
        return isSo()
    }

    /// A change HomeKit said yes to that wasn't seen: it can still come, so it's watched for.
    private struct Unseen {
        /// Whether it shows now.
        var isThere: () -> Bool
        /// Takes it back, and does no harm when it never came.
        var undo: SaveJournal.Change
        /// The scene's own action it's in place of.
        var replaces: String?
    }

    /// `rename`: its new name; nil keeps it.
    static func change(_ scene: any EditableScene, ops: [ActionChanges.Op], writes: [SceneWrite], rename: String?, pause: @escaping Pause = sleep) async -> SceneSaveResult {
        let journal = SaveJournal(), oldName = scene.name, before = scene.contents
        let originals = Dictionary(scene.actions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let wanted = Dictionary(writes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var doing = String(localized: "save it")
        var unseen: Unseen?, hasCome = false

        func isOriginal(_ action: SceneAction) -> Bool {
            guard let old = originals[action.id] else { return false }
            guard let value = action.value, let oldValue = old.value else { return action.value == nil && old.value == nil }
            return abs(value - oldValue) < 0.01
        }
        func has(_ id: String) -> Bool { scene.actions.contains { $0.id == id } }
        func hasOriginal(_ id: String) -> Bool { scene.actions.contains { $0.id == id && isOriginal($0) } }
        /// The one this save put in, told from the scene's own by its value.
        func added(_ id: String) -> SceneAction? { scene.actions.first { $0.id == id && !isOriginal($0) } }
        // Each looks first: the scene never gets its own action twice, and never loses it for the new one.
        func takeOut(_ write: SceneWrite) async throws {
            try await scene.remove(added(write.id) ?? SceneAction(id: write.id, serviceID: "", value: write.value, label: write.label))
            _ = await shows(pause) { added(write.id) == nil }
        }
        func putBack(_ id: String) async throws {
            if !hasOriginal(id) { try await scene.putBack(id) }
        }
        /// One step. A yes that isn't seen stops the save, but the step is in the journal by then, so it's
        /// taken back with the rest. `isSeen` when that's not the same as `isThere`.
        func step(_ label: String, isThere: @escaping () -> Bool, isSeen: (() -> Bool)? = nil, replaces: String? = nil, _ change: SaveJournal.Change, undo: @escaping SaveJournal.Change) async throws {
            doing = label
            var isUnseen = false
            try await journal.run(label, isDone: isThere, change) {
                if isUnseen, isThere() { hasCome = true }
                try await undo()
            }
            guard await shows(pause, isSeen ?? isThere) else {
                isUnseen = true
                unseen = Unseen(isThere: isThere, undo: undo, replaces: replaces)
                throw SceneNotChanged()
            }
        }
        do {
            for op in ops {
                switch op {
                case .add(let id):
                    guard let write = wanted[id] else { continue }
                    try await step(String(localized: "set \(write.label)"), isThere: { added(id) != nil }) { try await scene.add(write) } undo: { try await takeOut(write) }
                case .replace(let id):
                    guard let write = wanted[id], let old = originals[id] else { continue }
                    let label = String(localized: "change \(write.label)")
                    // HomeKit won't let an app change a value in place (15c).
                    try await step(label, isThere: { !hasOriginal(id) }) { try await scene.remove(old) } undo: { try await putBack(id) }
                    // The old one was seen to go, so any there is the new one, even if HomeKit rounded it.
                    try await step(label, isThere: { added(id) != nil }, isSeen: { has(id) }, replaces: id) { try await scene.add(write) } undo: { try await takeOut(write) }
                case .remove(let id):
                    guard let old = originals[id] else { continue }
                    try await step(String(localized: "take out \(old.label)"), isThere: { !hasOriginal(id) }) { try await scene.remove(old) } undo: { try await putBack(id) }
                }
            }
            // Last: other devices and the room's Bedtime choice follow a name, so it changes only once the rest has.
            if let rename, rename != oldName {
                try await step(String(localized: "rename it"), isThere: { scene.name != oldName }) { try await scene.rename(rename) } undo: { try await scene.rename(oldName) }
            }
            return .saved(id: scene.id)
        } catch {
            _ = await journal.rollBack()
            // Not seen yet, even as it was taken back: it's given as long again to come, and goes then.
            if let unseen, !hasCome, await shows(pause, unseen.isThere) {
                hasCome = true
                try? await unseen.undo()
                // It may have come in the place of the old one, which was put back by then but can show late.
                if let id = unseen.replaces, await !shows(pause, { hasOriginal(id) }) { try? await putBack(id) }
            }
            // What the scene holds now decides, not what HomeKit said; it can show that late too.
            let isAsItWas = await shows(pause) { scene.name == oldName && scene.contents == before }
            Log.debug("scene save stopped at \(doing); as it was: \(isAsItWas); \(unseen == nil ? "refused" : hasCome ? "came late" : "never seen")")
            // Seen to come and to go is certain; one that never came may still.
            if isAsItWas, unseen != nil, !hasCome { return .partly(SceneSaveText.mayStillChange(step: doing)) }
            if isAsItWas, let rename, SceneSaveText.isNameTaken(error) { return .badName(SceneSaveText.taken(rename)) }
            return SceneSaveText.refused(step: doing, error: error, isAsItWas: isAsItWas, left: journal.left)
        }
    }

    static func make(_ name: String, writes: [SceneWrite], in home: any SceneHome, pause: Pause = sleep) async -> SceneSaveResult {
        var scene: (any EditableScene)?
        var step = String(localized: "make the scene")
        do {
            let new = try await home.make(name)
            scene = new
            guard await shows(pause, { home.contains(new) }) else { throw SceneNotChanged() }
            for write in writes {
                step = String(localized: "set \(write.label)")
                try await new.add(write)
                guard await shows(pause, { new.actions.contains { $0.id == write.id } }) else { throw SceneNotChanged() }
            }
            return .saved(id: new.id)
        } catch {
            Log.debug("new scene stopped at \(step): \(error.localizedDescription)")
            // Only the scene HomeKit gave back is deleted. One found by its name can be someone else's.
            if let scene {
                let wasListed = home.contains(scene)
                do { try await home.delete(scene) } catch { Log.debug("unfinished scene not deleted: \(error.localizedDescription)") }
                // The home's list decides, not what HomeKit said.
                guard await shows(pause, { !home.contains(scene) }) else { return .partly(SceneSaveText.stayed(scene.name, step: step, error: error)) }
                // Never in that list, so nothing shows that it went.
                guard wasListed else { return .partly(SceneSaveText.mayBeMade(name, step: step, error: error)) }
            }
            if SceneSaveText.isNameTaken(error) { return .badName(SceneSaveText.taken(name)) }
            // HomeKit can say no and have made it, and show it a moment later.
            if scene == nil, await shows(pause, { home.hasNewNamesake }) { return .partly(SceneSaveText.mayBeMade(name, step: step, error: error)) }
            return .failed(String(localized: "HomeKit wouldn’t \(step) (\(SceneSaveText.why(error))). No scene was made."))
        }
    }
}

/// What a refused save says (A7, A8, A12).
nonisolated enum SceneSaveText {
    static var gone: String { String(localized: "This scene isn’t in the home any more.") }
    static var loading: String { String(localized: "The home is still loading. Try again in a moment.") }
    static var noDevice: String { String(localized: "A device it sets isn’t in this room any more.") }
    static var readOnly: String { String(localized: "This scene also runs something this app can’t show, such as a Shortcut. Change it in the Home app.") }
    static var automations: String { String(localized: "This scene is an automation’s. Change it in the automation.") }

    static func taken(_ name: String) -> String {
        String(localized: "HomeKit says the home already has something called \(name), or close to it. Choose another name.")
    }

    // HMErrorDomain's codes, by number so this file doesn't need HomeKit.
    static let errorDomain = "HMErrorDomain"

    /// HomeKit's words, without their full stop, to go in brackets.
    static func why(_ error: any Error) -> String { error.localizedDescription.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }

    static func isNameTaken(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == errorDomain && [31, 33, 95].contains(error.code)
    }

    /// HomeKit lets only the Home app change it (15e: "Missing entitlement for API").
    static func isHomesOnly(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == errorDomain && error.code == 80
    }

    static func refused(step: String, error: any Error, isAsItWas: Bool, left: [String]) -> SceneSaveResult {
        let text = why(error)
        guard isAsItWas else {
            return .partly(left.isEmpty ? String(localized: "HomeKit wouldn’t \(step) (\(text)), and part of the change stayed. Check this scene in the Home app.")
                : String(localized: "HomeKit wouldn’t \(step) (\(text)), and wouldn’t take these back: \(left.joined(separator: ", ")). Check this scene in the Home app."))
        }
        let refusal = String(localized: "HomeKit wouldn’t \(step) (\(text)).")
        return .failed(isHomesOnly(error) ? refusal + " " + String(localized: "This scene can only be changed in the Home app. It’s as it was.")
            : refusal + " " + String(localized: "The scene is as it was."))
    }

    /// After a yes that was never seen: it's looked for twice, and HomeKit can be later still.
    static func mayStillChange(step: String) -> String {
        String(localized: "HomeKit said yes, but this never showed: \(step). The rest was put back, and it may still come. Check this scene in the Home app.")
    }

    static func mayBeMade(_ name: String, step: String, error: any Error) -> String {
        String(localized: "HomeKit wouldn’t \(step) (\(why(error))), but a scene called \(name) may have been made. Check in the Home app.")
    }

    static func stayed(_ name: String, step: String, error: any Error) -> String {
        String(localized: "HomeKit wouldn’t \(step) (\(SceneSaveText.why(error))), and the unfinished scene \(name) stayed in the home. Delete it in the Home app.")
    }

    /// Asked before a scene goes (A10). `elsewhere`: it sets devices in other rooms too.
    /// Two automations share it, as a room's accent lights and its Lights at Dusk do (F3o, Q8).
    static func changing(runBy: [String]) -> String? {
        runBy.count < 2 ? nil : String(localized: "A change here changes what \(runBy.sorted().formatted(.list(type: .and))) do.")
    }

    static func deleting(runBy: [String], elsewhere: Bool) -> String {
        var parts: [String] = []
        if runBy.count == 1 {
            parts.append(String(localized: "The automation \(runBy[0]) runs it, and won’t any more."))
        } else if !runBy.isEmpty {
            parts.append(String(localized: "The automations \(runBy.sorted().formatted(.list(type: .and))) run it, and won’t any more."))
        }
        if elsewhere { parts.append(String(localized: "It also sets devices in other rooms.")) }
        parts.append(String(localized: "It’s deleted from Apple Home for everyone, and can’t be undone."))
        return parts.joined(separator: " ")
    }
}
