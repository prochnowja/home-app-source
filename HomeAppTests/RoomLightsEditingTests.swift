import SwiftData
import Testing
@testable import HomeApp

@MainActor
struct RoomLightsEditingTests {
    private let container = HomeData.container(inMemory: true)
    private var context: ModelContext { container.mainContext }

    private func fetchAll() throws -> [RoomLights] { try context.fetch(FetchDescriptor<RoomLights>()) }

    private let lights = [
        Device(id: "a", name: "A", kind: .light, reachable: true, unreachableSince: nil,
               channels: [Channel(id: "a.c", name: "A", isOn: true, level: 60)]),
        Device(id: "relay", name: "Relay", kind: .light, reachable: true, unreachableSince: nil,
               channels: [Channel(id: "relay.a", name: "A", isOn: true, level: nil),
                          Channel(id: "relay.b", name: "B", isOn: false, level: nil)]),
    ]

    @Test func saveCurrentStoresEveryChannelAndReplaces() throws {
        RoomLightsEditing.saveCurrent(lights, roomID: "room", existing: nil, in: context)
        var state = RoomLightsEditing.state(of: RoomLightsEditing.find("room", in: try fetchAll()))
        #expect(state.entries == ["a.c": .init(isOn: true, brightness: 60),
                                  "relay.a": .init(isOn: true, brightness: nil),
                                  "relay.b": .init(isOn: false, brightness: nil)])

        var changed = lights
        changed[0].channels[0].level = 20
        RoomLightsEditing.saveCurrent(changed, roomID: "room", existing: RoomLightsEditing.find("room", in: try fetchAll()), in: context)
        try context.save()
        #expect(try fetchAll().count == 1)
        #expect(try context.fetch(FetchDescriptor<SavedLight>()).count == 3)
        state = RoomLightsEditing.state(of: RoomLightsEditing.find("room", in: try fetchAll()))
        #expect(state.entries["a.c"]?.brightness == 20)
    }

    @Test func useAsRoomLevelChangesOnlyThatLight() throws {
        RoomLightsEditing.saveCurrent(lights, roomID: "room", existing: nil, in: context)
        var dimmed = lights[0]
        dimmed.channels[0].level = 25
        RoomLightsEditing.useAsRoomLevel(dimmed, roomID: "room", existing: RoomLightsEditing.find("room", in: try fetchAll()), in: context)
        let state = RoomLightsEditing.state(of: RoomLightsEditing.find("room", in: try fetchAll()))
        #expect(state.entries["a.c"]?.brightness == 25)
        #expect(state.entries["relay.a"] == .init(isOn: true, brightness: nil))
    }

    @Test func setIncludedStoresExclusionsWithoutSavedLights() throws {
        RoomLightsEditing.setIncluded(lights[0], false, roomID: "room", existing: nil, in: context)
        var roomLights = try #require(RoomLightsEditing.find("room", in: try fetchAll()))
        #expect(RoomLightsEditing.state(of: roomLights).excludedLightIDs == ["a"])
        #expect(!RoomLightsEditing.state(of: roomLights).hasSavedLights)
        RoomLightsEditing.setIncluded(lights[0], false, roomID: "room", existing: roomLights, in: context)
        #expect(roomLights.excludedLightIDs == ["a"])
        RoomLightsEditing.setIncluded(lights[0], true, roomID: "room", existing: roomLights, in: context)
        roomLights = try #require(RoomLightsEditing.find("room", in: try fetchAll()))
        #expect(roomLights.excludedLightIDs.isEmpty)
    }

    /// C6: item 1's choice for a whole relay moves onto every channel row, hidden ones and ones
    /// shown as a fan too, so a hidden channel doesn't quietly become included later.
    @Test func anAccessoryChoiceMovesOntoEveryChannelRow() throws {
        let relay = Device(id: "r", name: "Relay", kind: .light, reachable: true, unreachableSince: nil,
                           channels: [Channel(id: "r.a", name: "A", isOn: true, level: nil, canBeFan: true),
                                      Channel(id: "r.b", name: "B", isOn: true, level: nil, canBeFan: true),
                                      Channel(id: "r.c", name: "C", isOn: false, level: nil, canBeFan: true)])
        let room = RoomSnapshot(id: "room", name: "Room", sensors: [], scenes: [], lights: [relay], air: [], media: [])
        var choices = RoomChoices(hiddenChannelIDs: ["r.b"], fanChannelIDs: ["r.c"])
        let arranged = RoomArrangement.arrange(room, choices)
        #expect(arranged.lights.map(\.id) == ["r.a"])
        #expect(arranged.air.map(\.id) == ["r.c"])

        // Item 1 left the whole relay out.
        let saved = RoomLights(roomID: "room")
        saved.excludedLightIDs = ["r"]
        context.insert(saved)
        let light = try #require(arranged.lights.first)
        #expect(!RoomLightsLogic.isIncluded(light, RoomLightsEditing.state(of: saved)))

        RoomLightsEditing.setIncluded(light, true, among: arranged.lights, accessories: room.lights,
                                      roomID: "room", existing: saved, in: context)
        #expect(Set(saved.excludedLightIDs) == ["r.b", "r.c"])
        #expect(saved.includedLightIDs.isEmpty)
        #expect(RoomLightsLogic.isIncluded(light, RoomLightsEditing.state(of: saved)))

        // Unhidden and shown as lights again, the other channels are still left out.
        choices = RoomChoices()
        let later = RoomArrangement.arrange(room, choices)
        #expect(later.lights.map(\.id) == ["r.a", "r.b", "r.c"])
        #expect(later.lights.map { RoomLightsLogic.isIncluded($0, RoomLightsEditing.state(of: saved)) } == [true, false, false])
    }

    /// C6, the other way: a two-outlet strip item 1 added keeps its hidden outlet added.
    @Test func anAddedAccessoryStaysAddedOnItsHiddenChannel() throws {
        let strip = Device(id: "o", name: "Strip", kind: .outlet, reachable: true, unreachableSince: nil,
                           channels: [Channel(id: "o.a", name: "A", isOn: true, level: nil, canBeFan: true, lightByDefault: false),
                                      Channel(id: "o.b", name: "B", isOn: true, level: nil, canBeFan: true, lightByDefault: false)])
        let room = RoomSnapshot(id: "room", name: "Room", sensors: [], scenes: [], lights: [strip], air: [], media: [])
        let arranged = RoomArrangement.arrange(room, RoomChoices(hiddenChannelIDs: ["o.b"]))
        let saved = RoomLights(roomID: "room")
        saved.includedLightIDs = ["o"]
        context.insert(saved)
        let light = try #require(arranged.lights.first)

        RoomLightsEditing.setIncluded(light, false, among: arranged.lights, accessories: room.lights,
                                      roomID: "room", existing: saved, in: context)
        #expect(saved.includedLightIDs == ["o.b"])
        #expect(saved.excludedLightIDs.isEmpty)
        let later = RoomArrangement.arrange(room, RoomChoices())
        #expect(later.lights.map { RoomLightsLogic.isIncluded($0, RoomLightsEditing.state(of: saved)) } == [false, true])
    }

    @Test func outletIsAddedRatherThanUnexcluded() throws {
        var outlet = lights[0]
        outlet.id = "outlet"
        outlet.roomLightByDefault = false
        #expect(!RoomLightsLogic.isIncluded(outlet, SavedState()))
        RoomLightsEditing.setIncluded(outlet, true, roomID: "room", existing: nil, in: context)
        let roomLights = try #require(RoomLightsEditing.find("room", in: try fetchAll()))
        let state = RoomLightsEditing.state(of: roomLights)
        #expect(state.includedLightIDs == ["outlet"] && state.excludedLightIDs.isEmpty)
        #expect(RoomLightsLogic.isIncluded(outlet, state))
        RoomLightsEditing.setIncluded(outlet, false, roomID: "room", existing: roomLights, in: context)
        #expect(!RoomLightsLogic.isIncluded(outlet, RoomLightsEditing.state(of: roomLights)))
    }
}
