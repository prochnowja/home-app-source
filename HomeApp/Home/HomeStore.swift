import Foundation
import Observation

enum HomeAccess: Equatable {
    /// Waiting for Home access or for the home to load.
    case waiting
    /// Home access was turned off (B1).
    case denied
    case noHome
    case noRoom(String)
    case ready
}

struct AccessoryRemoval: Identifiable {
    enum Option {
        case remove(@MainActor () async throws -> Void)
        case bridged
        case bridge
    }

    let id: UUID
    let name: String
    let model: String?
    let reachable: Bool
    let option: Option
}

/// Where the room comes from: HomeKit on a device, or the sample home (`-sampleHome`) for the
/// simulator and screenshots.
protocol HomeStore: AnyObject, Observable {
    var access: HomeAccess { get }
    var room: RoomSnapshot? { get }
    /// Every room in the home, this one too (F3.32, F53).
    var homeRooms: [RoomSnapshot] { get }
    /// Writes all at once, each with a timeout; returns the names of accessories that didn't
    /// respond (B10).
    func write(_ writes: [ChannelWrite]) async -> [String]
    func accessoryRemoval(for reference: AccessoryReference) -> AccessoryRemoval?
    var accessorySettings: [AccessoryRemoval] { get }
    func updateThermostat(_ id: String, change: RoomThermostat.Change) async -> Bool
    /// Writes an explicit target to an accessory in the selected room.
    func updateFixture(_ id: String, target: Int) async -> Bool
    /// Stops a moving shade where it is (HoldPosition; 25).
    func holdFixture(_ id: String) async -> Bool
    /// Turns a television in the room on or off, or picks its input (21e). False if it refused or didn't answer.
    func setTelevision(_ id: String, _ change: TelevisionChange) async -> Bool
    /// Asks a television for its power and input again, as its popover opens (21e, T10).
    func readTelevision(_ id: String)
    func vacuumStatus(_ id: String) async -> RoomFixture.Vacuum?
    func sendVacuumCommand(_ command: RoomFixture.Vacuum.Command, to id: String) async -> Bool
    func cleanVacuumAreas(_ areaIDs: [UInt32], with id: String) async -> RoomFixture.Vacuum.AreaCleaningResult
    /// Vacuum, mop or both, for the next run (26). False if the vacuum refused.
    func setVacuumCleaningType(_ type: RoomFixture.Vacuum.CleaningType, for id: String) async -> Bool
    /// Runs a scene; false if it didn't run.
    func run(_ scene: RoomScene) async -> Bool
    /// Debug only (B11): every room and accessory, without the home's name, to
    /// Documents/accessories.json. Returns the file's URL.
    func exportAccessoryList() throws -> URL
    /// Reads the room's values again (on returning to the app).
    func refresh()
    /// Every automation's UUID in the home (not only this room's), once HomeKit has finished
    /// loading them; nil before. A paused automation missing from it was deleted (C5).
    var triggerIDs: Set<String>? { get }
    /// Turns one of the room's automations on or off (A11, A12). Nothing else about it changes.
    func setEnabled(_ on: Bool, triggerID: String) async -> TriggerUpdate
    /// Save Off and Turn On (12, A7): creates the automation, or for one opened from the list
    /// (`draft.triggerID`) changes it, then turns it on (`enable`) or leaves it off. Nothing is
    /// written to HomeKit anywhere else in the builder.
    func saveAutomation(_ draft: AutomationDraft, enable: Bool) async -> AutomationSaveResult
    /// The same, saying which of its breaks divide it into automations of their own in HomeKit (F3i). Nil keeps
    /// it as it is, unless its hours or breaks change.
    func saveAutomation(_ draft: AutomationDraft, enable: Bool, form: BreakForm?) async -> AutomationSaveResult
    /// Every automation's name in the home, so a new one isn't named like another; nil before
    /// HomeKit has loaded them.
    var automationNames: [String: String]? { get }
    /// Setup only (14): tries to turn Adaptive Lighting on for one light channel and says, in
    /// plain lines, what it found and what came back.
    func testAdaptive(channelID: String) async -> String
    /// Match Lights (15): creates the scene, or replaces the actions of the room's own scene of
    /// that name, with these writes. False if HomeKit refused.
    func saveScene(named name: String, writes: [ChannelWrite]) async -> Bool
    /// Every scene in the home this can see, each once, for the names they had (F3c, N4).
    var knownScenes: [RoomScene] { get }
    /// Gives a scene another name (F3c, N3). Nil once it has it, else why it doesn't.
    func renameScene(_ id: String, to name: String) async -> String?
    /// The Scene Editor (29): a scene as this room can show and change it; nil once it's gone.
    func sceneReading(_ id: String) -> SceneReading?
    /// Makes a scene, or changes the devices that differ in one, and puts everything back if HomeKit refuses.
    func saveScene(_ save: SceneSave) async -> SceneSaveResult
    /// Deletes a scene. Nil once it's gone, else why it isn't.
    func deleteScene(_ id: String) async -> String?
    /// Diagnose Save (15e, Setup only): what HomeKit says about this automation, with probes
    /// that put back what they change. Nil where there's no HomeKit to ask.
    func diagnoseSave(triggerID: String) async -> String?
    /// Suggest Changes (P4): the whole home's automations and scenes with everything they set, read
    /// only. Nil before HomeKit has loaded them.
    func homeAutomations() -> HomeAutomations?
    /// Whether saving this would move a Home-made automation's actions into a scene (P4, T7). Reads only.
    func movesActions(saving draft: AutomationDraft) -> Bool
    /// Makes an automation's changes now, as its button's press would (27). Nothing about the
    /// automation changes, and one that's off, or that has an action the app can't make, isn't run.
    func runAutomation(triggerID: String) async -> AutomationRunResult
    /// Takes away an automation this app just made, with the actions it made for it (P4, Undo).
    func removeAutomation(triggerID: String, actionSetID: String?) async -> AutomationRemoval
    /// Creates an automation that runs a scene there is, as it is, and turns it on (F3a, T7). Only
    /// its name and start come from the draft; the scene is neither copied nor changed.
    func saveAutomation(_ draft: AutomationDraft, running sceneID: String) async -> AutomationSaveResult
    /// Creates Lights at Dusk with the accent lights' scene, as it is (F3o, Q2). Its start, conditions and
    /// breaks come from the draft; the scene only gets its new name, where it has an old one.
    func saveAutomation(_ draft: AutomationDraft, sharing share: SceneShare, form: BreakForm?) async -> AutomationSaveResult
    /// Moves a Lights at Dusk there is onto that scene and deletes the one it had (Q3). All of it, or nothing.
    func shareScene(_ share: SceneShare, with triggerID: String) async -> AutomationSaveResult
    /// Undo for the first: takes the new one away, and the scene gets the name it had.
    func removeAutomation(triggerID: String, unsharing share: SceneShare) async -> AutomationRemoval
    /// The way back: a scene with the draft's steps and scene name again, and the shared one as it was called.
    func unshareScene(_ share: SceneShare, from triggerID: String, draft: AutomationDraft) async -> AutomationSaveResult
    /// Takes away one made that way, and nothing else: the scene stays whatever it is.
    func removeAutomationOnly(triggerID: String) async -> AutomationRemoval
    /// Takes these shades' steps out of an automation, whichever rooms it's for (F3.19, D3, D4). Everything
    /// else it does stays as the home has it, not as steps here would write it, and so do its name, what
    /// starts it, its conditions and whether it's on. Nothing changes unless all of that is certain.
    func takeOut(_ steps: [AutomationDraft.Step], triggerID: String) async -> AutomationSaveResult
    /// Puts them back into it, for Undo and for a change that was refused partway.
    func putBack(_ steps: [AutomationDraft.Step], triggerID: String) async -> AutomationSaveResult
}

extension HomeStore {
    func accessoryRemoval(for reference: AccessoryReference) -> AccessoryRemoval? { nil }
    var accessorySettings: [AccessoryRemoval] { [] }
    var homeRooms: [RoomSnapshot] { room.map { [$0] } ?? [] }

    func accessoryRemoval(for device: Device) -> AccessoryRemoval? {
        device.accessoryRemovalReference.flatMap { accessoryRemoval(for: $0) }
    }
    func updateThermostat(_ id: String, change: RoomThermostat.Change) async -> Bool { false }
    func updateFixture(_ id: String, target: Int) async -> Bool { false }
    func holdFixture(_ id: String) async -> Bool { false }
    func setTelevision(_ id: String, _ change: TelevisionChange) async -> Bool { false }
    func readTelevision(_ id: String) {}
    func vacuumStatus(_ id: String) async -> RoomFixture.Vacuum? { nil }
    func sendVacuumCommand(_ command: RoomFixture.Vacuum.Command, to id: String) async -> Bool { false }
    func cleanVacuumAreas(_ areaIDs: [UInt32], with id: String) async -> RoomFixture.Vacuum.AreaCleaningResult { .unavailable }
    func setVacuumCleaningType(_ type: RoomFixture.Vacuum.CleaningType, for id: String) async -> Bool { false }
    func saveAutomation(_ draft: AutomationDraft, enable: Bool) async -> AutomationSaveResult {
        .failed(String(localized: "Automations can't be saved here."))
    }
    func saveAutomation(_ draft: AutomationDraft, enable: Bool, form: BreakForm?) async -> AutomationSaveResult { await saveAutomation(draft, enable: enable) }
    var automationNames: [String: String]? { nil }
    func testAdaptive(channelID: String) async -> String {
        String(localized: "Adaptive Lighting can only be tested on a real light.")
    }
    func saveScene(named name: String, writes: [ChannelWrite]) async -> Bool { false }
    var knownScenes: [RoomScene] { room.map { RoomScene.distinct([$0]) } ?? [] }
    func renameScene(_ id: String, to name: String) async -> String? { String(localized: "Scenes can’t be renamed here.") }
    func sceneReading(_ id: String) -> SceneReading? { nil }
    func saveScene(_ save: SceneSave) async -> SceneSaveResult { .failed(String(localized: "Scenes can’t be saved here.")) }
    func deleteScene(_ id: String) async -> String? { String(localized: "Scenes can’t be deleted here.") }
    func diagnoseSave(triggerID: String) async -> String? { nil }
    func homeAutomations() -> HomeAutomations? { nil }
    func movesActions(saving draft: AutomationDraft) -> Bool { false }
    func runAutomation(triggerID: String) async -> AutomationRunResult { .refused }
    func removeAutomation(triggerID: String, actionSetID: String?) async -> AutomationRemoval {
        .failed(String(localized: "Automations can't be removed here."))
    }
    func saveAutomation(_ draft: AutomationDraft, running sceneID: String) async -> AutomationSaveResult {
        .failed(String(localized: "Automations can't be saved here."))
    }
    func saveAutomation(_ draft: AutomationDraft, sharing share: SceneShare, form: BreakForm?) async -> AutomationSaveResult {
        .failed(String(localized: "Automations can't be saved here."))
    }
    func removeAutomation(triggerID: String, unsharing share: SceneShare) async -> AutomationRemoval { .failed(String(localized: "Automations can't be saved here.")) }
    func shareScene(_ share: SceneShare, with triggerID: String) async -> AutomationSaveResult { .failed(String(localized: "Automations can't be saved here.")) }
    func unshareScene(_ share: SceneShare, from triggerID: String, draft: AutomationDraft) async -> AutomationSaveResult {
        .failed(String(localized: "Automations can't be saved here."))
    }
    func removeAutomationOnly(triggerID: String) async -> AutomationRemoval {
        .failed(String(localized: "Automations can't be removed here."))
    }
    func takeOut(_ steps: [AutomationDraft.Step], triggerID: String) async -> AutomationSaveResult {
        .failed(String(localized: "Automations can't be saved here."))
    }
    func putBack(_ steps: [AutomationDraft.Step], triggerID: String) async -> AutomationSaveResult {
        .failed(String(localized: "Automations can't be saved here."))
    }

    /// How long a write waits for an accessory before calling it unresponsive.
    static var writeTimeout: Duration { .seconds(8) }
}
