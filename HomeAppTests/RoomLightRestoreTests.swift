import Foundation
import Testing
@testable import HomeApp

/// 12d - Mixed room restore: turning a mixed room off from the app remembers which lights were on
/// and at what level, and the next On brings back exactly that.
@MainActor
struct RoomLightRestoreTests {
    private func light(_ id: String, on: Bool, level: Int?) -> Device {
        Device(id: id, name: id, kind: .light, reachable: true, unreachableSince: nil,
               channels: [Channel(id: "\(id).c", name: id, isOn: on, level: level)])
    }

    private let reachable: (Channel) -> Bool = { _ in true }

    @Test func aMixedRoomRemembersOnlyTheLightsThatWereOn() {
        let lights = [light("a", on: true, level: 30), light("b", on: false, level: 80), light("c", on: true, level: nil)]
        let restore = RoomLightsLogic.remember(lights, SavedState(), reachable: reachable)
        #expect(restore == RoomLightRestore(lights: [.init(channelID: "a.c", level: 30), .init(channelID: "c.c", level: nil)]))
    }

    @Test func allOnOrAllOffRemembersNothing() {
        #expect(RoomLightsLogic.remember([light("a", on: true, level: 30), light("b", on: true, level: 80)],
                                         SavedState(), reachable: reachable) == nil)
        #expect(RoomLightsLogic.remember([light("a", on: false, level: 30)], SavedState(), reachable: reachable) == nil)
    }

    @Test func restoreTurnsOnExactlyTheRememberedLightsAtTheirLevels() {
        let lights = [light("a", on: false, level: 30), light("b", on: false, level: 80), light("c", on: false, level: nil)]
        let restore = RoomLightRestore(lights: [.init(channelID: "a.c", level: 30), .init(channelID: "c.c", level: nil)])
        #expect(RoomLightsLogic.restore(lights, SavedState(), restore) == [
            ChannelWrite(channelID: "a.c", on: true, level: 30), ChannelWrite(channelID: "c.c", on: true, level: nil),
        ])
        // The slider from off brings back the same mix, scaled.
        #expect(RoomLightsLogic.slide(lights, SavedState(), to: 0.5, restoring: restore) == [
            ChannelWrite(channelID: "a.c", on: true, level: 15), ChannelWrite(channelID: "c.c", on: true, level: nil),
        ])
    }

    @Test func aRememberedLightThatLeftTheRoomFallsBackToOn() {
        let lights = [light("a", on: false, level: 30)]
        var saved = SavedState()
        saved.entries["a.c"] = .init(isOn: true, brightness: 60)
        let gone = RoomLightRestore(lights: [.init(channelID: "zz.c", level: 40)])
        #expect(RoomLightsLogic.restore(lights, saved, gone) == RoomLightsLogic.turnOn(lights, saved))
    }

    @Test func offThenOnBringsBackTheMixAndSurvivesARelaunch() async throws {
        let suite = "RoomLightRestoreTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var room = SampleHomeStore.bedroom()
        let left = try #require(room.lights.firstIndex { $0.name == "Left Lamp" })
        let closet = try #require(room.lights.firstIndex { $0.name == "Closet Light" })
        // Mixed: only the left lamp on, at 25%; the right lamp and closet off.
        for index in room.lights.indices where room.lights[index].kind == .light {
            for channel in room.lights[index].channels.indices { room.lights[index].channels[channel].isOn = false }
        }
        room.lights[left].channels[0].isOn = true
        room.lights[left].channels[0].level = 25
        room.lights[closet].channels[0].level = 40
        let store = SampleHomeStore(room: room)
        let saved = SavedState(excludedLightIDs: Set(SampleHomeStore.sampleExcludedLightIDs))

        let writes = RoomLightWrites(defaults: defaults)
        let mixed = quickLights(try #require(store.room), saved: saved)
        #expect(mixed.status == .mixed)
        await writes.toggle(mixed, roomID: room.id, store: store)
        let off = quickLights(try #require(store.room), saved: saved)
        #expect(off.status == .off)
        writes.roomLightsChanged(off.status, roomID: room.id)

        // A relaunch reads the remembered mix back.
        let relaunched = RoomLightWrites(defaults: defaults)
        #expect(relaunched.restores[room.id] == writes.restores[room.id])
        await relaunched.toggle(off, roomID: room.id, store: store)

        let restored = try #require(store.room)
        let on = restored.lights.filter { $0.kind == .light }.flatMap(\.channels).filter(\.isOn).map(\.id)
        #expect(on.contains(SampleHomeStore.leftLampID))
        #expect(!on.contains(SampleHomeStore.rightLampID) && !on.contains(SampleHomeStore.closetID))
        #expect(restored.lights[left].channels[0].level == 25)

        // Once a light is on again the mix no longer applies.
        relaunched.roomLightsChanged(quickLights(restored, saved: saved).status, roomID: room.id)
        #expect(relaunched.restores[room.id] == nil)
        #expect(RoomLightWrites(defaults: defaults).restores[room.id] == nil)
    }

    @Test func withNothingRememberedOnKeepsTodaysBehavior() {
        let lights = [light("a", on: false, level: 30), light("b", on: false, level: 80)]
        let quick = RoomQuickLights(lights: lights, saved: SavedState(), sources: lights)
        #expect(quick.status == .off)
        #expect(quick.toggleWrites(restoring: nil) == RoomLightsLogic.turnOn(lights, SavedState()))
    }

    private func quickLights(_ room: RoomSnapshot, saved: SavedState) -> RoomQuickLights {
        let choices = RoomChoices(hiddenChannelIDs: Set(SampleHomeStore.sampleHiddenChannelIDs))
        return RoomQuickLights(lights: RoomArrangement.arrange(room, choices).lights, saved: saved, sources: room.lights)
    }
}
