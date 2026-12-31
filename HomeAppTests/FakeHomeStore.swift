import Foundation
import Observation
@testable import HomeApp

/// A store whose automation switches answer as a test says, and which lets a test look at what's
/// saved at the moment each switch is asked for.
@MainActor @Observable
final class FakeHomeStore: HomeStore {
    var access: HomeAccess = .ready
    var room: RoomSnapshot?
    /// nil until a test says HomeKit has loaded the home's automations (C5).
    var triggerIDs: Set<String>?
    /// How each trigger's switch answers; `.done` when not given.
    @ObservationIgnored var answers: [String: TriggerUpdate] = [:]
    /// Called as each switch is asked for, before it answers.
    @ObservationIgnored var willSetEnabled: (Bool, String) -> Void = { _, _ in }
    /// Every switch asked for, in order.
    @ObservationIgnored var asked: [String] = []

    /// `AutomationPause` runs once at a time per room, app-wide: a test that runs beside another
    /// suite's pauses needs a room of its own.
    init(automations: [RoomAutomation], roomID: String = "room") {
        room = RoomSnapshot(id: roomID, name: "Room", sensors: [], scenes: [], lights: [], air: [], media: [],
                            automations: automations)
    }

    func write(_ writes: [ChannelWrite]) async -> [String] { [] }

    /// Every fixture position and hold asked for, in order (25), and how each answers.
    @ObservationIgnored var fixtureTargets: [Int] = []
    @ObservationIgnored var holds: [String] = []
    @ObservationIgnored var fixtureSucceeds = true
    /// Called while a position write is out, before it answers.
    @ObservationIgnored var willUpdateFixture: (Int) -> Void = { _ in }

    func updateFixture(_ id: String, target: Int) async -> Bool {
        fixtureTargets.append(target)
        await Task.yield()
        willUpdateFixture(target)
        return fixtureSucceeds
    }

    func holdFixture(_ id: String) async -> Bool {
        holds.append(id)
        return fixtureSucceeds
    }

    func run(_ scene: RoomScene) async -> Bool { true }
    func exportAccessoryList() throws -> URL { throw CocoaError(.featureUnsupported) }
    func refresh() {}

    func setEnabled(_ on: Bool, triggerID: String) async -> TriggerUpdate {
        asked.append(triggerID)
        willSetEnabled(on, triggerID)
        await Task.yield()
        let answer = answers[triggerID] ?? .done
        if answer == .done, let index = room?.automations.firstIndex(where: { $0.id == triggerID }) {
            room?.automations[index].isEnabled = on
        }
        return answer
    }
}
