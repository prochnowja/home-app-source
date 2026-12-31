import Foundation
import HomeKit

// 29 - Scene Editor: scenes read and written for one room. Only a save from the editor, or Delete
// Scene, changes anything, and only an ordinary scene: never an automation's own actions.

extension HomeKitStore {
    func sceneReading(_ id: String) -> SceneReading? { defaultRoomID.flatMap { sceneReading(id, roomID: $0) } }

    func saveScene(_ save: SceneSave) async -> SceneSaveResult {
        guard let defaultRoomID else { return .failed(String(localized: "Room unavailable")) }
        return await saveScene(save, roomID: defaultRoomID)
    }

    /// A scene as this room's editor shows it. Reads only what HomeKit already has.
    func sceneReading(_ id: String, roomID: String) -> SceneReading? {
        guard let home, triggerIDs != nil, let room = room(id: roomID), let set = editableSet(id, in: home) else { return nil }
        let vocabulary = AutomationVocabulary(room: room), plan = scenePlan(set, roomID: roomID)
        let accessories = Self.accessories(in: roomID, of: home)
        let read = AutomationMapping.draft(from: plan, triggerID: nil, purifiers: Self.purifierIDs(in: accessories), purifierModes: Self.purifierModeIDs(in: accessories)).steps
        let steps = vocabulary.targets.compactMap { target in read.first { $0.channelID == target.id } }
        let shown = Set(steps.map(\.channelID))
        var kept: [SceneReading.Kept] = []
        for case let write as HMCharacteristicWriteAction<NSCopying> in set.actions {
            guard let service = write.characteristic.service, let accessory = service.accessory else { continue }
            let serviceID = service.uniqueIdentifier.uuidString, isHere = accessory.room?.uniqueIdentifier.uuidString == roomID
            guard !shown.contains(serviceID), !kept.contains(where: { $0.serviceID == serviceID }) else { continue }
            let name = room.fixtures.first { isHere && $0.id == serviceID }?.name ?? accessory.name
            kept.append(.init(serviceID: serviceID, name: name, room: isHere ? nil : accessory.room?.name ?? String(localized: "another room")))
        }
        let runBy = breakPairs(in: home).once(home.triggers) { $0.uniqueIdentifier.uuidString }.filter { $0.actionSets.contains(set) }.map(\.name)
        return SceneReading(id: id, name: set.name, isBuiltIn: set.actionSetType != HMActionSetTypeUserDefined, steps: steps, kept: kept,
                            isReadOnly: Self.hasUnread(set), runBy: runBy.sorted())
    }

    func saveScene(_ save: SceneSave, roomID: String) async -> SceneSaveResult {
        guard let home else { return .failed(String(localized: "Room unavailable")) }
        let accessories = Self.accessories(in: roomID, of: home)
        let services = Dictionary(accessories.flatMap(\.services).map { ($0.uniqueIdentifier.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        guard let actions = Self.writeActions(save.writes(purifiers: Self.purifierIDs(in: accessories)), services: services) else { return .failed(SceneSaveText.noDevice) }
        let targets = Dictionary(actions.map { ($0.characteristic.uniqueIdentifier.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        let writes = actions.map { SceneWrite(id: $0.characteristic.uniqueIdentifier.uuidString, value: $0.value.doubleValue, label: Self.sceneLabel($0.characteristic)) }
        let name = save.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var taken = Self.namesInUse(home)

        guard let id = save.sceneID else {
            if let problem = SceneNames.problem(name, taken: taken) { return .badName(problem) }
            guard !writes.isEmpty else { return .failed(String(localized: "A scene needs at least one device.")) }
            defer { rebuildAfterOwnChange() }
            return await SceneSaver.make(name, writes: writes, in: HomeKitSceneHome(home: home, name: name, targets: targets))
        }
        guard let set = editableSet(id, in: home) else {
            return .failed(home.actionSets.contains { $0.uniqueIdentifier.uuidString == id } ? SceneSaveText.automations : SceneSaveText.gone)
        }
        // It may have got one since it was opened.
        guard !Self.hasUnread(set) else { return .failed(SceneSaveText.readOnly) }
        let renames = save.renames && name != set.name && set.actionSetType == HMActionSetTypeUserDefined
        if renames {
            // Its own name isn't in its way.
            if let own = taken.firstIndex(of: set.name) { taken.remove(at: own) }
            if let problem = SceneNames.problem(name, taken: taken) { return .badName(problem) }
        }
        let scene = HomeKitScene(set: set, targets: targets)
        let ops = SceneChanges.ops(scene.actions, save: save, writes: writes, keptColor: scenePlan(set, roomID: roomID).keptColor)
        defer { rebuildAfterOwnChange() }
        return await SceneSaver.change(scene, ops: ops, writes: writes, rename: renames ? name : nil)
    }

    func deleteScene(_ id: String) async -> String? {
        guard let home, home.actionSets.contains(where: { $0.uniqueIdentifier.uuidString == id }) else { return SceneSaveText.gone }
        guard let set = editableSet(id, in: home) else { return SceneSaveText.automations }
        guard set.actionSetType == HMActionSetTypeUserDefined else { return String(localized: "This is one of Apple Home’s own scenes, so it can’t be deleted.") }
        defer { rebuildAfterOwnChange() }
        do {
            try await home.removeActionSet(set)
            return nil
        } catch {
            // HomeKit can say no and have done it.
            guard home.actionSets.contains(where: { $0.uniqueIdentifier.uuidString == id }) else { return nil }
            Log.debug("scene not deleted: \(error.localizedDescription)")
            return String(localized: "HomeKit wouldn’t delete it (\(SceneSaveText.why(error))).")
        }
    }

    /// An ordinary scene; nil for an automation's own actions, whether Home's or this app's (A11).
    private func editableSet(_ id: String, in home: HMHome) -> HMActionSet? {
        guard !ownedActionSetIDs(in: home).contains(id) else { return nil }
        return home.actionSets.first { $0.uniqueIdentifier.uuidString == id && $0.actionSetType != HMActionSetTypeTriggerOwned }
    }

    /// What it sets in this room.
    private func scenePlan(_ set: HMActionSet, roomID: String) -> TriggerPlan {
        var plan = TriggerPlan(name: set.name)
        Self.read(set.actions, into: &plan) { $0.service?.accessory?.room?.uniqueIdentifier.uuidString == roomID }
        return AutomationMapping.keepingUnpairedColor(plan)
    }

    private static func accessories(in roomID: String, of home: HMHome) -> [HMAccessory] {
        home.accessories.filter { $0.room?.uniqueIdentifier.uuidString == roomID }
    }

    /// An action that sets no device (a Shortcut), or one HomeKit can't trace to a device.
    private static func hasUnread(_ set: HMActionSet) -> Bool {
        set.actions.contains { ($0 as? HMCharacteristicWriteAction<NSCopying>)?.characteristic.service?.accessory == nil }
    }

    /// "Lamp's Brightness", for the step a refusal names.
    fileprivate static func sceneLabel(_ characteristic: HMCharacteristic) -> String {
        let device = characteristic.service?.name ?? characteristic.service?.accessory?.name ?? String(localized: "a device")
        return String(localized: "\(device)’s \(characteristic.localizedDescription)")
    }
}

private final class HomeKitScene: EditableScene {
    fileprivate let actionSet: HMActionSet
    /// What a save writes, by characteristic, as HomeKit takes it.
    private let targets: [String: (characteristic: HMCharacteristic, value: NSNumber)]
    /// The actions taken out, to put back just as they were.
    private var removed: [String: (characteristic: HMCharacteristic, value: NSCopying)] = [:]
    /// The actions a save added, to take out even before the scene shows them.
    private var added: [String: HMCharacteristicWriteAction<NSCopying>] = [:]

    init(set: HMActionSet, targets: [String: (characteristic: HMCharacteristic, value: NSNumber)]) {
        (actionSet, self.targets) = (set, targets)
    }

    var id: String { actionSet.uniqueIdentifier.uuidString }
    var name: String { actionSet.name }
    private var writes: [HMCharacteristicWriteAction<NSCopying>] { actionSet.actions.compactMap { $0 as? HMCharacteristicWriteAction<NSCopying> } }

    var actions: [SceneAction] {
        writes.map { write in
            let characteristic = write.characteristic
            // As a step would read it, by itself.
            var plan = TriggerPlan(name: "")
            HomeKitStore.read([write], into: &plan) { $0.service != nil }
            return SceneAction(id: characteristic.uniqueIdentifier.uuidString, serviceID: characteristic.service?.uniqueIdentifier.uuidString ?? "",
                               field: plan.writes.first?.field, value: HomeKitStore.number(write.targetValue), label: HomeKitStore.sceneLabel(characteristic))
        }
    }

    var contents: [String] {
        actionSet.actions.map { action in
            guard let write = action as? HMCharacteristicWriteAction<NSCopying> else { return "other \(action.uniqueIdentifier)" }
            return "\(write.characteristic.uniqueIdentifier) \(HomeKitStore.number(write.targetValue).map { "\($0)" } ?? "\(write.targetValue)")"
        }.sorted()
    }

    func rename(_ name: String) async throws { try await actionSet.updateName(name) }

    func add(_ write: SceneWrite) async throws {
        guard let target = targets[write.id] else { throw CocoaError(.featureUnsupported) }
        let action = try HomeKitStore.setAction(target.characteristic, to: target.value as NSCopying)
        added[write.id] = action
        try await actionSet.addAction(action)
    }

    func remove(_ old: SceneAction) async throws {
        let id = old.id
        guard let action = writes.first(where: { $0.characteristic.uniqueIdentifier.uuidString == id && HomeKitStore.number($0.targetValue) == old.value }) else {
            // Not shown yet: HomeKit may still know the one that was added, and says no if it doesn't.
            if let action = added[id], targets[id].map({ $0.value.doubleValue }) == old.value { try await actionSet.removeAction(action) }
            return
        }
        // Kept from the first time, which is the scene's own.
        if removed[id] == nil { removed[id] = (action.characteristic, action.targetValue) }
        try await actionSet.removeAction(action)
    }

    func putBack(_ id: String) async throws {
        guard let old = removed[id] else { throw CocoaError(.featureUnsupported) }
        try await actionSet.addAction(HMCharacteristicWriteAction(characteristic: old.characteristic, targetValue: old.value))
    }
}

private final class HomeKitSceneHome: SceneHome {
    private let home: HMHome
    private let name: String
    private let targets: [String: (characteristic: HMCharacteristic, value: NSNumber)]
    private let before: Set<UUID>

    init(home: HMHome, name: String, targets: [String: (characteristic: HMCharacteristic, value: NSNumber)]) {
        (self.home, self.name, self.targets, before) = (home, name, targets, Set(home.actionSets.map(\.uniqueIdentifier)))
    }

    func make(_ name: String) async throws -> any EditableScene {
        HomeKitScene(set: try await home.addActionSet(named: name), targets: targets)
    }

    var hasNewNamesake: Bool { home.actionSets.contains { !before.contains($0.uniqueIdentifier) && $0.name == name } }

    func contains(_ scene: any EditableScene) -> Bool { home.actionSets.contains { $0.uniqueIdentifier.uuidString == scene.id } }

    /// Asked for even when the home doesn't list it yet.
    func delete(_ scene: any EditableScene) async throws {
        guard let set = (scene as? HomeKitScene)?.actionSet else { throw CocoaError(.featureUnsupported) }
        try await home.removeActionSet(set)
    }
}
