import Foundation
import SwiftData
import Testing
@testable import HomeApp

@MainActor
struct RoomArrangementTests {
    private func lamp(_ id: String, on: Bool = true, reachable: Bool = true) -> Device {
        Device(id: id, name: id.capitalized, kind: .light, reachable: reachable, unreachableSince: nil,
               channels: [Channel(id: "\(id).c", name: id.capitalized, isOn: on, level: 50)])
    }

    private func room(lights: [Device] = [], air: [Device] = [], media: [Device] = [], sensors: [SensorReading] = [],
                      groups: [LightGroup] = []) -> RoomSnapshot {
        RoomSnapshot(id: "room", name: "Room", sensors: sensors, scenes: [], lights: lights, air: air, media: media,
                     lightGroups: groups)
    }

    /// A switch channel HomeKit marks as powering a fan, beside a light channel on the same relay.
    private var relay: Device {
        Device(id: "relay", name: "Relay", kind: .light, reachable: true, unreachableSince: nil,
               channels: [Channel(id: "relay.light", name: "Ceiling Light", isOn: false, level: nil, canBeFan: true),
                          Channel(id: "relay.fan", name: "Ceiling Fan", isOn: true, level: nil, canBeFan: true,
                                  fanByAssociation: true, lightByDefault: false)])
    }

    // MARK: A2 Hide

    @Test func hiddenChannelHasNoRowAndIsListed() {
        let arranged = RoomArrangement.arrange(room(lights: [lamp("a"), lamp("b")]), RoomChoices(hiddenChannelIDs: ["b.c"]))
        #expect(arranged.lights.map(\.id) == ["a"])
        #expect(arranged.hidden == [HiddenDevice(id: "b", name: "B", channelIDs: ["b.c"])])
        // Counted nowhere: the header's dots and its button only see what's left.
        #expect(RoomLightsLogic.dots(arranged.lights, SavedState()) == [true])
    }

    @Test func hidingOneSideOfARelayKeepsTheOther() {
        let arranged = RoomArrangement.arrange(room(lights: [relay]), RoomChoices(hiddenChannelIDs: ["relay.fan"]))
        #expect(arranged.air.isEmpty)
        #expect(arranged.lights.map(\.name) == ["Ceiling Light"])
        #expect(arranged.hidden.first?.channelIDs == ["relay.fan"])
    }

    @Test func hiddenAirAndMediaDevicesLeaveTheirCards() {
        let purifier = Device(id: "p", name: "Purifier", kind: .purifier, reachable: true, unreachableSince: nil,
                              channels: [Channel(id: "p.c", name: "Purifier", isOn: true, level: 20)])
        let tv = Device(id: "tv", name: "TV", kind: .television, reachable: true, unreachableSince: nil,
                        channels: [Channel(id: "tv.c", name: "TV", isOn: false, level: nil)])
        let arranged = RoomArrangement.arrange(room(air: [purifier], media: [tv]), RoomChoices(hiddenChannelIDs: ["p.c", "tv.c"]))
        #expect(arranged.air.isEmpty && arranged.media.isEmpty)
        #expect(arranged.hidden.map(\.id) == ["p", "tv"])
    }

    /// Fix round 1: a device with nothing to switch is hidden by its accessory UUID.
    @Test func aDeviceWithNoChannelsIsHiddenByItsAccessory() {
        let tv = Device(id: "tv", name: "TV", kind: .television, reachable: true, unreachableSince: nil, channels: [])
        #expect(RoomArrangement.hideIDs(tv) == ["tv"])
        #expect(RoomArrangement.hideIDs(lamp("a")) == ["a.c"])
        #expect(RoomArrangement.arrange(room(media: [tv]), RoomChoices()).media.map(\.id) == ["tv"])
        let arranged = RoomArrangement.arrange(room(media: [tv]), RoomChoices(hiddenChannelIDs: ["tv"]))
        #expect(arranged.media.isEmpty)
        #expect(arranged.hidden == [HiddenDevice(id: "tv", name: "TV", channelIDs: ["tv"])])
    }

    // MARK: A3 Fans

    @Test func fanByAssociationGoesToAir() {
        let arranged = RoomArrangement.arrange(room(lights: [relay]), RoomChoices())
        #expect(arranged.lights.map(\.name) == ["Ceiling Light"])
        #expect(arranged.air.map(\.id) == ["relay.fan"])
        #expect(arranged.air.first?.kind == .fan)
        #expect(arranged.air.first?.name == "Ceiling Fan")
    }

    @Test func showAsFanMovesASwitchAndShowAsLightMovesItBack() {
        let plug = Device(id: "plug", name: "Plug", kind: .outlet, reachable: true, unreachableSince: nil,
                          channels: [Channel(id: "plug.c", name: "Plug", isOn: true, level: nil, canBeFan: true, lightByDefault: false)],
                          roomLightByDefault: false)
        let asFan = RoomArrangement.arrange(room(lights: [plug]), RoomChoices(fanChannelIDs: ["plug.c"]))
        #expect(asFan.lights.isEmpty)
        #expect(asFan.air.map(\.name) == ["Plug"])
        let asLight = RoomArrangement.arrange(room(lights: [plug]), RoomChoices())
        #expect(asLight.lights.map(\.id) == ["plug"])
        #expect(asLight.air.isEmpty)
    }

    @Test func aLightBulbIsNeverAFan() {
        let arranged = RoomArrangement.arrange(room(lights: [lamp("a")]), RoomChoices(fanChannelIDs: ["a.c"]))
        #expect(arranged.lights.map(\.id) == ["a"])
        #expect(arranged.air.isEmpty)
    }

    // MARK: A4 Rows and groups

    @Test func aGroupIsOneRowWhereItsFirstMemberWas() {
        let groups = [LightGroup(id: "g", name: "Lamps", channelIDs: ["b.c", "c.c"])]
        let arranged = RoomArrangement.arrange(room(lights: [lamp("a"), lamp("b"), lamp("c"), lamp("d")], groups: groups), RoomChoices())
        #expect(arranged.lights.map(\.id) == ["a", "g", "d"])
        let group = arranged.lights[1]
        #expect(group.name == "Lamps")
        #expect(group.memberCount == 2)
        #expect(group.channels.map(\.id) == ["b.c", "c.c"])
    }

    @Test func aGroupWithOneVisibleMemberIsAPlainRow() {
        let groups = [LightGroup(id: "g", name: "Lamps", channelIDs: ["b.c", "c.c"])]
        let arranged = RoomArrangement.arrange(room(lights: [lamp("b"), lamp("c")], groups: groups), RoomChoices(hiddenChannelIDs: ["c.c"]))
        #expect(arranged.lights.map(\.id) == ["b"])
        #expect(arranged.lights.first?.memberCount == nil)
    }

    @Test func aGroupRowRespondsOnlyWhenEveryMemberDoes() {
        let groups = [LightGroup(id: "g", name: "Lamps", channelIDs: ["a.c", "b.c"])]
        let arranged = RoomArrangement.arrange(room(lights: [lamp("a"), lamp("b", reachable: false)], groups: groups), RoomChoices())
        #expect(arranged.lights.first?.reachable == false)
    }

    @Test func eachLightChannelOfAnAccessoryIsItsOwnRow() {
        let double = Device(id: "dual", name: "Dual", kind: .light, reachable: true, unreachableSince: nil,
                            channels: [Channel(id: "dual.1", name: "Left", isOn: true, level: nil),
                                       Channel(id: "dual.2", name: "Right", isOn: false, level: nil)])
        let arranged = RoomArrangement.arrange(room(lights: [double]), RoomChoices())
        #expect(arranged.lights.map(\.id) == ["dual.1", "dual.2"])
        #expect(arranged.lights.map(\.name) == ["Left", "Right"])
        #expect(arranged.lights.map(\.sourceAccessoryIDs) == [["dual"], ["dual"]])
    }

    /// Fix round 1: a row's ID doesn't change when its accessory's other channel is hidden or
    /// moved to Air, so what's stored under it still applies.
    @Test func aRowsIDStaysWhenItsSiblingIsHiddenOrMoved() {
        let double = Device(id: "dual", name: "Dual", kind: .light, reachable: true, unreachableSince: nil,
                            channels: [Channel(id: "dual.1", name: "Left", isOn: true, level: nil, canBeFan: true),
                                       Channel(id: "dual.2", name: "Right", isOn: false, level: nil, canBeFan: true)])
        let shown = RoomArrangement.arrange(room(lights: [double]), RoomChoices()).lights
        let hidden = RoomArrangement.arrange(room(lights: [double]), RoomChoices(hiddenChannelIDs: ["dual.2"])).lights
        let moved = RoomArrangement.arrange(room(lights: [double]), RoomChoices(fanChannelIDs: ["dual.2"])).lights
        #expect(shown.first?.id == "dual.1")
        #expect(hidden.map(\.id) == ["dual.1"] && hidden.map(\.name) == ["Left"])
        #expect(moved.map(\.id) == ["dual.1"] && moved.map(\.name) == ["Left"])
        // The relay's light, beside its fan channel, keeps its channel's ID too.
        #expect(RoomArrangement.arrange(room(lights: [relay]), RoomChoices()).lights.map(\.id) == ["relay.light"])
        // A one-channel light is the accessory's own row, as item 1 stored it.
        #expect(RoomArrangement.arrange(room(lights: [lamp("a")]), RoomChoices()).lights.first?.sourceAccessoryIDs == [])
    }

    /// Fix round 1: what item 1 stored for a whole accessory still applies to each of its rows,
    /// and changing one row leaves the others as they were.
    @Test func itemOnesChoicesByAccessoryStillApply() throws {
        let double = Device(id: "dual", name: "Dual", kind: .light, reachable: true, unreachableSince: nil,
                            channels: [Channel(id: "dual.1", name: "Left", isOn: true, level: nil),
                                       Channel(id: "dual.2", name: "Right", isOn: true, level: nil)])
        let rows = RoomArrangement.arrange(room(lights: [double, lamp("a")]), RoomChoices()).lights
        #expect(RoomLightsLogic.dots(rows, SavedState(excludedLightIDs: ["dual"])) == [true])

        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let saved = RoomLights(roomID: "room")
        saved.excludedLightIDs = ["dual"]
        context.insert(saved)
        RoomLightsEditing.setIncluded(rows[0], true, among: rows, roomID: "room", existing: saved, in: context)
        #expect(saved.excludedLightIDs == ["dual.2"])
        #expect(RoomLightsLogic.dots(rows, RoomLightsEditing.state(of: saved)) == [true, true])

        // An outlet's channel added in item 1 by accessory stays added.
        let outlets = Device(id: "strip", name: "Strip", kind: .outlet, reachable: true, unreachableSince: nil,
                             channels: [Channel(id: "strip.1", name: "One", isOn: true, level: nil, lightByDefault: false),
                                        Channel(id: "strip.2", name: "Two", isOn: true, level: nil, lightByDefault: false)],
                             roomLightByDefault: false)
        let outletRows = RoomArrangement.arrange(room(lights: [outlets]), RoomChoices()).lights
        #expect(RoomLightsLogic.included(outletRows, SavedState(includedLightIDs: ["strip"])).map(\.id) == ["strip.1", "strip.2"])
    }

    // MARK: A6 Counting

    @Test func everyVisibleLightCountsAndAnOutletOnlyWhenAdded() {
        let outlet = Device(id: "o", name: "Outlet", kind: .outlet, reachable: true, unreachableSince: nil,
                            channels: [Channel(id: "o.c", name: "Outlet", isOn: true, level: nil, lightByDefault: false)],
                            roomLightByDefault: false)
        let arranged = RoomArrangement.arrange(room(lights: [lamp("a"), lamp("b", on: false), outlet]), RoomChoices())
        #expect(RoomLightsLogic.dots(arranged.lights, SavedState()) == [true, false])
        #expect(RoomLightsLogic.dots(arranged.lights, SavedState(includedLightIDs: ["o"])) == [true, false, true])
    }

    // MARK: A7, A8 Chips

    @Test func unreachableSensorReadingsAreDropped() {
        let sensors = [
            SensorReading(id: "t", kind: .temperature, value: 21, sensorName: "Humidifier", updated: nil, accessoryReachable: false),
            SensorReading(id: "l", kind: .lightLevel, value: 16, sensorName: "Sensor", updated: nil),
        ]
        #expect(RoomArrangement.chips(sensors).map(\.id) == ["l"])
    }

    @Test func occupancyTakesPrecedenceAndMotionKeepsItsOwnState() {
        let motion = SensorReading(id: "m", kind: .motion, value: 1, sensorName: "Sensor", updated: nil)
        let occupancy = SensorReading(id: "o", kind: .occupancy, value: 1, sensorName: "Sensor", updated: nil)
        let chips = RoomArrangement.chips([motion, occupancy])
        #expect(chips.count == 1)
        #expect(chips.first == occupancy)
        #expect(RoomArrangement.chips([motion]) == [motion])

        var empty = occupancy
        empty.value = 0
        #expect(RoomArrangement.chips([empty]).isEmpty)
        #expect(RoomArrangement.chips([empty, motion]) == [motion])

        var offline = occupancy
        offline.accessoryReachable = false
        #expect(RoomArrangement.chips([offline, motion]) == [motion])
    }

    // MARK: A9 Speakers

    private func speaker(_ id: String, homePod: Bool) -> Device {
        Device(id: id, name: id, kind: .speaker, reachable: true, unreachableSince: nil, channels: [],
               mediaHardware: homePod ? .homePod : nil)
    }

    private var tv: Device {
        Device(id: "tv", name: "TV", kind: .television, reachable: true, unreachableSince: nil,
               channels: [Channel(id: "tv.c", name: "TV", isOn: false, level: nil)])
    }

    @Test func homePodsFoldIntoTheTV() {
        let two = RoomArrangement.arrange(room(media: [tv, speaker("L", homePod: true), speaker("R", homePod: true)]), RoomChoices())
        #expect(two.media.map(\.id) == ["tv"])
        #expect(two.media.first?.subtitle == "HomePods")
        let one = RoomArrangement.arrange(room(media: [speaker("L", homePod: true), tv]), RoomChoices())
        #expect(one.media.map(\.id) == ["tv"])
        #expect(one.media.first?.subtitle == "HomePod")
    }

    @Test func otherSpeakersFoldInByName() {
        let arranged = RoomArrangement.arrange(room(media: [tv, speaker("Soundbar", homePod: false)]), RoomChoices())
        #expect(arranged.media.first?.subtitle == "Soundbar")
    }

    @Test func withoutATVSpeakersKeepTheirRows() {
        let arranged = RoomArrangement.arrange(room(media: [speaker("L", homePod: true), speaker("R", homePod: true)]), RoomChoices())
        #expect(arranged.media.map(\.id) == ["L", "R"])
        #expect(arranged.media.allSatisfy { $0.subtitle == nil })
    }

    // MARK: A10 Scenes

    @Test func pinnedScenesFollowTheRoomsOwnOnce() {
        var snapshot = room()
        snapshot.scenes = [RoomScene(id: "s1", name: "Bedtime", kind: .sleep)]
        snapshot.homeScenes = [RoomScene(id: "s1", name: "Bedtime", kind: .sleep),
                               RoomScene(id: "s2", name: "Vacuum", kind: .other),
                               RoomScene(id: "s3", name: "Leave", kind: .leave)]
        let arranged = RoomArrangement.arrange(snapshot, RoomChoices(pinnedSceneIDs: ["s1", "s2"]))
        #expect(arranged.scenes.map(\.id) == ["s1", "s2"])
    }

    // MARK: A14 Sample home

    @Test func theSampleHomeShowsEveryCase() throws {
        let sample = SampleHomeStore.bedroom()
        // As the sample starts (31): the wall switch's fan side shown as a fan, its relay hidden.
        let choices = SampleHomeStore.sampleChoices
        let arranged = RoomArrangement.arrange(sample, choices)
        #expect(arranged.lights.map(\.name) == ["Ceiling Light", "Lamps", "Closet Light", "Bedside Lamp", "Reading Light", "Night Light"])
        #expect(arranged.lights.last?.reachable == false)
        #expect(arranged.air.map(\.name) == ["Ceiling Fan", "Purifier", "Humidifier"])
        #expect(arranged.media.map(\.name) == ["TV"])
        #expect(arranged.media.first?.subtitle == "HomePods")
        #expect(arranged.hidden.map(\.name) == ["Dual Relay", "Wall Switch"])
        #expect(arranged.sensors.map(\.kind) == [.occupancy, .airQuality, .lightLevel])
        #expect(arranged.scenes.map(\.name) == ["Bedtime", "Good Morning", "Reading", "Vacuum"])
        // The humidifier's Night Light keeps its row but is out of Room Lights (22), so it has no dot.
        #expect(RoomLightsLogic.dots(arranged.lights, SavedState()) == [false, true, true, true, true])

        // The Vacuum scene shows the vacuum symbol through the stored choice alone (C3).
        let vacuum = try #require(arranged.scenes.first { $0.name == "Vacuum" })
        #expect(vacuum.systemImage(isVacuum: choices.isVacuum(vacuum.id)) == "robotic.vacuum.fill")
        #expect(arranged.scenes.filter { choices.isVacuum($0.id) }.map(\.name) == ["Vacuum"])
        #expect(AutomationLogic.toPause(sample.automations).count == 9)
        #expect(sample.automations.filter(\.alsoElsewhere).map(\.name) == ["Lights Out"])
    }

    // MARK: C6 Accessory choices

    @Test func everyChannelOfARelayHasARow() {
        let rows = RoomArrangement.channelRows([relay, lamp("a")])
        #expect(rows.map(\.id) == ["relay.light", "relay.fan"])
        #expect(rows.allSatisfy { $0.sourceAccessoryIDs == ["relay"] })
        #expect(rows.map(\.roomLightByDefault) == [true, false])
    }
}
