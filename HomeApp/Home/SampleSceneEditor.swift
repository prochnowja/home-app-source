import Foundation

// 29 - Scene Editor in the sample home. Saves and deletes change the sample room only.

/// `-sampleSceneEditor <new|fromList|edit|kept|readOnly|builtIn|delete|nameTaken|refused|homeOnly|shade>` with
/// `-sampleHome` (Debug): the room opens with the editor showing, in that state. All but `shade` are the
/// Bedroom's; `new` works in any room.
enum SampleSceneEditor {
    enum State: String {
        /// New Scene, and Reading.
        case new, edit
        /// New Scene from the scene list (with `-sampleScenes`), which closes first.
        case fromList
        /// Reading also sets a lock in another room and a thermostat in this one.
        case kept
        /// It also runs a Shortcut.
        case readOnly
        /// Bedtime, one of Apple Home's own.
        case builtIn
        /// Delete Scene's question for Reading, which an automation runs.
        case delete
        /// A new scene called Reading, saved as it opens.
        case nameTaken
        /// Reading changed and saved as it opens: HomeKit refuses, and everything is put back.
        case refused
        /// The same, for a scene only the Home app can change.
        case homeOnly
        /// The Living Room's Movie Night, which closes the shade.
        case shade
    }

    static var state: State? {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-sampleHome") else { return nil }
        return UserDefaults.standard.string(forKey: "sampleSceneEditor").flatMap(State.init)
        #else
        nil
        #endif
    }

    /// What a save says, when it's refused; nil saves.
    static var refusal: SceneSaveResult? {
        let step = String(localized: "change Bedside Lamp’s Brightness")
        switch state {
        case .refused:
            return SceneSaveText.refused(step: step, error: NSError(domain: SceneSaveText.errorDomain, code: 48, userInfo: [NSLocalizedDescriptionKey: String(localized: "Operation is not supported.")]),
                                         isAsItWas: true, left: [])
        case .homeOnly:
            return SceneSaveText.refused(step: step, error: NSError(domain: SceneSaveText.errorDomain, code: 80, userInfo: [NSLocalizedDescriptionKey: String(localized: "Missing entitlement for API.")]),
                                         isAsItWas: true, left: [])
        default: return nil
        }
    }

    /// The Living Room's Movie Night, for the editor only: the shade closed, and a light left low.
    static let movieNight = "Movie Night"
    static func movieSteps(in room: RoomSnapshot) -> [AutomationDraft.Step] {
        let targets = AutomationVocabulary(room: room).offered
        return targets.filter { $0.kind == .light && $0.hasLevel }.prefix(1).map { .init(channelID: $0.id, on: true, level: 20) }
            + targets.filter { $0.kind == .shade }.map { .init(channelID: $0.id, position: 0) }
    }

    #if DEBUG
    private static var hasOpened = false

    /// Once, in the room `-room` names, else the Bedroom.
    static func request(in room: RoomSnapshot) -> SceneEditorRequest? {
        guard let state, state != .fromList, !hasOpened, room.name == UserDefaults.standard.string(forKey: "room") ?? "Bedroom" else { return nil }
        let name = switch state {
        case .builtIn: "Bedtime"
        case .shade: movieNight
        default: "Reading"
        }
        let isNew = state == .new || state == .nameTaken, scene = room.scenes.first { $0.name == name }
        guard isNew || scene != nil else { return nil }
        hasOpened = true
        return isNew ? .new : scene.map { .scene($0.id) }
    }

    /// What someone would do next, for the states that show an answer.
    static func act(on model: SceneEditorModel, save: () -> Void, delete: () -> Void) async {
        if state == .delete {
            try? await Task.sleep(for: .seconds(1))
            delete()
        }
        guard let state, [.nameTaken, .refused, .homeOnly].contains(state) else { return }
        try? await Task.sleep(for: .seconds(1))
        if state == .nameTaken { model.draft.name = "Reading" } else if !model.draft.steps.isEmpty { model.draft.steps[0].level = 30 }
        save()
    }

    /// As if New Scene was tapped in the list.
    static func pickNew(_ edit: (SceneEditorRequest) -> Void) async {
        guard state == .fromList, !hasOpened else { return }
        hasOpened = true
        try? await Task.sleep(for: .seconds(2))
        edit(.new)
    }
    #endif
}

extension SampleHomeStore {
    private var scenes: [String: [AutomationDraft.Step]] {
        var steps = sceneSteps ?? Self.sampleSceneSteps
        if let room, let movie = room.scenes.first(where: { $0.name == SampleSceneEditor.movieNight }), steps[movie.id] == nil {
            steps[movie.id] = SampleSceneEditor.movieSteps(in: room)
        }
        return steps
    }

    func sceneReading(_ id: String) -> SceneReading? {
        guard let room, let scene = (room.scenes + room.homeScenes).first(where: { $0.id == id }), scene.source == nil else { return nil }
        var kept: [SceneReading.Kept] = []
        // One pinned from another room sets nothing here.
        if scenes[id] == nil { kept = [.init(serviceID: "sample-other", name: "Office Vacuum", room: "Office")] }
        if SampleSceneEditor.state == .kept {
            kept = [.init(serviceID: "sample-lock", name: "Entry Lock", room: "Hall"), .init(serviceID: "sample-thermostat", name: "Thermostat", room: nil)]
        }
        let order = AutomationVocabulary(room: room).targets.map(\.id), steps = scenes[id] ?? []
        return SceneReading(id: id, name: scene.name, isBuiltIn: scene.kind != .other, steps: order.compactMap { target in steps.first { $0.channelID == target } },
                            kept: kept, isReadOnly: SampleSceneEditor.state == .readOnly,
                            runBy: SampleSceneEditor.state == .delete ? ["Lamps at Sunset"] : room.automations.filter { $0.draft?.lockedScene == scene.name }.map(\.name))
    }

    func saveScene(_ save: SceneSave) async -> SceneSaveResult {
        try? await Task.sleep(for: .milliseconds(400))
        guard let room else { return .failed(String(localized: "Room unavailable")) }
        let name = save.name.trimmingCharacters(in: .whitespacesAndNewlines), listed = room.scenes + room.homeScenes
        if let id = save.sceneID, !listed.contains(where: { $0.id == id }) { return .failed(SceneSaveText.gone) }
        if save.sceneID == nil || save.renames {
            let taken = RoomScene.distinct([room]).filter { $0.id != save.sceneID }.map(\.name) + room.automations.map(\.name) + [room.name]
            if let problem = SceneNames.problem(name, taken: taken) { return .badName(problem) }
        }
        if let refusal = SampleSceneEditor.refusal { return refusal }
        let id = save.sceneID ?? "sample-scene-\(UUID().uuidString)"
        sceneSteps = scenes.merging([id: save.steps]) { _, new in new }
        changeRoom { room in
            if save.sceneID == nil {
                let scene = RoomScene(id: id, name: name, kind: .other)
                room.scenes.append(scene)
                room.homeScenes.append(scene)
            }
            for keyPath in [\RoomSnapshot.scenes, \.homeScenes] {
                for index in room[keyPath: keyPath].indices where save.renames && room[keyPath: keyPath][index].id == id { room[keyPath: keyPath][index].name = name }
            }
        }
        return .saved(id: id)
    }

    func deleteScene(_ id: String) async -> String? {
        try? await Task.sleep(for: .milliseconds(300))
        guard let scene = room.flatMap({ RoomScene.distinct([$0]).first { $0.id == id } }) else { return SceneSaveText.gone }
        guard scene.kind == .other else { return String(localized: "This is one of Apple Home’s own scenes, so it can’t be deleted.") }
        sceneSteps = scenes.filter { $0.key != id }
        changeRoom { room in
            room.scenes.removeAll { $0.id == id }
            room.homeScenes.removeAll { $0.id == id }
        }
        return nil
    }
}
