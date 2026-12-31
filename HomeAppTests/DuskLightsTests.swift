import Foundation
import Testing
@testable import HomeApp

/// F3m - Turn On Lights at Sunset in Bedrooms (M1 to M9), in a bedroom and a shared room, against a made-up home only.
@MainActor
struct DuskLightsTests {
    typealias Den = BedroomTemplateTests.Den
    typealias Shared = SharedRoomTests.Den
    typealias Sample = SampleBedroom
    typealias Living = SampleLivingRoom
    typealias Condition = AutomationDraft.Condition
    typealias Rule = RoomDayUse.Rule

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static let day = Condition.between(time(6, 30), time(20)), below = Condition.reading(sensorID: "bedroom-lux", above: false, value: 20)
    nonisolated private static let here = Condition.someoneHere(sensorID: "bedroom-occupancy"), off = Condition.television(id: "bedroom-tv", on: false)
    nonisolated private static let open = Condition.contact(sensorID: "bedroom-door", open: true)
    private static let sun = BedroomDay.Sun(rise: time(7, 12), set: time(17, 4))
    private static let once = "It checks once. If the room is still brighter then, the lights stay off."
    private static let ends = "It ends at bedtime, \(SuggestionText.time(time(20))). On days it would check later than that, nothing comes on."

    /// The Bedroom with its lights, air and vacant one each by itself, and a recording that says nothing.
    private static func den(lightSensor: Bool = true, _ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
        var room = Sample.room()
        Sample.split(&room)
        let den = Den(lightSensor: lightSensor) { drafts in
            drafts = room.automations.compactMap(\.draft)
            change(&drafts)
        }
        den.use = RoomDayUse()
        return den
    }
    private static func lights(_ change: @escaping (inout AutomationDraft) -> Void) -> (inout [AutomationDraft]) -> Void {
        { drafts in for index in drafts.indices where drafts[index].triggerID == Sample.lights { change(&drafts[index]) } }
    }
    private static func at(_ offset: Int) -> StandardTweak {
        var tweak = StandardTweak()
        tweak.sunsetOffset = offset
        return tweak
    }
    /// A bedtime of another time.
    private static func bedtime(_ time: TimeOfDay) -> Den {
        den { drafts in for index in drafts.indices where drafts[index].triggerID == Sample.night { drafts[index].start = .time(time) } }
    }
    private func conditions(_ den: Den, _ tweak: StandardTweak = StandardTweak()) throws -> [Condition]? { try den.plan(.dusk, tweak).new?.conditions }
    private func start(_ den: Den, _ tweak: StandardTweak = StandardTweak()) throws -> AutomationDraft.Start? { try den.plan(.dusk, tweak).new?.start }

    // MARK: The row (M1, M9)

    @Test func aBedroomGetsIt() async throws {
        let den = Self.den(), before = den.readings, plan = try den.plan(.dusk)
        #expect(plan.title == "Turn On Lights at Dusk" && plan.closed == "Floor Lamp and Light Strip, if the room is occupied" && plan.isReady && plan.changes.isEmpty)
        #expect(plan.new?.start == .sun(.sunset, offsetMinutes: 0) && plan.sunsetOffset == 0)
        #expect(plan.new?.conditions == [Self.day, Self.here, Self.below])
        #expect(plan.new?.steps == [.init(channelID: Sample.lamp, on: true, level: 50), .init(channelID: Sample.strip, on: true, level: 50)])
        #expect(plan.say == ["At sunset, the Floor Lamp and Light Strip come on if the room is occupied and it’s darker than 20 lux."])
        #expect(plan.notes == [Self.once, Self.ends])
        #expect(AutomationChecks.problems(try #require(plan.new), AutomationVocabulary(room: try #require(den.home.room)), otherNames: []).isEmpty)

        await den.make(plan)
        let made = try #require(den.made)
        #expect(made.name == "Bedroom - At Dusk" && den.read()?.items.first { $0.id == made.id }?.kind == .dusk && !den.has(.dusk))
        #expect(den.day(Self.sun)?.stops.first { $0.part == .sun(.sunset) }?.automations.map(\.id) == [made.id] && !den.parts(Self.sun).contains(.dusk) && den.isWhole(Self.sun))
        await den.undo()
        #expect(den.readings == before && den.has(.dusk))
        den.standard.dismiss(try den.plan(.dusk))
        #expect(!den.has(.dusk) && den.read()?.dismissedRows().contains { $0.row == .dusk } == true)
    }

    @Test func itNeedsTheOneForTheDark() {
        let mixed = Den()
        mixed.use = RoomDayUse()
        #expect(mixed.has(.darkLights) && !mixed.has(.dusk))
        #expect(!Self.den(Self.lights { $0.conditions = [Self.day] }).has(.dusk))
        let stopped = Self.den()
        stopped.home.set(stopped.home.automations.map { var one = $0; if one.id == Sample.lights { one.isEnabled = false }; return one })
        #expect(!stopped.has(.dusk))
    }

    /// It waits for whatever row would change that one, and comes back once that's dismissed.
    @Test func itWaitsForTheOtherRows() throws {
        for lights in [BedroomGoByTheTVTests.Lights.mixed, .accents] {
            let den = BedroomGoByTheTVTests.den(lights)
            den.use = RoomDayUse()
            #expect(den.has(.goByTV) && !den.has(.dusk))
            den.standard.dismiss(try den.plan(.goByTV))
            // With accents alone there's nothing to split (F3.28, B7).
            if lights == .mixed {
                #expect(den.has(.splitLights) && !den.has(.dusk))
                den.standard.dismiss(try den.plan(.splitLights))
            }
            #expect(den.has(.dusk), "\(den.rows.map(\.row))")
        }
        // One by sunset, whose light level row changes it.
        let bySunset = Self.den(Self.lights { $0.conditions = [Self.day, .dark(true)] })
        #expect(bySunset.has(.lightLevel) && !bySunset.has(.dusk))
        bySunset.standard.dismiss(try bySunset.plan(.lightLevel))
        #expect(try conditions(bySunset) == [Self.day, Self.here, Self.below])
    }

    // MARK: No wait (M2)

    @Test func nothingIsClaimedBeforeThereAreEnoughEvenings() throws {
        let den = Self.den(), shared = try Shared()
        func says(_ evenings: RoomDayUse.Evenings?) throws -> [[String]] {
            den.use?.evenings = evenings
            shared.use { $0.evenings = evenings }
            return try [den.plan(.dusk).say, shared.plan(.dusk).say]
        }
        for evenings in [nil, RoomDayUse.Evenings(), .init(recorded: 13, unlit: 12, bySunset: 2)] {
            for say in try says(evenings) { #expect(say.count == 1 && say[0].hasPrefix("At sunset, ") && !say[0].contains("evenings")) }
        }
        for say in try says(.init(recorded: 14, unlit: 8, bySunset: 6)) {
            #expect(say.dropFirst() == ["On 8 of 14 evenings someone was already here as it got dark, and the lights stayed off.", "On 6 of those it was dark enough by sunset for this to help."])
        }
        // A bedroom still has it where the evenings say little, and a shared room doesn't.
        den.use?.evenings = .init(recorded: 14, unlit: 1, bySunset: 1)
        #expect(try den.plan(.dusk).say.last == "On 1 of 14 evenings someone was already here as it got dark, and the lights stayed off.")
        den.use?.evenings = .init(recorded: 20, unlit: 0, bySunset: 0)
        #expect(try den.plan(.dusk).say.count == 1)
        shared.use { $0.evenings = .init(recorded: 20, unlit: 0, bySunset: 0) }
        #expect(!shared.has(.dusk))
        // Until the recording is read nothing says when to check.
        den.use = nil
        #expect(!den.has(.dusk))
        #expect(try !Shared().has(.dusk))
    }

    // MARK: Dark (M3)

    @Test func withoutALightSensorSunsetIsEnough() throws {
        let den = Self.den(lightSensor: false, Self.lights { $0.conditions = [Self.day, .dark(true)] })
        #expect(try conditions(den) == [Self.day, Self.here])
        #expect(try den.plan(.dusk).say == ["At sunset, the Floor Lamp and Light Strip come on if the room is occupied."] && den.plan(.dusk).notes == [Self.ends])
    }

    @Test func itGoesByTheRoomsOwnLevel() throws {
        let own = Condition.reading(sensorID: Sample.lux, above: false, value: 12, orEqual: true)
        #expect(try conditions(Self.den(Self.lights { $0.conditions = [Self.day, own] })) == [Self.day, Self.here, own])
    }

    // MARK: When it checks (M4)

    @Test func itCanCheckLater() async throws {
        let den = Self.den()
        for offset in Rule.duskOffsets { #expect(try start(den, Self.at(offset)) == .sun(.sunset, offsetMinutes: offset)) }
        let plan = try den.plan(.dusk, Self.at(30))
        #expect(plan.closed == "Floor Lamp and Light Strip, 30 min after sunset, if the room is occupied")
        #expect(plan.say == ["30 minutes after sunset, the Floor Lamp and Light Strip come on if the room is occupied and it’s darker than 20 lux."])
        // The line has both the row and what it adds then.
        let day = try #require(den.day(Self.sun))
        #expect(day.addingDusk(after: 30).stops.first { $0.part == .dusk }?.time == Self.time(17, 34) && !day.addingDusk().stops.contains { $0.part == .dusk })
        await den.make(plan)
        #expect(den.day(Self.sun)?.stops.first { $0.part == .dusk }?.time == Self.time(17, 34) && den.isWhole(Self.sun))
    }

    /// On the line it goes past what's there by then, and stays before a bedtime at its minute.
    @Test func laterIsLaterOnTheLine() throws {
        let den = Self.den { $0.append(AutomationDraft(triggerID: "five", name: "Fan", start: .time(Self.time(17, 20)), steps: [.init(channelID: Sample.fan, on: true)])) }
        func parts(_ offset: Int, _ sun: BedroomDay.Sun = Self.sun) -> [BedroomDay.Part] { Array(den.day(sun)?.addingDusk(after: offset).stops(in: .line).map(\.part).drop { $0 != .sun(.sunset) } ?? []) }
        #expect(parts(0) == [.sun(.sunset), .at(17 * 60 + 20), .bedtime] && parts(15) == [.sun(.sunset), .dusk, .at(17 * 60 + 20), .bedtime])
        #expect(parts(30) == [.sun(.sunset), .at(17 * 60 + 20), .dusk, .bedtime])
        #expect(parts(60, .init(rise: Self.time(6), set: Self.time(19))) == [.sun(.sunset), .dusk, .bedtime])
        #expect(parts(60, .init(rise: Self.time(6), set: Self.time(19, 30))) == [.sun(.sunset), .bedtime, .dusk])
    }

    @Test(arguments: [([], 0), ([20, 25], 0), ([20, 25, 5], 30), ([5, 10, 15], 15), ([16, 16, 16], 30), ([10, 20, 40, 50], 30), ([14, 16, 14, 16], 15), ([14, 17, 14, 17], 30), ([50, 55, 55], 60)])
    func itStartsWhenTheRoomGoesDark(_ after: [Int], _ offset: Int) throws {
        let den = Self.den(), shared = try Shared()
        den.use?.darkAfter = after
        shared.use { $0.darkAfter = after }
        #expect(try start(den) == .sun(.sunset, offsetMinutes: offset) && shared.plan(.dusk).new?.start == .sun(.sunset, offsetMinutes: offset))
        // Someone's own choice comes first.
        #expect(try start(den, Self.at(45)) == .sun(.sunset, offsetMinutes: 45))
    }

    /// Whether it was dark by sunset says nothing about a later check.
    @Test func theNumbersFitWhenItChecks() throws {
        let den = Self.den()
        den.use?.evenings = .init(recorded: 14, unlit: 8, bySunset: 6)
        #expect(try den.plan(.dusk).say.count == 3 && den.plan(.dusk, Self.at(30)).say.count == 2)
    }

    // MARK: Bedtime (M5)

    @Test func neverAfterBedtime() throws {
        #expect(try conditions(Self.bedtime(Self.time(21, 30)))?.first == .between(Self.time(6, 30), Self.time(21, 30)))
        // Past midnight is later than any sunset.
        #expect(try conditions(Self.bedtime(Self.time(0, 30)))?.first == .between(Self.time(6, 30), Self.time(0, 30)))
        // An hour after the earliest sunset is this bedtime, so that's never, and at sunset isn't.
        let early = Self.bedtime(Self.time(17)), late = try early.plan(.dusk, Self.at(60))
        #expect(late.problem != nil && !late.isReady)
        #expect(try early.plan(.dusk).isReady && early.plan(.dusk, Self.at(45)).isReady)
        early.use?.darkAfter = [55, 55, 55]
        #expect(!early.has(.dusk))
    }

    /// A shared room has no bedtime, so it has no hours.
    @Test func aSharedRoomHasNoHours() throws {
        let shared = try Shared()
        shared.use()
        #expect(try shared.plan(.dusk).new?.conditions == [.someoneHere(sensorID: Living.sensor), .reading(sensorID: Living.lux, above: false, value: 20)])
        #expect(try shared.plan(.dusk).notes == [Self.once])
    }

    // MARK: What it keeps (M6)

    @Test func itKeepsTheDoorAndTheTV() throws {
        let den = Self.den(Self.lights { $0.conditions += [Self.open, Self.off] })
        den.home.room?.televisions = [Sample.television]
        if var room = den.home.room {
            Sample.addDoor(&room)
            den.home.room = room
        }
        #expect(try conditions(den) == [Self.day, Self.here, Self.below, Self.open, Self.off])
        #expect(try den.plan(.dusk).notes.last == "It runs only if Bedroom Door is open and Example TV is off.")
    }

    /// With a break it's two automations in HomeKit, as any of a bedroom's is, and one here.
    @Test func itKeepsABreak() async throws {
        let den = Self.den(Self.lights { $0.conditions.append(Sample.nap.condition) })
        den.standard.change(den.roomID) { $0.breaks = [Sample.nap] }
        #expect(try conditions(den) == [Self.day, Self.here, Self.below, Sample.nap.condition])
        await den.make(try den.plan(.dusk))
        let made = try #require(den.read()?.items.first { $0.kind == .dusk })
        #expect(made.now.form == BreakForm(labels: [Sample.nap.id: "Nap"]) && den.read()?.breaks().count == 1 && den.read()?.breaks().first?.value.stops == [Sample.lights, made.id])
    }

    @Test(arguments: [Condition.setInHome(index: 0, fingerprint: "sample"), .days([2, 3]), .anyoneHome(true)])
    func noRowWithOneItCantKeep(_ condition: Condition) {
        #expect(!Self.den(Self.lights { $0.conditions.append(condition) }).has(.dusk))
    }

    // MARK: Which lights (M7)

    @Test func neverANightLight() throws {
        let den = Self.den()
        den.standard.setLightRole(.nightLight, of: Sample.strip, in: den.roomID)
        for plan in den.rows where plan.row == .nightLights { den.standard.dismiss(plan) }
        #expect(try den.plan(.dusk).lights.map(\.id) == [Sample.lamp])
    }

    /// The Ceiling Light is its main one, and the two lamps with color are its accents, each in their own.
    private static func accents(tv: Bool = false, _ change: @escaping (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
        let den = BedroomGoByTheTVTests.den(.split, tv: tv, change: change)
        den.use = RoomDayUse()
        return den
    }
    private static func with(_ light: String) -> StandardTweak {
        var tweak = StandardTweak()
        tweak.lights = [light: true]
        return tweak
    }
    nonisolated private static let accentID = "bedroom-accents"
    private static let lamps: [AutomationDraft.Step] = [.init(channelID: Sample.lamp, on: true, level: 50), .init(channelID: Sample.strip, on: true, level: 50)]
    private static let main = AutomationDraft.Step(channelID: Sample.ceiling, on: true, level: 80)

    /// What only bedtime turns on is a night light, so here it turns nothing on.
    private static func notAtBedtime(_ drafts: inout [AutomationDraft]) {
        for index in drafts.indices where drafts[index].triggerID == Sample.night { drafts[index].steps.removeAll { $0.turnsOn == true } }
    }

    @Test func theAccentsArePickedAtAnyLightLevel() async throws {
        let den = Self.accents()
        // How late the room goes dark says nothing about them.
        den.use?.darkAfter = [40, 40, 40]
        let plan = try den.plan(.dusk)
        #expect(plan.title == "Turn On Accent Lights at Dusk" && plan.closed == "Floor Lamp and Light Strip, if the room is occupied" && plan.isReady)
        #expect(plan.new?.start == .sun(.sunset, offsetMinutes: 0) && plan.new?.conditions == [Self.day, Self.here] && plan.new?.steps == Self.lamps)
        #expect(plan.say == ["At sunset, the Floor Lamp and Light Strip come on if the room is occupied."] && plan.notes == [Self.ends])
        #expect(Set(plan.lights.filter(\.isIncluded).map(\.id)) == [Sample.lamp, Sample.strip] && plan.lights.last?.isIncluded == false)
        #expect(plan.lights.contains { $0.id == Sample.ceiling && !$0.isIncluded })
        await den.make(plan)
        #expect(den.made?.name == "Bedroom - At Dusk" && den.made?.draft.steps == Self.lamps && !den.has(.dusk))
    }

    @Test func aMainLightIsOneTapAway() throws {
        let den = Self.accents()
        den.use?.darkAfter = [40, 40, 40]
        let plan = try den.plan(.dusk, Self.with(Sample.ceiling))
        #expect(plan.title == "Turn On Lights at Dusk" && plan.new?.steps == Self.lamps + [Self.main] && plan.new?.conditions == [Self.day, Self.here, Self.below])
        #expect(plan.new?.start == .sun(.sunset, offsetMinutes: 45))
        #expect(plan.notes == ["Main lights go by the light level, so with one in it the accent lights do too.", Self.once, Self.ends])
    }

    /// The TV is only for a main light, and the break and door are the accents' own (M6).
    @Test func theTVIsOnlyForAMainLight() throws {
        let den = Self.accents(tv: true) { drafts in
            for index in drafts.indices where drafts[index].triggerID == Sample.lights { drafts[index].conditions += [Self.open, Self.off] }
        }
        if var room = den.home.room {
            Sample.addDoor(&room)
            den.home.room = room
        }
        #expect(try conditions(den) == [Self.day, Self.here])
        #expect(try conditions(den, Self.with(Sample.ceiling)) == [Self.day, Self.here, Self.below, Self.open, Self.off])
        let own = Self.accents { drafts in for index in drafts.indices where drafts[index].triggerID == Self.accentID { drafts[index].conditions.append(Self.open) } }
        if var room = own.home.room {
            Sample.addDoor(&room)
            own.home.room = room
        }
        #expect(try conditions(own) == [Self.day, Self.here, Self.open])
        // Something theirs waits for that this can't.
        #expect(!Self.accents { drafts in for index in drafts.indices where drafts[index].triggerID == Self.accentID { drafts[index].conditions.append(.days([2])) } }.has(.dusk))
    }

    /// The accents need no Turn On Lights When Dark, nor any automation: then it's the usual level.
    @Test func theAccentsNeedNoOther() throws {
        let alone = Self.accents { $0.removeAll { $0.triggerID == Sample.lights } }
        #expect(try alone.plan(.dusk).new?.steps == Self.lamps && conditions(alone) == [Self.day, Self.here])
        let none = Self.accents { drafts in
            drafts.removeAll { [Sample.lights, Self.accentID].contains($0.triggerID) }
            Self.notAtBedtime(&drafts)
        }
        none.home.scenes = []
        let plan = try none.plan(.dusk)
        #expect(Set(plan.new?.steps.map(\.channelID) ?? []) == [Sample.lamp, Sample.strip] && plan.new?.steps.allSatisfy { $0.turnsOn == true } == true)
        #expect(plan.defaults.isSuperset(of: [Sample.lamp, Sample.strip]))
        // A dimmer that's off reports 0% (F49).
        let index = try #require(none.home.room?.lights.firstIndex { $0.channels.first?.id == Sample.lamp })
        none.home.room?.lights[index].channels[0].level = 0
        none.home.room?.lights[index].channels[0].isOn = false
        func lamp(_ tweak: StandardTweak = StandardTweak()) throws -> Int? { try none.plan(.dusk, tweak).new?.steps.first { $0.channelID == Sample.lamp }?.level }
        // An accent light starts at the template's 50%, whatever the home sets it to (F3.28, B15).
        #expect(try lamp() == 50 && lamp(StandardTweak(levels: [Sample.lamp: 25])) == 25)
        // The room's sensor is all it can't do without.
        none.home.room?.sensors.removeAll { $0.kind.isPresence }
        #expect(!none.has(.dusk))
    }

    /// One that's locked can't be copied, so its main light would lose the TV, the door and the light level.
    @Test func aMainLightInALockedOneIsNotOffered() throws {
        let den = Self.accents { drafts in
            for index in drafts.indices where drafts[index].triggerID == Sample.lights {
                drafts[index].conditions += [.setInHome(index: 0, fingerprint: "sample")]
            }
        }
        let plan = try den.plan(.dusk, Self.with(Sample.ceiling))
        #expect(!plan.lights.contains { $0.id == Sample.ceiling } && plan.new?.steps == Self.lamps && plan.new?.conditions == [Self.day, Self.here])
    }

    /// Bright, or a temperature, is no light level to leave out.
    @Test(arguments: [Condition.reading(sensorID: "bedroom-temperature", above: false, value: 18), .reading(sensorID: "bedroom-lux", above: true, value: 50), .dark(false)])
    func noRowForAReadingItWouldDrop(_ condition: Condition) {
        #expect(!Self.accents { drafts in for index in drafts.indices where drafts[index].triggerID == Self.accentID { drafts[index].conditions.append(condition) } }.has(.dusk))
    }

    /// A Vacant that's made after it still turns every light off.
    @Test func aNewVacantStaysWhole() async throws {
        let den = Self.accents { drafts in
            drafts.removeAll { [Sample.lights, Self.accentID, Sample.vacant, Sample.occupied].contains($0.triggerID) }
            Self.notAtBedtime(&drafts)
        }
        den.home.scenes = []
        func off() -> Set<String> { Set(den.rows.first { $0.row == .oneVacant }?.lights.filter(\.isIncluded).map(\.id) ?? []) }
        let before = off()
        await den.make(try den.plan(.dusk))
        #expect(before.contains(Sample.ceiling) && off() == before)
    }

    /// A door or a break that comes later holds it off as well.
    @Test func aLaterDoorAndBreakCoverIt() async throws {
        let den = Self.accents()
        await den.make(try den.plan(.dusk))
        let id = try #require(den.made?.id), read = try #require(den.read())
        #expect(read.breakChoices().first { $0.id == id }.map { $0.turnsLightsOn && $0.why == nil && $0.when == "At dusk" } == true)
        den.doors.append(.init(id: Sample.door, name: "Bedroom Door", reachable: true))
        let plan = try den.plan(.doorShut)
        #expect(plan.changes.contains { $0.id == id && $0.draft.conditions.contains(Self.open) } && plan.say[0].contains("at dusk"))
        // Someone's own lock stays, and Suggest Changes still leaves it alone.
        #expect(read.items.first { $0.id == id }.map { $0.lock == .locked && $0.hoursLock == .unlocked } == true)
        den.standard.change(den.roomID) { $0.locks[id] = true }
        #expect(try !den.plan(.doorShut).changes.contains { $0.id == id })
    }

    @Test func someonesOwnChoiceComesFirst() throws {
        let den = Self.accents()
        den.standard.setLightRole(.main, of: Sample.strip, in: den.roomID)
        #expect(try den.plan(.dusk).lights.filter(\.isIncluded).map(\.id) == [Sample.lamp])
        den.standard.setLightRole(.secondary, of: Sample.ceiling, in: den.roomID)
        #expect(try Set(den.plan(.dusk).lights.filter(\.isIncluded).map(\.id)) == [Sample.lamp, Sample.ceiling])
    }

    /// What only this turns on still goes off as the room empties.
    @Test func vacantTurnsThemOff() async throws {
        let den = Self.accents { drafts in
            drafts.removeAll { $0.triggerID == Self.accentID }
            Self.notAtBedtime(&drafts)
            for index in drafts.indices where drafts[index].triggerID == Sample.vacant { drafts[index].steps.removeAll { [Sample.lamp, Sample.strip].contains($0.channelID) } }
        }
        den.home.scenes = []
        func off() -> Set<String> { Set(den.rows.first { $0.row == .oneVacant }?.lights.filter(\.isIncluded).map(\.id) ?? []).intersection([Sample.lamp, Sample.strip]) }
        // In a bedroom they go off whatever turns them on (F3.28, B14).
        #expect(off() == [Sample.lamp, Sample.strip])
        await den.make(try den.plan(.dusk))
        #expect(off() == [Sample.lamp, Sample.strip])
        await den.make(try den.plan(.oneVacant))
        let steps = den.home[Sample.vacant]?.draft.steps ?? []
        #expect([Sample.lamp, Sample.strip].allSatisfy { light in steps.contains { $0.channelID == light && $0.on == false } })
    }

    /// The same in a shared room, whatever its evenings say, since accents aren't for the dark only.
    @Test func aSharedRoomsAccents() async throws {
        let den = try await Shared.setUp()
        var room = try #require(den.home.room)
        let light = try #require(room.lights.first { $0.kind == .light && $0.roomLightByDefault }), id = light.channels[0].id
        for index in room.lights.indices { room.lights[index].channels[0].color = nil }
        den.home.room = room
        for one in room.lights { den.standard.setLightRole(one.id == light.id ? .secondary : .main, of: one.channels[0].id, in: den.roomID) }
        den.use { $0.evenings = .init(recorded: 20, unlit: 0, bySunset: 0) }
        for row in [StandardRow.splitLights, .goByTV] where den.has(row) { den.standard.dismiss(try den.plan(row)) }
        let plan = try den.plan(.dusk)
        #expect(plan.title == "Turn On Accent Lights at Dusk" && plan.new?.conditions == [.someoneHere(sensorID: Living.sensor)] && plan.new?.steps.map(\.channelID) == [id])
        #expect(plan.notes.isEmpty && plan.say.count == 1)
    }

    @Test func devicesCanBeLeftOut() throws {
        var tweak = StandardTweak()
        tweak.lights = [Sample.lamp: false]
        #expect(try Self.den().plan(.dusk, tweak).new?.steps == [.init(channelID: Sample.strip, on: true, level: 50)])
        tweak.lights[Sample.strip] = false
        #expect(try !Self.den().plan(.dusk, tweak).isReady)
    }

    // MARK: Not twice (M8)

    @Test(arguments: [-60, 0, 25]) func notBesideOneThatDoesThis(_ offset: Int) throws {
        func other(_ channel: String, on: Bool = true, enabled: Bool = true) -> Den {
            let den = Self.den { $0.append(AutomationDraft(triggerID: "own", name: "Lamps at Sunset", start: .sun(.sunset, offsetMinutes: offset), steps: [.init(channelID: channel, on: on)])) }
            den.home.set(den.home.automations.map { var one = $0; if one.id == "own" { one.isEnabled = enabled }; return one })
            return den
        }
        #expect(!other(Sample.glow).has(.dusk) && !other(Sample.lamp).has(.dusk))
        #expect(other(Sample.lamp, on: false).has(.dusk) && other(Sample.fan).has(.dusk) && other(Sample.lamp, enabled: false).has(.dusk))
    }

    // MARK: Afterwards (M9)

    @Test(arguments: [AutomationDraft.Start.sun(.sunset, offsetMinutes: 45), .sun(.sunset, offsetMinutes: -30), .time(TimeOfDay(hour: 18, minute: 0))])
    func anotherStartKeepsItThat(_ start: AutomationDraft.Start) async throws {
        let den = Self.den(), shared = try Shared()
        shared.use()
        await den.make(try den.plan(.dusk))
        await shared.make(try shared.plan(.dusk))
        for (home, read, standard) in [(den.home, den.read, den.standard), (shared.home, shared.read, shared.standard)] {
            home.set(home.automations.map { var one = $0; if one.id.hasPrefix("made-") { one.draft.start = start }; return one })
            let room = try #require(read()), made = try #require(room.items.first { $0.id.hasPrefix("made-") })
            #expect(made.kind == .dusk && room.timelineName(made) == "Lights at Dusk" && !room.rows().contains { $0.row == .dusk })
            // By its name alone, as on another device.
            #expect(StandardKind.of(made.id, made.draft, in: room.room.name, known: [:]) == .dusk)
            #expect(standard.choices(in: room.room.id).standard[made.id] == .dusk)
        }
    }

    /// The other rows are what they were, with it there and without: only itself comes and goes.
    @Test func theOtherRowsStay() async throws {
        let den = Self.den()
        den.use = nil
        let without = den.rows
        den.use = RoomDayUse()
        #expect(den.rows.filter { $0.row != .dusk } == without && den.has(.dusk))
        await den.make(try den.plan(.dusk))
        #expect(den.rows == without, "\(den.rows.map(\.row))")

        let shared = try await Shared.setUp()
        // Without one, Match the Template would list the new one's levels too (F3.30).
        shared.home.room?.televisions = [RoomTelevision(id: "living-tv", name: "Example TV", reachable: true)]
        shared.use { $0.evenings = .init(recorded: 14) }
        let rows = try #require(shared.read()).rows()
        shared.use { $0.evenings = nil }
        let now = try #require(shared.read()).rows()
        #expect(now.filter { $0.row != .dusk } == rows && now.count == rows.count + 1)
        await shared.make(try shared.plan(.dusk))
        #expect(shared.read()?.rows() == rows)
    }

    /// A new device is asked about beside it (H12).
    @Test func aNewDeviceDoesntWaitForIt() {
        let den = Self.den { drafts in for index in drafts.indices where drafts[index].triggerID == Sample.vacant { drafts[index].steps.append(.init(channelID: Sample.humidifier, on: false)) } }
        func adds() -> [StandardRow] { den.rows.map(\.row).filter { if case .add = $0 { true } else { false } } }
        den.standard.change(den.roomID) { choices in
            choices.known = den.home.room.map(StandardRoom.deviceIDs)?.filter { !$0.hasPrefix(Sample.humidifier) }
            choices.knownSince = .distantPast
        }
        den.home.set(den.home.automations.map { var one = $0; one.draft.steps.removeAll { $0.channelID == Sample.humidifier }; return one })
        den.home.scenes = []
        let now = adds(), hasDusk = den.has(.dusk)
        den.use = nil
        #expect(hasDusk && !now.isEmpty && now == adds())
    }

    /// With a TV it splits and goes by the TV as before.
    @Test func theSplitAndTheTVStillWork() async throws {
        func rows(_ den: Den) -> [StandardRow] { den.rows.map(\.row) }
        let den = BedroomGoByTheTVTests.den(.mixed)
        let before = rows(den)
        for row in [StandardRow.splitLights, .goByTV] { den.standard.dismiss(try den.plan(row)) }
        den.use = RoomDayUse()
        await den.make(try den.plan(.dusk))
        for row in [StandardRow.splitLights, .goByTV] {
            den.standard.bringBack(try #require(den.read()?.dismissedRows().first { $0.row == row }))
        }
        #expect(rows(den) == before)
        await den.make(try den.plan(.splitLights))
        let items = try #require(den.read()?.items)
        #expect(items.contains { $0.kind == .secondaryLights } && items.contains { $0.kind == .darkLights } && items.contains { $0.kind == .dusk })
    }

    /// It counts among the room's suggestions on Rooms while it shows (F43).
    @Test func itCounts() async throws {
        let den = Self.den()
        func counted() -> Bool {
            den.standard.setRows(den.rows, in: den.roomID)
            #expect(den.standard.count(in: den.roomID, role: .setup) == den.rows.count)
            return den.standard.listed[den.roomID]?.contains(.dusk) == true
        }
        #expect(counted())
        await den.make(try den.plan(.dusk))
        #expect(!counted())
    }
}

/// F3m, M4: how long after sunset the record says the room goes dark.
struct DarkAfterTests {
    typealias Base = RoomDayUseTests

    @Test func howLongAfterSunset() {
        let stays = (1...20).map { (back: $0, from: 16.0, to: 22.0) }
        func use(_ hour: Double, sensor: Bool = true) -> RoomDayUse {
            Base.use(stays, lights: Base.off, lux: sensor ? Base.lux { $0 >= hour ? 5 : 100 } : nil, hasLightSensor: sensor, place: Base.place)
        }
        // Sunset is from about 5:40 to 6:10 PM over those days, and dark from 6:45.
        let later = use(18.75)
        #expect(!later.darkAfter.isEmpty && later.darkAfter.count <= 28 && later.darkAfter.allSatisfy { (30...60).contains($0) })
        #expect([45, 60].contains(later.duskOffset))
        // Before sunset, never, or by the sun alone: at sunset.
        for use in [use(17.5), use(23), use(18, sensor: false)] { #expect(use.darkAfter.isEmpty && use.duskOffset == 0) }
    }
}
