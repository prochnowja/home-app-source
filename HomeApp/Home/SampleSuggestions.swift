import Foundation

/// The sample home's Suggest Changes (P4, S17): made-up answers to the sample home's own facts,
/// without Apple Intelligence. The facts, checks and cards are worked out as in the real home.
nonisolated enum SampleSuggestions {
    /// `-sampleSuggest <state>` with `-sampleHome` (debug).
    enum State: String, CaseIterable {
        case results, running, nothing, dropped, failed, noSensor, shortRecord, noUsage, noIntelligence
    }

    static var state: State {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-sampleHome") else { return .results }
        return UserDefaults.standard.string(forKey: "sampleSuggest").flatMap(State.init) ?? .results
        #else
        return .results
        #endif
    }

    /// The Bedroom without its occupancy sensor, for `noSensor`.
    static func room(_ room: RoomSnapshot, _ state: State = state) -> RoomSnapshot {
        guard state == .noSensor else { return room }
        var room = room
        room.sensors.removeAll { $0.kind == .occupancy }
        return room
    }

    #if DEBUG
    private static func has(_ argument: String) -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("-sampleHome") && arguments.contains(argument)
    }

    /// `-sampleSuggestRoom`: the room opens with Suggest Changes for all its lights.
    static var opensRoomRun: Bool { has("-sampleSuggestRoom") }

    /// `-sampleSuggestHouse` (W1): Rooms opens with Suggest Changes for the whole home.
    static var opensHouse: Bool { has("-sampleSuggestHouse") }

    /// `-sampleSuggestHouseState <state>`: held there. `running` answers for the first room and
    /// never for the second; `stopped` is stopped at the second.
    enum HouseState: String, CaseIterable { case running, finished, stopped, unavailable }

    static var houseState: HouseState? {
        has("-sampleSuggestHouseState") ? UserDefaults.standard.string(forKey: "sampleSuggestHouseState").flatMap(HouseState.init) : nil
    }

    /// The other sample rooms with an occupancy sensor where their usage has one, so there's more
    /// than the Bedroom to check.
    static func houseRooms(_ rooms: [RoomSnapshot]) -> [RoomSnapshot] {
        rooms.map { room in
            guard ["Living Room", "Office", "Kitchen"].contains(room.name) else { return room }
            var room = room
            room.sensors.append(SensorReading(id: "sample-occupancy-\(room.id)", kind: .occupancy, value: 0, sensorName: "Presence Sensor", updated: .now))
            return room
        }
    }

    @MainActor static func houseWriter(_ held: HouseState? = houseState) -> SampleSuggestionWriter {
        switch held {
        case nil: SampleSuggestionWriter()
        case .unavailable: SampleSuggestionWriter(state: .noIntelligence)
        case .finished: SampleSuggestionWriter(state: .results, delay: .zero)
        case .running, .stopped: SampleSuggestionWriter(state: .results, delay: .zero, holdsSecondRoom: true)
        }
    }

    /// `-sampleSuggestions`: starts with the Bedroom's suggestions, as if its lights had been run.
    static var startsWithResults: Bool { has("-sampleSuggestions") }

    /// `-sampleSuggestionCard <n>`: opens the nth suggestion's card in the Bedroom.
    static var opensCard: Int? { has("-sampleSuggestionCard") ? UserDefaults.standard.integer(forKey: "sampleSuggestionCard") : nil }

    /// `-sampleSuggestionState <tweaked|failed|made>`: that card (the first, without a number)
    /// tweaked, refused by HomeKit, or made in the sample home.
    enum CardState: String, CaseIterable { case tweaked, failed, made }

    static var cardState: CardState? {
        has("-sampleSuggestionState") ? UserDefaults.standard.string(forKey: "sampleSuggestionState").flatMap(CardState.init) : nil
    }

    /// Fills the store the way a run does.
    @MainActor static func seed(_ suggestions: SuggestionStore, bedroom: SampleHomeStore, library: UsageLibrary, choices: RoomChoices) async {
        guard let room = bedroom.room else { return }
        let request = SuggestionRequest(room: room, lights: SuggestionLight.all(in: room, choices: choices), isRoom: true) { bedroom.homeAutomations() }
        await SuggestionRunner().run(request, library: library, suggestions: suggestions, writer: SampleSuggestionWriter(state: .results, delay: .zero),
                                     choice: .onDevice)
        if let number = opensCard, suggestions.suggestions.indices.contains(number - 1) {
            suggestions.show(suggestions.suggestions[number - 1].id)
        }
        if let state = cardState, let id = suggestions.opened ?? suggestions.suggestions.first?.id {
            suggestions.show(id)
            await show(state, id, suggestions, bedroom)
        }
    }

    /// Puts a card in one of its states through the same steps as its own controls. The sample home only.
    @MainActor static func show(_ state: CardState, _ id: UUID, _ suggestions: SuggestionStore, _ bedroom: SampleHomeStore) async {
        switch state {
        case .tweaked:
            suggestions.tweak(id) { draft in
                if draft.hasSquares, let last = draft.included.last { draft.include(last.id, false) }
                draft.set(SuggestionHours(from: TimeOfDay(hour: 5, minute: 30), to: TimeOfDay(hour: 9, minute: 0)))
                for setting in draft.changes.flatMap(\.settings) { draft.set(35, for: setting.light) }
            }
        case .failed, .made:
            bedroom.refusesSaves = state == .failed
            await suggestions.make(id, in: bedroom, pauses: { [] }) { _, _ in }
            bedroom.refusesSaves = false
        }
    }
    #endif
}

/// Answers from the facts, in the shape the model's schema gives.
final class SampleSuggestionWriter: SuggestionWriter {
    let state: SampleSuggestions.State
    let delay: Duration

    /// Never answers for any room but the first (W1).
    private let holdsSecondRoom: Bool
    private var firstRoom: String?

    init(state: SampleSuggestions.State = SampleSuggestions.state, delay: Duration = .milliseconds(1200), holdsSecondRoom: Bool = false) {
        self.state = state
        self.holdsSecondRoom = holdsSecondRoom
        self.delay = state == .running ? .seconds(3600) : delay
    }

    func state(_ choice: AutomationModelChoice) -> AutomationModelState {
        state == .noIntelligence ? .unavailable(String(localized: "Turn on Apple Intelligence in Settings to build automations.")) : .available
    }

    struct Failed: Error {}

    func answer(_ facts: SuggestionFacts, instructions: String, choice: AutomationModelChoice) async throws -> String {
        firstRoom = firstRoom ?? facts.roomName
        try await Task.sleep(for: holdsSecondRoom && facts.roomName != firstRoom ? .seconds(3600) : delay)
        if state == .failed { throw Failed() }
        guard state != .nothing, facts.use.empty.total >= SuggestionUse.leastEmpty else { return #"{"suggestions": []}"# }
        // Backwards, so the page has only why the light was left on (R12).
        if state == .dropped {
            return #"{"suggestions": [{"reason": "It helps.", "changes": [{"kind": "newAutomation", "start": "roomEmpties", "power": "on"}]}]}"#
        }
        var suggestions: [[String: Any]] = []
        let empties = facts.automations.first { automation in
            guard automation.isReadable, automation.isEnabled, case .presence(_, false, _) = automation.draft.start else { return false }
            return true
        }
        if let empties, facts.step(empties.draft.steps) == nil {
            suggestions.append(["reason": "\(empties.name) turns off the other lights when the room empties, but not this one.",
                                "changes": [["kind": "addLight", "automation": empties.name, "power": "off"]]])
            // Its other half on its own, for the app to put with the first (R10).
            var on: [String: Any] = ["kind": "newAutomation", "start": "someoneDetected", "power": "on"]
            if let level = facts.use.level, facts.light.hasLevel { on["level"] = level }
            suggestions.append(["reason": "Nothing turns it on again when someone comes back.", "changes": [on]])
            if let scene = facts.scenes.first(where: { facts.step($0.steps) == nil && $0.steps.allSatisfy { $0.turnsOn == false } }) {
                suggestions.append(["reason": "\(scene.name) leaves this light on.",
                                    "changes": [["kind": "addToScene", "scene": scene.name, "power": "off"]]])
            }
        } else {
            suggestions.append(["reason": "It’s often still on in the morning, after everyone has left.",
                                "changes": [["kind": "newAutomation", "start": "time", "hour": 9, "minute": 0, "power": "off"]]])
        }
        // One HomeKit can't do, so Copy has something under Dropped, where there's room for it.
        if suggestions.count < SuggestionReader.limit {
            suggestions.append(["reason": "It would allow for short trips.",
                                "changes": [["kind": "newAutomation", "start": "roomEmpties", "power": "off", "waitMinutes": 10]]])
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: ["suggestions": suggestions], options: [.prettyPrinted, .sortedKeys]), as: UTF8.self)
    }
}
