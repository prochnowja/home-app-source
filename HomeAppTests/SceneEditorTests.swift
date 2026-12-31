import Foundation
import Testing
@testable import HomeApp

/// A made-up scene. Each call can be refused, go through though HomeKit says it didn't, be said to
/// work and do nothing, or show what it did only once `arrive` is called.
@MainActor
final class FakeScene: EditableScene {
    enum Answer { case works, refused, worksButSaysNo, saysYesButDoesnt, worksLate }

    let id = "scene"
    private var nameNow: String
    private var actionsNow: [SceneAction]
    /// The answer to the nth call; the rest work.
    var answers: [Int: Answer] = [:]
    var code = 48
    /// An action added takes the place of the one there on the same characteristic.
    var keepsOneEach = false
    /// What was done late lands just after the next look, which doesn't see it.
    var arrivesAfterNextLook = false
    private(set) var calls: [String] = []
    private var removed: [String: SceneAction] = [:]
    private var late: [() -> Void] = []
    /// What each characteristic of a write is.
    private let known: [String: SceneAction]

    init(_ name: String, _ actions: [SceneAction], known: [SceneAction] = []) {
        (nameNow, actionsNow) = (name, actions)
        self.known = Dictionary((known + actions).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func look<Value>(_ value: Value) -> Value {
        if arrivesAfterNextLook {
            arrivesAfterNextLook = false
            arrive()
        }
        return value
    }
    var name: String { look(nameNow) }
    var actions: [SceneAction] { look(actionsNow) }
    // In no set order, as HomeKit's.
    var contents: [String] { actionsNow.map { "\($0.id) \($0.value ?? -1)" }.sorted() }

    /// What was done late shows now.
    func arrive() {
        for change in late { change() }
        late = []
    }

    private func call(_ what: String, _ change: @escaping () -> Void) throws {
        let answer = answers[calls.count] ?? .works
        calls.append(what)
        if answer == .works || answer == .worksButSaysNo { change() }
        if answer == .worksLate { late.append(change) }
        if answer == .refused || answer == .worksButSaysNo { throw NSError(domain: SceneSaveText.errorDomain, code: code) }
    }

    func rename(_ name: String) async throws { try call("rename \(name)") { [self] in nameNow = name } }
    func add(_ write: SceneWrite) async throws {
        try call("add \(write.id)") { [self] in
            var action = known[write.id] ?? SceneAction(id: write.id, serviceID: "", label: write.label)
            action.value = write.value
            if keepsOneEach { actionsNow.removeAll { $0.id == write.id } }
            actionsNow.append(action)
        }
    }
    func remove(_ action: SceneAction) async throws {
        if removed[action.id] == nil { removed[action.id] = actionsNow.first { $0.id == action.id && $0.value == action.value } }
        try call("remove \(action.id)") { [self] in actionsNow.removeAll { $0.id == action.id && $0.value == action.value } }
    }
    func putBack(_ id: String) async throws { try call("put back \(id)") { [self] in if let old = removed[id] { actionsNow.append(old) } } }
}

@MainActor
final class FakeSceneHome: SceneHome {
    var makeAnswer = FakeScene.Answer.works
    var deletes = true
    /// It says no to a delete, and has done it.
    var deletesButSaysNo = false
    var code = 48
    /// How the calls to the new scene are answered.
    var addAnswers: [Int: FakeScene.Answer] = [:]
    /// The name the home lists it by, when it isn't the one asked for.
    var listedName: String?
    /// Every scene in the home, listed or not yet.
    private(set) var scenes: [FakeScene] = []
    private var isListed = true
    private(set) var deleted = 0
    private var asked = ""

    /// Someone else's scene, there as this one is asked for or, with `theirsIsLate`, a moment later.
    var theirs: FakeScene?
    var theirsIsLate = false

    var listed: [FakeScene] { isListed ? scenes : [] }
    var hasNewNamesake: Bool { listed.contains { $0.name == asked } }
    func contains(_ scene: any EditableScene) -> Bool { listed.contains { $0 === scene } }
    /// The home lists what it made.
    func arrive() {
        isListed = true
        if theirsIsLate, let theirs { scenes.append(theirs) }
        theirsIsLate = false
    }

    func make(_ name: String) async throws -> any EditableScene {
        asked = name
        if let theirs, !theirsIsLate { scenes.append(theirs) }
        let scene = FakeScene(listedName ?? name, [])
        (scene.code, scene.answers) = (code, addAnswers)
        if makeAnswer != .refused && makeAnswer != .saysYesButDoesnt { scenes.append(scene) }
        if makeAnswer == .worksLate { isListed = false }
        if makeAnswer == .refused || makeAnswer == .worksButSaysNo || saysNo { throw NSError(domain: SceneSaveText.errorDomain, code: code) }
        return scene
    }
    /// With `.worksLate`: it also says no.
    var saysNo = false

    func delete(_ scene: any EditableScene) async throws {
        deleted += 1
        if deletes { scenes.removeAll { $0 === scene } }
        if !deletes || deletesButSaysNo { throw NSError(domain: SceneSaveText.errorDomain, code: code) }
    }
}

/// A store that only reads one scene, as a test says.
@MainActor
private final class EditorStore: HomeStore {
    var access = HomeAccess.ready
    var room: RoomSnapshot?
    var triggerIDs: Set<String>? = []
    var reading: SceneReading?

    func sceneReading(_ id: String) -> SceneReading? { reading }
    func write(_ writes: [ChannelWrite]) async -> [String] { [] }
    func run(_ scene: RoomScene) async -> Bool { false }
    func exportAccessoryList() throws -> URL { throw CocoaError(.featureUnsupported) }
    func refresh() {}
    func setEnabled(_ on: Bool, triggerID: String) async -> TriggerUpdate { .done }
}

/// 29 - Scene Editor. Made-up scenes and the sample home only.
@MainActor
struct SceneEditorTests {
    private typealias Step = AutomationDraft.Step

    // MARK: What's written (A7, A9)

    private static func action(_ service: String, _ field: TriggerPlan.Field?, _ value: Double?) -> SceneAction {
        SceneAction(id: "\(service).\(field.map { "\($0)" } ?? "extra")", serviceID: service, field: field, value: value, label: "\(service)’s \(field.map { "\($0)" } ?? "extra")")
    }

    /// Two of this room's lights, a lock here, a light in another room.
    private static let scene = [
        action("lamp", .power, 1), action("lamp", .level, 60), action("ceiling", .power, 0),
        action("lock", nil, 1), action("elsewhere", .power, 1), action("elsewhere", .level, 20),
    ]
    private static let steps: [AutomationDraft.Step] = [.init(channelID: "lamp", on: true, level: 60), .init(channelID: "ceiling", on: false)]
    /// Looks again without waiting.
    private let noPause: SceneSaver.Pause = { _ in }

    private func writes(_ save: SceneSave, purifiers: Set<String> = []) -> [SceneWrite] {
        save.writes(purifiers: purifiers).map {
            SceneWrite(id: "\($0.channelID).\($0.field)", value: Double($0.value), label: "\($0.channelID)’s \($0.field)")
        }
    }

    private func ops(_ save: SceneSave, _ actions: [SceneAction] = scene, keptColor: Set<String> = []) -> [ActionChanges.Op] {
        SceneChanges.ops(actions, save: save, writes: writes(save), keptColor: keptColor)
    }

    @Test func aSceneSavedAsItWasWritesNothing() async {
        let save = SceneSave(sceneID: "scene", name: "Reading", original: Self.steps, steps: Self.steps.reversed())
        #expect(save.changed.isEmpty && writes(save).isEmpty && ops(save).isEmpty)
        let scene = FakeScene("Reading", Self.scene)
        #expect(await SceneSaver.change(scene, ops: ops(save), writes: writes(save), rename: nil, pause: noPause) == .saved(id: "scene"))
        #expect(scene.calls.isEmpty)
    }

    @Test func onlyTheDeviceThatChangedIsWritten() {
        var steps = Self.steps
        steps[0].level = 30
        #expect(ops(SceneSave(name: "", original: Self.steps, steps: steps)) == [.replace("lamp.level")])
    }

    /// A9: whatever is done to this room's steps, the lock and the other room are never asked about.
    @Test func otherRoomsAndDevicesWithoutAStepStayWhenEveryStepGoes() async {
        let save = SceneSave(sceneID: "scene", name: "Reading", original: Self.steps, steps: [.init(channelID: "fan", on: true)])
        let scene = FakeScene("Reading", Self.scene, known: [Self.action("fan", .power, nil)])
        #expect(await SceneSaver.change(scene, ops: ops(save), writes: writes(save), rename: nil, pause: noPause) == .saved(id: "scene"))
        #expect(!scene.calls.contains { $0.contains("lock") || $0.contains("elsewhere") })
        let left = scene.actions.filter { ["lock", "elsewhere"].contains($0.serviceID) }
        #expect(left == Self.scene.filter { ["lock", "elsewhere"].contains($0.serviceID) })
        #expect(Set(scene.actions.map(\.serviceID)) == ["fan", "lock", "elsewhere"])
        // The new one goes in before the others come out.
        #expect(scene.calls.first == "add fan.power")
    }

    @Test func aColorNoStepShowsStaysUntilOneIsPicked() {
        let actions = [Self.action("lamp", .power, 1), Self.action("lamp", .level, 60), Self.action("lamp", .hue, 20)]
        let original = [Step(channelID: "lamp", on: true, level: 60)]
        var dimmed = original, colored = original
        dimmed[0].level = 40
        colored[0].color = .color(hue: 200, saturation: 80)
        #expect(ops(SceneSave(name: "", original: original, steps: dimmed), actions, keptColor: ["lamp"]) == [.replace("lamp.level")])
        #expect(ops(SceneSave(name: "", original: original, steps: colored), actions, keptColor: ["lamp"]).contains(.replace("lamp.hue")))
    }

    /// 17: a purifier on at a speed is its speed alone.
    @Test func aPurifierAtASpeedSavesTheSpeedAlone() {
        let save = SceneSave(name: "", steps: [Step(channelID: "purifier", on: true, level: 40, mode: .manual)])
        #expect(save.writes(purifiers: ["purifier"]).map(\.field) == [.level])
    }

    @Test(arguments: [
        Step(channelID: "x", on: false), Step(channelID: "x", on: true, level: 35), Step(channelID: "x", on: true, level: 35, color: .color(hue: 200, saturation: 80)),
        Step(channelID: "x", on: true, level: 50, swing: true, reversed: false), Step(channelID: "x", on: true, level: 40, target: 55, mute: true),
        Step(channelID: "x", position: 0), Step(channelID: "x", position: 40), Step(channelID: "x", position: 100),
    ]) func eachKindOfStepIsWrittenAndReadBackTheSame(_ step: AutomationDraft.Step) {
        var plan = TriggerPlan(name: "")
        plan.writes = SceneSave(name: "", steps: [step]).writes(purifiers: [])
        #expect(!plan.writes.isEmpty)
        #expect(AutomationMapping.draft(from: plan, triggerID: nil).steps == [step])
    }

    // MARK: Refusals (A7, A12)

    private var bigSave: SceneSave {
        SceneSave(sceneID: "scene", name: "Evening", original: Self.steps, steps: [.init(channelID: "lamp", on: true, level: 30), .init(channelID: "fan", on: true)])
    }

    /// Whichever call is refused, even one HomeKit did all the same, the scene ends as it was.
    @Test(arguments: 0..<5, [FakeScene.Answer.refused, .worksButSaysNo]) func aRefusalAtAnyStepPutsEverythingBack(_ step: Int, _ answer: FakeScene.Answer) async {
        let scene = FakeScene("Reading", Self.scene, known: [Self.action("fan", .power, nil)]), before = scene.contents
        scene.answers = [step: answer]
        // The fan in, the lamp's level out and in, the ceiling light out, and the name.
        let result = await SceneSaver.change(scene, ops: ops(bigSave), writes: writes(bigSave), rename: "Evening", pause: noPause)
        #expect(scene.calls.count > step)
        guard case .failed(let text) = result else { Issue.record("\(result)"); return }
        #expect(text.contains("The scene is as it was."))
        #expect(scene.name == "Reading" && scene.contents == before)
    }

    @Test func aSaveNothingRefusesIsWhole() async {
        let scene = FakeScene("Reading", Self.scene, known: [Self.action("fan", .power, nil)])
        #expect(await SceneSaver.change(scene, ops: ops(bigSave), writes: writes(bigSave), rename: "Evening", pause: noPause) == .saved(id: "scene"))
        #expect(scene.calls == ["add fan.power", "remove lamp.level", "add lamp.level", "remove ceiling.power", "rename Evening"])
        #expect(scene.actions.contains { $0.id == "lamp.level" && $0.value == 30 })
    }

    @Test func aRefusalNamesTheStep() async {
        let scene = FakeScene("Reading", Self.scene, known: [Self.action("fan", .power, nil)])
        scene.answers = [1: .refused]
        guard case .failed(let text) = await SceneSaver.change(scene, ops: ops(bigSave), writes: writes(bigSave), rename: "Evening", pause: noPause) else { Issue.record("saved"); return }
        #expect(text.contains("change lamp’s level"))
    }

    /// It never says the scene is as it was when it isn't.
    @Test func whatCantBePutBackIsSaid() async {
        let scene = FakeScene("Reading", Self.scene, known: [Self.action("fan", .power, nil)])
        // The new level is refused, and so is putting the old one back.
        scene.answers = [2: .refused, 3: .refused]
        guard case .partly(let text) = await SceneSaver.change(scene, ops: ops(bigSave), writes: writes(bigSave), rename: "Evening", pause: noPause) else { Issue.record("not partly"); return }
        #expect(!text.contains("as it was") && text.contains("Home app"))
    }

    @Test func aSceneOnlyHomeCanChangeSaysSo() async {
        let scene = FakeScene("Reading", Self.scene), before = scene.contents
        (scene.code, scene.answers) = (80, [0: .refused])
        var steps = Self.steps
        steps[0].level = 30
        let save = SceneSave(sceneID: "scene", name: "Reading", original: Self.steps, steps: steps)
        guard case .failed(let text) = await SceneSaver.change(scene, ops: ops(save), writes: writes(save), rename: nil, pause: noPause) else { Issue.record("saved"); return }
        #expect(text.contains("can only be changed in the Home app") && text.contains("as it was"))
        #expect(scene.contents == before)
    }

    @Test(arguments: [nil, 0, 1]) func aNewSceneIsMadeWholeOrNotAtAll(_ refused: Int?) async {
        let home = FakeSceneHome(), save = SceneSave(name: "Evening", steps: Self.steps)
        if let refused { home.addAnswers = [refused: .refused] }
        let result = await SceneSaver.make("Evening", writes: writes(save), in: home, pause: noPause)
        if refused == nil {
            #expect(result == .saved(id: "scene"))
            #expect(Set(home.scenes.first?.actions.map(\.id) ?? []) == ["lamp.power", "lamp.level", "ceiling.power"])
        } else {
            guard case .failed(let text) = result else { Issue.record("\(result)"); return }
            #expect(home.scenes.isEmpty && text.contains("No scene was made"))
        }
    }

    @Test func aNewSceneThatCantBeTakenBackIsNamed() async {
        let home = FakeSceneHome()
        (home.addAnswers, home.deletes) = ([0: .refused], false)
        guard case .partly(let text) = await SceneSaver.make("Evening", writes: writes(SceneSave(name: "Evening", steps: Self.steps)), in: home, pause: noPause) else { Issue.record("not partly"); return }
        #expect(text.contains("Evening"))
    }

    /// HomeKit says no to a new scene and gives none back, and one with that name is there, at once or a
    /// moment later. It may be this one or someone else's, so it stays and is named.
    @Test(arguments: [false, true]) func aNewSceneRefusedButMadeStaysAndIsNamed(_ late: Bool) async {
        let home = FakeSceneHome()
        (home.makeAnswer, home.saysNo) = (late ? .worksLate : .worksButSaysNo, true)
        let result = await SceneSaver.make("Evening", writes: writes(SceneSave(name: "Evening", steps: Self.steps)), in: home) { _ in home.arrive() }
        guard case .partly(let text) = result else { Issue.record("\(result)"); return }
        #expect(home.scenes.count == 1 && home.deleted == 0)
        #expect(text.contains("Evening") && text.contains("may have been made") && text.contains("Check in the Home app"))
    }

    /// Someone else makes a scene by the same name in the Home app: whatever HomeKit says, theirs is left alone.
    @Test(arguments: [95, 48], [false, true]) func someoneElsesSceneByTheSameNameIsNeverTouched(_ code: Int, _ late: Bool) async {
        let home = FakeSceneHome(), theirs = FakeScene("Evening", Self.scene), before = theirs.contents
        (home.makeAnswer, home.code, home.theirs, home.theirsIsLate) = (.refused, code, theirs, late)
        let result = await SceneSaver.make("Evening", writes: writes(SceneSave(name: "Evening", steps: Self.steps)), in: home) { _ in home.arrive() }
        if code == 95 {
            #expect(result == .badName(SceneSaveText.taken("Evening")))
        } else {
            guard case .partly(let text) = result else { Issue.record("\(result)"); return }
            #expect(text.contains("Evening") && text.contains("may have been made"))
        }
        #expect(home.deleted == 0 && theirs.calls.isEmpty && theirs.contents == before && theirs.name == "Evening")
        #expect(late && code == 95 || home.scenes.count == 1 && home.scenes.first === theirs)
    }

    /// The same while the app's own is made and then refused a step: only its own goes.
    @Test func onlyTheAppsOwnUnfinishedSceneIsDeleted() async {
        let home = FakeSceneHome(), theirs = FakeScene("Evening", Self.scene), before = theirs.contents
        (home.theirs, home.addAnswers) = (theirs, [1: .refused])
        guard case .failed(let text) = await SceneSaver.make("Evening", writes: writes(SceneSave(name: "Evening", steps: Self.steps)), in: home, pause: noPause) else { Issue.record("not failed"); return }
        #expect(text.contains("No scene was made") && home.deleted == 1)
        #expect(home.scenes.count == 1 && home.scenes.first === theirs && theirs.calls.isEmpty && theirs.contents == before)
    }

    /// The scene HomeKit gave back is the one that goes, though the home lists it by another name.
    @Test func aNewSceneListedByAnotherNameIsTakenBack() async {
        let home = FakeSceneHome()
        (home.listedName, home.addAnswers) = ("Evening 2", [1: .refused])
        guard case .failed(let text) = await SceneSaver.make("Evening", writes: writes(SceneSave(name: "Evening", steps: Self.steps)), in: home, pause: noPause) else { Issue.record("not failed"); return }
        #expect(home.scenes.isEmpty && text.contains("No scene was made"))
    }

    /// Never seen in the home: it's deleted all the same, and isn't said to be gone.
    @Test(arguments: [false, true]) func aNewSceneThatMayBeThereIsNamed(_ deletes: Bool) async {
        let home = FakeSceneHome()
        (home.makeAnswer, home.deletes) = (.worksLate, deletes)
        guard case .partly(let text) = await SceneSaver.make("Evening", writes: [], in: home, pause: noPause) else { Issue.record("not partly"); return }
        #expect(home.deleted == 1 && text.contains("Evening") && text.contains("may have been made"))
        // One that was seen, and is gone though HomeKit says it isn't, was deleted.
        let other = FakeSceneHome()
        (other.addAnswers, other.deletesButSaysNo) = ([0: .refused], true)
        guard case .failed = await SceneSaver.make("Evening", writes: writes(SceneSave(name: "Evening", steps: Self.steps)), in: other, pause: noPause) else { Issue.record("not failed"); return }
        #expect(other.scenes.isEmpty)
    }

    // MARK: HomeKit says yes, and doesn't (A7)

    /// Every kind of step: one added, a replaced one out and in, one taken out, and the name. What did
    /// change goes back, taking back what never came does no harm, and it isn't said to be certain.
    @Test(arguments: 0..<5) func aYesThatNeverShowsIsNotSaved(_ step: Int) async {
        let scene = FakeScene("Reading", Self.scene, known: [Self.action("fan", .power, nil)]), before = scene.contents
        scene.answers = [step: .saysYesButDoesnt]
        var waited = Duration.zero
        let result = await SceneSaver.change(scene, ops: ops(bigSave), writes: writes(bigSave), rename: "Evening") { waited += $0 }
        guard case .partly(let text) = result else { Issue.record("\(result)"); return }
        #expect(!text.contains("as it was") && text.contains("Check this scene in the Home app"))
        #expect(scene.name == "Reading" && scene.contents == before)
        // Looked for before and after it's taken back.
        #expect(waited == .seconds(6))
    }

    enum Landing: CaseIterable { case beforeTheUndo, afterTheUndo }

    /// The same steps, landing once the looks are over: taken back, whether that's before the undo or after it.
    @Test(arguments: 0..<5, Landing.allCases) func aChangeThatLandsTooLateIsTakenBack(_ step: Int, _ landing: Landing) async {
        for keepsOneEach in [false, true] {
            let scene = FakeScene("Reading", Self.scene, known: [Self.action("fan", .power, nil)]), before = scene.contents
            (scene.answers, scene.keepsOneEach) = ([step: .worksLate], keepsOneEach)
            var looks = 0, callsBefore = 0
            let result = await SceneSaver.change(scene, ops: ops(bigSave), writes: writes(bigSave), rename: "Evening") { _ in
                looks += 1
                if landing == .beforeTheUndo, looks == SceneSaver.looks.count {
                    (scene.arrivesAfterNextLook, callsBefore) = (true, scene.calls.count)
                }
                if landing == .afterTheUndo, looks == 2 * SceneSaver.looks.count {
                    callsBefore = scene.calls.count
                    scene.arrive()
                }
            }
            guard case .failed(let text) = result else { Issue.record("\(result)"); return }
            #expect(text.contains("The scene is as it was."))
            #expect(scene.name == "Reading" && scene.contents == before)
            #expect(callsBefore > 0 && scene.calls.count > callsBefore)
        }
    }

    /// A new value and the old one put back both land late: the old one is there once.
    @Test func aValuePutBackLateIsntPutBackTwice() async {
        let scene = FakeScene("Reading", Self.scene, known: [Self.action("fan", .power, nil)]), before = scene.contents
        // The new level in, and after it's asked out, the old one in.
        scene.answers = [2: .worksLate, 4: .worksLate]
        var looks = 0
        let result = await SceneSaver.change(scene, ops: ops(bigSave), writes: writes(bigSave), rename: "Evening") { _ in
            looks += 1
            if looks == SceneSaver.looks.count + 1 { scene.arrive() }
        }
        guard case .failed(let text) = result else { Issue.record("\(result)"); return }
        #expect(text.contains("The scene is as it was.") && scene.contents == before)
        #expect(scene.calls.filter { $0 == "put back lamp.level" }.count == 1)
    }

    /// Later than all of that, nothing can take it back, so the message doesn't promise anything.
    @Test(arguments: 0..<5) func aChangeThatLandsAfterTheMessageWasWarnedAbout(_ step: Int) async {
        let scene = FakeScene("Reading", Self.scene, known: [Self.action("fan", .power, nil)]), before = scene.contents
        scene.answers = [step: .worksLate]
        let result = await SceneSaver.change(scene, ops: ops(bigSave), writes: writes(bigSave), rename: "Evening", pause: noPause)
        scene.arrive()
        #expect(scene.name != "Reading" || scene.contents != before)
        guard case .partly(let text) = result else { Issue.record("\(result)"); return }
        #expect(!text.contains("as it was") && text.contains("may still come") && text.contains("Check this scene in the Home app"))
    }

    /// One that shows during the looks is saved, and never undone.
    @Test(arguments: 0..<5) func aChangeThatShowsLateIsKept(_ step: Int) async {
        let scene = FakeScene("Reading", Self.scene, known: [Self.action("fan", .power, nil)])
        scene.answers = [step: .worksLate]
        var looks = 0
        let result = await SceneSaver.change(scene, ops: ops(bigSave), writes: writes(bigSave), rename: "Evening") { _ in
            looks += 1
            if looks == SceneSaver.looks.count { scene.arrive() }
        }
        #expect(result == .saved(id: "scene"))
        #expect(scene.calls == ["add fan.power", "remove lamp.level", "add lamp.level", "remove ceiling.power", "rename Evening"])
        #expect(scene.name == "Evening" && scene.actions.contains { $0.id == "lamp.level" && $0.value == 30 })
    }

    /// What was put back can show late as well.
    @Test func aSceneThatGoesBackLateIsAsItWas() async {
        let scene = FakeScene("Reading", Self.scene, known: [Self.action("fan", .power, nil)]), before = scene.contents
        // The new level is refused; the old one is put back, late.
        scene.answers = [2: .refused, 3: .worksLate]
        guard case .failed = await SceneSaver.change(scene, ops: ops(bigSave), writes: writes(bigSave), rename: "Evening", pause: { _ in scene.arrive() }) else { Issue.record("not failed"); return }
        #expect(scene.contents == before)
    }

    @Test func aNewSceneWithAStepThatIsntThereIsNotMade() async {
        let save = SceneSave(name: "Evening", steps: Self.steps), home = FakeSceneHome()
        home.addAnswers = [1: .saysYesButDoesnt]
        guard case .failed(let text) = await SceneSaver.make("Evening", writes: writes(save), in: home, pause: noPause) else { Issue.record("saved"); return }
        #expect(home.scenes.isEmpty && text.contains("No scene was made"))
        let never = FakeSceneHome()
        never.makeAnswer = .saysYesButDoesnt
        guard case .partly = await SceneSaver.make("Evening", writes: writes(save), in: never, pause: noPause) else { Issue.record("not partly"); return }
        // One the home lists late is made, once.
        let late = FakeSceneHome()
        late.makeAnswer = .worksLate
        #expect(await SceneSaver.make("Evening", writes: writes(save), in: late) { _ in late.arrive() } == .saved(id: "scene"))
        #expect(late.scenes.count == 1 && late.deleted == 0)
    }

    @Test func aNameHomeKitRefusesIsABadName() async {
        let home = FakeSceneHome()
        (home.makeAnswer, home.code) = (.refused, 95)
        #expect(await SceneSaver.make("Evening", writes: [], in: home, pause: noPause) == .badName(SceneSaveText.taken("Evening")))
        let scene = FakeScene("Reading", Self.scene)
        (scene.code, scene.answers) = (33, [0: .refused])
        #expect(await SceneSaver.change(scene, ops: [], writes: [], rename: "Evening", pause: noPause) == .badName(SceneSaveText.taken("Evening")))
        #expect(scene.name == "Reading")
    }

    // MARK: The editor (A3 to A5, A8 to A10)

    private func sample() throws -> (SampleHomeStore, RoomSnapshot, AutomationVocabulary) {
        let store = SampleHomeStore(), room = try #require(store.room)
        return (store, room, AutomationVocabulary(room: room))
    }

    private func reading(_ name: String, in store: SampleHomeStore) throws -> SceneReading {
        let scene = try #require(store.room?.scenes.first { $0.name == name })
        return try #require(store.sceneReading(scene.id))
    }

    /// Icons in memory only.
    private var icons: SceneIcons { SceneIcons(defaults: nil) }

    @Test func aNewSceneStartsAsTheRoomIsNow() throws {
        let (_, _, vocabulary) = try sample(), model = SceneEditorModel(newIn: vocabulary)
        let responding = vocabulary.offered.filter(\.reachable), quiet = vocabulary.offered.filter { !$0.reachable }
        #expect(!responding.isEmpty && !quiet.isEmpty)
        #expect(model.draft.steps == responding.map(AutomationOptions.currentStep))
        #expect(model.others(in: vocabulary).map(\.id) == quiet.map(\.id))
        // A name and a device.
        #expect(!model.canSave && !model.hasChanges)
        model.draft.name = "  "
        #expect(!model.canSave)
        model.draft.name = "Evening"
        #expect(model.canSave)
        model.draft.steps = []
        #expect(!model.canSave && model.hasChanges)
    }

    @Test func aDeviceTakenOutGoesBackToTheOthersAndCanBeAddedAsItIsNow() throws {
        let (store, _, vocabulary) = try sample(), model = SceneEditorModel(try reading("Reading", in: store))
        let first = try #require(model.draft.steps.first), others = model.others(in: vocabulary).count
        #expect(!model.hasChanges)
        model.draft.steps.removeFirst()
        #expect(model.hasChanges && model.others(in: vocabulary).count == others + 1)
        let target = try #require(model.others(in: vocabulary).first { $0.id == first.channelID })
        model.add(target, in: vocabulary)
        model.add(target, in: vocabulary)
        #expect(model.draft.steps.count == 2 && model.draft.steps.first == AutomationOptions.currentStep(target))
        #expect(model.others(in: vocabulary).count == others)
    }

    /// F3k, L6: Edit Scene from a night light opens with it added as off, and saves nothing by itself.
    @Test func aLightCanBeAddedAsOff() throws {
        let (store, room, vocabulary) = try sample(), read = try reading("Reading", in: store)
        let plain = SceneEditorModel(read), had = try #require(read.steps.first)
        let lamp = try #require(plain.others(in: vocabulary).first { $0.kind == .light })
        let model = try SceneEditorModel.open(.turningOff([lamp.id, had.channelID, "gone"], in: read.id), store: store, vocabulary: vocabulary, room: room, usage: nil)
        #expect(model.draft.steps.count == read.steps.count + 1)
        #expect(model.draft.steps.contains(.init(channelID: lamp.id, on: false)) && model.draft.steps.contains(had))
        #expect(model.hasChanges && model.canSave && store.sceneReading(read.id) == read)
        // One that's only shown stays as it is.
        var shown = read
        shown.isReadOnly = true
        let readOnly = SceneEditorModel(shown)
        readOnly.turnOff([lamp.id], in: vocabulary)
        #expect(!readOnly.hasChanges)
    }

    /// A3: one hidden from the room isn't offered, unless the scene had it.
    @Test func aHiddenDeviceIsOfferedOnlyWhereTheSceneHadIt() throws {
        let (store, room, _) = try sample(), read = try reading("Reading", in: store), id = try #require(read.steps.first?.channelID)
        let vocabulary = AutomationVocabulary(room: room, hidden: [id])
        let model = SceneEditorModel(read)
        model.draft.steps.removeAll { $0.channelID == id }
        #expect(model.others(in: vocabulary).contains { $0.id == id })
        #expect(!SceneEditorModel(newIn: vocabulary).others(in: vocabulary).contains { $0.id == id })
    }

    /// A3: a humidifier's night light, which Room Lights leaves out.
    @Test func aHumidifiersNightLightIsThere() throws {
        let (_, _, vocabulary) = try sample(), model = SceneEditorModel(newIn: vocabulary)
        let ids = Set(model.draft.steps.map(\.channelID)).union(model.others(in: vocabulary).map(\.id))
        let night = try #require(vocabulary.targets.first { $0.name.contains("Night Light") })
        #expect(ids.contains(night.id))
    }

    @Test func useRoomNowKeepsWhatIsntResponding() throws {
        let (store, _, vocabulary) = try sample(), quiet = try #require(vocabulary.offered.first { !$0.reachable })
        let model = SceneEditorModel(try reading("Reading", in: store)), live = try #require(model.draft.steps.first)
        let target = try #require(vocabulary.target(live.channelID))
        model.draft.steps[0] = Step(channelID: live.channelID, on: true, level: 3, other: "keeps this")
        model.draft.steps.append(Step(channelID: quiet.id, on: true, level: 7))
        model.useRoomNow(vocabulary)
        var now = AutomationOptions.currentStep(target)
        now.other = "keeps this"
        #expect(model.draft.steps[0] == now)
        #expect(model.draft.steps.last == Step(channelID: quiet.id, on: true, level: 7))
    }

    @Test func savingWritesOnceAndKeepsTheIconAndBedtimeChoices() async throws {
        let (store, _, _) = try sample(), read = try reading("Reading", in: store), icons = icons
        let model = SceneEditorModel(read)
        model.draft.steps[0].level = 25
        model.draft.name = "Evening "
        model.icon = .init(symbol: "book.fill", color: .teal)
        model.isBedtime = true
        #expect(store.sceneReading(read.id) == read && icons.choices.isEmpty)
        var renamed = 0, bedtime: [String] = []
        let id = await model.save(in: store, icons: icons, willRename: { renamed += 1 }, setBedtime: { isOn, name, id in bedtime = ["\(isOn)", name, id] })
        #expect(id == read.id && renamed == 1 && bedtime == ["true", "Evening", read.id])
        let saved = try #require(store.sceneReading(read.id))
        #expect(saved.name == "Evening" && saved.steps == model.draft.steps)
        #expect(icons.choices[read.id] == .init(symbol: "book.fill", color: .teal))
    }

    @Test func aTakenNameSaysSoAndNothingElseIsKept() async throws {
        let (store, room, vocabulary) = try sample(), icons = icons
        let model = SceneEditorModel(newIn: vocabulary)
        model.draft.name = "reading"
        model.icon = .init(symbol: "book.fill")
        #expect(await model.save(in: store, icons: icons) == nil)
        #expect(model.nameProblem != nil && model.failure == nil && icons.choices.isEmpty)
        #expect(store.room?.scenes == room.scenes)
        model.draft.name = "Evening"
        #expect(model.nameProblem == nil)
        let id = try #require(await model.save(in: store, icons: icons))
        #expect(store.sceneReading(id)?.steps == model.draft.steps && icons.choices[id]?.symbol == "book.fill")
    }

    @Test func anUnchangedSceneCantBeSaved() throws {
        let (store, _, _) = try sample(), model = SceneEditorModel(try reading("Reading", in: store))
        #expect(!model.canSave && !model.hasChanges)
        model.isBedtime = true
        #expect(model.canSave && model.hasChanges)
    }

    @Test func aSceneWithSomethingThatCantBeShownIsReadOnly() throws {
        let (store, _, vocabulary) = try sample()
        var read = try reading("Reading", in: store)
        read.isReadOnly = true
        let model = SceneEditorModel(read)
        model.draft.name = "Evening"
        #expect(!model.canSave && !model.canRename && model.others(in: vocabulary).isEmpty)
    }

    @Test func whatsKeptIsNamedOnce() {
        let kept: [SceneReading.Kept] = [.init(serviceID: "1", name: "Example Lamp", room: "Den"), .init(serviceID: "2", name: "Example Lamp", room: "Den"),
                                         .init(serviceID: "3", name: "Thermostat"), .init(serviceID: "4", name: "Example Shade")]
        #expect(SceneReading.keptText(kept) == ["Example Shade", "Thermostat", "Example Lamp in Den"].formatted(.list(type: .and)))
        #expect(SceneReading.keptText([]) == nil)
        // It can be saved without this room's devices while it still sets something.
        let model = SceneEditorModel(SceneReading(id: "a", name: "Away", steps: Self.steps, kept: [kept[0]]))
        model.draft.steps = []
        #expect(model.canSave)
    }

    @Test func deletingNamesWhatRunsItAndBuiltInScenesHaveNoDelete() async throws {
        let (store, _, _) = try sample()
        #expect(SceneSaveText.deleting(runBy: ["Late", "Early"], elsewhere: true).contains(["Early", "Late"].formatted(.list(type: .and))))
        #expect(SceneSaveText.deleting(runBy: ["Late"], elsewhere: false).contains("The automation Late runs it"))
        #expect(!SceneSaveText.deleting(runBy: [], elsewhere: false).contains("automation"))
        let bedtime = SceneEditorModel(try reading("Bedtime", in: store))
        #expect(!bedtime.canDelete && !bedtime.canRename)
        #expect(await bedtime.delete(in: store) == false)
        #expect(store.room?.scenes.contains { $0.name == "Bedtime" } == true)
        let own = try reading("Reading", in: store), model = SceneEditorModel(own)
        #expect(await model.delete(in: store))
        #expect(store.sceneReading(own.id) == nil && store.room?.scenes.contains { $0.id == own.id } == false)
    }

    /// The automations are read as Delete is tapped, not as the editor opened.
    @Test func deletingAsksAboutTheAutomationsThatRunItNow() throws {
        let store = EditorStore(), room = shadeRoom
        store.reading = SceneReading(id: "movie", name: "Matinee", runBy: ["Late"])
        let model = try SceneEditorModel.open(.scene("movie"), store: store, vocabulary: AutomationVocabulary(room: room), room: room, usage: nil)
        #expect(model.deleteText(in: store) == SceneSaveText.deleting(runBy: ["Late"], elsewhere: false))
        store.reading?.runBy = ["Late", "Early"]
        store.reading?.kept = [.init(serviceID: "1", name: "Example Lamp", room: "Den 2")]
        #expect(model.deleteText(in: store) == SceneSaveText.deleting(runBy: ["Late", "Early"], elsewhere: true))
        store.reading?.runBy = []
        #expect(!model.deleteText(in: store).contains("automation"))
        // One made before is said by the name it's shown by (F42, A1).
        store.reading?.runBy = ["Den - Secondary Lights When Occupied"]
        #expect(model.deleteText(in: store).contains("The automation Den - Accent Lights When Occupied runs it"))
        // While it can't be read, what was known.
        store.reading = nil
        #expect(model.deleteText(in: store).contains("Late"))
    }

    /// A11: an automation's own scene can't be opened. Nor can one that's gone, or before the home has loaded: each says so.
    @Test func whatCantBeOpenedSaysWhy() throws {
        let (store, room, vocabulary) = try sample(), scene = try #require(room.automationScenes.first)
        func why(_ id: String, in store: any HomeStore) -> String? {
            do throws(SceneEditorModel.Unavailable) {
                _ = try SceneEditorModel.open(.scene(id), store: store, vocabulary: vocabulary, room: room, usage: nil)
                return nil
            } catch { return error.text }
        }
        #expect(why(scene.id, in: store) == SceneSaveText.automations)
        #expect(why("gone", in: store) == SceneSaveText.gone)
        #expect(why(try #require(room.scenes.first).id, in: store) == nil)
        let loading = EditorStore()
        loading.triggerIDs = nil
        #expect(why("gone", in: loading) == SceneSaveText.loading)
        // A new one needs neither.
        #expect(try SceneEditorModel.open(.new, store: loading, vocabulary: vocabulary, room: room, usage: nil).isNew)
    }

    /// A light with only a hue has no step, so it's kept, and not offered as well.
    @Test func whatsKeptIsntOffered() throws {
        let vocabulary = AutomationVocabulary(room: shadeRoom)
        let model = SceneEditorModel(SceneReading(id: "movie", name: "Matinee", steps: [Step(channelID: "shade", position: 0)], kept: [.init(serviceID: "lamp", name: "Lamp")]))
        #expect(model.keptText == "Lamp")
        #expect(model.others(in: vocabulary).map(\.id) == ["quiet"])
        #expect(SceneEditorModel(SceneReading(id: "movie", name: "Matinee")).others(in: vocabulary).contains { $0.id == "lamp" })
    }

    /// Bedtime Scene says which scene it would take the place of.
    @Test func theBedtimeSwitchNamesTheSceneItReplaces() {
        var room = shadeRoom, bedtimes = UsageBedtimes()
        room.scenes.append(RoomScene(id: "night", name: "Lights Out", kind: .other))
        #expect(room.otherBedtime(than: "Matinee", bedtimes) == nil)
        bedtimes.set(UsageID.scene("Lights Out"), in: UsageID.room(room.name), at: .now)
        #expect(room.otherBedtime(than: "Matinee", bedtimes) == String(localized: "Now: Lights Out"))
        #expect(room.otherBedtime(than: "Lights Out", bedtimes) == nil)
    }

    // MARK: New Scene without a scene button (A1)

    @Test func aRoomWithoutScenesOffersNewSceneInItsMenuForSetupOnly() {
        var room = shadeRoom
        let scene = room.scenes[0]
        // Its button has New Scene.
        #expect(room.hasSceneButton && !room.offersNewScene(.setup))
        room.scenes = []
        #expect(!room.hasSceneButton && room.offersNewScene(.setup))
        #expect(!room.offersNewScene(.everyday) && !room.offersNewScene(.kid))
        // An automation's scene brings the button too; one in another room doesn't.
        room.homeScenes = [scene]
        #expect(room.offersNewScene(.setup))
        room.automationScenes = [scene]
        #expect(room.hasSceneButton && !room.offersNewScene(.setup))
    }

    /// Deleting a room's last scene moves New Scene to the menu, and making one there moves it back.
    @Test func newSceneIsStillThereOnceTheLastSceneIsDeleted() async throws {
        let store = SampleHomeStore(room: shadeRoom)
        store.sceneSteps = ["movie": [Step(channelID: "shade", position: 0)]]
        #expect(await SceneEditorModel(try #require(store.sceneReading("movie"))).delete(in: store))
        let room = try #require(store.room)
        #expect(room.scenes.isEmpty && room.offersNewScene(.setup))
        let model = SceneEditorModel(newIn: AutomationVocabulary(room: room))
        #expect(model.draft.steps.map(\.channelID).sorted() == ["lamp", "shade"])
        model.draft.name = "Evening"
        #expect(await model.save(in: store, icons: icons) != nil)
        #expect(store.room?.hasSceneButton == true && store.room?.offersNewScene(.setup) == false)
    }

    // MARK: Shades (A6): a position, and no on or off

    private static let shaded = [action("lamp", .power, 1), action("lamp", .level, 60), action("shade", .position, 40), action("garage", nil, 1)]
    private static let shadedSteps = [Step(channelID: "lamp", on: true, level: 60), Step(channelID: "shade", position: 40)]

    /// A room with a lamp, a shade at 65% and one that isn't responding.
    private var shadeRoom: RoomSnapshot {
        var room = RoomSnapshot(id: "den", name: "Den", sensors: [], scenes: [RoomScene(id: "movie", name: "Matinee", kind: .other)],
                                lights: [SampleStandardSet.device("lamp", "Lamp", .light, level: 60)], air: [], media: [])
        room.fixtures = [RoomFixture(id: "shade", name: "Window Shade", kind: .shade, reachable: true, state: 65, target: 65, writable: true),
                         RoomFixture(id: "quiet", name: "Door Shade", kind: .shade, reachable: false, state: nil, target: nil, writable: true)]
        return room
    }

    private func shadeSave(_ steps: [AutomationDraft.Step], renames: Bool = false) -> SceneSave {
        SceneSave(sceneID: "scene", name: "Matinee", renames: renames, original: Self.shadedSteps, steps: steps)
    }

    @Test func aShadeSavedAsItWasWritesNothing() async {
        let save = shadeSave(Self.shadedSteps), scene = FakeScene("Movie", Self.shaded)
        #expect(save.changed.isEmpty)
        #expect(await SceneSaver.change(scene, ops: ops(save, Self.shaded), writes: writes(save), rename: nil, pause: noPause) == .saved(id: "scene"))
        #expect(scene.calls.isEmpty)
        // Nor does it when only the lamp changes.
        var steps = Self.shadedSteps
        steps[0].level = 20
        #expect(ops(shadeSave(steps), Self.shaded) == [.replace("lamp.level")])
    }

    @Test(arguments: [0, 100, 75]) func aShadesPositionIsAllThatsWritten(_ position: Int) async {
        var steps = Self.shadedSteps
        steps[1].position = position
        let save = shadeSave(steps), scene = FakeScene("Movie", Self.shaded)
        #expect(ops(save, Self.shaded) == [.replace("shade.position")])
        #expect(await SceneSaver.change(scene, ops: ops(save, Self.shaded), writes: writes(save), rename: nil, pause: noPause) == .saved(id: "scene"))
        #expect(scene.actions.first { $0.id == "shade.position" }?.value == Double(position))
        #expect(!scene.actions.contains { $0.id == "shade.power" })
    }

    @Test func aShadeIsAddedAndTakenOutByItself() async {
        let without = [Self.shadedSteps[0]], lampOnly = Array(Self.shaded.prefix(2))
        #expect(ops(shadeSave(without), Self.shaded) == [.remove("shade.position")])
        let add = SceneSave(name: "", original: without, steps: Self.shadedSteps)
        #expect(ops(add, lampOnly) == [.add("shade.position")])
        #expect(writes(add).map(\.value) == [40])
    }

    @Test(arguments: 0..<3) func aRefusalPutsTheShadeBack(_ step: Int) async {
        var steps = Self.shadedSteps
        steps[1].position = 0
        let save = shadeSave(steps, renames: true), scene = FakeScene("Movie", Self.shaded), before = scene.contents
        // Its old position out, the new one in, and the name.
        scene.answers = [step: .refused]
        guard case .failed(let text) = await SceneSaver.change(scene, ops: ops(save, Self.shaded), writes: writes(save), rename: "Matinee", pause: noPause) else { Issue.record("saved"); return }
        #expect(text.contains("as it was") && (step == 2 || text.contains("shade’s position")))
        #expect(scene.contents == before && scene.name == "Movie")
    }

    @Test func aNewSceneHasTheShadeWhereItIsNow() throws {
        let vocabulary = AutomationVocabulary(room: shadeRoom), model = SceneEditorModel(newIn: vocabulary)
        #expect(model.draft.steps.first { $0.channelID == "shade" } == Step(channelID: "shade", position: 65))
        #expect(model.others(in: vocabulary).map(\.id) == ["quiet"])
        // Out, back under Other Devices, and in again.
        model.draft.steps.removeAll { $0.channelID == "shade" }
        let shade = try #require(model.others(in: vocabulary).first { $0.id == "shade" })
        model.add(shade, in: vocabulary)
        #expect(model.draft.steps.last == Step(channelID: "shade", position: 65))
    }

    @Test func useRoomNowMovesAShadeAndKeepsOneNotResponding() {
        let model = SceneEditorModel(SceneReading(id: "movie", name: "Matinee", steps: [Step(channelID: "shade", position: 0), Step(channelID: "quiet", position: 30)]))
        model.useRoomNow(AutomationVocabulary(room: shadeRoom))
        #expect(model.draft.steps == [Step(channelID: "shade", position: 65), Step(channelID: "quiet", position: 30)])
    }

    /// One that responds but hasn't said where it is, is like one that doesn't respond.
    @Test func aShadeWhosePositionIsntKnownIsNeverSavedAsClosed() throws {
        var room = shadeRoom
        room.fixtures.append(RoomFixture(id: "unread", name: "Side Shade", kind: .shade, reachable: true, state: nil, target: nil, writable: true))
        let vocabulary = AutomationVocabulary(room: room), new = SceneEditorModel(newIn: vocabulary)
        #expect(!new.draft.steps.contains { $0.channelID == "unread" })
        #expect(new.others(in: vocabulary).map(\.id) == ["quiet", "unread"])
        let model = SceneEditorModel(SceneReading(id: "movie", name: "Matinee", steps: [Step(channelID: "unread", position: 30)]))
        model.useRoomNow(vocabulary)
        #expect(model.draft.steps == [Step(channelID: "unread", position: 30)] && !model.hasChanges)
        // An automation still takes it as closed (F3.19).
        #expect(AutomationOptions.currentStep(try #require(vocabulary.target("unread"))).position == 0)
    }

    /// Through a store, as the editor does it.
    @Test func aShadeGoesThroughTheEditor() async throws {
        let store = SampleHomeStore(room: shadeRoom)
        store.sceneSteps = ["movie": [Step(channelID: "shade", position: 0)]]
        let read = try #require(store.sceneReading("movie"))
        #expect(read.steps == [Step(channelID: "shade", position: 0)] && read.kept.isEmpty)
        let model = SceneEditorModel(read)
        #expect(!model.hasChanges)
        model.draft.steps[0].position = 100
        #expect(model.canSave)
        #expect(await model.save(in: store, icons: icons) == "movie")
        #expect(store.sceneReading("movie")?.steps == [Step(channelID: "shade", position: 100)])
    }
}
