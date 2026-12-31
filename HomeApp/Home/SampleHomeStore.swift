import Foundation
import Observation

/// A made-up room for the simulator, previews and screenshots (`-sampleHome`), so the real
/// home never appears in either. Writes land after a short delay, as HomeKit's would. It has one
/// of each thing the room view handles (A14): a two-channel on/off wall switch for a ceiling light
/// and fan (the fan channel shown as a fan) and the two-channel relay it drives (31), a hidden
/// wall switch, two lamps in a service group, a closet light, an unreachable humidifier (its
/// night light, and a stale temperature), a purifier with air quality and PM2.5, a TV and two
/// HomePods, occupancy and lux, scenes with a pinned scene marked as the vacuum's, and six
/// automations: one already off, and one that also acts in other rooms.
@Observable
final class SampleHomeStore: HomeStore {
    @ObservationIgnored private var answering: [String: Task<Void, Never>] = [:]
    private(set) var access: HomeAccess
    private(set) var room: RoomSnapshot?
    private var vacuumStates: [String: RoomFixture.Vacuum.State] = [:]
    private var vacuumSelections: [String: [UInt32]] = [:]
    /// The Office Vacuum's cleaning type, and which of its run's rooms it's in (26).
    private var vacuumType = RoomFixture.Vacuum.CleaningType.vacuumAndMop
    private var vacuumRoom = 0
    @ObservationIgnored private var vacuumRun: Task<Void, Never>?
    private var savedCount = 0

    /// The sample home's rooms, this one too, where the whole home is shown.
    @ObservationIgnored var siblings: [SampleHomeStore] = []
    var homeRooms: [RoomSnapshot] { siblings.isEmpty ? [room].compactMap(\.self) : siblings.compactMap(\.room) }

    /// The sample home has no automations beyond the room's, all loaded from the start.
    var triggerIDs: Set<String>? { room.map { Set($0.automations.map(\.id)) } }

    #if DEBUG
    /// `-sampleTicks` (32, S1): the room's first reading arrives again, as HomeKit's do, so a
    /// scroll profile shows how far one room's change reaches. Nothing shown changes.
    func sampleTick() {
        guard var room, !room.sensors.isEmpty else { return }
        room.sensors[0].updated = .now
        self.room = room
    }
    #endif

    init(access: HomeAccess = .ready, room: RoomSnapshot? = nil) {
        self.access = access
        self.room = access == .ready ? (room ?? Self.bedroom()) : nil
    }

    func write(_ writes: [ChannelWrite]) async -> [String] {
        try? await Task.sleep(for: .milliseconds(300))
        guard var room else { return [] }
        var failed: Set<String> = []
        for write in writes {
            for keyPath in [\RoomSnapshot.lights, \RoomSnapshot.air, \RoomSnapshot.media] {
                for d in room[keyPath: keyPath].indices {
                    guard let c = room[keyPath: keyPath][d].channels.firstIndex(where: { $0.id == write.channelID }) else { continue }
                    guard room[keyPath: keyPath][d].reachable, !SlideSample.fails(write.channelID) else {
                        failed.insert(room[keyPath: keyPath][d].name)
                        continue
                    }
                    if let on = write.on {
                        room[keyPath: keyPath][d].channels[c].isOn = on
                        if let fixture = room.fixtures.firstIndex(where: { $0.id == write.channelID && $0.kind == .outlet }) {
                            room.fixtures[fixture].state = on ? 1 : 0
                            room.fixtures[fixture].target = on ? 1 : 0
                        }
                        if keyPath == \RoomSnapshot.media, !room[keyPath: keyPath][d].isOn {
                            room[keyPath: keyPath][d].mediaPlaying = false
                        }
                    }
                    if let level = write.level, room[keyPath: keyPath][d].channels[c].level != nil {
                        room[keyPath: keyPath][d].channels[c].level = level
                    }
                    if var purifier = room[keyPath: keyPath][d].channels[c].purifier {
                        if let mode = write.purifierMode, purifier.mode != nil { purifier.mode = mode }
                        if let lock = write.childLock, purifier.childLock != nil { purifier.childLock = lock }
                        if write.resetFilter, purifier.canResetFilter {
                            purifier.filterLife = 100
                            purifier.filterChange = false
                        }
                        let on = room[keyPath: keyPath][d].channels[c].isOn
                        if purifier.activity != nil { purifier.activity = on ? .purifying : .inactive }
                        room[keyPath: keyPath][d].channels[c].purifier = purifier
                    }
                    // A fan's mode, toggles and lock (18), each only if it has it.
                    if var fan = room[keyPath: keyPath][d].channels[c].fan {
                        if let mode = write.purifierMode, fan.mode != nil { fan.mode = mode }
                        if let swing = write.swing, fan.swing != nil { fan.swing = swing }
                        if let reversed = write.reversed, fan.reversed != nil { fan.reversed = reversed }
                        if let lock = write.childLock, fan.childLock != nil { fan.childLock = lock }
                        room[keyPath: keyPath][d].channels[c].fan = fan
                    }
                    // A humidifier's target, lock and mute (22), each only if it has it; on, it
                    // humidifies while the room is below the target.
                    if var humidifier = room[keyPath: keyPath][d].channels[c].humidifier {
                        if let target = write.target, humidifier.target != nil {
                            humidifier.target = min(max(target, humidifier.targetRange.lowerBound), humidifier.targetRange.upperBound)
                        }
                        if let lock = write.childLock, humidifier.childLock != nil { humidifier.childLock = lock }
                        if let mute = write.mute, humidifier.mute != nil { humidifier.mute = mute }
                        if humidifier.activity != nil {
                            let on = room[keyPath: keyPath][d].channels[c].isOn
                            let below = (humidifier.current ?? 0) < (humidifier.target ?? 0)
                            humidifier.activity = on ? (below ? .humidifying : .idle) : .inactive
                        }
                        room[keyPath: keyPath][d].channels[c].humidifier = humidifier
                    }
                    if let choice = write.color, var color = room[keyPath: keyPath][d].channels[c].color {
                        switch choice {
                        case let .color(hue, saturation):
                            (color.hue, color.saturation, color.mode) = (hue, saturation, .color)
                        case let .white(kelvin):
                            (color.kelvin, color.mode) = (kelvin, .white)
                        case .adaptive:
                            color.mode = .adaptive
                        }
                        room[keyPath: keyPath][d].channels[c].color = color
                    }
                }
            }
        }
        self.room = room
        return failed.sorted()
    }

    /// The sample home keeps no scenes it saves; it only says it did.
    func saveScene(named name: String, writes: [ChannelWrite]) async -> Bool {
        try? await Task.sleep(for: .milliseconds(300))
        return !writes.isEmpty
    }

    /// Every list it's in has the new name. Nothing leaves the app.
    func renameScene(_ id: String, to name: String) async -> String? {
        try? await Task.sleep(for: .milliseconds(300))
        guard var room, let scene = RoomScene.distinct([room]).first(where: { $0.id == id }) else { return String(localized: "This scene isn’t in the home any more.") }
        if let why = scene.whyNamed { return why }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let taken = RoomScene.distinct([room]).filter { $0.id != id }.map(\.name) + room.automations.map(\.name) + [room.name]
        if let problem = SceneNames.problem(name, taken: taken) { return problem }
        for keyPath in [\RoomSnapshot.homeScenes, \RoomSnapshot.scenes] {
            for index in room[keyPath: keyPath].indices where room[keyPath: keyPath][index].id == id { room[keyPath: keyPath][index].name = name }
        }
        self.room = room
        return nil
    }

    /// Running a scene makes it the room's only active one, as if it set every light (16).
    func run(_ scene: RoomScene) async -> Bool {
        try? await Task.sleep(for: .milliseconds(300))
        guard var room else { return true }
        let now = Date.now
        for keyPath in [\RoomSnapshot.scenes, \RoomSnapshot.automationScenes] {
            for index in room[keyPath: keyPath].indices {
                let ran = room[keyPath: keyPath][index].id == scene.id
                room[keyPath: keyPath][index].isActive = ran
                if ran { room[keyPath: keyPath][index].lastRun = now }
            }
        }
        self.room = room
        return true
    }

    func updateFixture(_ id: String, target: Int) async -> Bool {
        guard var room, let index = room.fixtures.firstIndex(where: { $0.id == id }),
              room.fixtures[index].permits(target) else { return false }
        if SlideSample.fails(id) || room.fixtures[index].kind == .shade && ShadeState.chosen == .failed {
            try? await Task.sleep(for: .milliseconds(600))
            return false
        }
        let reports = SlideSample.reports(room.fixtures[index], movingTo: target)
        room.fixtures[index].target = target
        if reports.isEmpty {
            Self.report(target, at: index, in: &room)
        } else {
            answer(id, target: target, with: reports)
        }
        self.room = room
        return true
    }

    /// What a fixture says after a write, as a real one would (24c): each state after its wait. A
    /// newer write ends it.
    private func answer(_ id: String, target: Int, with reports: [(after: Duration, state: Int)]) {
        answering[id]?.cancel()
        answering[id] = Task { [weak self] in
            for report in reports {
                try? await Task.sleep(for: report.after)
                guard !Task.isCancelled, let self, var room = self.room,
                      let index = room.fixtures.firstIndex(where: { $0.id == id }) else { return }
                Self.report(report.state, at: index, in: &room)
                self.room = room
            }
        }
    }

    private static func report(_ state: Int, at index: Int, in room: inout RoomSnapshot) {
        let fixture = room.fixtures[index]
        if [.garageDoor, .lock].contains(fixture.kind), fixture.state != state { room.fixtures[index].since = .now }
        room.fixtures[index].state = state
        room.fixtures[index].motion = nil
        if fixture.kind == .outlet {
            for deviceIndex in room.lights.indices {
                if let channel = room.lights[deviceIndex].channels.firstIndex(where: { $0.id == fixture.id }) {
                    room.lights[deviceIndex].channels[channel].isOn = state != 0
                }
            }
        }
    }

    func holdFixture(_ id: String) async -> Bool {
        guard var room, let index = room.fixtures.firstIndex(where: { $0.id == id }),
              room.fixtures[index].reachable, room.fixtures[index].canHold else { return false }
        room.fixtures[index].target = room.fixtures[index].state
        room.fixtures[index].motion = nil
        self.room = room
        return true
    }

    func setTelevision(_ id: String, _ change: TelevisionChange) async -> Bool {
        try? await Task.sleep(for: .milliseconds(600))
        guard var room, let index = room.televisions.firstIndex(where: { $0.id == id }), room.televisions[index].responds,
              SampleTelevision.state != .failed else { return false }
        switch change {
        case .power(let on): room.televisions[index].power = on
        case .input(let input): room.televisions[index].inputID = input
        }
        self.room = room
        return true
    }

    /// The Office Vacuum reports everything the popover shows; the Hallway Vacuum only the basics (26).
    func vacuumStatus(_ id: String) async -> RoomFixture.Vacuum? {
        guard room?.fixtures.contains(where: { $0.id == id && $0.kind == .vacuum && $0.reachable }) == true,
              !VacuumSample.isSilent(id) else {
            return nil
        }
        let state = vacuumStates[id] ?? VacuumSample.state(id) ?? .docked
        let commands: [RoomFixture.Vacuum.Command] = switch state {
        case .docked, .charging: [.start]
        case .running: [.pause, .dock]
        case .paused: [.resume, .dock]
        case .seekingCharger: [.pause]
        default: []
        }
        var vacuum = RoomFixture.Vacuum(state: state, commands: commands)
        guard id == Self.sampleMappedVacuumID else { return vacuum }
        vacuum.areas = [.init(id: 1, name: "Living Room"), .init(id: 4, name: "Kitchen"), .init(id: 2, name: "Office"),
                        .init(id: 3, name: "Dining Nook"), .init(id: 5, name: "Hall")]
        let selected = vacuumSelections[id] ?? (VacuumSample.opens(id) ? [2, 3] : [])
        vacuum.selectedAreaIDs = selected
        vacuum.canSelectAreas = true
        guard !VacuumSample.roomsOnly else { return vacuum }
        vacuum.cleaningTypes = [.vacuum, .mop, .vacuumAndMop]
        vacuum.cleaningType = vacuumType
        vacuum.battery = VacuumSample.isLow(id) ? 12 : state == .docked ? 100 : 82
        vacuum.lowBattery = VacuumSample.isLow(id)
        vacuum.problem = state == .error ? .stuck : nil
        if [.running, .paused].contains(state) {
            let run = vacuum.areas.map(\.id).filter { selected.isEmpty || selected.contains($0) }
            vacuum.currentAreaID = run.indices.contains(vacuumRoom) ? run[vacuumRoom] : run.last
            for (index, area) in run.enumerated() {
                vacuum.areaProgress[area] = index < vacuumRoom ? .done : index == vacuumRoom ? .cleaning : .waiting
            }
        }
        return vacuum
    }

    func sendVacuumCommand(_ command: RoomFixture.Vacuum.Command, to id: String) async -> Bool {
        guard let status = await vacuumStatus(id), status.commands.contains(command), !VacuumSample.fails(id) else { return false }
        if command == .start { vacuumRoom = 0 }
        vacuumStates[id] = switch command {
        case .start, .resume: .running
        case .pause: .paused
        // On its way for a moment in the app; tests have it back at once.
        case .dock: VacuumSample.isLive ? .seekingCharger : .docked
        }
        carryOn(id)
        return true
    }

    func cleanVacuumAreas(_ areaIDs: [UInt32], with id: String) async -> RoomFixture.Vacuum.AreaCleaningResult {
        guard let status = await vacuumStatus(id), status.canSelectAreas, status.commands.contains(.start),
              status.containsAreas(areaIDs) else { return .unavailable }
        guard !VacuumSample.fails(id) else {
            try? await Task.sleep(for: .milliseconds(600))
            return .selectionFailed
        }
        vacuumSelections[id] = areaIDs
        vacuumRoom = 0
        vacuumStates[id] = .running
        carryOn(id)
        return .started
    }

    func setVacuumCleaningType(_ type: RoomFixture.Vacuum.CleaningType, for id: String) async -> Bool {
        guard let status = await vacuumStatus(id), status.cleaningTypes.contains(type), !VacuumSample.fails(id) else { return false }
        vacuumType = type
        return true
    }

    /// In the app, a sample run goes through its rooms, back to the dock and docks (26).
    private func carryOn(_ id: String) {
        vacuumRun?.cancel()
        guard VacuumSample.isLive else { return }
        vacuumRun = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, let self, let status = await self.vacuumStatus(id) else { return }
                switch status.state {
                case .running:
                    let rooms = status.selectedAreaIDs?.count ?? 1
                    if self.vacuumRoom < rooms - 1 { self.vacuumRoom += 1 } else { self.vacuumStates[id] = .seekingCharger }
                case .seekingCharger:
                    self.vacuumStates[id] = .docked
                    return
                default: return
                }
            }
        }
    }

    func updateThermostat(_ id: String, change: RoomThermostat.Change) async -> Bool {
        guard var room, let index = room.thermostats.firstIndex(where: { $0.id == id && $0.reachable }) else { return false }
        var thermostat = room.thermostats[index]
        switch change {
        case .mode(let mode):
            guard thermostat.availableModes.contains(mode) else { return false }
            thermostat.mode = mode
        case .target(let target, let requested):
            guard requested.isFinite, let setpoint = thermostat.targets[target] else { return false }
            let fitted = setpoint.fitted(requested)
            guard thermostat.permits(target, value: fitted) else { return false }
            thermostat.targets[target]?.celsius = fitted
        }
        if let current = thermostat.currentTemperature {
            let target = thermostat.targets[.temperature]?.celsius ?? current
            switch thermostat.mode {
            case .heat: thermostat.activity = current < target ? .heat : .off
            case .cool: thermostat.activity = current > target ? .cool : .off
            case .auto:
                let heating = thermostat.targets[.heating]?.celsius ?? current
                let cooling = thermostat.targets[.cooling]?.celsius ?? current
                thermostat.activity = current < heating ? .heat : current > cooling ? .cool : .off
            default: thermostat.activity = .off
            }
        }
        room.thermostats[index] = thermostat
        self.room = room
        return true
    }

    func exportAccessoryList() throws -> URL {
        throw CocoaError(.featureUnsupported)
    }

    func refresh() {}

    func setEnabled(_ on: Bool, triggerID: String) async -> TriggerUpdate {
        try? await Task.sleep(for: .milliseconds(200))
        guard let index = room?.automations.firstIndex(where: { $0.id == triggerID }) else { return .missing }
        room?.automations[index].isEnabled = on
        return .done
    }

    /// A key's automation (27): its draft's steps, as the real home writes its actions.
    func runAutomation(triggerID: String) async -> AutomationRunResult {
        guard let automation = room?.automations.first(where: { $0.id == triggerID }), automation.isEnabled,
              automation.buttonStart?.canRun == true, let draft = automation.draft else { return .refused }
        if case .button(let id, _) = draft.start,
           let button = room?.buttons.first(where: { $0.id == id }), RemoteSample.fails(button.accessoryID) {
            try? await Task.sleep(for: .milliseconds(600))
            return .failed(draft.steps.first.flatMap { AutomationVocabulary(room: room!).target($0.channelID)?.name }.map { [$0] } ?? [])
        }
        let failed = await write(draft.steps.map { step in
            ChannelWrite(channelID: step.channelID, on: step.on, level: step.level, color: step.color)
        })
        return failed.isEmpty ? .ran : .failed(failed)
    }

    /// Every save is refused, as HomeKit does (P4, `-sampleSuggestionState failed`).
    @ObservationIgnored var refusesSaves = false
    /// The ones made in the Home app, whose actions a save moves into a scene (W2a).
    @ObservationIgnored var homeMade: Set<String> = []
    /// Refuses one save, after this many more (`-sampleStandardSet failed`).
    @ObservationIgnored var refusesAfter: Int?

    /// A light and a fan that turned up since (`-sampleStandardSet newDevices`).
    func add(lights: [Device], air: [Device]) {
        room?.lights += lights
        room?.air += air
    }

    /// For the Scene Editor's saves (29, `SampleSceneEditor`).
    func changeRoom(_ change: (inout RoomSnapshot) -> Void) {
        guard var room else { return }
        change(&room)
        self.room = room
    }

    /// The home's other rooms, and what starts these automations there, which this room can't read (F3.29, T18).
    @ObservationIgnored var otherRooms: [RoomSnapshot] = []
    @ObservationIgnored var startsElsewhere: [String: AutomationDraft.Start] = [:]
    /// What the scenes set, in place of the sample's own (F3a).
    @ObservationIgnored var sceneSteps: [String: [AutomationDraft.Step]]?

    func movesActions(saving draft: AutomationDraft) -> Bool {
        guard let id = draft.triggerID, homeMade.contains(id) else { return false }
        return room?.automations.first { $0.id == id }?.draft?.steps != draft.steps
    }

    /// Undo for one a suggestion made (P4).
    func removeAutomation(triggerID: String, actionSetID: String?) async -> AutomationRemoval {
        try? await Task.sleep(for: .milliseconds(200))
        guard let index = room?.automations.firstIndex(where: { $0.id == triggerID }) else { return .missing }
        room?.automations.remove(at: index)
        listSharedScenes()
        return .removed(leftScene: nil)
    }

    /// One that runs a scene there is (F3a): locked to that scene, as HomeKit's reader has it.
    func saveAutomation(_ draft: AutomationDraft, running sceneID: String) async -> AutomationSaveResult {
        try? await Task.sleep(for: .milliseconds(400))
        guard let room, let scene = homeAutomations()?.scenes.first(where: { $0.id == sceneID }) else { return .failed(String(localized: "Room unavailable")) }
        savedCount += 1
        var saved = draft
        (saved.triggerID, saved.steps, saved.lockedScene, saved.sceneName) = ("sample-automation-\(room.id)-\(savedCount)", scene.steps, scene.name, nil)
        self.room?.automations.append(Self.automation(saved, enabled: true, in: AutomationVocabulary(room: room)))
        return .saved(triggerID: saved.triggerID ?? "", actionSetID: nil)
    }

    func removeAutomationOnly(triggerID: String) async -> AutomationRemoval { await removeAutomation(triggerID: triggerID, actionSetID: nil) }

    /// Save Off and Turn On in the sample home: the automation goes into the room's list, as
    /// HomeKit would read it back. Nothing leaves the app.
    func saveAutomation(_ draft: AutomationDraft, enable: Bool) async -> AutomationSaveResult { await saveAutomation(draft, enable: enable, form: nil) }

    func saveAutomation(_ draft: AutomationDraft, enable: Bool, form: BreakForm?) async -> AutomationSaveResult {
        try? await Task.sleep(for: .milliseconds(400))
        guard let room else { return .failed(String(localized: "Room unavailable")) }
        let vocabulary = AutomationVocabulary(room: room)
        // As HomeKit, it takes new hours or conditions while a device it sets isn't responding (F3.14).
        let keepsActions = draft.triggerID != nil && room.automations.first { $0.id == draft.triggerID }?.draft?.steps == draft.steps
        if AutomationChecks.problems(draft, vocabulary).isEmpty == false || !AutomationChecks.notResponding(draft, vocabulary, keepsActions: keepsActions).isEmpty {
            return .failed(String(localized: "It can't be saved as it is."))
        }
        // As HomeKit's refusal reads once everything is put back (P4, `-sampleSuggestionState failed`).
        let isRefused = refusesAfter == 0
        refusesAfter = refusesAfter.flatMap { $0 > 0 ? $0 - 1 : nil }
        if refusesSaves || isRefused {
            return AutomationSaveText.refused(step: String(localized: "change its conditions"), error: String(localized: "The operation couldn’t be completed."),
                                              rolledBack: true)
        }
        savedCount += 1
        let movesHome = movesActions(saving: draft)
        let id = draft.triggerID ?? "sample-automation-\(room.id)-\(savedCount)"
        var saved = draft
        saved.triggerID = id
        saved.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var automation = Self.automation(saved, enabled: enable, in: vocabulary)
        let old = room.automations.first { $0.id == id }
        let home = homeAutomations(), isBedroom = home.map { StandardRoom.isBedroom(room, RoomNight.of(room, in: $0, StandardSetStore.shared.bedtimes)) } ?? false
        automation.form = .saving(saved, over: old?.draft, now: old?.form ?? .one, asked: form, canPair: !homeMade.contains(id), divides: isBedroom) { _ in nil }
        if let index = room.automations.firstIndex(where: { $0.id == id }) {
            self.room?.automations[index] = automation
        } else {
            self.room?.automations.append(automation)
        }
        // The other one of a shared scene does the same from now on (F3o).
        if let other = partner(of: id), let index = self.room?.automations.firstIndex(where: { $0.id == other }), var draft = self.room?.automations[index].draft {
            (draft.steps, draft.sceneName) = (saved.steps, saved.sceneName ?? draft.sceneName)
            replace(index, with: draft)
        }
        listSharedScenes()
        let moves = homeMade.contains(id) && (movesHome || draft.sceneName != nil)
        if moves { homeMade.remove(id) }
        return .saved(triggerID: id, actionSetID: moves ? "sample-actions-\(id)" : nil)
    }

    // MARK: One scene for the accent lights and Lights at Dusk (F3o)

    /// The scene of each automation that has another's; any other has one of its own.
    @ObservationIgnored private var sceneIDs: [String: String] = [:]

    private func sceneID(of automation: RoomAutomation) -> String? {
        guard automation.draft?.sceneName != nil, automation.draft?.lockedScene == nil, !homeMade.contains(automation.id) else { return nil }
        return sceneIDs[automation.id] ?? "sample-actions-\(automation.id)"
    }
    private func partner(of id: String) -> String? {
        guard let all = room?.automations, let scene = all.first(where: { $0.id == id }).flatMap(sceneID) else { return nil }
        return all.first { $0.id != id && sceneID(of: $0) == scene }?.id
    }
    private func replace(_ index: Int, with draft: AutomationDraft) {
        guard let room else { return }
        var automation = Self.automation(draft, enabled: room.automations[index].isEnabled, in: AutomationVocabulary(room: room))
        automation.form = room.automations[index].form
        self.room?.automations[index] = automation
    }
    /// A shared scene is one of the room's own, and each automation knows the other (Q5, Q8).
    private func listSharedScenes() {
        guard var room else { return }
        room.scenes.removeAll { $0.id.hasPrefix("sample-actions-") }
        for index in room.automations.indices {
            let automation = room.automations[index], other = partner(of: automation.id)
            room.automations[index].sharedWith = other
            guard other != nil, let id = sceneID(of: automation), let name = automation.draft?.sceneName, !room.scenes.contains(where: { $0.id == id }) else { continue }
            room.scenes.append(RoomScene(id: id, name: name, kind: .other))
        }
        self.room = room
    }
    /// Renames the scene for whoever runs it.
    private func renameShared(_ id: String, to name: String) {
        for index in room?.automations.indices ?? 0..<0 {
            guard let automation = room?.automations[index], sceneID(of: automation) == id, var draft = automation.draft else { continue }
            draft.sceneName = name
            replace(index, with: draft)
        }
    }

    func saveAutomation(_ draft: AutomationDraft, sharing share: SceneShare, form: BreakForm?) async -> AutomationSaveResult {
        let result = await saveAutomation(draft, enable: true, form: form)
        guard case .saved(let id, _) = result else { return result }
        sceneIDs[id] = share.sceneID
        renameShared(share.sceneID, to: share.nameAfter)
        listSharedScenes()
        return .saved(triggerID: id, actionSetID: share.sceneID)
    }

    func removeAutomation(triggerID: String, unsharing share: SceneShare) async -> AutomationRemoval {
        let removal = await removeAutomation(triggerID: triggerID, actionSetID: nil)
        sceneIDs[triggerID] = nil
        renameShared(share.sceneID, to: share.name)
        listSharedScenes()
        return removal
    }

    func shareScene(_ share: SceneShare, with triggerID: String) async -> AutomationSaveResult {
        try? await Task.sleep(for: .milliseconds(400))
        guard let index = room?.automations.firstIndex(where: { $0.id == triggerID }), var draft = room?.automations[index].draft,
              let owner = room?.automations.first(where: { $0.id == share.ownerID })?.draft else { return .failed(String(localized: "The automation is no longer in the home.")) }
        (draft.steps, draft.sceneName) = (owner.steps, share.nameAfter)
        replace(index, with: draft)
        sceneIDs[triggerID] = share.sceneID
        renameShared(share.sceneID, to: share.nameAfter)
        listSharedScenes()
        return .saved(triggerID: triggerID, actionSetID: share.sceneID)
    }

    func unshareScene(_ share: SceneShare, from triggerID: String, draft: AutomationDraft) async -> AutomationSaveResult {
        try? await Task.sleep(for: .milliseconds(400))
        guard let index = room?.automations.firstIndex(where: { $0.id == triggerID }) else { return .failed(String(localized: "The automation is no longer in the home.")) }
        sceneIDs[triggerID] = nil
        replace(index, with: draft)
        renameShared(share.sceneID, to: share.name)
        listSharedScenes()
        return .saved(triggerID: triggerID, actionSetID: "sample-actions-\(triggerID)")
    }

    /// A shade out of one, with the rest as it is, as the real home does it (F3.19). Refused like a save.
    func takeOut(_ steps: [AutomationDraft.Step], triggerID: String) async -> AutomationSaveResult {
        await changeShades(triggerID) { draft in
            let ids = Set(steps.map(\.channelID))
            guard ids.allSatisfy({ id in draft.steps.contains { $0.channelID == id } }) else { return false }
            draft.steps.removeAll { ids.contains($0.channelID) }
            return true
        }
    }

    func putBack(_ steps: [AutomationDraft.Step], triggerID: String) async -> AutomationSaveResult {
        guard !homeMade.contains(triggerID) else { return .failed(ActionsTakeOut.Problem.notOurs.text) }
        return await changeShades(triggerID) { draft in
            let there = Set(draft.steps.map(\.channelID))
            draft.steps += steps.filter { !there.contains($0.channelID) }
            return true
        }
    }

    private func changeShades(_ id: String, _ change: (inout AutomationDraft) -> Bool) async -> AutomationSaveResult {
        try? await Task.sleep(for: .milliseconds(400))
        guard let room, let index = room.automations.firstIndex(where: { $0.id == id }), var draft = room.automations[index].draft else {
            return .failed(String(localized: "The automation is no longer in the home."))
        }
        let isRefused = refusesAfter == 0
        refusesAfter = refusesAfter.flatMap { $0 > 0 ? $0 - 1 : nil }
        if refusesSaves || isRefused {
            return AutomationSaveText.refused(step: String(localized: "change its actions"), error: String(localized: "The operation couldn’t be completed."), rolledBack: true)
        }
        guard change(&draft) else { return .failed(ActionsTakeOut.Problem.notThere.text) }
        let moves = homeMade.remove(id) != nil
        if moves { draft.sceneName = String(localized: "\(draft.name) Actions") }
        var automation = Self.automation(draft, enabled: room.automations[index].isEnabled, in: AutomationVocabulary(room: room))
        automation.form = room.automations[index].form
        self.room?.automations[index] = automation
        return .saved(triggerID: id, actionSetID: moves ? "sample-actions-\(id)" : nil)
    }

    var automationNames: [String: String]? {
        room.map { Dictionary($0.automations.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }) }
    }

    private static func id(_ n: Int) -> String { String(format: "00000000-0000-0000-0000-%012d", n) }

    /// What the sample room starts with stored (A2, A10, C3): the wall switch hidden, and the
    /// Vacuum scene pinned and marked "Use Vacuum Symbol", as if chosen from the menus.
    static let sampleRoomID = id(1)
    static let sampleMappedRoomID = id(1000)
    static let sampleMappedVacuumID = id(2102)
    static let sampleBasicVacuumID = id(41)
    static let sampleHiddenChannelIDs = [id(113)]
    /// The wall switch's fan channel shown as a fan, as if chosen with Show As (31).
    static let sampleFanChannelIDs = [id(112)]
    /// The relay's two channels: hidden from the start, as a tidy home has them before Add Relay (31).
    static let sampleRelayChannelIDs = [ceilingLightRelayID, ceilingFanRelayID]
    /// The Bedroom's choices as the sample starts without `-sampleRelays`: what's hidden (the
    /// spare wall switch and the relay), the fan shown as a fan, and the pinned vacuum scene.
    static var sampleChoices: RoomChoices {
        RoomChoices(hiddenChannelIDs: Set(sampleHiddenChannelIDs + sampleRelayChannelIDs),
                    fanChannelIDs: Set(sampleFanChannelIDs), pinnedSceneIDs: Set(samplePinnedSceneIDs),
                    vacuumSceneIDs: Set(sampleVacuumSceneIDs))
    }
    /// `-sampleRelays`: both of the wall switch's channels with their relay added (31).
    static let sampleRelayPairs = [RelayPairs.encode(switchID: id(111), relayID: ceilingLightRelayID),
                                   RelayPairs.encode(switchID: id(112), relayID: ceilingFanRelayID)]
    static let sampleExcludedLightIDs = [id(111), id(16), id(22), id(17), id(18)]
    static let samplePinnedSceneIDs = [id(404)]
    static let sampleVacuumSceneIDs = [id(404)]
    /// Scene symbols and colors (16): Reading, Bedtime and Lamps at Sunset's scene; Movie Night.
    static let sampleSceneIcons: [(String, String, SceneColor)] = [
        (id(403), "book.fill", .amber), (id(401), "moon.stars.fill", .indigo),
        (id(411), "sunset.fill", .orange), (id(1401), "film.fill", .violet),
    ]

    static let areas = [
        // Two camera rooms (Living Room, Hall) and two short ones (Office, Kitchen), for the
        // placement rule (10 - Arrange Rooms).
        RoomArea(id: "main-floor", name: "Main Floor", roomIDs: [id(1000), id(2000), id(3000), id(6000)]),
        // Three short rooms, for arranging them as one column, a stacked one and a blank third (10b).
        RoomArea(id: "outdoors", name: "Outdoors", roomIDs: [id(4000), id(5000), id(7000)]),
        RoomArea(id: "upper-floor", name: "Upper Floor", roomIDs: [sampleRoomID])
    ]

    static let mediaFeed: [MediaBridgeDevice] = {
        let now = Date.now.timeIntervalSince1970
        let devices: [MediaBridgeDevice] = [
            .init(id: "sample-tv", name: "Apple TV", hardware: .appleTV, reachable: true, state: .playing,
                  mediaKind: "video", appName: "TV",
                  title: ProcessInfo.processInfo.arguments.contains("-sampleLongTitle")
                      ? "How We Restored an Old Wooden Sailboat and Took It Around the Lake" : "Sample Show",
                  secondLine: "Season 2, Episode 4",
                  position: 461, length: 1291, readAt: now, roomName: "Living Room", power: "on",
                  controls: ["play", "pause", "skipBackward", "skipForward"], live: false, volume: 38,
                  artwork: "sample-show"),
            .init(id: "sample-left", name: "Left HomePod", hardware: .homePod, reachable: true, state: .idle,
                  mediaKind: nil, appName: nil, title: nil, secondLine: nil, position: nil, length: nil,
                  readAt: now, roomName: "Living Room"),
            .init(id: "sample-right", name: "Right HomePod", hardware: .homePod, reachable: true, state: .idle,
                  mediaKind: nil, appName: nil, title: nil, secondLine: nil, position: nil, length: nil,
                  readAt: now, roomName: "Living Room"),
            .init(id: "sample-mini", name: "HomePod mini", hardware: .homePodMini, reachable: true, state: .paused,
                  mediaKind: "music", appName: "Music", title: "Morning Light", secondLine: "Sample Artist",
                  position: 60, length: 181, readAt: now, roomName: "Office",
                  controls: ["play", "pause", "previous", "next"], live: false, volume: 25, artwork: "sample-song"),
            .init(id: "sample-unplaced", name: "AirPlay Speaker", hardware: .airPlay, reachable: true, state: .idle,
                  mediaKind: nil, appName: nil, title: nil, secondLine: nil, position: nil, length: nil,
                  readAt: now, roomName: nil)
        ]
        #if DEBUG
        // `-sampleLivingRoom splitAnyHour`: no TV at all (F3l).
        if SampleLivingRoom.state == .splitAnyHour { return devices.filter { $0.hardware != .appleTV } }
        #endif
        // `-sampleTV <state>` (21e).
        return SampleTelevision.state.map { SampleTelevision.feed(devices, $0) } ?? devices
    }()

    static func otherRooms(now: Date = .now) -> [RoomSnapshot] {
        var sampleThermostat = RoomThermostat(id: id(1012), name: "Thermostat", reachable: true, mode: .heat, activity: .heat,
                                              availableModes: RoomThermostat.Mode.allCases, currentTemperature: 21, targets: [
                                                  .temperature: .init(celsius: 23, bounds: 10...35),
                                                  .heating: .init(celsius: 20, bounds: 10...30),
                                                  .cooling: .init(celsius: 25, bounds: 16...35),
                                              ])
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-sampleThermostat") {
            sampleThermostat.mode = .auto
            sampleThermostat.activity = .off
            switch UserDefaults.standard.string(forKey: "sampleThermostatState") {
            case "partial":
                sampleThermostat.availableModes = []
                sampleThermostat.targets[.cooling] = nil
                sampleThermostat.targets[.heating]?.writable = false
            case "offline":
                sampleThermostat.reachable = false
                sampleThermostat.currentTemperature = nil
            default:
                break
            }
        }
        #endif
        func room(_ number: Int, _ name: String, light: String, on: Bool, reachable: Bool = true, hardware: LightHardware? = nil, scenes: [RoomScene] = [],
                  sensors: [SensorReading] = [], thermostats: [RoomThermostat] = [],
                  fixtures: [RoomFixture] = [], cameras: [RoomCamera] = [], air: [Device] = [],
                  moreLights: [Device] = []) -> RoomSnapshot {
            var room = RoomSnapshot(id: id(number), name: name, sensors: sensors, scenes: scenes, lights: [
                Device(id: id(number + 10), name: light, kind: .light, reachable: reachable,
                       unreachableSince: reachable ? nil : now.addingTimeInterval(-3600),
                       channels: [Channel(id: id(number + 100), name: light, isOn: on, level: 55, hardware: hardware)])
            ] + moreLights, air: air, media: [], thermostats: thermostats, fixtures: fixtures, cameras: cameras)
            let vocabulary = AutomationVocabulary(room: room)
            room.automations = (sampleTrendDrafts[room.id] ?? []).map { automation($0, enabled: true, in: vocabulary) }
            return room
        }
        return [
            room(1000, "Living Room", light: "Floor Lamp", on: true, scenes: [
                // None matches now: the selector shows No Scene (16).
                RoomScene(id: id(1401), name: "Movie Night", kind: .other, lastRun: now.addingTimeInterval(-28 * 3600)),
                RoomScene(id: id(1402), name: "Bright", kind: .other, lastRun: now.addingTimeInterval(-50 * 3600)),
            ], sensors: [
                SensorReading(id: id(1301), kind: .temperature, value: 21, sensorName: "Climate Sensor", updated: now,
                              accessoryID: id(1031)),
                SensorReading(id: id(1302), kind: .humidity, value: 42, sensorName: "Climate Sensor", updated: now,
                              accessoryID: id(1031))
            ], thermostats: [sampleThermostat], fixtures: [
                sampleShade
            ], cameras: [
                .init(id: id(1103), name: "Front Doorbell", controls: .liveAndSnapshot, reachable: true)
            ], air: [
                // A fan with every toggle and a light on the same accessory (18): Oscillate,
                // Direction, Child Lock, free speeds; its light is its own squircle too.
                Device(id: id(1021) + FanLight.airSuffix, name: "Ceiling Fan", kind: .fan, reachable: true, unreachableSince: nil,
                       channels: [Channel(id: livingFanID, name: "Ceiling Fan", isOn: true, level: 60,
                                          fan: FanState(swing: true, reversed: false, childLock: false))])
            ], moreLights: [
                Device(id: id(1021), name: "Fan Light", kind: .light, reachable: true, unreachableSince: nil,
                       channels: [Channel(id: id(1122), name: "Fan Light", isOn: !sampleFanLightOff, level: 40)])
            ]),
            room(2000, "Office", light: "Desk Lamp", on: false, hardware: .plug, sensors: [
                SensorReading(id: id(2301), kind: .temperature, value: 22, sensorName: "Desk Sensor", updated: now,
                              accessoryID: id(2031)),
                SensorReading(id: id(2302), kind: .motion, value: 1, sensorName: "Desk Sensor", updated: now,
                              accessoryID: id(2031))
            ], fixtures: [
                .init(id: sampleMappedVacuumID, name: "Office Vacuum", kind: .vacuum, reachable: true)
            ], air: [
                // A speed-only purifier (17): power and Speed, nothing else.
                Device(id: id(2021), name: "Desk Purifier", kind: .purifier, reachable: true, unreachableSince: nil,
                       channels: [Channel(id: id(2121), name: "Desk Purifier", isOn: true, level: 40, purifier: PurifierState())]),
                // A VOCOlinc-like humidifier (22): a target, its own humidity, Child Lock and a color
                // night light; no mist speed or Mute.
                Device(id: id(2022) + FanLight.airSuffix, name: "Humidifier", kind: .humidifier, reachable: true,
                       unreachableSince: nil,
                       channels: [Channel(id: officeHumidifierID, name: "Humidifier", isOn: true, level: nil,
                                          humidifier: HumidifierState(target: 50, current: 47, currentID: id(2124),
                                                                      activity: .humidifying, childLock: false))])
            ], moreLights: [
                // The humidifier's night light: out of Room Lights, a gold dot on its card glyph (22).
                Device(id: id(2022), name: "Night Light", kind: .light, reachable: true, unreachableSince: nil,
                       channels: [Channel(id: id(2123), name: "Night Light", isOn: true, level: 30,
                                          color: LightColor(supportsColor: true, whiteRange: nil, hue: 20, saturation: 65,
                                                            mode: .color))],
                       roomLightByDefault: false)
            ]),
            room(3000, "Hall", light: "Hall Light", on: false, reachable: false, fixtures: [
                // A keypad lock and its door's contact sensor (35): `-sampleContacts` combines them.
                SlideSample.lock.applied(to: .init(id: entryLockID, name: "Entry Lock", kind: .lock, reachable: true, state: 1,
                                                   target: 1, writable: true, since: now.addingTimeInterval(-95 * 60),
                                                   battery: 62, lockAction: 4)),
                .init(id: entryDoorID, name: "Entry Door", kind: .contact, reachable: true, state: sampleDoorOpen ? 1 : 0,
                      since: now.addingTimeInterval(sampleDoorOpen ? -3 * 60 : -40 * 60), battery: 80),
                .init(id: id(3104), name: "Scene Remote", kind: .button, reachable: true)
            ], cameras: [
                .init(id: id(3105), name: "Side Door Camera", controls: .live, reachable: false),
                .init(id: id(3106), name: "Back Door Camera", controls: .snapshot, reachable: true)
            ]),
            room(4000, "Courtyard", light: "Path Lights", on: true, fixtures: [
                SlideSample.garageDoor.applied(to: .init(id: garageDoorID, name: "Garage Door", kind: .garageDoor, reachable: true,
                                                         state: 1, target: 1, writable: true,
                                                         since: now.addingTimeInterval(-40 * 60)))
            ]),
            room(5000, "Terrace", light: "Sconce", on: false, fixtures: [
                SlideSample.outlet.applied(to: .init(id: outletID, name: "Outdoor Outlet", kind: .outlet, reachable: true, state: 0,
                                                     target: 0, writable: true))
            ], moreLights: [
                // The outlet's own row, as HomeKit's rooms list it, so its popover has Show As (24).
                Device(id: id(5012), name: "Outdoor Outlet", kind: .outlet, reachable: !SlideSample.outlet.isIn(.noResponse),
                       unreachableSince: nil,
                       channels: [Channel(id: outletID, name: "Outdoor Outlet", isOn: SlideSample.outlet.isIn(.open), level: nil,
                                          canBeFan: true, lightByDefault: false)],
                       roomLightByDefault: false)
            ]),
            room(6000, "Kitchen", light: "Pendant Lights", on: true, sensors: [
                // The Sleekpoint-like humidifier's own sensors (22): its popover's chips.
                SensorReading(id: id(6301), kind: .temperature, value: 19, sensorName: "Tower Humidifier", updated: now,
                              accessoryID: id(6022)),
                SensorReading(id: id(6302), kind: .humidity, value: 51, sensorName: "Tower Humidifier", updated: now,
                              accessoryID: id(6022))
            ], fixtures: [
                // A chest freezer's contact sensor (35), open 6 minutes: past a freezer's 5-minute alert
                // once `-sampleContacts` shows it as a freezer.
                .init(id: freezerID, name: "Chest Freezer", kind: .contact, reachable: true, state: 1,
                      since: now.addingTimeInterval(-6 * 60 - 10), battery: 90)
            ], air: [
                // A three-speed fan with Auto / Manual and Oscillate (18): "On · Medium · Oscillating".
                Device(id: id(6021) + FanLight.airSuffix, name: "Pedestal Fan", kind: .fan, reachable: true, unreachableSince: nil,
                       channels: [Channel(id: id(6121), name: "Pedestal Fan", isOn: true, level: 67, levelStep: 100.0 / 3,
                                          fan: FanState(mode: .manual, swing: true))]),
                // A Sleekpoint-like humidifier (22): Continuous (its threshold reads 100), a mist
                // speed, Mute, Child Lock and its own temperature and humidity sensors.
                Device(id: id(6022) + FanLight.airSuffix, name: "Tower Humidifier", kind: .humidifier, reachable: true,
                       unreachableSince: nil,
                       channels: [Channel(id: kitchenHumidifierID, name: "Tower Humidifier", isOn: true, level: 60,
                                          humidifier: HumidifierState(target: 100, current: 51, currentID: id(6124),
                                                                      activity: .humidifying, childLock: false, mute: true))])
            ]),
            room(7000, "Patio", light: "String Lights", on: false)
        ] + sampleSensorRoom + sampleRatingRoom
    }

    // MARK: Automations (12)

    static let leftLampID = id(114), rightLampID = id(115), closetID = id(116), ceilingLightID = id(111)
    static let ceilingFanID = id(112), purifierID = id(121), humidifierID = id(122), tvID = id(131)
    /// The relay the wall switch drives (31): one channel for the light, one for the fan.
    static let ceilingLightRelayID = id(191), ceilingFanRelayID = id(192)
    static let occupancyID = id(301), lightLevelID = id(305), closetButtonID = id(701)
    /// The Living Room's Ceiling Fan (18): every toggle, and a light.
    static let livingFanID = id(1121)
    /// The Office's humidifier (target, night light) and the Kitchen's Sleekpoint-like one (mist,
    /// Mute, its own sensors) (22).
    static let officeHumidifierID = id(2122), kitchenHumidifierID = id(6122)

    /// `-sampleRelays` (debug only, with `-sampleHome`, 31): the Bedroom starts with both of the
    /// wall switch's relays added, and its fan channel shown as a fan.
    static var sampleRelays: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-sampleRelays")
        #else
        false
        #endif
    }

    /// `-samplePausedAutomation` (debug only, with `-sampleHome`, 34): Bedtime starts paused on its
    /// own until 7 AM, so the Bedroom shows one of each: running, paused and stopped (Closet
    /// Light, Lamps When Dark). With `-sampleStore` it only applies to a fresh `SampleHome.store`.
    static var samplePausedAutomation: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-samplePausedAutomation")
        #else
        false
        #endif
    }

    /// The Hall's Entry Lock and Entry Door, and the Kitchen's Chest Freezer (35).
    static let garageDoorID = id(4102), outletID = id(5102)
    static let entryLockID = id(3102), entryDoorID = id(3103), freezerID = id(6103)
    static let hallRoomID = id(3000), kitchenRoomID = id(6000)

    /// `-sampleContacts` (debug only, with `-sampleHome`, 35): the Hall's Entry Door shows as a
    /// Door combined with the Entry Lock, and the Kitchen's Chest Freezer as a Freezer. With
    /// `-sampleStore` it only applies to a fresh `SampleHome.store`.
    static var sampleContacts: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-sampleContacts")
        #else
        false
        #endif
    }

    /// `-sampleDoorOpen` (debug only, 35): the Entry Door starts open (3 minutes), for the
    /// combined door's "Lock anyway?" and amber screenshots.
    static var sampleDoorOpen: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-sampleDoorOpen")
        #else
        false
        #endif
    }

    /// The automation `-samplePausedAutomation` pauses: Bedtime.
    static let samplePausedTriggerID = id(602)

    /// Automation icons (34) as if chosen in the icon picker: Lamps at Sunset's sunset, Bedtime's bed.
    static let sampleAutomationIcons: [(String, String)] = [
        (id(601), "sunset"), (id(602), "bed.double"),
        // The remote's keys (27).
        (id(2601), "lamp.floor"), (id(3601), "moon.stars"), (id(6601), "door.left.hand.open"),
        (id(604), "lightbulb"), (id(611), "lamp.floor"), (id(612), "sun.max"), (id(613), "moon.stars"), (id(614), "bed.double"),
    ]

    /// `-sampleShade <state>` (debug only, 25): the Living Room's Window Shade in that state, with
    /// its popover open.
    enum ShadeState: String {
        case normal, opening, closing, lowBattery, noResponse, both, obstructed, failed

        static var chosen: ShadeState? {
            #if DEBUG
            guard ProcessInfo.processInfo.arguments.contains("-sampleHome") else { return nil }
            return UserDefaults.standard.string(forKey: "sampleShade").flatMap(ShadeState.init(rawValue:))
            #else
            return nil
            #endif
        }

        /// `-sampleShadeWarning <lowBattery|noResponse|obstructed|failed>`: that warning's popover opens too.
        static var openWarning: AccessoryWarning.Kind? {
            guard chosen != nil else { return nil }
            return UserDefaults.standard.string(forKey: "sampleShadeWarning").flatMap(AccessoryWarning.Kind.init(rawValue:))
        }
    }

    /// The Bedroom's four-button remote and one-button device (27). The remote says it has single
    /// and long presses; its Button 3 is the Closet Button, whose automation is off.
    static let bedroomRemoteID = id(71), bedsideButtonID = id(72)
    static let bedsidePressID = id(721)

    /// A button's service, which an automation's start names.
    static func buttonServiceID(_ buttonID: String) -> String { buttonID + "-service" }

    static var sampleButtons: [RoomButton] {
        func key(_ inputID: String, _ name: String, _ label: Int, ownName: String? = nil) -> RoomButton {
            RoomButton(id: inputID, name: name, accessoryID: bedroomRemoteID, serviceID: buttonServiceID(inputID), labelIndex: label,
                       ownName: ownName, presses: [.single, .long])
        }
        return [key(closetButtonID, "Closet Button", 3), key(id(711), "Remote Button 1", 1), key(id(712), "Remote Button 2", 2),
                key(id(714), "Remote Button 4", 4),
                RoomButton(id: bedsidePressID, name: "Bedside Button", accessoryID: bedsideButtonID, serviceID: buttonServiceID(bedsidePressID))]
    }

    /// `-sampleRemote <remote|button>` (debug only, 27): the Bedroom Remote's or Bedside Button's
    /// popover opens, on Rooms or with `-room Bedroom`. `-sampleRemoteButton <1-4>` opens that
    /// button's ••• too, `-sampleRemoteState <lowBattery|noResponse|failed>` puts it in that state
    /// (`failed` refuses every press and tries one), and `-sampleRemoteWarning` opens a warning.
    enum RemoteSample: String {
        case remote, button

        enum State: String { case lowBattery, noResponse, failed }

        private static let chosen: RemoteSample? = value("sampleRemote").flatMap(RemoteSample.init(rawValue:))
        private static let state: State? = value("sampleRemoteState").flatMap(State.init(rawValue:))
        static let openButton: Int? = value("sampleRemoteButton").flatMap(Int.init)
        static let openWarning: AccessoryWarning.Kind? = chosen == nil ? nil
            : value("sampleRemoteWarning").flatMap(AccessoryWarning.Kind.init(rawValue:))

        private static func value(_ key: String) -> String? {
            #if DEBUG
            guard ProcessInfo.processInfo.arguments.contains("-sampleHome") else { return nil }
            return UserDefaults.standard.string(forKey: key)
            #else
            return nil
            #endif
        }

        static func opens(_ id: String) -> Bool {
            switch chosen {
            case .remote: id == SampleHomeStore.bedroomRemoteID
            case .button: id == SampleHomeStore.bedsideButtonID
            case nil: false
            }
        }

        static func fails(_ id: String) -> Bool { opens(id) && state == .failed }

        static func fixture(_ id: String, name: String, buttons: Int) -> RoomFixture {
            var fixture = RoomFixture(id: id, name: name, kind: .button, reachable: true, battery: 80, buttonCount: buttons)
            guard opens(id) else { return fixture }
            if state == .lowBattery { (fixture.battery, fixture.lowBattery) = (18, true) }
            if state == .noResponse { fixture.reachable = false }
            return fixture
        }
    }

    /// `-sampleSlide <garageDoor|lock|outlet|switch>` (debug only, 24): that device's popover opens:
    /// the Courtyard's Garage Door, the Hall's Entry Lock, the Terrace's Outdoor Outlet, or the
    /// Bedroom wall switch's fan side shown as a Switch. `-sampleSlideState <state>` puts it in a
    /// state, `-sampleSlideWarning <warning>` opens that warning's popover too.
    enum SlideSample: String {
        case garageDoor, lock, outlet
        case powerSwitch = "switch"

        /// `open` is open, unlocked or on; `failed` refuses every write, and tries one as it opens.
        enum State: String {
            case open, opening, closing, stopped, obstructed, jammed, lowBattery, noResponse, failed
        }

        static let chosen: SlideSample? = value("sampleSlide").flatMap(SlideSample.init(rawValue:))
        private static let state: State? = value("sampleSlideState").flatMap(State.init(rawValue:))
        static let openWarning: AccessoryWarning.Kind? = chosen == nil ? nil
            : value("sampleSlideWarning").flatMap(AccessoryWarning.Kind.init(rawValue:))

        private static func value(_ key: String) -> String? {
            #if DEBUG
            guard ProcessInfo.processInfo.arguments.contains("-sampleHome") else { return nil }
            return UserDefaults.standard.string(forKey: key)
            #else
            return nil
            #endif
        }

        private var id: String {
            switch self {
            case .garageDoor: SampleHomeStore.garageDoorID
            case .lock: SampleHomeStore.entryLockID
            case .outlet: SampleHomeStore.outletID
            case .powerSwitch: SampleHomeStore.ceilingFanID
            }
        }

        static func opens(_ id: String) -> Bool { chosen?.id == id }

        /// What a door, lock or outlet reports after a write, and when (24c): the lock turns for a
        /// second and the garage door says it's on its way first. Empty reports it at once, as
        /// tests do. `-sampleSlideReports flicker` says the new state, the old one, then the new one
        /// again; `unknown` has the lock say it doesn't know while it turns.
        static func reports(_ fixture: RoomFixture, movingTo target: Int) -> [(after: Duration, state: Int)] {
            guard ProcessInfo.processInfo.arguments.contains("-sampleHome"), let old = fixture.state, old != target,
                  [.garageDoor, .lock, .outlet].contains(fixture.kind) else { return [] }
            let delay: Duration = fixture.kind == .outlet ? .milliseconds(300) : .seconds(1)
            switch value("sampleSlideReports") {
            case "flicker":
                return [(delay, target), (.milliseconds(300), old), (.milliseconds(400), target)]
            case "unknown" where fixture.kind == .lock:
                return [(.milliseconds(300), 3), (.milliseconds(700), target)]
            default:
                return fixture.kind == .garageDoor ? [(delay, target == 0 ? 2 : 3), (.seconds(3), target)] : [(delay, target)]
            }
        }

        static func fails(_ id: String) -> Bool { opens(id) && state == .failed }
        static func moves(_ id: String) -> Bool {
            opens(id) && ProcessInfo.processInfo.arguments.contains("-sampleSlideMove")
        }
        func isIn(_ state: State) -> Bool { Self.chosen == self && Self.state == state }

        func applied(to fixture: RoomFixture) -> RoomFixture {
            guard Self.chosen == self, let state = Self.state else { return fixture }
            var fixture = fixture
            switch state {
            case .open: fixture.state = fixture.kind == .outlet ? 1 : 0
            case .opening: (fixture.state, fixture.target) = (2, 0)
            case .closing: (fixture.state, fixture.target) = (3, 1)
            case .stopped: fixture.state = 4
            case .obstructed: (fixture.state, fixture.obstructed) = (4, true)
            case .jammed: fixture.state = 2
            case .lowBattery: (fixture.battery, fixture.lowBattery) = (18, true)
            case .noResponse: fixture.reachable = false
            case .failed: break
            }
            return fixture
        }
    }

    /// `-sampleVacuum <state>` (debug only, 26): the Office Vacuum in that state, with its popover
    /// open. `-sampleVacuumReports rooms` leaves out what not every vacuum reports, and `basics`
    /// opens the Bedroom's Hallway Vacuum instead. `-sampleVacuumWarning <warning>` opens that
    /// warning's popover too, and `-sampleVacuumHold` shows Hold to Dock.
    enum VacuumSample: String {
        case docked, cleaning, paused, returning, lowBattery, stuck, noResponse, failed

        private static let chosen: VacuumSample? = value("sampleVacuum").flatMap(VacuumSample.init(rawValue:))
        private static let reports: String? = value("sampleVacuumReports")
        static let openWarning: AccessoryWarning.Kind? = chosen == nil ? nil
            : value("sampleVacuumWarning").flatMap(AccessoryWarning.Kind.init(rawValue:))
        static let holds = isLive && ProcessInfo.processInfo.arguments.contains("-sampleVacuumHold")
        static var roomsOnly: Bool { reports == "rooms" }

        /// The app itself, not a test.
        static var isLive: Bool {
            #if DEBUG
            ProcessInfo.processInfo.arguments.contains("-sampleHome")
            #else
            false
            #endif
        }

        private static func value(_ key: String) -> String? {
            isLive ? UserDefaults.standard.string(forKey: key) : nil
        }

        static func opens(_ id: String) -> Bool {
            chosen != nil && id == (reports == "basics" ? SampleHomeStore.sampleBasicVacuumID : SampleHomeStore.sampleMappedVacuumID)
        }

        /// What it starts in, until something is sent to it.
        static func state(_ id: String) -> RoomFixture.Vacuum.State? {
            guard opens(id) else { return nil }
            return switch chosen {
            case .cleaning, .lowBattery: .running
            case .paused: .paused
            case .returning: .seekingCharger
            case .stuck: .error
            case .docked, .noResponse, .failed, nil: .docked
            }
        }

        static func isSilent(_ id: String) -> Bool { chosen == .noResponse && opens(id) }
        static func isLow(_ id: String) -> Bool { chosen == .lowBattery && opens(id) }
        /// It refuses every command, and a start is tried as its popover opens.
        static func fails(_ id: String) -> Bool { chosen == .failed && opens(id) }
    }

    static var sampleShade: RoomFixture {
        let state = ShadeState.chosen
        var shade = RoomFixture(id: id(1102), name: "Window Shade", kind: .shade, reachable: true, state: 65, target: 65,
                                writable: true, battery: 80, canHold: true)
        switch state {
        case .opening: (shade.target, shade.motion) = (75, .opening)
        case .closing: (shade.target, shade.motion) = (0, .closing)
        default: break
        }
        if state == .lowBattery || state == .both { (shade.battery, shade.lowBattery) = (15, true) }
        if state == .noResponse || state == .both { shade.reachable = false }
        if state == .obstructed { shade.obstructed = true }
        return shade
    }

    /// `-sampleFanLightOff` (debug only, 18b): the Living Room's Fan Light starts off, for the
    /// fan icon's light-off screenshots.
    static var sampleFanLightOff: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-sampleFanLightOff")
        #else
        false
        #endif
    }

    /// `-sampleAirQuality <0-5>` (debug only, 19): the Bedroom purifier's air quality (HomeKit's
    /// 0 unknown … 5 poor), for the badge's screenshots; Excellent (1) otherwise.
    static var sampleAirQuality: Int {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-sampleAirQuality"), index + 1 < arguments.count,
           let value = Int(arguments[index + 1]), (0...5).contains(value) {
            return value
        }
        #endif
        return 1
    }

    /// The sample room's automations as HomeKit would read them, each with its whole draft: one
    /// at sunset, one at bedtime, one when someone's here in daylight, one when the room empties,
    /// a button that's off, a dark-room one that's off, and one that also acts in other rooms.
    static func sampleAutomations() -> [RoomAutomation] {
        let vocabulary = AutomationVocabulary(room: bedroomRoom(automations: []))
        return sampleDrafts.map { draft, enabled in automation(draft, enabled: enabled, in: vocabulary) }
    }

    /// Each sample automation's draft, and whether it's on.
    static var sampleDrafts: [(AutomationDraft, Bool)] {
        [
            (AutomationDraft(triggerID: id(601), name: "Lamps at Sunset", start: .sun(.sunset, offsetMinutes: 0),
                             steps: [.init(channelID: leftLampID, on: true, level: 70),
                                     .init(channelID: rightLampID, on: true, level: 70)]), true),
            (AutomationDraft(triggerID: id(602), name: "Bedtime", start: .time(TimeOfDay(hour: 22, minute: 30)),
                             steps: [.init(channelID: ceilingLightID, on: false), .init(channelID: leftLampID, on: false),
                                     .init(channelID: rightLampID, on: false), .init(channelID: closetID, on: false)]), !samplePausedAutomation),
            (AutomationDraft(triggerID: id(603), name: "Daytime Arrival", start: .presence(sensorID: occupancyID, detected: true),
                             conditions: [.dark(false)],
                             steps: [.init(channelID: purifierID, on: true, level: 25), .init(channelID: ceilingFanRelayID, on: true)]), true),
            (AutomationDraft(triggerID: id(605), name: "Room Empty", start: .presence(sensorID: occupancyID, detected: false),
                             steps: [.init(channelID: leftLampID, on: false), .init(channelID: rightLampID, on: false),
                                     .init(channelID: closetID, on: false),
                                     .init(channelID: purifierID, on: true, level: 100, mode: .manual)]), true),
            // Turned off already: a pause leaves it off and Resume never turns it on.
            (AutomationDraft(triggerID: id(604), name: "Closet Light", start: .button(buttonID: closetButtonID, press: .single),
                             steps: [.init(channelID: closetID, on: true, level: 40)]), false),
            (AutomationDraft(triggerID: id(607), name: "Lamps When Dark", start: .presence(sensorID: occupancyID, detected: true),
                             conditions: [.reading(sensorID: lightLevelID, above: false, value: 20)],
                             steps: [.init(channelID: leftLampID, on: true, level: 40), .init(channelID: rightLampID, on: true, level: 40)],
                             turnOffAfterMinutes: 10), false),
            // Turns off lights in other rooms too (C4): listed as "Other Rooms", and Pause and
            // Resume leave it alone; it opens read-only.
            (AutomationDraft(triggerID: id(606), name: "Lights Out", start: .time(TimeOfDay(hour: 23, minute: 30)),
                             steps: [.init(channelID: ceilingLightID, on: false), .init(channelID: closetID, on: false)],
                             changesOtherRooms: true), true),
            // The Bedroom Remote's and the Bedside Button's (27).
            (AutomationDraft(triggerID: id(611), name: "Lamps at 40%", start: .button(buttonID: id(711), press: .single),
                             steps: [.init(channelID: leftLampID, on: true, level: 40), .init(channelID: rightLampID, on: true, level: 40)]), true),
            (AutomationDraft(triggerID: id(612), name: "Reading Time", start: .button(buttonID: id(712), press: .single),
                             steps: [.init(channelID: id(119), on: true, level: 80)], turnOffAfterMinutes: 30), true),
            (AutomationDraft(triggerID: id(613), name: "All Lamps Off", start: .button(buttonID: id(712), press: .long),
                             steps: [.init(channelID: leftLampID, on: false), .init(channelID: rightLampID, on: false),
                                     .init(channelID: id(119), on: false)]), true),
            (AutomationDraft(triggerID: id(614), name: "Good Night", start: .button(buttonID: bedsidePressID, press: .single),
                             steps: [.init(channelID: leftLampID, on: false), .init(channelID: rightLampID, on: false)]), true),
            (AutomationDraft(triggerID: id(615), name: "Night Reading", start: .button(buttonID: bedsidePressID, press: .double),
                             steps: [.init(channelID: id(119), on: true, level: 30)]), true),
        ]
    }

    /// The automations Light Trends marks beside the Bedroom's Room Empty (F31), by room:
    /// `SampleUsage.automationChanges` says when each was added or changed.
    private static var sampleTrendDrafts: [String: [AutomationDraft]] {
        [id(2000): [AutomationDraft(triggerID: id(2601), name: "Office Off When Vacant", start: .presence(sensorID: id(2302), detected: false),
                                    steps: [.init(channelID: id(2100), on: false)]),
                    AutomationDraft(triggerID: id(2602), name: "Office On When Occupied", start: .presence(sensorID: id(2302), detected: true),
                                    steps: [.init(channelID: id(2100), on: true, level: 70)])],
         hallRoomID: [AutomationDraft(triggerID: id(3601), name: "Hall Light Off at Night", start: .time(TimeOfDay(hour: 23, minute: 0)),
                                      steps: [.init(channelID: id(3100), on: false)])],
         kitchenRoomID: [AutomationDraft(triggerID: id(6601), name: "Kitchen Off When Vacant", start: .unknown("Someone leaves the kitchen"),
                                         steps: [.init(channelID: id(6100), on: false)]),
                         AutomationDraft(triggerID: id(6602), name: "Kitchen On When Occupied", start: .unknown("Someone comes into the kitchen"),
                                         steps: [.init(channelID: id(6100), on: true, level: 55)])]]
    }

    /// The summaries the sample home starts with, as if each was written when it was saved.
    static let sampleSummaries: [String: String] = [
        id(601): "At sunset, turns on both lamps at 70%.",
        id(602): "At 10:30 PM, turns off the ceiling light, both lamps and the closet light.",
        id(603): "When someone comes in during the day, sets the purifier low and turns on the fan.",
        id(605): "When the room empties, turns off the lamps and closet light and runs the purifier on high.",
        id(604): "One press of the closet button turns on the closet light.",
        id(607): "When someone comes in and it's dark, turns on both lamps for 10 minutes.",
        id(611): "Button 1 on the remote turns on both lamps at 40%.",
        id(612): "Button 2 on the remote turns on the reading light at 80% for 30 minutes.",
        id(613): "Holding button 2 on the remote turns off both lamps and the reading light.",
        id(614): "One press of the bedside button turns off both lamps.",
        id(615): "Two presses of the bedside button turn on the reading light at 30%.",
        id(606): "At 11:30 PM, turns off the ceiling and closet lights here and in other rooms.",
        id(2601): "When the office empties, turns off the desk lamp.",
        id(3601): "At 11 PM, turns off the hall light.",
        id(6601): "When the kitchen empties, turns off the pendant lights.",
        id(2602): "When someone comes into the office, turns on the desk lamp at 70%.",
        id(6602): "When someone comes into the kitchen, turns on the pendant lights at 55%.",
    ]

    /// The sample drafts `-sampleDraft` opens in the builder, one for each check line.
    enum SampleDraft: String, CaseIterable {
        /// Overlaps (with Room Empty) and Ready, as in the mockup.
        case overlaps
        /// Sets the humidifier, which isn't responding.
        case notResponding
        /// Waits for the room to stay empty, which HomeKit can't do.
        case cantSave
        /// Apple Intelligence isn't available.
        case unavailable
        /// Still building.
        case building
        /// Room Empty, opened from the list.
        case edit
        /// A blank draft, as the sparkle opens with an empty field (30).
        case blank
        /// The lamps on at a warm ambient level, as the model picks one (12d).
        case ambient
        /// The Living Room's Ceiling Fan on at sunset, oscillating (18); open with
        /// `-room "Living Room"`.
        case fan
        /// The Kitchen's Tower Humidifier on at 55%, mist 40%, muted, when its humidity drops below
        /// 40% while someone's home (22); open with `-room Kitchen`.
        case humidifier
    }

    static func sampleDraft(_ kind: SampleDraft) -> AutomationDraft? {
        switch kind {
        case .overlaps:
            AutomationDraft(name: "Empty at Night", start: .presence(sensorID: occupancyID, detected: false),
                            conditions: [.between(TimeOfDay(hour: 21, minute: 0), TimeOfDay(hour: 6, minute: 0)), .anyoneHome(true)],
                            steps: [.init(channelID: leftLampID, on: false), .init(channelID: rightLampID, on: false),
                                    .init(channelID: closetID, on: false), .init(channelID: tvID, on: false)])
        case .notResponding:
            AutomationDraft(name: "Humidifier at Night", start: .time(TimeOfDay(hour: 21, minute: 0)),
                            steps: [.init(channelID: humidifierID, on: true), .init(channelID: purifierID, on: true, level: 25)])
        case .cantSave:
            AutomationDraft(name: "Empty for a While", start: .presence(sensorID: occupancyID, detected: false, waitMinutes: 10),
                            steps: [.init(channelID: tvID, on: false)])
        case .edit:
            sampleDrafts.first { $0.0.triggerID == id(605) }?.0
        case .ambient:
            AutomationDraft(name: "Warm Lamps", start: .presence(sensorID: occupancyID, detected: true),
                            conditions: [.dark(true)],
                            steps: [.init(channelID: leftLampID, on: true, level: 35), .init(channelID: rightLampID, on: true, level: 35)])
        case .fan:
            AutomationDraft(name: "Fan at Sunset", start: .sun(.sunset, offsetMinutes: 0),
                            steps: [.init(channelID: livingFanID, on: true, level: 60, swing: true, reversed: false)])
        case .humidifier:
            AutomationDraft(name: "Dry Kitchen", start: .reading(sensorID: id(6302), above: false, value: 40),
                            conditions: [.anyoneHome(true)],
                            steps: [.init(channelID: kitchenHumidifierID, on: true, level: 40, target: 55, mute: true)])
        case .blank:
            AutomationDraft.blank()
        case .unavailable, .building:
            nil
        }
    }

    /// What the sample home's scenes set, for Suggest Changes (P4): Bedtime leaves out the ceiling
    /// light, and Good Morning is run by nothing.
    static var sampleSceneSteps: [String: [AutomationDraft.Step]] {
        #if DEBUG
        if SampleLivingRoom.state?.hasScenes == true { return Dictionary(uniqueKeysWithValues: SampleLivingRoom.scenes.map { ($0.id, $0.steps) }) }
        #endif
        return [id(401): [leftLampID, rightLampID, closetID].map { .init(channelID: $0, on: false) },
         id(402): [.init(channelID: ceilingLightID, on: true)],
         id(403): [.init(channelID: id(118), on: true, level: 60), .init(channelID: id(119), on: true, level: 80)]]
    }

    /// The room's own automations and scenes, standing in for the home's (P4).
    func homeAutomations() -> HomeAutomations? {
        guard let room else { return nil }
        let sensors = Set(room.sensors.filter { $0.kind.isPresence }.map(\.id))
        return HomeAutomations(
            automations: room.automations.compactMap { automation in
                automation.draft.map { draft in
                    var draft = draft
                    if let start = startsElsewhere[automation.id] { draft.start = start }
                    var started: Set<String> = []
                    if case .presence(let id, _, _) = draft.start, sensors.contains(id) { started = [id] }
                    return .init(id: automation.id, name: automation.name, isEnabled: automation.isEnabled, draft: draft, sensorIDs: started, hasHomeActions: homeMade.contains(automation.id),
                                 sceneID: sceneID(of: automation), sharedWith: automation.sharedWith, form: automation.form)
                }
            },
            scenes: room.scenes.compactMap { scene in
                let runners = room.automations.filter { $0.sharedWith != nil && sceneID(of: $0) == scene.id }
                if let steps = runners.first?.draft?.steps { return .init(id: scene.id, name: scene.name, steps: steps, runBy: runners.map(\.id)) }
                return (sceneSteps ?? Self.sampleSceneSteps)[scene.id].map { .init(id: scene.id, name: scene.name, steps: $0) }
            },
            vocabulary: .home(around: room, rooms: otherRooms), buttonNames: DeviceStarts.buttonNames([room] + otherRooms, here: room.id))
    }

    /// A list row as HomeKit's reader makes one: the group and short "when" from the draft.
    static func automation(_ draft: AutomationDraft, enabled: Bool, in vocabulary: AutomationVocabulary) -> RoomAutomation {
        let when: String? = switch draft.start {
        case .sun(let sun, _): sun == .sunset ? "Sunset" : "Sunrise"
        case .time(let time): Calendar.current.date(from: DateComponents(hour: time.hour, minute: time.minute))?
            .formatted(date: .omitted, time: .shortened)
        case .presence(let id, _, _), .reading(let id, _, _): vocabulary.sensor(id)?.name
        case .button(let id, _): vocabulary.button(id)?.name
        case .power(let id, _): vocabulary.target(id)?.name
        case .lastPersonLeaves, .unknown: nil
        }
        var used: Set<String> = [], started: ButtonStart?
        if case .button(let id, let press) = draft.start {
            used = [buttonServiceID(id)]
            started = ButtonStart(presses: [.init(buttonID: id, press: press)], turnsOffAfter: draft.turnOffAfterMinutes != nil)
        }
        if case .power(let id, _) = draft.start { used = [id] }
        for case .contact(let id, _) in draft.conditions { used.insert(id) }
        return RoomAutomation(id: draft.triggerID ?? "", name: draft.name, isEnabled: enabled, group: draft.group, whenText: when,
                              actions: AutomationMapping.actions(of: draft, in: vocabulary),
                              alsoElsewhere: draft.changesOtherRooms, draft: draft,
                              usedChannelIDs: used, buttonStart: started)
    }

    /// `-sampleSensorRoom` with `-sampleHome` (debug): a room with only a climate sensor, for the Air
    /// page's list and card (F34, Q4).
    private static var sampleSensorRoom: [RoomSnapshot] {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-sampleSensorRoom") else { return [] }
        return [RoomSnapshot(id: id(20000), name: "Attic", sensors: [
            SensorReading(id: id(20303), kind: .temperature, value: 25, sensorName: "Attic Sensor", updated: .now, accessoryID: id(20031)),
            SensorReading(id: id(20304), kind: .humidity, value: 55, sensorName: "Attic Sensor", updated: .now, accessoryID: id(20031)),
        ], scenes: [], lights: [], air: [], media: [])]
        #else
        return []
        #endif
    }

    /// `-sampleRatingRoom` with `-sampleHome` (debug): a room whose purifier gives only a rating, for the
    /// Air page's Zones (F36, Z1).
    private static var sampleRatingRoom: [RoomSnapshot] {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-sampleRatingRoom") ? [nursery] : []
        #else
        []
        #endif
    }

    static var nursery: RoomSnapshot {
        RoomSnapshot(id: id(21000), name: "Nursery", sensors: [], scenes: [], lights: [], air: [
            Device(id: id(21021), name: "Purifier", kind: .purifier, reachable: true, unreachableSince: nil,
                   channels: [Channel(id: id(21121), name: "Purifier", isOn: true, level: 50, purifier: PurifierState(activity: .idle, airQuality: 2))]),
        ], media: [])
    }

    /// `-sampleBedroomDoor` with `-sampleHome` (debug): a contact sensor on the Bedroom's door, for the
    /// Air Quality card's Door row (F34).
    private static var sampleBedroomDoor: [RoomFixture] {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-sampleBedroomDoor") else { return [] }
        return [.init(id: id(194), name: "Bedroom Door", kind: .contact, reachable: true, state: 0, since: .now.addingTimeInterval(-3600), battery: 80)]
        #else
        return []
        #endif
    }

    static func bedroom(now: Date = .now) -> RoomSnapshot {
        bedroomRoom(now: now, automations: sampleAutomations())
    }

    private static func bedroomRoom(now: Date = .now, automations: [RoomAutomation]) -> RoomSnapshot {
        func lamp(_ n: Int, _ name: String, on: Bool, level: Int?) -> Device {
            Device(id: id(n), name: name, kind: .light, reachable: true, unreachableSince: nil,
                   channels: [Channel(id: id(n + 100), name: name, isOn: on, level: level)])
        }
        let ceilingLight = id(111), ceilingFan = id(112), leftLamp = id(114), rightLamp = id(115)
        let purifier = id(121)
        return RoomSnapshot(
            id: sampleRoomID, name: "Bedroom",
            sensors: [
                SensorReading(id: id(301), kind: .occupancy, value: 1, sensorName: "Motion Sensor", updated: now.addingTimeInterval(-60)),
                SensorReading(id: id(306), kind: .motion, value: 0, sensorName: "Doorway Sensor", updated: now),
                SensorReading(id: id(304), kind: .airQuality, value: Double(sampleAirQuality), sensorName: "Purifier",
                              updated: now.addingTimeInterval(-600), pm25: 6, accessoryID: id(21)),
                SensorReading(id: id(305), kind: .lightLevel, value: 16, sensorName: "Motion Sensor", updated: now.addingTimeInterval(-120)),
                // The humidifier stopped responding: its last readings are stale and left out (A7).
                SensorReading(id: id(302), kind: .temperature, value: 23.5, sensorName: "Humidifier",
                              updated: now.addingTimeInterval(-5 * 3600), accessoryReachable: false),
                SensorReading(id: id(303), kind: .humidity, value: 38, sensorName: "Humidifier",
                              updated: now.addingTimeInterval(-5 * 3600), accessoryReachable: false),
            ],
            // Reading and Bedtime both match the lights now; Reading ran last, so it shows (16).
            scenes: [
                RoomScene(id: id(401), name: "Bedtime", kind: .sleep, isActive: true, lastRun: SampleUsage.bedtime(1, now: now)),
                RoomScene(id: id(402), name: "Good Morning", kind: .wakeUp, lastRun: now.addingTimeInterval(-9 * 3600)),
                RoomScene(id: id(403), name: "Reading", kind: .other, isActive: true, lastRun: now.addingTimeInterval(-40 * 60)),
            ],
            lights: [
                // A two-channel wall switch for the ceiling light and fan (31): two lights with only
                // On, nothing marking either as a fan. The fan side is shown as a fan by choice.
                Device(id: id(11), name: "Ceiling Switch", kind: .light, reachable: true, unreachableSince: nil,
                       channels: [Channel(id: ceilingLight, name: "Ceiling Light", isOn: false, level: nil, canBeFan: true),
                                  Channel(id: ceilingFan, name: "Ceiling Fan", isOn: true, level: nil, canBeFan: true)]),
                // The two-channel relay in the canopy that the switch drives through the hub (31),
                // the same shape: hidden until it's added as the switch's relay.
                Device(id: id(12), name: "Dual Relay", kind: .light, reachable: true, unreachableSince: nil,
                       channels: [Channel(id: ceilingLightRelayID, name: "Ceiling Light Relay", isOn: false, level: nil,
                                          canBeFan: true),
                                  Channel(id: ceilingFanRelayID, name: "Ceiling Fan Relay", isOn: true, level: nil,
                                          canBeFan: true)]),
                // A wall switch that powers nothing useful here; hidden from the start.
                Device(id: id(13), name: "Wall Switch", kind: .light, reachable: true, unreachableSince: nil,
                       channels: [Channel(id: id(113), name: "Wall Switch", isOn: false, level: nil, canBeFan: true,
                                          lightByDefault: false)]),
                // The group's left lamp takes whites; the right one only dims (14: a group changes
                // only the members that can).
                Device(id: id(14), name: "Left Lamp", kind: .light, reachable: true, unreachableSince: nil,
                       channels: [Channel(id: leftLamp, name: "Left Lamp", isOn: true, level: 70,
                                          color: LightColor(supportsColor: false, whiteRange: 2700...5000, kelvin: 2700, mode: .white))]),
                lamp(15, "Right Lamp", on: true, level: 70),
                lamp(16, "Closet Light", on: true, level: 40),
                // A color bulb showing red, and a white-only bulb in Adaptive Lighting (14).
                Device(id: id(17), name: "Bedside Lamp", kind: .light, reachable: true, unreachableSince: nil,
                       channels: [Channel(id: id(118), name: "Bedside Lamp", isOn: true, level: 60,
                                          color: LightColor(supportsColor: true, whiteRange: 2000...6500, supportsAdaptive: true,
                                                            hue: 0, saturation: 90, kelvin: 2700, mode: .color))]),
                Device(id: id(18), name: "Reading Light", kind: .light, reachable: true, unreachableSince: nil,
                       channels: [Channel(id: id(119), name: "Reading Light", isOn: true, level: 80,
                                          color: LightColor(supportsColor: false, whiteRange: 2700...6500, supportsAdaptive: true,
                                                            kelvin: 3400, mode: .adaptive))]),
                // The humidifier's night light, unreachable with it; out of Room Lights (22).
                Device(id: id(22), name: "Night Light", kind: .light, reachable: false,
                       unreachableSince: now.addingTimeInterval(-5 * 3600),
                       channels: [Channel(id: id(117), name: "Night Light", isOn: true, level: 30)],
                       roomLightByDefault: false),
            ],
            air: [
                // Auto, four speeds (25% steps), a filter, a child lock and its own air sensor (17).
                Device(id: id(21), name: "Purifier", kind: .purifier, reachable: true, unreachableSince: nil,
                       channels: [Channel(id: purifier, name: "Purifier", isOn: true, level: 25, levelStep: 25,
                                          purifier: PurifierState(mode: .auto, activity: .purifying, airQuality: sampleAirQuality, pm25: 6,
                                                                  filterLife: 72, filterChange: false, canResetFilter: true,
                                                                  childLock: false))]),
                Device(id: id(22) + "-air", name: "Humidifier", kind: .humidifier, reachable: false,
                       unreachableSince: now.addingTimeInterval(-5 * 3600),
                       channels: [Channel(id: id(122), name: "Humidifier", isOn: false, level: nil,
                                          humidifier: HumidifierState(target: 45, childLock: false))]),
            ],
            media: [
                Device(id: id(31), name: "TV", kind: .television, reachable: true, unreachableSince: nil,
                       channels: [Channel(id: id(131), name: "TV", isOn: true, level: nil)], mediaPlaying: true),
                Device(id: id(32), name: "Left HomePod", kind: .speaker, reachable: true, unreachableSince: nil,
                       channels: [], mediaHardware: .homePod),
                Device(id: id(33), name: "Right HomePod", kind: .speaker, reachable: true, unreachableSince: nil,
                       channels: [], mediaHardware: .homePod),
            ],
            fixtures: [
                .init(id: sampleBasicVacuumID, name: "Hallway Vacuum", kind: .vacuum, reachable: true),
                RemoteSample.fixture(bedroomRemoteID, name: "Bedroom Remote", buttons: 4),
                RemoteSample.fixture(bedsideButtonID, name: "Bedside Button", buttons: 1),
            ] + sampleBedroomDoor,
            lightGroups: [LightGroup(id: id(51), name: "Lamps", channelIDs: [leftLamp, rightLamp])],
            automations: automations,
            homeScenes: [
                RoomScene(id: id(401), name: "Bedtime", kind: .sleep),
                RoomScene(id: id(402), name: "Good Morning", kind: .wakeUp),
                RoomScene(id: id(405), name: "Leave Home", kind: .leave),
                RoomScene(id: id(403), name: "Reading", kind: .other),
                RoomScene(id: id(404), name: "Vacuum", kind: .other),
            ],
            automationScenes: [
                RoomScene(id: id(411), name: "Lamps at Sunset Actions", kind: .other, lastRun: now.addingTimeInterval(-3 * 3600),
                          source: .init(triggerID: id(601), group: .time)),
                RoomScene(id: id(412), name: "Lights Out Actions 2", kind: .other, lastRun: now.addingTimeInterval(-20 * 3600),
                          source: .init(triggerID: id(606), group: .time)),
            ],
            buttons: sampleButtons)
    }
}
