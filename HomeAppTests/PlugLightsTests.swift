import Foundation
import Testing
@testable import HomeApp

/// F62 - Plugs Shown as Lights or Fans in Suggestions, against made-up homes only.
@MainActor
struct PlugLightsTests {
    typealias Den = BedroomTemplateTests.Den
    typealias Sample = SampleBedroom

    /// How Apple Home has the plug: as a light, or as an outlet that may power anything.
    private static func plug(_ id: String, _ name: String, isLight: Bool = true, kind: Device.Kind = .outlet) -> Device {
        Device(id: id + "-device", name: name, kind: kind, reachable: true, unreachableSince: nil,
               channels: [Channel(id: id, name: name, isOn: false, level: nil, canBeFan: true, lightByDefault: isLight, hardware: kind == .outlet ? .plug : nil)])
    }

    private static func fixture(_ id: String) -> RoomFixture {
        RoomFixture(id: id, name: id, kind: .outlet, reachable: true, state: 0, target: 0, writable: true)
    }

    /// The bedroom with its Floor Lamp on a plug. Only Bedtime turns it on, and Vacant is one automation, which turns
    /// everything else off.
    private func den(isLight: Bool = true, vacantHasIt: Bool = false) -> Den {
        let den = Den { drafts in
            drafts.removeAll { $0.triggerID == Sample.lampOff }
            for index in drafts.indices {
                if drafts[index].triggerID == Sample.occupied { drafts[index].steps.removeAll { $0.channelID == Sample.lamp } }
                if drafts[index].triggerID == Sample.vacant {
                    drafts[index].steps = ([Sample.strip, Sample.ceiling, Sample.fan, Sample.glow] + (vacantHasIt ? [Sample.lamp] : [])).map { .init(channelID: $0, on: false) }
                        + [.init(channelID: Sample.purifier, on: true, mode: .auto), .init(channelID: Sample.humidifier, on: false)]
                }
            }
        }
        den.home.room?.lights[0] = Self.plug(Sample.lamp, "Floor Lamp", isLight: isLight)
        if !isLight { den.home.room?.fixtures = [Self.fixture(Sample.lamp)] }
        return den
    }

    private func offered(_ den: Den) -> [String] { den.rows.first { $0.row == .oneVacant }?.lights.map(\.id) ?? [] }

    // MARK: A light (P1, P2)

    @Test func aPlugAppleHomeHasAsALightIsOfferedToVacant() async throws {
        let den = den()
        #expect(offered(den) == [Sample.lamp])
        let plan = try den.plan(.oneVacant)
        #expect(plan.lights.map(\.text) == ["Floor Lamp off"] && plan.lights[0].isIncluded && plan.lights[0].level == nil)
        await den.make(plan)
        #expect(den.home[Sample.vacant]?.draft.steps.contains(.init(channelID: Sample.lamp, on: false)) == true)
        #expect(!den.has(.oneVacant))
    }

    @Test func thereIsNoRowOnceVacantHasIt() { #expect(offered(den(vacantHasIt: true)).isEmpty) }

    @Test func aDismissedOneStaysDismissed() throws {
        let den = den()
        den.standard.dismiss(try den.plan(.oneVacant))
        #expect(!den.has(.oneVacant))
    }

    /// Only Bedtime turns it on, so it's a night light, which never comes on for someone coming in.
    @Test func itIsANightLight() throws {
        let read = try #require(den().read())
        #expect(read.nightLights.contains { $0.id == Sample.lamp })
        #expect(!read.comeOnLights.contains { $0.id == Sample.lamp })
    }

    @Test func aPlugAddedToTheRoomsLightsIsOne() throws {
        let den = den(isLight: false)
        den.saved.includedLightIDs = [Sample.lamp + "-device"]
        #expect(offered(den) == [Sample.lamp])
        #expect(try #require(den.read()?.vocabulary.target(Sample.lamp)).shown == .light)
        #expect(try #require(den.read()).nightLights.contains { $0.id == Sample.lamp })
    }

    // MARK: Not a light (P3)

    @Test func aPlainOutletIsNeverOffered() throws {
        let den = den(isLight: false), read = try #require(den.read())
        #expect(!read.lights.contains { $0.id == Sample.lamp } && offered(den).isEmpty)
        #expect(read.vocabulary.target(Sample.lamp)?.shown == .outlet)
        // Nor for what asks without the room's choices, nor one without a fixture.
        den.home.room?.fixtures = []
        let room = try #require(den.home.room)
        #expect(!SuggestionLight.all(in: room, choices: RoomChoices()).contains { $0.id == Sample.lamp })
        #expect(AutomationVocabulary(room: room).target(Sample.lamp)?.shown == .outlet)
    }

    @Test(arguments: [true, false]) func oneShownAsASwitchOrHiddenIsNeverOffered(isSwitch: Bool) throws {
        let den = den()
        if isSwitch { den.shown.switchChannelIDs = [Sample.lamp] } else { den.shown.hiddenChannelIDs = [Sample.lamp] }
        #expect(try #require(den.read()).lights.contains { $0.id == Sample.lamp } == false)
        #expect(!offered(den).contains(Sample.lamp))
    }

    // MARK: A fan (P4)

    /// A plug, whether or not Apple Home has it as a light, and a switch HomeKit lists with the lights.
    @Test(arguments: [(Device.Kind.outlet, false), (.outlet, true), (.light, false)]) func oneShownAsAFanIsAFan(_ kind: Device.Kind, isLight: Bool) throws {
        let den = den(isLight: isLight)
        den.home.room?.lights[0] = Self.plug(Sample.lamp, "Desk Blower", isLight: isLight, kind: kind)
        den.shown.fanChannelIDs = [Sample.lamp]
        let read = try #require(den.read())
        #expect(read.fans.map(\.id).contains(Sample.lamp) && read.fanChannels.contains(Sample.lamp))
        #expect(!read.lights.contains { $0.id == Sample.lamp } && !read.nightLights.contains { $0.id == Sample.lamp })
        let target = try #require(read.vocabulary.target(Sample.lamp))
        #expect(target.shown == .fan && target.styled == .fan && AutomationLabels.symbol(target) == "fan.fill")
        #expect(offered(den) == [Sample.lamp])
    }

    // MARK: What reads the home without the room (P1, P3, P4)

    /// Suggest Changes and its last check before a save go by this.
    private func locking(_ den: Den) throws -> HomeAutomations {
        try #require(den.home.homeAutomations()).locking(in: try #require(den.home.room), den.standard.choices(in: den.roomID), bedtimes: den.bedtimes, shown: den.shown, saved: den.saved)
    }

    @Test func theWholeHomeKnowsThemToo() throws {
        let marked = den(), added = den(isLight: false), plain = den(isLight: false), fan = den(), other = den()
        added.saved.includedLightIDs = [Sample.lamp + "-device"]
        fan.shown.fanChannelIDs = [Sample.lamp]
        other.shown.switchChannelIDs = [Sample.lamp]
        for (den, kind) in [(marked, Device.Kind.light), (added, .light), (plain, .outlet), (fan, .fan), (other, .powerSwitch)] {
            let home = try locking(den), room = try #require(den.home.room)
            #expect(home.nightLights.contains(Sample.lamp) == (kind == .light), "\(kind)")
            #expect(home.vocabulary.target(Sample.lamp)?.shown == kind)
            #expect(RoomArrangement.lightChannelIDs(in: room, choices: den.shown, saved: den.saved).contains(Sample.lamp) == (kind == .light), "\(kind)")
        }
    }

    // MARK: The other rows (P1, P2)

    @Test func itIsAnAccentLight() throws {
        let room = try #require(den().home.room)
        #expect(LightRole.counted(room.lights[0], chosen: [:]) == .secondary)
        #expect(LightRole.why(room.lights[0], isAtBedtime: false) == .plug)
    }

    /// A row that turns it on only does that, as it has no brightness.
    @Test func aRowTurnsItOnWithoutALevel() throws {
        typealias Living = SampleLivingRoom
        let den = try SharedRoomTests.Den { $0.removeAll() }
        den.home.scenes = []
        den.home.room?.televisions = [RoomTelevision(id: "living-tv", name: "Example TV", reachable: true)]
        let index = try #require(den.home.room?.lights.firstIndex { $0.channels.first?.id == Living.lamp })
        den.home.room?.lights[index] = Self.plug(Living.lamp, "Corner Lamp")
        let light = try #require(den.plan(.darkLights).lights.first { $0.id == Living.lamp })
        #expect(light.level == nil && !light.text.contains("%"))
        #expect(try den.plan(.darkLights, StandardTweak(lights: [Living.lamp: true])).new?.steps.first { $0.channelID == Living.lamp } == .init(channelID: Living.lamp, on: true))
    }

    // MARK: A shared room (P5)

    @Test(arguments: [true, false]) func aSharedRoomOffersItToo(isLight: Bool) throws {
        typealias Living = SampleLivingRoom
        let den = try SharedRoomTests.Den { drafts in
            drafts.removeAll { $0.triggerID == Living.stripOff }
            for index in drafts.indices where drafts[index].triggerID == Living.vacant {
                drafts[index].steps = [Living.strip, Living.fan].map { .init(channelID: $0, on: false) }
            }
        }
        let index = try #require(den.home.room?.lights.firstIndex { $0.channels.contains { $0.id == Living.lamp } })
        den.home.room?.lights[index] = Self.plug(Living.lamp, "Corner Lamp", isLight: isLight)
        if !isLight { den.home.room?.fixtures.append(Self.fixture(Living.lamp)) }
        let row = den.read()?.rows().first { $0.row == .oneVacant }
        #expect((row?.lights.contains { $0.id == Living.lamp } ?? false) == isLight)
    }

    // MARK: Its popover and icon (P6)

    private func context(_ room: RoomSnapshot) -> DeviceRoomContext {
        DeviceRoomContext(room: room, choices: RoomChoices(), write: { _ in }, setEnabled: { _, _ in }, setShownAs: { _, _ in }, setRelay: { _, _ in })
    }

    @Test func itsKindCanBePickedAndItKeepsThePlugsIcon() throws {
        let room = try #require(den().home.room), light = context(room)
        #expect(light.pickableKind(of: room.lights[0], role: .setup)?.light == Sample.lamp)
        #expect(AutomationLabels.symbol(try #require(light.vocabulary.target(Sample.lamp))) == Device.outletSymbol)
        let plain = try #require(den(isLight: false).home.room)
        #expect(context(plain).pickableKind(of: plain.lights[0], role: .setup) == nil)
    }

    /// What a lock's or a thermostat's popover stands in with has a plug's kind too.
    @Test func aStandInIsNoLight() throws {
        let room = try #require(den().home.room), stand = context(room).device(service: "door-lock", name: "Lock")
        #expect(!context(room).isLight(stand) && context(room).pickableKind(of: stand, role: .setup) == nil)
    }
}
