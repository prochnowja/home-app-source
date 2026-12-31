import Foundation
import Testing
@testable import HomeApp

/// F3g - Living Room Template (S1 to S8), against a made-up home only.
@MainActor
struct SharedRoomTests {
    typealias Sample = SampleLivingRoom

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static func hours(_ from: TimeOfDay, _ to: TimeOfDay) -> SuggestionHours { SuggestionHours(from: from, to: to) }
    private static let day = hours(time(6, 30), time(22))
    private static let limit = AutomationDraft.Condition.reading(sensorID: Sample.lux, above: false, value: 20)

    @MainActor final class Den {
        let home: WritableHomeStore
        let standard = StandardSetStore(file: nil)
        let suggestions = SuggestionStore(file: nil)
        var bedtimes: UsageBedtimes? = UsageBedtimes()
        var roomID: String { home.room?.id ?? "" }

        /// Today's sunset, for the shades' row, which only shows with a shade (F3.19).
        var sun: BedroomDay.Sun?

        init(lightSensor: Bool = true, shades: [String] = [], _ change: (inout [AutomationDraft]) -> Void = { _ in }) throws {
            var room = Sample.room(try #require(SampleHomeStore.otherRooms().first { $0.name == Sample.roomName }))
            room.scenes = []
            room.fixtures = shades.map { RoomFixture(id: $0, name: $0, kind: .shade, reachable: true, state: 100, target: 100, writable: true) }
            if !lightSensor { room.sensors.removeAll { $0.kind == .lightLevel } }
            var drafts = Sample.drafts
            change(&drafts)
            home = WritableHomeStore(drafts.map { SuggestionDen.automation($0) }, room: room)
        }

        /// With its rows added: Lights, Air and Everything.
        static func setUp() async throws -> Den {
            let den = try Den()
            for row in [StandardRow.darkLights, .quietPurifier, .oneVacant] { await den.make(try den.plan(row)) }
            return den
        }

        func read() -> StandardRoom? {
            guard let room = home.room, let now = home.homeAutomations() else { return nil }
            var read = StandardRoom(room: room, home: now, lights: SuggestionLight.all(in: room, choices: RoomChoices()), vocabulary: AutomationVocabulary(room: room),
                                    alwaysMoves: StandardRoom.alwaysMoves(room, home), choices: standard.choices(in: roomID),
                                    fans: SuggestionFan.all(in: room, choices: RoomChoices()), night: RoomNight.of(room, in: now, bedtimes),
                                    bedtimeKey: bedtimes?.scene(in: UsageID.room(room.name)), morningKey: bedtimes?.morning(in: UsageID.room(room.name)))
            (read.use, read.sun, read.hasBridgeTV) = (standard.uses[roomID], sun, standard.bridgeTVs.contains(room.name))
            return read
        }
        func use(_ change: (inout RoomDayUse) -> Void = { _ in }) {
            var use = RoomDayUse()
            (use.days, use.first, use.last) = (20, 5 * 60 + 45, 22 * 60 + 45)
            change(&use)
            standard.setUse(use, in: roomID)
        }
        func ends() -> RoomDayEnds? { read()?.day(sun: nil)?.ends }
        func parts(_ sun: BedroomDay.Sun? = Sample.sun) -> [BedroomDay.Part] { read()?.day(sun: sun)?.stops.map(\.part) ?? [] }
        var rows: [StandardRow] { read()?.rows().map(\.row) ?? [] }
        func plan(_ row: StandardRow, _ tweak: StandardTweak = StandardTweak()) throws -> StandardPlan { try #require(read()?.plan(row, tweak)) }
        func has(_ row: StandardRow) -> Bool { rows.contains(row) }
        func make(_ plan: StandardPlan) async { await standard.make(plan, in: home, role: .setup, suggestions: suggestions, read: read, record: { _, _ in }) }
        func undo() async {
            guard let id = standard.results[roomID]?.last(where: { $0.undo != nil })?.id else { Issue.record("nothing to undo"); return }
            await standard.undo(id, of: roomID, in: home, role: .setup, suggestions: suggestions, read: read) { _, _ in }
        }
        var result: StandardResult? { standard.results[roomID]?.last }
        var readings: [String: SuggestionReading] { Dictionary(uniqueKeysWithValues: home.automations.map { ($0.id, SuggestionReading($0)) }) }
        func one(_ kind: StandardKind) -> HomeAutomations.Automation? { read()?.items.first { $0.kind == kind }?.now }
    }

    // MARK: Where, and the line (S1, S2)

    @Test func whereItShows() throws {
        let den = try Den()
        #expect(den.read()?.isShared == true && den.read()?.isBedroom == false)
        // Until the bedtime scenes are read it isn't known.
        den.bedtimes = nil
        #expect(den.read()?.hasDay == false && den.read()?.day(sun: nil) == nil)
        den.bedtimes = UsageBedtimes()
        // One with a bedtime scene of its own asks about it, until that's dismissed.
        den.home.room?.scenes = [RoomScene(id: "bed", name: "Good Night", kind: .sleep)]
        den.home.scenes = [.init(id: "bed", name: "Good Night", steps: [.init(channelID: Sample.lamp, on: false)])]
        #expect(den.read()?.hasDay == false)
        #expect(den.has(.lightsOn) || den.has(.lightsOff))
        den.standard.change(den.roomID) { $0.dismissedBedtime = true }
        #expect(den.read()?.isShared == true)
        // Without an occupancy sensor, never.
        den.home.room?.sensors.removeAll { $0.kind == .occupancy }
        #expect(den.read()?.hasDay == false)
    }

    @Test func aBedroomIsNeverShared() {
        let bedroom = BedroomTemplateTests.Den()
        #expect(bedroom.read()?.isBedroom == true && bedroom.read()?.isShared == false && bedroom.day()?.ends == nil)
        // A bedroom that isn't set up yet asks for its scene instead.
        #expect(BedroomTemplateTests.Den(tagged: false).read()?.hasDay == false)
    }

    @Test func theLine() throws {
        let den = try Den {
            $0.append(AutomationDraft(triggerID: "porch", name: "Porch", start: .sun(.sunset, offsetMinutes: -30), steps: [.init(channelID: Sample.lamp, on: true, level: 5)]))
            $0.append(AutomationDraft(triggerID: "odd", name: "Odd", start: .unknown("something"), steps: [.init(channelID: Sample.lamp, on: false)]))
            $0.append(AutomationDraft(triggerID: "wake", name: "Good Morning", start: .time(Self.time(7)), steps: [.init(channelID: Sample.fan, on: true, level: 20)]))
        }
        // Room Occupied's hours, and Room Vacant's, are on the line too (F3.29, T4).
        let own = [true, false].map { BedroomDay.Part.stretch(DayStretch(isOccupied: $0, from: Self.day.from, to: Self.day.to)) }
        #expect(den.parts() == [.firstOccupied] + own + [.at(420), .sun(.sunrise), .at(994), .sun(.sunset), .at(1230), .lastOccupied, .someoneHere, .empty, .devices])
        // Without a place nobody knows when the one before sunset runs, and no device starts it.
        #expect(den.parts(nil) == [.firstOccupied] + own + [.at(420), .at(1230), .lastOccupied, .someoneHere, .empty, .other, .devices])
        for sun in [nil, Sample.sun] {
            #expect(den.read()?.day(sun: sun)?.stops.flatMap(\.automations).map(\.id).sorted() == den.home.room?.automations.map(\.id).sorted())
        }
        // No breaks, no day to hold.
        #expect(den.read()?.wakingHours == nil)
    }

    // MARK: First and Last Occupied (S3)

    @Test func whatTheEndsSay() throws {
        let den = try Den()
        #expect(den.ends()?.first.time == Self.time(6, 30) && den.ends()?.firstText == "Automations’ start")
        den.standard.setUse(RoomDayUse(), in: den.roomID)
        #expect(den.ends()?.lastText == "Automations’ end")
        den.use()
        #expect(den.ends()?.hours == Self.day)
        #expect(den.ends()?.firstText == "Automations’ start. The room’s is 5:45 AM.".replacing(" AM", with: "\u{202F}AM") || den.ends()?.firstText == "Automations’ start. The room’s is 5:45 AM.")
        den.use { ($0.first, $0.last) = (390, 1320) }
        #expect(den.ends()?.firstText == "Usual time, by the occupancy sensor")
    }

    @Test func withoutASharedTime() throws {
        let den = try Den {
            $0.append(AutomationDraft(triggerID: "air", name: "Air", start: .presence(sensorID: Sample.sensor, detected: true), conditions: [.between(Self.time(8), Self.time(21))], steps: [.init(channelID: Sample.fan, on: true, level: 20)]))
        }
        #expect(den.ends()?.hours == Self.hours(Self.time(6), Self.time(22)))
        // Nothing to say until the record is read.
        #expect(den.ends()?.firstText == "")
        den.standard.setUse(RoomDayUse(), in: den.roomID)
        #expect(den.ends()?.lastText == "Not enough days recorded yet")
        den.use { $0.last = 25 * 60 }
        #expect(den.ends()?.hours == Self.hours(Self.time(5, 45), Self.time(1)))
        #expect(den.read()?.day(sun: Sample.sun)?.stops(in: .line).last?.part == .lastOccupied)
    }

    // MARK: The bedroom's rows here (S5, S6)

    @Test func theRowsAsFound() throws {
        let den = try Den()
        #expect(den.rows == [.darkLights, .quietPurifier, .oneVacant])
        let vacant = try den.plan(.oneVacant)
        #expect(vacant.hours == nil && vacant.isReady)
        #expect(vacant.notes.contains("It runs at any hour, since this room has no bedtime."))
        #expect(vacant.say.first?.contains("at any hour") == true)
        #expect(vacant.changes.first?.draft.conditions.contains(where: \.isHours) == false)
    }

    @Test func hoursAloneAreNoRow() throws {
        let den = try Den { $0.removeAll { $0.triggerID == Sample.stripOff } ; $0[1].steps = [Sample.lamp, Sample.strip, Sample.fan].map { .init(channelID: $0, on: false) } + [.init(channelID: Sample.purifier, on: true, mode: .auto)] }
        #expect(!den.has(.oneVacant))
    }

    @Test func aNewOneRunsFirstToLast() throws {
        let den = try Den { $0.removeAll() }
        #expect(try den.plan(.quietPurifier).hours == Self.hours(Self.time(6), Self.time(22)))
        den.use()
        let plan = try den.plan(.quietPurifier)
        #expect(plan.hours == Self.hours(Self.time(5, 45), Self.time(22, 45)))
        #expect(plan.notes == ["The hours are from First to Last Occupied."])
        #expect(try den.plan(.darkLights).new?.conditions.contains(Self.limit) == true)
    }

    @Test func byTheLightLevelInsteadOfSunset() async throws {
        let den = try Den(), before = den.readings, plan = try den.plan(.darkLights)
        #expect(plan.closed == "Below 20 lux instead of after sunset")
        #expect(plan.hours == Self.day)
        await den.make(plan)
        let made = try #require(den.one(.darkLights))
        #expect(made.draft.conditions.contains(Self.limit) && !made.draft.conditions.contains(.dark(true)))
        #expect(den.home.automations.first { $0.id == Sample.occupied }?.isEnabled == false)
        #expect(!den.has(.darkLights))
        await den.undo()
        #expect(den.readings == before)
        // Without a light sensor sunset is all there is.
        #expect(try !Den(lightSensor: false).has(.darkLights))
        // One that's locked stays, and nothing is offered beside it.
        den.standard.setLocked(true, Sample.occupied, in: den.roomID)
        #expect(!den.has(.darkLights))
    }

    @Test func oneOfThisAppsOwnOnlyChangesItsLimit() async throws {
        let den = try Den { $0[0].name = StandardKind.darkLights.name(in: Sample.roomName) }
        let before = den.readings, plan = try den.plan(.darkLights)
        #expect(plan.new == nil && plan.isReady && plan.changes.map(\.id) == [Sample.occupied])
        await den.make(plan)
        #expect(den.home.automations.first { $0.id == Sample.occupied }?.draft.conditions.contains(Self.limit) == true)
        #expect(!den.has(.darkLights))
        await den.undo()
        #expect(den.readings == before)
    }

    @Test func aBedroomStillGoesBySunsetOnItsOwn() {
        let den = BedroomTemplateTests.Den { $0[0].conditions.append(.dark(true)) }
        #expect(!den.has(.darkLights))
        // It has a row that changes only that (F3h).
        #expect(den.has(.lightLevel))
    }

    // MARK: Match the Hours (S7)

    private static let mornings = [5 * 60 + 50, 6 * 60, 6 * 60 + 10]

    @Test func matchesTheHours() async throws {
        let den = try await Den.setUp()
        den.use { $0.missed = Self.mornings }
        let before = den.readings, plan = try den.plan(.matchHours)
        #expect(plan.changes.count == 2 && plan.lights.count == 2)
        #expect(plan.closed?.hasPrefix("Air and Lights") == true || plan.closed?.hasPrefix("Lights and Air") == true)
        await den.make(plan)
        #expect(den.result?.isCareful == false)
        for kind in [StandardKind.darkLights, .occupied] { #expect(den.one(kind).flatMap { SuggestionHours($0.draft.conditions) } == Self.hours(Self.time(5, 45), Self.time(22, 45))) }
        #expect(den.one(.darkLights)?.draft.conditions.contains(Self.limit) == true)
        #expect(!den.has(.matchHours))
        await den.undo()
        #expect(den.readings == before && den.has(.matchHours))
    }

    /// Only a bedroom's breaks make two of one (F3i, Z12): a second window made in Home stays one here.
    @Test func otherHoursDivideNothing() async throws {
        let gap = AutomationDraft.Condition.outside(Self.time(12, 30), Self.time(15)), pair = BreakForm(labels: ["750-900": "Nap"])
        for form in [BreakForm.one, pair] {
            let den = try await Den.setUp()
            den.use { $0.missed = Self.mornings }
            let id = try #require(den.one(.occupied)?.id)
            den.home.edit(id) { ($0.form, $0.draft.conditions) = (form, $0.draft.conditions + [gap]) }
            let old = try #require(den.one(.occupied)?.draft)
            await den.make(try den.plan(.matchHours))
            let now = try #require(den.one(.occupied))
            #expect(den.result?.isCareful == false && SuggestionHours(now.draft.conditions) != SuggestionHours(old.conditions))
            #expect(now.draft.conditions.contains(gap) && now.form == form)
            // As the editor saves it, which says nothing about breaks.
            den.home.isBedroom = den.read()?.isBedroom == true
            var draft = now.draft
            draft.conditions = draft.conditions.map { $0.isHours ? .between(Self.time(7), Self.time(21)) : $0 }
            _ = await den.home.saveAutomation(draft, enable: true)
            #expect(den.one(.occupied)?.draft.conditions == draft.conditions && den.one(.occupied)?.form == form)
        }
    }

    @Test func needsThreeMisses() async throws {
        let den = try await Den.setUp()
        den.use { $0.missed = Array(Self.mornings.prefix(2)) }
        #expect(!den.has(.matchHours))
        // One within the hours isn't one.
        den.use { $0.missed = Array(Self.mornings.prefix(2)) + [18 * 60] }
        #expect(!den.has(.matchHours))
        den.use { ($0.missed, $0.last) = (Self.mornings, nil) }
        #expect(!den.has(.matchHours))
        // None that longer hours would have helped.
        den.use { $0.missed = [250, 260, 270] }
        #expect(!den.has(.matchHours))
    }

    @Test func onlyWidens() {
        let room = Self.hours(Self.time(5, 45), Self.time(1))
        #expect(StandardRoom.widened(Self.day, to: room) == room)
        #expect(StandardRoom.widened(Self.hours(Self.time(5), Self.time(2)), to: room) == Self.hours(Self.time(5), Self.time(2)))
        #expect(StandardRoom.widened(Self.hours(Self.time(17), Self.time(22)), to: room) == Self.hours(Self.time(17), Self.time(1)))
        #expect(StandardRoom.widened(Self.hours(Self.time(21), Self.time(6)), to: room) == Self.hours(Self.time(21), Self.time(6)))
    }

    /// Hours from midnight, or nearly all day, never come out shorter.
    @Test func neverShortens() {
        let midnight = Self.hours(Self.time(0), Self.time(22)), long = Self.hours(Self.time(8), Self.time(7))
        #expect(StandardRoom.widened(midnight, to: Self.hours(Self.time(6), Self.time(0, 15))) == midnight)
        #expect(StandardRoom.widened(midnight, to: Self.hours(Self.time(6), Self.time(0))) == midnight)
        #expect(StandardRoom.widened(long, to: Self.hours(Self.time(5, 45), Self.time(22))) == long)
    }

    /// Day and evening lights: only the outer ends move, so both never run at once.
    @Test func aDaySplitInTwoStaysSplit() throws {
        let den = try Den { drafts in
            drafts[0].conditions = [.between(Self.time(6, 30), Self.time(17)), Self.limit]
            drafts.append(AutomationDraft(triggerID: "late", name: "Evening Lights", start: .presence(sensorID: Sample.sensor, detected: true),
                                          conditions: [.between(Self.time(17), Self.time(22)), Self.limit], steps: [.init(channelID: Sample.lamp, on: true, level: 30)]))
        }
        den.use { $0.missed = Self.mornings }
        let plan = try den.plan(.matchHours)
        let hours = Dictionary(uniqueKeysWithValues: plan.changes.map { ($0.id, SuggestionHours($0.draft.conditions)) })
        #expect(hours == [Sample.occupied: Self.hours(Self.time(5, 45), Self.time(17)), "late": Self.hours(Self.time(17), Self.time(22, 45))])
    }

    @Test func chipsAndKept() async throws {
        let den = try await Den.setUp()
        den.use { $0.missed = Self.mornings }
        var tweak = StandardTweak()
        tweak.hours = Self.hours(Self.time(5), Self.time(23))
        #expect(try den.plan(.matchHours, tweak).changes.allSatisfy { SuggestionHours($0.draft.conditions) == tweak.hours })
        // Narrower than now changes nothing, and the row stays to be put right.
        tweak.hours = Self.hours(Self.time(9), Self.time(20))
        #expect(try den.plan(.matchHours, tweak).isReady == false)
        let air = try #require(den.one(.occupied))
        den.standard.setLocked(true, air.id, in: den.roomID)
        let plan = try den.plan(.matchHours)
        #expect(plan.kept.map(\.id) == [air.id] && plan.changes.count == 1)
    }

    @Test func dismissedUntilTheRoomMoves() async throws {
        let den = try await Den.setUp()
        den.use { $0.missed = Self.mornings }
        den.standard.dismiss(try den.plan(.matchHours))
        #expect(!den.has(.matchHours) && den.read()?.dismissedRows().contains { $0.row == .matchHours } == true)
        den.use { ($0.missed, $0.first) = (Self.mornings, 5 * 60 + 31) }
        #expect(!den.has(.matchHours))
        den.use { ($0.missed, $0.first) = (Self.mornings, 5 * 60 + 30) }
        #expect(den.has(.matchHours))
        var choices = StandardRoomChoices()
        choices.dismissedMatch = [345, 1365]
        #expect(try JSONDecoder().decode(StandardRoomChoices.self, from: JSONEncoder().encode(choices)) == choices)
    }

    // MARK: At dusk (S8)

    @Test func turnsOnLightsAtDusk() async throws {
        let den = try await Den.setUp()
        den.use { $0.evenings = .init(recorded: 14, unlit: 7, bySunset: 7) }
        let before = den.readings, plan = try den.plan(.dusk)
        #expect(plan.new?.start == .sun(.sunset, offsetMinutes: 0))
        #expect(plan.new?.conditions == [.someoneHere(sensorID: Sample.sensor), Self.limit])
        #expect(plan.new?.steps.compactMap(\.level).sorted() == [40, 55])
        #expect(plan.closed == "Floor Lamp and Light Strip, if the room is occupied")
        await den.make(plan)
        #expect(den.one(.dusk)?.name == "Living Room - At Dusk")
        #expect(den.read()?.day(sun: Sample.sun)?.stops.first { $0.part == .sun(.sunset) }?.automations.map(\.name) == ["Living Room - At Dusk"] && !den.parts().contains(.dusk))
        #expect(den.parts(nil).last == .other)
        #expect(!den.has(.dusk))
        await den.undo()
        #expect(den.readings == before && den.has(.dusk))
        den.standard.dismiss(try den.plan(.dusk))
        #expect(!den.has(.dusk))
    }

    /// Before the lights go by the light level, the one at dusk does already.
    @Test func duskKeepsToTheLimitWithoutTheOther() throws {
        let den = try Den()
        den.use { $0.evenings = .init(recorded: 14, unlit: 8, bySunset: 8) }
        #expect(try den.plan(.dusk).new?.conditions == [.someoneHere(sensorID: Sample.sensor), Self.limit])
        let bySun = try Den(lightSensor: false)
        bySun.use { $0.evenings = .init(recorded: 14, unlit: 8, bySunset: 8) }
        #expect(try bySun.plan(.dusk).new?.conditions == [.someoneHere(sensorID: Sample.sensor)])
    }

    @Test(arguments: [(13, 13, 13, true), (13, 0, 0, true), (0, 0, 0, true), (14, 6, 6, false), (14, 7, 7, true), (15, 7, 7, false), (28, 14, 1, true), (14, 14, 0, false)])
    func theNumbersForDusk(_ recorded: Int, _ unlit: Int, _ bySunset: Int, _ isThere: Bool) async throws {
        let den = try await Den.setUp()
        den.use { $0.evenings = .init(recorded: recorded, unlit: unlit, bySunset: bySunset) }
        #expect(den.has(.dusk) == isThere)
    }

    @Test func duskHasAPlaceWhileItWaits() throws {
        let day = try #require(try Den().read()?.day(sun: Sample.sun))
        #expect(day.addingDusk(after: 15).stops.map(\.part).filter { $0 == .dusk }.count == 1)
        #expect(try Den().read()?.day(sun: nil)?.addingDusk(after: 15).stops.contains { $0.part == .dusk } == false)
    }

    @Test func someoneHereIsReadWrittenAndChecked() throws {
        let den = try Den(), here = AutomationDraft.Condition.someoneHere(sensorID: Sample.sensor)
        let draft = AutomationDraft(triggerID: "t", name: "Test", start: .sun(.sunset, offsetMinutes: 0), conditions: [here, Self.limit], steps: [.init(channelID: Sample.lamp, on: true)])
        let plan = AutomationMapping.plan(for: draft)
        #expect(plan.predicates.first == .occupied(id: Sample.sensor))
        #expect(AutomationMapping.draft(from: plan, triggerID: "t").conditions == draft.conditions)
        #expect(try JSONDecoder().decode([AutomationDraft.Condition].self, from: JSONEncoder().encode(draft.conditions)) == draft.conditions)
        let vocabulary = AutomationVocabulary(room: try #require(den.home.room))
        #expect(AutomationChecks.problems(draft, vocabulary, otherNames: []).isEmpty)
        // One on each of two sensors holds together; the same one twice doesn't.
        var room = try #require(den.home.room)
        room.sensors.append(SensorReading(id: "second", kind: .occupancy, value: 0, sensorName: "Second", updated: .now))
        var both = draft
        both.conditions = [here, .someoneHere(sensorID: "second")]
        #expect(AutomationChecks.problems(both, AutomationVocabulary(room: room), otherNames: []).isEmpty)
        both.conditions = [here, here]
        #expect(!AutomationChecks.problems(both, AutomationVocabulary(room: room), otherNames: []).isEmpty)
        var gone = draft
        gone.conditions = [.someoneHere(sensorID: Sample.lux)]
        #expect(!AutomationChecks.problems(gone, vocabulary, otherNames: []).isEmpty)
        #expect(AutomationLabels.condition(here, vocabulary).0 == "Occupied")
        // One of several, and one that isn't the room's, say which (F3n, O7).
        #expect(AutomationLabels.condition(here, AutomationVocabulary(room: room)).0 == "Presence Sensor Occupied")
        #expect(AutomationLabels.condition(.someoneHere(sensorID: "elsewhere"), vocabulary).0 == "Sensor Occupied")
    }
}

/// F3g - Living Room Template (S4, S7, S8): what the record says.
struct RoomDayUseTests {
    typealias Rule = RoomDayUse.Rule

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
    static let place = HomeUsagePlace(latitude: 40, longitude: 0)
    /// Noon on the day after the last full one.
    static let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 20, hour: 12))!

    /// `back` 1 is yesterday; hours past 24 are the next morning.
    static func second(_ back: Int, _ hour: Double) -> Int {
        Int(calendar.startOfDay(for: now).timeIntervalSince1970) - back * 86_400 + Int((hour * 3600).rounded())
    }
    static let start = second(40, 0), end = Int(now.timeIntervalSince1970)

    static func use(_ stays: [(back: Int, from: Double, to: Double)], gaps: [Range<Int>] = [], lights: RoomDayUse.Lights? = nil, lux: RoomLux? = nil, hasLightSensor: Bool = false, place: HomeUsagePlace? = nil) -> RoomDayUse {
        let known = UsageRanges.subtract(UsageRanges.union(gaps), from: start..<end)
        let occupied = UsageRanges.intersection(UsageRanges.union(stays.map { second($0.back, $0.from)..<second($0.back, $0.to) }), known)
        let empty = known.flatMap { UsageRanges.subtract(occupied, from: $0) }
        return RoomDayUse(occupied: occupied, empty: empty, lights: lights, lux: lux, hasLightSensor: hasLightSensor, limit: 20, place: place, now: now, calendar: calendar)
    }
    static let off = RoomDayUse.Lights(on: [], recorded: [start..<end])

    @Test func theUsualTimes() {
        // 5:50, 6:05, 6:20, 6:35, 6:50, and out at 9:01 to 10:01 PM.
        var stays: [(back: Int, from: Double, to: Double)] = []
        for day in 0..<5 {
            let later = Double(day) / 4, first: Double = 5 + 50.0 / 60, last: Double = 21 + 1.0 / 60
            stays.append((back: day + 1, from: first + later, to: 8))
            stays.append((back: day + 1, from: 18, to: last + later))
        }
        let use = Self.use(stays)
        #expect(use.days == 28)
        // The second earliest rounds down, the second latest up.
        #expect(use.first == 6 * 60)
        #expect(use.last == 22 * 60)
    }

    @Test func fourDaysSayNothing() {
        let use = Self.use((1...4).map { (back: $0, from: 6.0, to: 7.0) })
        #expect(use.first == nil && use.last == nil && use.days == 28)
    }

    @Test func whatCountsAsAStay() {
        // Under 5 minutes, before 4 AM, and a first one after noon.
        let short = Self.use((1...10).map { (back: $0, from: 6.0, to: 6 + 299.0 / 3600) })
        #expect(short.first == nil && short.last == nil)
        #expect(Self.use((1...10).map { (back: $0, from: 6.0, to: 6 + 300.0 / 3600) }).first == 360)
        #expect(Self.use((1...10).map { (back: $0, from: 3.5, to: 3.9) }).first == nil)
        let late = Self.use((1...10).map { (back: $0, from: 12.0, to: 13.0) })
        #expect(late.first == nil && late.last == 13 * 60)
    }

    @Test func pastMidnight() {
        #expect(Self.use((1...10).map { (back: $0, from: 23.0, to: 25.1) }).last == 25 * 60 + 15)
        // Someone still there at 2 AM counts until then.
        #expect(Self.use((1...10).map { (back: $0, from: 23.0, to: 27.0) }).last == 26 * 60)
    }

    @Test func daysWithAGapAreLeftOut() {
        let stays = (1...6).map { (back: $0, from: 6.0, to: 7.0) }
        let gaps = [Self.second(1, 15)..<Self.second(1, 15) + 300, Self.second(2, 25)..<Self.second(2, 25.5)]
        #expect(Self.use(stays, gaps: gaps).days == 26)
        #expect(Self.use(stays, gaps: gaps).first == nil)
        // Too short to hide a stay, or in the hours nobody asks about.
        #expect(Self.use(stays, gaps: [Self.second(1, 15)..<Self.second(1, 15) + 299, Self.second(1, 3)..<Self.second(1, 3.9)]).days == 28)
    }

    @Test func missesInTheDark() {
        // In at 5 AM and at noon, every day for six days.
        var stays: [(back: Int, from: Double, to: Double)] = []
        for day in 1...6 { stays += [(back: day, from: 5, to: 6), (back: day, from: 12.5, to: 22)] }
        #expect(Self.use(stays).missed.isEmpty)
        #expect(Self.use(stays, lights: Self.off, place: Self.place).missed == Array(repeating: 300, count: 6))
        // Neither a light sensor nor a place says it was dark.
        #expect(Self.use(stays, lights: Self.off).missed.isEmpty)
        // Lit within 10 minutes, or not known.
        let lit = RoomDayUse.Lights(on: [Self.second(2, 5) + 600..<Self.second(2, 6), Self.second(1, 5) + 599..<Self.second(1, 6)], recorded: [Self.start..<Self.second(3, 5.05), Self.second(3, 6)..<Self.end])
        #expect(Self.use(stays, lights: lit, place: Self.place).missed.count == 4)
        // By the light sensor, where there is one.
        #expect(Self.use(stays, lights: Self.off, lux: Self.lux { _ in 19 }, hasLightSensor: true).missed.count == 12)
        #expect(Self.use(stays, lights: Self.off, lux: Self.lux { _ in 20 }, hasLightSensor: true).missed.isEmpty)
        #expect(Self.use(stays, lights: Self.off, hasLightSensor: true, place: Self.place).missed.isEmpty)
    }

    static func lux(_ level: (Double) -> Double?) -> RoomLux {
        RoomLux(start: start, lux: (0..<(end - start) / UsageBlock.slot).map { slot in level(Double(slot * UsageBlock.slot % 86_400) / 3600) })
    }

    /// Sunset there is from about 5:40 to 6:10 PM over those days.
    @Test func evenings() {
        let stays = (1...20).map { (back: $0, from: 16.0, to: 22.0) }
        // Dark from 5:30 PM: before sunset, so it would help.
        let dark = Self.use(stays, lights: Self.off, lux: Self.lux { $0 >= 17.5 ? 5 : 100 }, hasLightSensor: true, place: Self.place)
        #expect(dark.evenings == .init(recorded: 28, unlit: 20, bySunset: 20) && dark.hasDarkEvenings)
        // Dark half an hour after it.
        #expect(Self.use(stays, lights: Self.off, lux: Self.lux { $0 >= 18.75 ? 5 : 100 }, hasLightSensor: true, place: Self.place).evenings == .init(recorded: 28, unlit: 20, bySunset: 0))
        // Never, or too early.
        for hour in [23.0, 16.0] { #expect(Self.use(stays, lights: Self.off, lux: Self.lux { $0 >= hour ? 5 : 100 }, hasLightSensor: true, place: Self.place).evenings?.unlit == 0) }
        // Coming in after it's dark isn't being there.
        #expect(Self.use((1...20).map { (back: $0, from: 18.6, to: 22.0) }, lights: Self.off, lux: Self.lux { $0 >= 17.5 ? 5 : 100 }, hasLightSensor: true, place: Self.place).evenings?.unlit == 0)
        // No light sensor: by the sun. No place, or no lights: not known.
        #expect(Self.use(stays, lights: Self.off, place: Self.place).evenings == .init(recorded: 28, unlit: 20, bySunset: 20))
        #expect(Self.use(stays, lights: Self.off).evenings == nil && Self.use(stays, place: Self.place).evenings == nil)
        // An evening whose light level or lights weren't recorded isn't one.
        #expect(Self.use(stays, lights: Self.off, lux: Self.lux { $0 > 17.5 && $0 < 17.6 ? nil : 100 }, hasLightSensor: true, place: Self.place).evenings?.recorded == 0)
        #expect(Self.use(stays, lights: .init(on: [], recorded: [Self.start..<Self.second(10, 0)]), place: Self.place).evenings?.recorded ?? 0 < 28)
        // A light on within 10 minutes of it.
        #expect(Self.use(stays, lights: .init(on: UsageRanges.union((1...20).map { Self.second($0, 17.6)..<Self.second($0, 22) }), recorded: [Self.start..<Self.end]), lux: Self.lux { $0 >= 17.5 ? 5 : 100 }, hasLightSensor: true, place: Self.place).evenings?.unlit == 0)
    }

    /// The sample home's own record, all the way through.
    @Test @MainActor func readsTheRecord() async {
        let library = SampleUsage.library()
        let use = await library.roomUse(.init(sensors: [SampleLivingRoom.accessory], lights: [], hasLightSensor: true, limit: 20), place: .sample, now: .now)
        #expect(use.days > 0 && use.evenings == nil && use.missed.isEmpty)
        #expect(use.first.map { (6 * 60 + 30...7 * 60).contains($0) } == true)
        #expect(use.last.map { (21 * 60 + 30...22 * 60).contains($0) } == true)
        let none = await library.roomUse(.init(sensors: ["nothing"], lights: [], hasLightSensor: true, limit: 20), place: nil, now: .now)
        #expect(none == RoomDayUse())
    }
}
