import Foundation
import Testing
@testable import HomeApp

/// F3g - Living Room Template, next round (N1 to N7, N10), against made-up homes only.
@MainActor
struct SplitLightsTests {
    typealias Sample = SampleLivingRoom
    typealias Den = SharedRoomTests.Den

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static let day = AutomationDraft.Condition.between(time(6, 30), time(22))
    nonisolated private static let below = AutomationDraft.Condition.reading(sensorID: Sample.lux, above: false, value: 20)
    nonisolated private static let tvOff = AutomationDraft.Condition.television(id: Sample.tv, on: false)

    /// The sample room with its lights in one automation for the dark, and one that turns them off.
    private func den(tv: Bool = true, lightSensor: Bool = true, use: [String: LightRole.Use] = Sample.splitUse, extra: [AutomationDraft.Condition] = [],
                     hours: AutomationDraft.Condition? = day, _ change: (inout [AutomationDraft]) -> Void = { _ in }) throws -> Den {
        let den = try Den(lightSensor: lightSensor) { drafts in
            drafts[0].name = StandardKind.darkLights.name(in: Sample.roomName)
            drafts[0].conditions = [hours, lightSensor ? Self.below : .dark(true)].compactMap(\.self) + extra
            drafts[1].name = StandardKind.vacant.name(in: Sample.roomName)
            drafts[1].steps.append(.init(channelID: Sample.strip, on: false))
            drafts.remove(at: 2)
            change(&drafts)
        }
        den.home.room = try Sample.withMainLight(#require(den.home.room), hasTV: tv)
        den.use { $0.lights = use }
        return den
    }

    private func split(_ den: Den, _ tweak: StandardTweak = StandardTweak()) async throws { await den.make(try den.plan(.splitLights, tweak)) }

    /// The automations that turn a light on as someone comes in.
    private func turningOn(_ light: String, _ den: Den) -> [String] {
        den.home.automations.filter { automation in
            guard automation.isEnabled, case .presence(_, true, _) = automation.draft.start else { return false }
            return automation.draft.steps.contains { $0.channelID == light && $0.turnsOn == true }
        }.map(\.id)
    }

    // MARK: Whose bedtime (N1)

    @Test func aWholeHouseSceneIsNoSharedRoomsBedtime() throws {
        let den = try Den(), scene = RoomScene(id: "night", name: "Good Night", kind: .sleep)
        den.home.room?.scenes = [scene]
        den.home.scenes = [.init(id: "night", name: "Good Night", steps: [.init(channelID: Sample.lamp, on: false), .init(channelID: "elsewhere", on: false)])]
        func notice() throws -> BedtimeNotice? {
            BedtimeNotice.of(try #require(den.home.room), in: den.home.homeAutomations(), den.bedtimes, isDismissed: false, role: .setup)
        }
        #expect(den.read()?.isShared == true)
        #expect(try notice() == nil)
        // Locking a door that isn't here says so too.
        den.home.scenes[0].steps.removeLast()
        #expect(den.read()?.isShared == false)
        #expect(try notice()?.scene.id == "night")
        den.home.scenes[0].securing = [.init(name: "Entry Lock", kind: .lock, isSecured: true)]
        #expect(den.read()?.isShared == true)
        // A bedroom is still asked, whatever the scene sets.
        den.home.room?.name = "Guest Bedroom"
        #expect(den.read()?.isShared == false)
        #expect(try notice()?.scene.id == "night")
        // Where it can't be told, it's asked as before.
        den.home.room?.name = Sample.roomName
        den.home.scenes = []
        #expect(try notice()?.scene.id == "night")
    }

    // MARK: Which is which (N3)

    @Test func whatALightIsFor() {
        func role(_ color: Bool, _ days: Int, _ used: Int, _ dark: Int, automated: Bool = false, chosen: LightRole? = nil) -> LightRole {
            LightRole.decide(hasColor: color, use: .init(days: days, used: used, dark: dark), isAutomated: automated, chosen: chosen).role
        }
        #expect(role(false, 20, 15, 12) == .main)
        #expect(role(true, 20, 20, 20) == .secondary)
        #expect(role(false, 20, 1, 1) == .leftOut)
        // By day only isn't what the room is lit with once it's dark.
        #expect(role(false, 20, 18, 0) == .leftOut)
        #expect(role(false, 20, 4, 4) == .main && role(false, 20, 3, 3) == .leftOut)
        // Too few days are an early guess, once it was on in the dark, and say nothing without that.
        for days in 1...4 {
            #expect(LightRole.decide(hasColor: false, use: .init(days: days, used: 1, dark: 1), isAutomated: false) == .init(role: .main, reason: .usedInTheDarkSoFar))
            #expect(LightRole.decide(hasColor: false, use: .init(days: days, used: 1, dark: 0), isAutomated: false) == .init(role: .leftOut, reason: .unknown))
        }
        #expect(LightRole.decide(hasColor: false, use: .init(days: 6, used: 1, dark: 1), isAutomated: false) == .init(role: .leftOut, reason: .hardlyUsed))
        #expect(LightRole.decide(hasColor: false, use: nil, isAutomated: false) == .init(role: .leftOut, reason: .unknown))
        #expect(role(true, 1, 1, 1) == .secondary && role(false, 1, 1, 1, chosen: .leftOut) == .leftOut)
        #expect(LightRole.decide(hasColor: false, use: nil, isAutomated: true) == .init(role: .main, reason: .automated))
        #expect(role(true, 20, 0, 0, chosen: .main) == .main && role(false, 20, 15, 12, chosen: .leftOut) == .leftOut)
        #expect(LightRole.main.next(canLeaveOut: true) == .secondary && LightRole.secondary.next(canLeaveOut: true) == .leftOut && LightRole.leftOut.next(canLeaveOut: true) == .main)
        #expect(LightRole.secondary.next(canLeaveOut: false) == .main)
    }

    @Test func aMovedLightIsKept() async throws {
        let den = try den(), room = den.roomID
        func roles() throws -> [String: LightRole?] { Dictionary(uniqueKeysWithValues: try den.plan(.splitLights).lights.map { ($0.id, $0.role) }) }
        #expect(try roles() == [Sample.lamp: .secondary, Sample.strip: .secondary, Sample.fanLight: .main, Sample.reading: .leftOut])
        den.standard.tweak(.splitLights, in: room) { $0.roles[Sample.reading] = .main }
        #expect(den.standard.choices(in: room).lightRoles == [Sample.reading: .main])
        // Without the row's own changes, as after the app was closed.
        den.standard.forgetTweaks(.splitLights, in: room)
        #expect(try roles()[Sample.reading] == .main)
        try await split(den)
        #expect(Set(den.one(.darkLights)?.draft.steps.map(\.channelID) ?? []) == [Sample.fanLight, Sample.reading])
        #expect(den.standard.choices(in: room).lightRoles == [Sample.reading: .main])
        // A file from another version keeps the rest.
        let file = Data(#"{"lightRoles":{"a":"main","b":"later"},"handled":["x"]}"#.utf8), read = try JSONDecoder().decode(StandardRoomChoices.self, from: file)
        #expect(read.lightRoles == ["a": .main] && read.handled == ["x"])
    }

    // MARK: The split (N2, N4, N5, N10)

    @Test(arguments: [false, true]) func itMakesTwoOfOne(_ inDark: Bool) async throws {
        let den = try den(), before = den.readings
        var tweak = StandardTweak()
        tweak.secondaryInDark = inDark
        let plan = try den.plan(.splitLights, tweak)
        #expect(plan.isReady)
        #expect(plan.closed == (inDark ? "Fan Light when it’s dark, 2 others too" : "Fan Light when it’s dark, 2 others any time"))
        #expect(plan.say == ["The Fan Light comes on when it’s dark and the TV is off.",
                             inDark ? "The Floor Lamp and Light Strip come on when it’s dark, TV or not." : "The Floor Lamp and Light Strip come on whenever someone comes in.",
                             "The Fan Light is used here when it’s dark."])
        // The other rows that change the same automation wait.
        #expect(!den.has(.darkLights) && !den.has(.dusk))
        await den.make(plan)
        let main = try #require(den.one(.darkLights)), secondary = try #require(den.one(.secondaryLights))
        #expect(main.id == Sample.occupied && main.isEnabled && secondary.isEnabled)
        #expect(main.draft.steps.map(\.channelID) == [Sample.fanLight] && main.draft.conditions == [Self.day, Self.below, Self.tvOff])
        #expect(secondary.draft.steps == [.init(channelID: Sample.lamp, on: true, level: 55), .init(channelID: Sample.strip, on: true, level: 40)])
        #expect(secondary.draft.conditions == (inDark ? [Self.day, Self.below] : [Self.day]))
        #expect(!den.has(.splitLights))
        // Each light in exactly one, and the room turns off both kinds once it's empty.
        for light in [Sample.lamp, Sample.strip, Sample.fanLight] { #expect(turningOn(light, den).count == 1) }
        await den.undo()
        #expect(den.readings == before && den.one(.secondaryLights) == nil && den.has(.splitLights))
        await den.make(try den.plan(.splitLights, tweak))
        #expect(try den.plan(.oneVacant).lights.filter(\.isIncluded).map(\.id).contains(Sample.fanLight))
        await den.make(try den.plan(.oneVacant))
        let off = Set(den.one(.vacant)?.draft.steps.filter { $0.turnsOn == false }.map(\.channelID) ?? [])
        #expect(off.isSuperset(of: [Sample.lamp, Sample.strip, Sample.fanLight]))
    }

    @Test(arguments: ["make a scene", "make it", "change its actions", "turn it on"]) func aRefusedSplitLeavesTheHomeAsItWas(_ step: String) async throws {
        let den = try den(), before = den.readings
        den.home.refuses = step
        try await split(den)
        #expect(den.readings == before)
        #expect(den.standard.choices(in: den.roomID).standard.values.contains(.secondaryLights) == false)
        for light in [Sample.lamp, Sample.strip] { #expect(turningOn(light, den) == [Sample.occupied]) }
    }

    @Test func theSecondChangeRefusedTakesTheFirstBack() async throws {
        let den = try den(), before = den.readings
        // The new one is saved first, then the one there is.
        (den.home.refuses, den.home.refusesOn) = ("change its actions", 2)
        try await split(den)
        #expect(den.readings == before)
        #expect(den.result?.state != .done)
    }

    /// A TV that isn't in Apple Home can't be gone by (N5; F3l, O1).
    @Test func withATVElsewhereTheMainLightStopsAtATime() async throws {
        let den = try den(tv: false)
        den.standard.setBridgeTVs([Sample.roomName])
        let plan = try den.plan(.splitLights)
        #expect(plan.hours == SuggestionHours(from: Self.time(6, 30), to: Self.time(18, 30)) && plan.televisions == 0)
        #expect(plan.say.first == "The Fan Light comes on when it’s dark.")
        #expect(plan.notes.first?.contains("only the accent lights") == true)
        var tweak = StandardTweak()
        tweak.hours = SuggestionHours(from: Self.time(6, 30), to: Self.time(19))
        await den.make(try den.plan(.splitLights, tweak))
        #expect(den.one(.darkLights)?.draft.conditions == [.between(Self.time(6, 30), Self.time(19)), Self.below])
        #expect(den.one(.secondaryLights)?.draft.conditions == [Self.day])
        // Its end isn't the room's, and Match the Hours leaves it there.
        #expect(den.ends()?.last.time == Self.time(22))
        den.use { $0.missed = [5 * 60 + 50, 6 * 60, 22 * 60 + 10, 22 * 60 + 20] }
        let match = try den.plan(.matchHours)
        func hours(_ id: String?) -> AutomationDraft.Condition? { match.changes.first { $0.id == id }?.draft.conditions.first(where: \.isHours) }
        #expect(hours(den.one(.darkLights)?.id) == .between(Self.time(5, 45), Self.time(19)))
        #expect(hours(den.one(.secondaryLights)?.id) == .between(Self.time(5, 45), Self.time(22, 45)))
    }

    /// By the sun alone, an early end would leave the main light hardly any time.
    @Test(arguments: [false, true]) func withoutALightSensorOrATVTheHoursStay(_ isElsewhere: Bool) throws {
        let den = try den(tv: false, lightSensor: false)
        if isElsewhere { den.standard.setBridgeTVs([Sample.roomName]) }
        let plan = try den.plan(.splitLights)
        #expect(plan.hours == SuggestionHours(from: Self.time(6, 30), to: Self.time(22)) && plan.changes[0].draft.conditions == [Self.day, .dark(true)])
    }

    /// It could be told to wait for the dark, and the air doesn't.
    @Test func thePurifierStaysOutOfTheSecondaryLights() async throws {
        let den = try den()
        try await split(den)
        let plan = try den.plan(.quietPurifier)
        #expect(plan.changes.isEmpty && plan.new?.steps.map(\.channelID) == [Sample.purifier])
    }

    @Test func aBreakStaysOnBoth() async throws {
        let nap = AutomationDraft.Condition.outside(Self.time(13), Self.time(15)), den = try den(extra: [nap])
        try await split(den)
        #expect(den.one(.darkLights)?.draft.conditions.contains(nap) == true && den.one(.secondaryLights)?.draft.conditions.contains(nap) == true)
    }

    @Test func whereThereIsNothingToSplit() throws {
        // Only secondary ones and no main light to add.
        #expect(try !den(use: [:]).has(.splitLights))
        // Only the main light.
        #expect(try !den { $0[0].steps = [.init(channelID: Sample.fanLight, on: true, level: 100)] }.has(.splitLights))
        // Two turn lights on already.
        #expect(try !den { $0.append(AutomationDraft(triggerID: "two", name: "Two", start: .presence(sensorID: Sample.sensor, detected: true), conditions: [Self.day], steps: [.init(channelID: Sample.reading, on: true)])) }.has(.splitLights))
        // It does something else as well.
        #expect(try !den { $0[0].steps.append(.init(channelID: Sample.fan, on: true, level: 50)) }.has(.splitLights))
        // One that's locked.
        let locked = try den()
        locked.standard.change(locked.roomID) { $0.locks[Sample.occupied] = true }
        #expect(!locked.has(.splitLights))
        // Dismissed, it can be brought back, and the one for the dark isn't dismissed with it.
        let den = try den(), plan = try den.plan(.splitLights)
        den.standard.dismiss(plan)
        #expect(!den.has(.splitLights) && den.read()?.dismissedRows().contains { $0.row == .splitLights } == true)
        #expect(den.standard.choices(in: den.roomID).dismissed == [.secondaryLights])
        den.standard.bringBack(plan)
        #expect(den.has(.splitLights))
    }

    /// It says something this would undo.
    @Test(arguments: [false, true]) func oneThatGoesByTheTVIsLeftAlone(_ on: Bool) throws {
        #expect(try !den(extra: [.television(id: Sample.tv, on: on)]).has(.splitLights))
    }

    /// Motion alone isn't the room's day, but it's someone coming in (N10).
    @Test func aLightThatMotionTurnsOnIsntTurnedOnTwice() throws {
        func motion(_ light: String) throws -> Den {
            let den = try den { $0.append(AutomationDraft(triggerID: "motion", name: "Motion", start: .presence(sensorID: "motion-only", detected: true), steps: [.init(channelID: light, on: true)])) }
            den.home.room?.sensors.append(SensorReading(id: "motion-only", kind: .motion, value: 0, sensorName: "Motion", updated: .now, accessoryID: "other"))
            // The Reading Lamp as another main light, so there's something to split.
            den.standard.change(den.roomID) { $0.lightRoles[Sample.reading] = .main }
            return den
        }
        let plan = try motion(Sample.fanLight).plan(.splitLights)
        #expect(!plan.lights.contains { $0.id == Sample.fanLight } && plan.changes[0].draft.steps.map(\.channelID) == [Sample.reading])
        #expect(plan.kept.map(\.why) == ["Motion turns it on already."])
        #expect(try !motion(Sample.lamp).has(.splitLights))
    }

    /// What starts it can't be told, so the row says so and leaves it to whoever taps Add.
    @Test func anUnseenStartIsSaid() throws {
        let den = try den { drafts in
            var unseen = Sample.withoutStart
            unseen.steps = [.init(channelID: Sample.fanLight, on: true)]
            drafts.append(unseen)
        }
        let plan = try den.plan(.splitLights)
        #expect(plan.isReady && plan.kept.map(\.name) == ["High Temperature"])
    }

    /// Kept on the device, so it has to stay where it can be changed back.
    @Test func theRowStaysOnceALightIsMoved() throws {
        let den = try den()
        den.standard.tweak(.splitLights, in: den.roomID) { $0.roles[Sample.fanLight] = .secondary }
        den.standard.forgetTweaks(.splitLights, in: den.roomID)
        #expect(den.has(.splitLights))
    }

    /// One recorded day with the white light on in the dark: the row is there, and says it's a guess.
    @Test func anEarlyDayIsEnoughToOfferTheSplit() throws {
        let den = try den()
        den.use { $0.days = 1; $0.lights = [Sample.fanLight: .init(days: 1, used: 1, dark: 1), Sample.reading: .init(days: 1)] }
        let plan = try den.plan(.splitLights), light = try #require(plan.lights.first { $0.id == Sample.fanLight })
        #expect(plan.isReady && light.role == .main && light.why == LightRole.Reason.usedInTheDarkSoFar.text)
        #expect(plan.lights.first { $0.id == Sample.reading }?.role == .leftOut)
    }

    /// No main light yet: the row asks for one instead of staying away. A pick finishes it.
    @Test(arguments: [0, 4]) func withoutAMainLightYetItAsks(_ days: Int) async throws {
        let den = try den()
        den.use { $0.days = days; $0.lights = days == 0 ? [:] : [Sample.fanLight: .init(days: days), Sample.reading: .init(days: days)] }
        let plan = try den.plan(.splitLights)
        #expect(!plan.isReady && plan.problem == "Make at least one light Main." && plan.closed == "Choose the room’s main light")
        #expect(Set(plan.lights.map(\.id)) == [Sample.lamp, Sample.strip, Sample.fanLight, Sample.reading] && plan.changes.count <= 1 && plan.new == nil)
        den.standard.tweak(.splitLights, in: den.roomID) { $0.roles[Sample.fanLight] = .main }
        #expect(try den.plan(.splitLights).isReady)
    }

    /// Enough days that say no white light is used: as before, no row. Nor where every light has color.
    @Test func withEnoughDaysOrNoWhiteLightItDoesntAsk() throws {
        let den = try den()
        den.use { $0.days = 5; $0.lights = [Sample.fanLight: .init(days: 5), Sample.reading: .init(days: 5)] }
        #expect(!den.has(.splitLights))
        // Nor before the record is read.
        den.standard.setUse(nil, in: den.roomID)
        #expect(!den.has(.splitLights))
        den.use { $0.days = 1; $0.lights = [:] }
        #expect(den.has(.splitLights))
        den.home.room?.lights.removeAll { $0.channels.contains { $0.color == nil } }
        #expect(!den.has(.splitLights))
    }

    /// A kind picked in a light's popover (F41, U8) where every light is a main one: no row that can't
    /// be finished, and the ones it would hide stay.
    @Test func aPickedKindAloneDoesntAskForASplit() throws {
        let den = try den()
        for index in den.home.room?.lights.indices ?? 0..<0 { den.home.room?.lights[index].channels[0].color = nil }
        let rows = try #require(den.read()).rows().map(\.row)
        #expect(!rows.contains(.splitLights))
        for (light, role) in [(Sample.lamp, LightRole.main), (Sample.fanLight, .main), (Sample.fanLight, .secondary)] {
            den.standard.setLightRole(role, of: light, in: den.roomID)
            #expect(try #require(den.read()).rows().map(\.row) == rows)
            den.standard.setLightRole(nil, of: light, in: den.roomID)
        }
        // One of two that come on by themselves is something to split.
        den.standard.setLightRole(.secondary, of: Sample.lamp, in: den.roomID)
        #expect(try den.plan(.splitLights).isReady)
    }

    @Test func aNewLightWithoutColorGoesWithTheMainOne() async throws {
        let den = try den()
        try await split(den)
        den.home.room?.lights.append(SampleStandardSet.device("new-lamp", "New Lamp", .light, level: 50))
        var colored = SampleStandardSet.device("new-strip", "New Strip", .light, level: 50)
        colored.channels[0].color = LightColor(supportsColor: true, whiteRange: 2200...6500, mode: .white)
        den.home.room?.lights.append(colored)
        let read = try #require(den.read()), items = read.items
        func home(_ id: String) throws -> StandardKind? {
            let light = try #require(read.lights.first { $0.channelIDs == [id] })
            return read.bedroomHome(for: .init(id: id, name: light.name, channels: [id], light: light), on: true, items)?.item?.kind
        }
        #expect(try home("new-lamp") == .darkLights && home("new-strip") == .secondaryLights)
    }

    /// A dimmer that's off reports 0%, and the split only turned it on (F49).
    @Test func aNewMainLightThatsOffGetsALevel() async throws {
        let den = try den(), index = try #require(den.home.room?.lights.firstIndex { $0.channels.first?.id == Sample.fanLight })
        den.home.room?.lights[index].channels[0].level = 0
        den.home.room?.lights[index].channels[0].isOn = false
        func level(_ tweak: StandardTweak = StandardTweak()) throws -> Int? { try den.plan(.splitLights, tweak).lights.first { $0.id == Sample.fanLight }?.level }
        #expect(try level() == StandardRoom.usualLevel)
        var tweak = StandardTweak()
        tweak.levels[Sample.fanLight] = 40
        #expect(try level(tweak) == 40)
        try await split(den, tweak)
        #expect(den.home.automations.flatMap(\.draft.steps).contains { $0.channelID == Sample.fanLight && $0.turnsOn == true && $0.level == 40 })
    }

    @Test func aLightThatComesOnByItselfCantBeLeftOut() throws {
        let den = try den()
        den.standard.change(den.roomID) { $0.lightRoles[Sample.lamp] = .leftOut }
        let plan = try den.plan(.splitLights)
        #expect(plan.new?.steps.map(\.channelID) == [Sample.lamp, Sample.strip])
        #expect(plan.lights.first { $0.id == Sample.lamp }?.canLeaveOut == false)
        // With every light on one side it stays open and says what's missing.
        var tweak = StandardTweak()
        tweak.roles[Sample.fanLight] = .secondary
        den.standard.tweak(.splitLights, in: den.roomID) { $0 = tweak }
        let none = try den.plan(.splitLights, tweak)
        #expect(!none.isReady && none.problem != nil)
    }

    // MARK: What the timeline says

    @Test func namesAndLines() async throws {
        let den = try den()
        try await split(den)
        let room = try #require(den.home.room), day = try #require(den.read()?.day(sun: nil)), vocabulary = AutomationVocabulary(room: room)
        let known = den.standard.choices(in: den.roomID).standard
        func line(_ kind: StandardKind) throws -> (String, [String]) {
            let listed = try #require(den.read()?.items.first { $0.kind == kind }?.listed)
            return (day.shownName(listed, in: room.name, known: known), AutomationBullets.all(try #require(listed.draft), said: [.start, .hours], vocabulary))
        }
        #expect(try line(.darkLights) == ("Main Light", ["Only below 20 lux", "Only if the TV is off", "Fan Light at 100%"]))
        #expect(try line(.secondaryLights) == ("Accent Lights", ["Floor Lamp at 55%", "Light Strip at 40%"]))
        // On a device that didn't make them, by their names.
        #expect(StandardKind.isSplit(room.automations, in: room.name, known: [:]))
    }

    // MARK: The switch on an open one (N2)

    @Test func theSwitchKeepsTheRest() throws {
        var room = try #require(den().home.room)
        room.sensors.append(SensorReading(id: "warmth", kind: .temperature, value: 21, sensorName: "Climate", updated: .now))
        let vocabulary = AutomationVocabulary(room: room), cool = AutomationDraft.Condition.reading(sensorID: "warmth", above: false, value: 16)
        let nap = AutomationDraft.Condition.outside(Self.time(13), Self.time(15))
        var draft = AutomationDraft(name: "Secondary", start: .presence(sensorID: Sample.sensor, detected: true), conditions: [Self.day, nap, cool], steps: [])
        // Below a temperature isn't dark.
        #expect(!draft.waitsForDark(vocabulary))
        draft.waitForDark(true, by: Self.below, vocabulary)
        #expect(draft.conditions == [Self.day, nap, cool, Self.below])
        draft.waitForDark(true, by: .dark(true), vocabulary)
        #expect(draft.conditions == [Self.day, nap, cool, Self.below])
        draft.waitForDark(false, by: Self.below, vocabulary)
        #expect(draft.conditions == [Self.day, nap, cool])
    }

    // MARK: TV is off (N5)

    @Test func theTVIsReadWrittenAndKept() throws {
        let den = try den(), room = try #require(den.home.room), vocabulary = AutomationVocabulary(room: room)
        let draft = AutomationDraft(triggerID: "t", name: "Test", start: .presence(sensorID: Sample.sensor, detected: true), conditions: [Self.day, Self.tvOff], steps: [.init(channelID: Sample.lamp, on: true)])
        let plan = AutomationMapping.plan(for: draft)
        #expect(plan.predicates.contains(.television(serviceID: Sample.tv, on: false)))
        #expect(AutomationMapping.draft(from: plan, triggerID: "t").conditions == draft.conditions)
        #expect(try JSONDecoder().decode([AutomationDraft.Condition].self, from: JSONEncoder().encode(draft.conditions)) == draft.conditions)
        #expect(AutomationChecks.problems(draft, vocabulary, otherNames: []).isEmpty && Self.tvOff.isKept)
        #expect(AutomationLabels.condition(Self.tvOff, vocabulary).0 == "TV is off")
        // Without one there it can't be saved, and one that doesn't respond is said.
        var none = room
        none.televisions = []
        #expect(!AutomationChecks.problems(draft, AutomationVocabulary(room: none), otherNames: []).isEmpty)
        // It adds no row.
        #expect(!room.media.contains { $0.name == "Example TV" })
    }

    @Test func theAppleTVIsTheOnlyTVShown() {
        func tv(_ id: String, _ hardware: Device.MediaHardware?) -> Device {
            var device = Device(id: id, name: id, kind: .television, reachable: true, unreachableSince: nil, channels: [])
            device.mediaHardware = hardware
            return device
        }
        var room = RoomSnapshot(id: "r", name: "R", sensors: [], scenes: [], lights: [], air: [], media: [tv("Television", nil), tv("Apple TV", .appleTV)])
        #expect(RoomArrangement.arrange(room, RoomChoices()).media.map(\.id) == ["Apple TV"])
        room.media.removeLast()
        #expect(RoomArrangement.arrange(room, RoomChoices()).media.map(\.id) == ["Television"])
    }

    // MARK: No start (N6)

    @Test func noStartAgainstOneThatCantBeRead() {
        var none = TriggerPlan(name: "None")
        none.events = []
        var draft = AutomationMapping.draft(from: none, triggerID: "none")
        #expect(draft.hasUnseenStart && draft.unsupported == [AutomationMapping.missingStart])
        draft.begin(with: .time(Self.time(8)))
        #expect(!draft.hasUnseenStart && draft.unsupported.isEmpty)
        // What else it has that this app can't change still stops it.
        var other = AutomationMapping.draft(from: none, triggerID: "none")
        other.unsupported.append("something else")
        other.begin(with: .time(Self.time(8)))
        #expect(other.unsupported == ["something else"])
        none.hasUnreadStart = true
        #expect(!AutomationMapping.draft(from: none, triggerID: "unread").hasUnseenStart)
        #expect(!AutomationDraft(name: "", start: .unknown(""), steps: []).hasUnseenStart)
    }

    @Test func aStartCanBeChosen() throws {
        let den = try Den(), vocabulary = AutomationVocabulary(room: try #require(den.home.room))
        var draft = Sample.withoutStart
        #expect(AutomationChecks.problems(draft, vocabulary, otherNames: []) == ["Pick what starts it."])
        draft.begin(with: .presence(sensorID: Sample.sensor, detected: true))
        #expect(AutomationChecks.problems(draft, vocabulary, otherNames: []).isEmpty)
    }

    // MARK: Icons (N7)

    @Test func aScenesIconIsItsParts() async throws {
        let icons = SceneIcons(defaults: nil), room = try #require(Den().home.room)
        #expect(icons.symbol(named: "Bedtime", in: room, part: .bedtime) == "bed.double.fill")
        #expect(icons.symbol(named: nil, in: room, part: .secondaryLights) == "lightbulb.2.fill")
        #expect(icons.symbol(named: "Anything", in: room, part: nil) == RoomScene.defaultSymbol)
        // Each of the two gets its own, with its scene.
        let den = try den()
        try await split(den)
        let now = try #require(den.home.room), parts = RoomParts(now, known: den.standard.choices(in: den.roomID).standard, bedtimes: nil)
        let secondary = try #require(now.automations.first { $0.id == den.one(.secondaryLights)?.id }), main = try #require(now.automations.first { $0.id == Sample.occupied })
        #expect(parts.part(of: secondary) == .secondaryLights && parts.part(of: main) == .lights)
    }
}

/// N3's measure: on how many days a light was used, and in the dark.
struct LightUseTests {
    typealias Record = RoomDayUseTests

    @Test func howOftenALightIsUsed() {
        let all = [Record.start..<Record.end]
        func on(_ days: ClosedRange<Int>, _ from: Double, _ to: Double) -> RoomDayUse.Lights {
            .init(on: days.map { Record.second($0, from)..<Record.second($0, to) }.sorted { $0.lowerBound < $1.lowerBound }, recorded: all)
        }
        let stays = (1...10).flatMap { [(back: $0, from: 11.0, to: 13.0), (back: $0, from: 19.0, to: 22.0)] }
        let occupied = stays.map { Record.second($0.back, $0.from)..<Record.second($0.back, $0.to) }.sorted { $0.lowerBound < $1.lowerBound }
        let window = Record.second(11, 0)..<Record.end
        func use(_ lux: RoomLux?, place: HomeUsagePlace?) -> [String: LightRole.Use] {
            RoomDayUse(occupied: occupied, empty: UsageRanges.subtract(occupied, from: window), lights: nil,
                       each: ["evening": on(1...8, 19.5, 21), "noon": on(1...8, 11.5, 12.5), "empty": on(1...8, 15, 16), "blip": on(1...8, 20, 20.05)],
                       lux: lux, hasLightSensor: lux != nil, limit: 20, place: place, now: Record.now, calendar: Record.calendar).lights
        }
        let night = use(nil, place: Record.place)
        #expect(night["evening"]?.used == 8 && night["evening"]?.dark == 8)
        #expect(night["noon"]?.used == 8 && night["noon"]?.dark == 0)
        // With no one there, or for a moment, it isn't used.
        #expect(night["empty"]?.used == 0 && night["blip"]?.used == 0)
        // A dark room by day counts, by the level just before the light came on: once on, it's bright.
        let slots = (Record.end - window.lowerBound) / UsageBlock.slot
        let lit = on(1...8, 11.5, 12.5).on
        let lux = RoomLux(start: window.lowerBound, lux: (0..<slots).map { slot in
            let second = window.lowerBound + slot * UsageBlock.slot
            return lit.contains { $0.contains(second) } ? 80 : 5
        })
        #expect(use(lux, place: nil)["noon"]?.dark == 8)
    }
}
