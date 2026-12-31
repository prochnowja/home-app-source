import Testing
@testable import HomeApp

@MainActor
struct RoomQuickLightsTests {
    @Test func bedroomToggleRestoresBothLampsAndLeavesOtherLightsAndRoomsAlone() async throws {
        let bedroom = SampleHomeStore()
        let otherRoom = try #require(SampleHomeStore.otherRooms().first)
        let livingRoom = SampleHomeStore(room: otherRoom)
        let initial = try #require(bedroom.room)
        let lamps = try #require(initial.lightGroups.first?.channelIDs)
        var saved = SavedState(excludedLightIDs: Set(SampleHomeStore.sampleExcludedLightIDs))
        saved.entries = Dictionary(uniqueKeysWithValues: lamps.map {
            ($0, SavedState.Entry(isOn: true, brightness: 70))
        })

        let starting = quickLights(initial, saved: saved)
        #expect(starting.status == .on)
        #expect(starting.status.litBulbs == 3)
        #expect(Set(starting.toggleWrites.map(\.channelID)) == Set(lamps))

        // Dimming a lamp by hand must not change what the room restores.
        _ = await bedroom.write([ChannelWrite(channelID: lamps[0], on: true, level: 25)])
        #expect(await bedroom.write(starting.toggleWrites).isEmpty)
        let off = quickLights(try #require(bedroom.room), saved: saved)
        #expect(off.status == .off)
        #expect(off.status.litBulbs == 0)
        #expect(await bedroom.write(off.toggleWrites).isEmpty)

        let restored = try #require(bedroom.room)
        #expect(restored.lights == initial.lights)
        #expect(livingRoom.room == otherRoom)

        _ = await bedroom.write([ChannelWrite(channelID: lamps[0], on: false, level: nil)])
        let mixed = quickLights(try #require(bedroom.room), saved: saved)
        #expect(mixed.status == .mixed)
        #expect(mixed.status.litBulbs == 1)
    }

    @Test func partialGroupWriteReportsFailureAndAllUnreachableDisablesToggle() async throws {
        var room = SampleHomeStore.bedroom()
        let left = try #require(room.lights.firstIndex { $0.name == "Left Lamp" })
        let right = try #require(room.lights.firstIndex { $0.name == "Right Lamp" })
        room.lights[left].channels[0].isOn = false
        room.lights[right].channels[0].isOn = false
        room.lights[right].reachable = false

        let store = SampleHomeStore(room: room)
        let saved = SavedState(excludedLightIDs: Set(SampleHomeStore.sampleExcludedLightIDs))
        let off = quickLights(room, saved: saved)
        #expect(off.status == .off)
        #expect(await store.write(off.toggleWrites) == ["Right Lamp"])

        let partial = quickLights(try #require(store.room), saved: saved)
        #expect(partial.status == .mixed)
        #expect(partial.toggleWrites.allSatisfy { $0.on == false })

        room.lights[left].reachable = false
        let unavailable = quickLights(room, saved: saved)
        #expect(unavailable.status == .unavailable)
        #expect(unavailable.toggleWrites.isEmpty)
    }

    private func quickLights(_ room: RoomSnapshot, saved: SavedState) -> RoomQuickLights {
        // As the sample starts: the spare switch and the relay hidden, the fan shown as a fan (31).
        let choices = SampleHomeStore.sampleChoices
        return RoomQuickLights(lights: RoomArrangement.arrange(room, choices).lights, saved: saved, sources: room.lights)
    }
}
