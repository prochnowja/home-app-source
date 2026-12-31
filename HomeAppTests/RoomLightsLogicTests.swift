import Testing
@testable import HomeApp

@MainActor
struct RoomLightsLogicTests {
    private func light(_ id: String, on: Bool, level: Int?) -> Device {
        Device(id: id, name: id, kind: .light, reachable: true, unreachableSince: nil,
               channels: [Channel(id: "\(id).c", name: id, isOn: on, level: level)])
    }

    private var relay: Device {
        Device(id: "relay", name: "Relay", kind: .light, reachable: true, unreachableSince: nil,
               channels: [Channel(id: "relay.a", name: "A", isOn: true, level: nil),
                          Channel(id: "relay.b", name: "B", isOn: false, level: nil)])
    }

    @Test func summaryCountsIncludedLightsAndRelayOnce() {
        let lights = [light("a", on: true, level: 50), light("b", on: false, level: 50), relay]
        var saved = SavedState()
        #expect(RoomLightsLogic.summary(lights, saved) == (2, 3))
        saved.excludedLightIDs = ["a"]
        #expect(RoomLightsLogic.summary(lights, saved) == (1, 2))
    }

    @Test func unreachableLightDoesNotMakeTheRoomOn() {
        var lamp = light("a", on: true, level: 50)
        lamp.reachable = false
        let lights = [lamp, light("b", on: false, level: 50)]
        #expect(!RoomLightsLogic.isOn(lights, SavedState()))
        #expect(RoomLightsLogic.summary(lights, SavedState()) == (1, 2))
    }

    @Test func unreachableLightDoesNotMoveTheSlider() {
        var lamp = light("a", on: true, level: 80)
        lamp.reachable = false
        let lights = [lamp, light("b", on: true, level: 60)]
        #expect(RoomLightsLogic.currentScale(lights, SavedState()) == 0.6)
    }

    @Test func onRestoresSavedState() {
        let lights = [light("a", on: false, level: 10), light("b", on: false, level: 90)]
        let saved = SavedState(entries: ["a.c": .init(isOn: true, brightness: 60), "b.c": .init(isOn: false, brightness: 30)])
        #expect(RoomLightsLogic.turnOn(lights, saved) == [
            ChannelWrite(channelID: "a.c", on: true, level: 60),
            ChannelWrite(channelID: "b.c", on: false, level: nil),
        ])
    }

    @Test func onWithNothingSavedKeepsLastBrightness() {
        let lights = [light("a", on: false, level: 10), relay]
        #expect(RoomLightsLogic.turnOn(lights, SavedState()) == [
            ChannelWrite(channelID: "a.c", on: true, level: nil),
            ChannelWrite(channelID: "relay.a", on: true, level: nil),
            ChannelWrite(channelID: "relay.b", on: true, level: nil),
        ])
    }

    @Test func offSkipsExcludedLights() {
        let lights = [light("a", on: true, level: 10), light("b", on: true, level: 10)]
        let saved = SavedState(excludedLightIDs: ["b"])
        #expect(RoomLightsLogic.turnOff(lights, saved) == [ChannelWrite(channelID: "a.c", on: false, level: nil)])
    }

    @Test func slideScalesSavedBrightness() {
        let lights = [light("a", on: true, level: 60), light("b", on: true, level: 40)]
        let saved = SavedState(entries: ["a.c": .init(isOn: true, brightness: 60), "b.c": .init(isOn: true, brightness: 40)])
        #expect(RoomLightsLogic.slide(lights, saved, to: 0.5) == [
            ChannelWrite(channelID: "a.c", on: true, level: 30),
            ChannelWrite(channelID: "b.c", on: true, level: 20),
        ])
        #expect(RoomLightsLogic.currentScale(lights, saved) == 1)
    }

    @Test func slideLeavesLightsTurnedOffByHand() {
        let lights = [light("a", on: true, level: 60), light("b", on: false, level: 40)]
        let saved = SavedState(entries: ["a.c": .init(isOn: true, brightness: 60), "b.c": .init(isOn: true, brightness: 40)])
        #expect(RoomLightsLogic.slide(lights, saved, to: 0.5) == [ChannelWrite(channelID: "a.c", on: true, level: 30)])
    }

    @Test func slideFromOffTurnsOnScaled() {
        let lights = [light("a", on: false, level: 60), light("b", on: false, level: 40), light("c", on: false, level: 90)]
        let saved = SavedState(entries: ["a.c": .init(isOn: true, brightness: 80), "b.c": .init(isOn: false, brightness: 40)])
        #expect(RoomLightsLogic.slide(lights, saved, to: 0.25) == [
            ChannelWrite(channelID: "a.c", on: true, level: 20),
            ChannelWrite(channelID: "b.c", on: false, level: nil),
            // Not saved: at the slider's level, as it would be with the room on.
            ChannelWrite(channelID: "c.c", on: true, level: 25),
        ])
    }

    @Test func slideToZeroTurnsOffAndNeverBelowOnePercent() {
        let lights = [light("a", on: true, level: 2)]
        let saved = SavedState(entries: ["a.c": .init(isOn: true, brightness: 2)])
        #expect(RoomLightsLogic.slide(lights, saved, to: 0) == [ChannelWrite(channelID: "a.c", on: false, level: nil)])
        #expect(RoomLightsLogic.slide(lights, saved, to: 0.1) == [ChannelWrite(channelID: "a.c", on: true, level: 1)])
    }

    @Test func currentScaleWithNothingSaved() {
        let lights = [light("a", on: true, level: 30), light("b", on: true, level: 70)]
        #expect(RoomLightsLogic.currentScale(lights, SavedState()) == 0.7)
        #expect(RoomLightsLogic.currentScale([light("a", on: false, level: 30)], SavedState()) == 0)
        #expect(RoomLightsLogic.currentScale([relay], SavedState()) == 1)
    }
}
