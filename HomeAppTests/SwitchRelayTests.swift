import Foundation
import SwiftData
import Testing
import UIKit
@testable import HomeApp

/// 31 - Combine a Wall Switch With Its Relay: Add Relay…, the relay out of every row, its page,
/// Show As, a light group's member rows, a device's Automations, and the sample home.
@MainActor
struct SwitchRelayTests {
    /// A two-channel wall switch whose channels are lights with only On.
    private var wallSwitch: Device {
        Device(id: "switch", name: "Wall Switch", kind: .light, reachable: true, unreachableSince: nil,
               channels: [Channel(id: "sw.light", name: "Ceiling Light", isOn: true, level: nil, canBeFan: true),
                          Channel(id: "sw.fan", name: "Ceiling Fan", isOn: false, level: nil, canBeFan: true)])
    }

    /// The two-channel relay it drives: the same shape.
    private var relay: Device {
        Device(id: "relay", name: "Dual Relay", kind: .light, reachable: true, unreachableSince: nil,
               channels: [Channel(id: "relay.light", name: "Ceiling Light Relay", isOn: true, level: nil, canBeFan: true),
                          Channel(id: "relay.fan", name: "Ceiling Fan Relay", isOn: false, level: nil, canBeFan: true)])
    }

    private func lamp(_ id: String, on: Bool = true) -> Device {
        Device(id: id, name: id.capitalized, kind: .light, reachable: true, unreachableSince: nil,
               channels: [Channel(id: "\(id).c", name: id.capitalized, isOn: on, level: 60)])
    }

    /// A plug: an outlet channel, listed with the lights but not a room light by default.
    private var plug: Device {
        Device(id: "plug", name: "Plug", kind: .outlet, reachable: true, unreachableSince: nil,
               channels: [Channel(id: "plug.c", name: "Plug", isOn: true, level: nil, canBeFan: true, lightByDefault: false)],
               roomLightByDefault: false)
    }

    private func sample(automations: [RoomAutomation] = [], watching: [RoomAutomation] = []) -> RoomSnapshot {
        RoomSnapshot(id: "room", name: "Room", sensors: [], scenes: [], lights: [wallSwitch, relay, lamp("left"), lamp("right"), plug],
                     air: [], media: [],
                     fixtures: [RoomFixture(id: "plug.c", name: "Plug", kind: .outlet, reachable: true, state: 1, target: 1,
                                            writable: true)],
                     lightGroups: [LightGroup(id: "lamps", name: "Lamps", channelIDs: ["left.c", "right.c"])],
                     automations: automations, watchingAutomations: watching)
    }

    private let paired = RoomChoices(relays: ["sw.light": "relay.light", "sw.fan": "relay.fan"])

    private func row(_ arranged: ArrangedRoom, _ channelID: String) -> Device? {
        (arranged.lights + arranged.air + arranged.switches).first { $0.channels.map(\.id) == [channelID] }
    }

    // MARK: A1 Add Relay…

    @Test func addRelayIsOfferedForOnOffChannelsWithNoRelay() throws {
        let room = sample()
        let arranged = RoomArrangement.arrange(room, RoomChoices())
        let switchLight = try #require(row(arranged, "sw.light"))
        let plugRow = try #require(row(arranged, "plug.c"))
        let group = try #require(arranged.lights.first { $0.id == "lamps" })
        #expect(RoomArrangement.offersAddRelay(switchLight, in: room, choices: RoomChoices()))
        #expect(RoomArrangement.offersAddRelay(plugRow, in: room, choices: RoomChoices()))
        // Not for a dimmable light, nor a group.
        #expect(!RoomArrangement.offersAddRelay(group, in: room, choices: RoomChoices()))
        #expect(!RoomArrangement.offersAddRelay(Device.groupMember(group.channels[0], reachable: true), in: room,
                                                choices: RoomChoices()))
        // Not once it has one.
        #expect(!RoomArrangement.offersAddRelay(switchLight, in: room, choices: paired))
    }

    @Test func addRelayListsOnlyTheRoomsOtherOnOffChannelsThatArentRelays() throws {
        let room = sample()
        let switchLight = try #require(row(RoomArrangement.arrange(room, RoomChoices()), "sw.light"))
        let all = RoomArrangement.relayCandidates(for: switchLight, in: room, choices: RoomChoices())
        #expect(all.map(\.id) == ["sw.fan", "relay.light", "relay.fan", "plug.c"])
        #expect(all.map(\.accessoryName) == ["Wall Switch", "Dual Relay", "Dual Relay", "Plug"])
        // A hidden relay is still offered: a relay is often hidden before it's added.
        let hidden = RoomChoices(hiddenChannelIDs: ["relay.light"])
        #expect(RoomArrangement.relayCandidates(for: switchLight, in: room, choices: hidden).map(\.id).contains("relay.light"))
        // Once the fan side has its relay, neither the fan side nor its relay is offered.
        let fanPaired = RoomChoices(relays: ["sw.fan": "relay.fan"])
        #expect(RoomArrangement.relayCandidates(for: switchLight, in: room, choices: fanPaired).map(\.id)
                == ["relay.light", "plug.c"])
    }

    @Test func pickingARelayMovesItIntoTheSwitchsPopover() throws {
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        RoomLightsEditing.setRelay("relay.light", for: "sw.light", roomID: "room", existing: nil, in: context)
        let saved = try #require(context.fetch(FetchDescriptor<RoomLights>()).first)
        #expect(saved.relayPairs == ["sw.light relay.light"])
        let choices = RoomLightsEditing.choices(of: saved)
        #expect(choices.relays == ["sw.light": "relay.light"])

        let room = sample()
        let arranged = RoomArrangement.arrange(room, choices)
        #expect(row(arranged, "relay.light") == nil)
        let switchLight = try #require(row(arranged, "sw.light"))
        let relayRow = try #require(RoomArrangement.relay(of: switchLight, in: room, choices: choices))
        #expect(relayRow.channels.map(\.id) == ["relay.light"] && relayRow.name == "Ceiling Light Relay")

        // Picking it for the other side moves the pair: a channel is in one pair at most.
        RoomLightsEditing.setRelay("relay.light", for: "sw.fan", roomID: "room", existing: saved, in: context)
        #expect(saved.relayPairs == ["sw.fan relay.light"])
    }

    // MARK: A2 The relay is in no row, count, All Off, room lights or Hidden Devices

    @Test func theRelayIsInNoRowCountOrAllOff() throws {
        // Hidden before it was added, and shown as a fan: still nowhere.
        var choices = paired
        choices.hiddenChannelIDs = ["relay.light"]
        choices.fanChannelIDs = ["relay.fan", "sw.fan"]
        let room = sample()
        let arranged = RoomArrangement.arrange(room, choices)
        let relayIDs: Set<String> = ["relay.light", "relay.fan"]
        let shown = (arranged.lights + arranged.air + arranged.switches + arranged.media).flatMap { $0.channels.map(\.id) }
        #expect(relayIDs.isDisjoint(with: shown))
        #expect(arranged.hidden.isEmpty, "not under Hidden Devices")
        #expect(!RoomArrangement.fixtures(in: room, arranged: arranged, choices: choices, saved: SavedState())
            .contains { relayIDs.contains($0.id) })
        // The Lights button's count and All Off see only the switch.
        let lights = RoomQuickLights(lights: arranged.lights, saved: SavedState(), sources: room.lights)
        let off = RoomLightsLogic.turnOff(arranged.lights, SavedState())
        #expect(relayIDs.isDisjoint(with: off.map(\.channelID)))
        #expect(off.map(\.channelID).contains("sw.light"))
        #expect(relayIDs.isDisjoint(with: RoomLightsLogic.included(arranged.lights, SavedState()).flatMap { $0.channels.map(\.id) }))
        #expect(lights.status != .unavailable)
    }

    @Test func theDevicesRowIsTheSwitchsAndWritesOnlyTheSwitch() throws {
        let arranged = RoomArrangement.arrange(sample(), paired)
        let switchLight = try #require(row(arranged, "sw.light"))
        #expect(switchLight.id == "sw.light" && switchLight.name == "Ceiling Light")
        #expect(switchLight.channels.map(\.id) == ["sw.light"])
        #expect(switchLight.valueText == "On")
        // The switch is on and the relay off: the row says the switch's state.
        var room = sample()
        room.lights[1].channels[0].isOn = false
        let mismatched = try #require(row(RoomArrangement.arrange(room, paired), "sw.light"))
        #expect(mismatched.isOn)
        #expect(DeviceWrites.power(false, switchLight.channels).map(\.channelID) == ["sw.light"])
    }

    // MARK: A3 Relay page and Remove Relay

    @Test func theRelaysRowWritesOnlyTheRelay() throws {
        let room = sample()
        let switchFan = try #require(row(RoomArrangement.arrange(room, paired), "sw.fan"))
        let relayRow = try #require(RoomArrangement.relay(of: switchFan, in: room, choices: paired))
        #expect(DeviceWrites.power(true, relayRow.channels) == [ChannelWrite(channelID: "relay.fan", on: true, level: nil)])
        // Its plain state, with no warning when it disagrees with the switch.
        #expect(relayRow.plainState == "Off")
    }

    @Test func removeRelayBringsItBackAsItWas() throws {
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let icons = LightIcons(defaults: nil)
        let room = sample()
        // Before: the relay's fan side was shown as a fan, with its own icon.
        RoomLightsEditing.setShownAs("relay.fan", .fan, roomID: "room", existing: nil, in: context)
        let saved = try #require(context.fetch(FetchDescriptor<RoomLights>()).first)
        let before = try #require(row(RoomArrangement.arrange(room, RoomLightsEditing.choices(of: saved)), "relay.fan"))
        #expect(before.kind == .fan)
        icons.set("fan.ceiling.fill", for: before)

        RoomLightsEditing.setRelay("relay.fan", for: "sw.fan", roomID: "room", existing: saved, in: context)
        #expect(row(RoomArrangement.arrange(room, RoomLightsEditing.choices(of: saved)), "relay.fan") == nil)

        RoomLightsEditing.setRelay(nil, for: "sw.fan", roomID: "room", existing: saved, in: context)
        #expect(saved.relayPairs.isEmpty)
        let after = try #require(row(RoomArrangement.arrange(room, RoomLightsEditing.choices(of: saved)), "relay.fan"))
        #expect(after == before)
        #expect(icons.symbol(for: after) == "fan.ceiling.fill")
        #expect(saved.fanChannelIDs == ["relay.fan"])
    }

    @Test func aPairWhoseSwitchLeftTheRoomDoesNothing() {
        var room = sample()
        room.lights.removeFirst()
        let arranged = RoomArrangement.arrange(room, paired)
        #expect(row(arranged, "relay.light") != nil && row(arranged, "relay.fan") != nil)
    }

    // MARK: A4 Show As

    @Test func showAsIsOfferedForOnOffLightsSwitchesAndOutlets() throws {
        let arranged = RoomArrangement.arrange(sample(), RoomChoices())
        #expect(RoomArrangement.offersShowAs(try #require(row(arranged, "sw.light"))))
        #expect(RoomArrangement.offersShowAs(try #require(row(arranged, "plug.c"))))
        let lampRow = Device.groupMember(Channel(id: "x", name: "Lamp", isOn: true, level: 40), reachable: true)
        #expect(!RoomArrangement.offersShowAs(lampRow), "not a dimmable light")
        #expect(!RoomArrangement.offersShowAs(try #require(arranged.lights.first { $0.id == "lamps" })), "not a group")
        let marked = Device(id: "vent", name: "Vent", kind: .fan, reachable: true, unreachableSince: nil,
                            channels: [Channel(id: "vent.c", name: "Vent", isOn: true, canBeFan: true, fanByAssociation: true)])
        #expect(!RoomArrangement.offersShowAs(marked), "not one HomeKit marks as a fan")
    }

    @Test func showAsMovesTheDeviceToLightsAirOrTheOutlets() throws {
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let room = sample()
        RoomLightsEditing.setRelay("relay.fan", for: "sw.fan", roomID: "room", existing: nil, in: context)
        let saved = try #require(context.fetch(FetchDescriptor<RoomLights>()).first)
        func arranged() -> ArrangedRoom { RoomArrangement.arrange(room, RoomLightsEditing.choices(of: saved)) }

        #expect(arranged().lights.contains { $0.id == "sw.fan" })

        // Fan: on Air, power only, with the switch's other side as its light (18b's toggle).
        RoomLightsEditing.setShownAs("sw.fan", .fan, roomID: "room", existing: saved, in: context)
        let fan = try #require(arranged().air.first { $0.id == "sw.fan" })
        #expect(fan.kind == .fan && fan.channels.first?.fan == nil && fan.channels.first?.level == nil)
        let found = FanLight.light(for: fan, lights: arranged().lights, sources: room.lights,
                                   choices: RoomLightsEditing.choices(of: saved))
        #expect(found.light?.channels.map(\.id) == ["sw.light"])
        #expect(RoomArrangement.relay(of: fan, in: room, choices: RoomLightsEditing.choices(of: saved))?.channels.map(\.id)
                == ["relay.fan"])

        // Switch: a squircle with the outlets, out of the room's lights and All Off.
        RoomLightsEditing.setShownAs("sw.fan", .powerSwitch, roomID: "room", existing: saved, in: context)
        #expect(saved.fanChannelIDs.isEmpty && saved.switchChannelIDs == ["sw.fan"])
        let switched = arranged()
        let switchRow = try #require(switched.switches.first)
        #expect(switchRow.kind == .powerSwitch && switchRow.channels.map(\.id) == ["sw.fan"])
        #expect(!switched.lights.contains { $0.id == "sw.fan" } && !switched.air.contains { $0.id == "sw.fan" })
        #expect(DeviceInventory.shortcuts(in: switched).contains { $0.id == "sw.fan" })
        #expect(!RoomLightsLogic.turnOff(switched.lights, SavedState()).contains { $0.channelID == "sw.fan" })
        #expect(!RoomLightsLogic.included(switched.lights, SavedState()).contains { $0.id == "sw.fan" })

        // Light: back in Lights.
        RoomLightsEditing.setShownAs("sw.fan", .light, roomID: "room", existing: saved, in: context)
        #expect(saved.fanChannelIDs.isEmpty && saved.switchChannelIDs.isEmpty)
        #expect(arranged().lights.contains { $0.id == "sw.fan" })
    }

    @Test func anOutletShownAsASwitchIsOneSquircle() {
        let arranged = RoomArrangement.arrange(sample(), RoomChoices(switchChannelIDs: ["plug.c"]))
        #expect(arranged.switches.map(\.id) == ["plug"])
        // Its outlet fixture isn't a second squircle.
        #expect(RoomArrangement.fixtures(in: sample(), arranged: arranged, choices: RoomChoices(switchChannelIDs: ["plug.c"]),
                                         saved: SavedState()).isEmpty)
    }

    // MARK: A5 Light group popover

    @Test func aGroupsMembersEachWriteOnlyThemselves() throws {
        let arranged = RoomArrangement.arrange(sample(), RoomChoices())
        let group = try #require(arranged.lights.first { $0.id == "lamps" })
        #expect(group.channels.map(\.id) == ["left.c", "right.c"])
        for member in group.channels {
            #expect(DeviceWrites.power(false, [member]) == [ChannelWrite(channelID: member.id, on: false, level: nil)])
        }
        #expect(DeviceWrites.power(true, group.channels).map(\.channelID) == ["left.c", "right.c"])
    }

    // MARK: A6 Automations ›

    private func automation(_ id: String, uses: Set<String> = [], acts: [String] = []) -> RoomAutomation {
        RoomAutomation(id: id, name: id.capitalized, isEnabled: true, group: .other, whenText: nil,
                       actions: acts.map { AutomationAction(channelID: $0, targetName: $0) }, usedChannelIDs: uses)
    }

    @Test func automationsListExactlyThoseUsingTheDeviceOrItsRelay() throws {
        let room = sample(automations: [automation("motion", acts: ["relay.fan"]),
                                      automation("bedtime", acts: ["sw.light", "left.c"]),
                                      automation("condition", uses: ["sw.fan"], acts: ["left.c"]),
                                      automation("lamps", acts: ["left.c"])],
                        watching: [automation("elsewhere", uses: ["relay.fan"])])
        let fan = try #require(row(RoomArrangement.arrange(room, paired), "sw.fan"))
        let relayRow = RoomArrangement.relay(of: fan, in: room, choices: paired)
        let ids = DeviceAutomations.channelIDs(of: fan, relay: relayRow)
        #expect(ids == ["sw.fan", "relay.fan"])
        #expect(DeviceAutomations.using(ids, in: room).map(\.id) == ["condition", "elsewhere", "motion"])
        // A group lists what uses any member.
        let group = try #require(RoomArrangement.arrange(room, paired).lights.first { $0.id == "lamps" })
        #expect(DeviceAutomations.using(DeviceAutomations.channelIDs(of: group, relay: nil), in: room).map(\.id)
                == ["bedtime", "condition", "lamps"])
    }

    @Test func automationSwitchesWorkAndCombiningChangesNothingInHomeKit() async throws {
        let container = HomeData.container(inMemory: true)
        let store = FakeHomeStore(automations: [automation("motion", acts: ["relay.fan"])])
        store.room?.lights = sample().lights
        let context = DeviceRoomContext.make(room: try #require(store.room), existing: nil, store: store,
                                             writes: RoomLightWrites(defaults: nil), context: container.mainContext)
        await context.setEnabled(false, "motion")
        #expect(store.room?.automations.first?.isEnabled == false)
        #expect(store.asked == ["motion"])

        context.setRelay("relay.fan", "sw.fan")
        let saved = try #require(container.mainContext.fetch(FetchDescriptor<RoomLights>()).first)
        #expect(saved.relayPairs == ["sw.fan relay.fan"])
        context.setRelay(nil, "sw.fan")
        // Only the switch was asked of HomeKit: adding and removing a relay writes nothing there.
        #expect(store.asked == ["motion"])
        #expect(store.room?.automations.map(\.isEnabled) == [false])
        #expect(saved.relayPairs.isEmpty && saved.hiddenChannelIDs.isEmpty && saved.fanChannelIDs.isEmpty)
    }

    // MARK: A8 Sample home

    @Test func theSampleBedroomHasTheSameShape() throws {
        let bedroom = SampleHomeStore.bedroom()
        let before = RoomArrangement.arrange(bedroom, SampleHomeStore.sampleChoices)
        #expect(before.air.first?.name == "Ceiling Fan" && before.air.first?.channels.map(\.id) == [SampleHomeStore.ceilingFanID])
        #expect(before.hidden.map(\.name) == ["Dual Relay", "Wall Switch"])

        var relays = SampleHomeStore.sampleChoices
        relays.relays = RelayPairs.decode(SampleHomeStore.sampleRelayPairs)
        relays.hiddenChannelIDs.subtract(SampleHomeStore.sampleRelayChannelIDs)
        let arranged = RoomArrangement.arrange(bedroom, relays)
        // Two devices where there were four; the relays are nowhere, not even Hidden Devices.
        #expect(arranged.hidden.map(\.name) == ["Wall Switch"])
        let shown = (arranged.lights + arranged.air).flatMap { $0.channels.map(\.id) }
        #expect(!shown.contains(SampleHomeStore.ceilingLightRelayID) && !shown.contains(SampleHomeStore.ceilingFanRelayID))
        let fan = try #require(arranged.air.first { $0.name == "Ceiling Fan" })
        #expect(fan.kind == .fan)
        #expect(RoomArrangement.relay(of: fan, in: bedroom, choices: relays)?.name == "Ceiling Fan Relay")
        // The motion automation sets the relay, so it's on the fan's Automations page.
        let automations = DeviceAutomations.using(
            DeviceAutomations.channelIDs(of: fan, relay: RoomArrangement.relay(of: fan, in: bedroom, choices: relays)), in: bedroom)
        #expect(automations.map(\.name) == ["Daytime Arrival"])
        // The fan's light is the switch's other side.
        let light = FanLight.light(for: fan, lights: arranged.lights, sources: bedroom.lights, choices: relays)
        #expect(light.light?.name == "Ceiling Light")
    }

    @Test func switchAndRelayIconsAreInTheSDK() {
        for symbol in LightIcons.plugOptions + [Device.switchSymbol, Device.relaySymbol, ShownAs.fan.systemImage,
                                                  ShownAs.light.systemImage, "square.on.circle", "plus.circle", "minus.circle"] {
            #expect(UIImage(systemName: symbol) != nil, "\(symbol)")
        }
        #expect(LightIcons.canChoose(.powerSwitch))
        #expect(LightIcons.options(for: .powerSwitch) == LightIcons.plugOptions)
    }

    @Test func everyFixtureAndThermostatPopoverFindsItsAutomations() throws {
        var room = sample(automations: [automation("lock up", acts: ["lock"]), automation("warm", uses: ["thermostat"]),
                                        automation("plug", acts: ["plug.c"])])
        room.fixtures.append(RoomFixture(id: "lock", name: "Front Door", kind: .lock, reachable: true, state: 1, target: 1,
                                         writable: true))
        let context = DeviceRoomContext(room: room, choices: RoomChoices(), write: { _ in }, setEnabled: { _, _ in },
                                        setShownAs: { _, _ in }, setRelay: { _, _ in })
        // A lock or thermostat: a stand-in that only names its service, so Automations › and nothing else.
        let lock = context.device(service: "lock", name: "Front Door")
        #expect(context.automations(of: lock).map(\.id) == ["lock up"])
        #expect(!RoomArrangement.offersShowAs(lock) && !RoomArrangement.offersAddRelay(lock, in: room, choices: RoomChoices()))
        #expect(context.automations(of: context.device(service: "thermostat", name: "Thermostat")).map(\.id) == ["warm"])
        // An outlet's squircle is its row in Lights, so it offers Show As and Add Relay as that row does.
        let plug = context.device(service: "plug.c", name: "Plug")
        #expect(plug.kind == .outlet && RoomArrangement.offersShowAs(plug))
        #expect(RoomArrangement.offersAddRelay(plug, in: room, choices: RoomChoices()))
        #expect(context.automations(of: plug).map(\.id) == ["plug"])
    }

    @Test func anIconFromAnotherKindShowsTheKindsDefaultAndIsKept() throws {
        let icons = LightIcons(defaults: nil)
        let light = try #require(row(RoomArrangement.arrange(sample(), RoomChoices()), "sw.fan"))
        // Not one of the plugs' icons, which a switch takes too (37).
        icons.set("chandelier.fill", for: light)
        let switched = try #require(RoomArrangement.arrange(sample(), RoomChoices(switchChannelIDs: ["sw.fan"])).switches.first)
        #expect(icons.symbol(for: switched) == Device.switchSymbol)
        #expect(icons.chosen(for: switched) == nil)
        #expect(icons.symbol(channelID: "sw.fan", kind: .powerSwitch, default: Device.switchSymbol) == Device.switchSymbol)
        // Shown as a light again, the stored choice is back.
        #expect(icons.symbol(for: light) == "chandelier.fill")
        icons.set("power", for: switched)
        #expect(icons.symbol(for: switched) == "power")
    }

    @Test func showAsIconsTakeTheirKindsColor() {
        #expect(ShownAs.light.color == Theme.light && ShownAs.fan.color == Theme.air && ShownAs.powerSwitch.color == Theme.switchInk)
    }

    @Test func relayPairsSkipMalformedEntries() {
        #expect(RelayPairs.decode(["a b", "c", "d d", "e  f", ""]) == ["a": "b", "e": "f"])
        #expect(RelayPairs.encode(switchID: "a", relayID: "b") == "a b")
    }
}
