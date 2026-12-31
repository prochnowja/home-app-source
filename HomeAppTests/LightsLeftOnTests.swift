import Foundation
import Testing
@testable import HomeApp

/// F43 - Suggestion Counts on Rooms, step 2: the lights a hand leaves on (L1 to L6), against made-up homes only.
@MainActor
struct LightsLeftOnTests {
    typealias Living = SampleLivingRoom
    typealias Bed = SampleBedroom

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    /// One trip a day from today back, at these times.
    private static func trips(_ times: (hour: Int, minutes: Int)...) -> LightTrips {
        Living.tableTrips(times.enumerated().map { (daysAgo: $0.offset + 1, hour: $0.element.hour, minutes: $0.element.minutes) })
    }
    private static let usual = Living.tableTrips()

    /// All set up, with a Table Lamp that nothing turns on or off.
    private static func living(_ trips: LightTrips = usual, setUp: Bool = true, _ change: (inout [AutomationDraft]) -> Void = { _ in }) async throws -> SharedRoomTests.Den {
        let den = try SharedRoomTests.Den { drafts in change(&drafts) }
        den.home.room = den.home.room.map(Living.withTableLamp)
        if setUp { for row in [StandardRow.darkLights, .quietPurifier, .oneVacant] { await den.make(try den.plan(row)) } }
        den.use { $0.leftOn = [Living.table: trips] }
        return den
    }
    private static func off(_ den: SharedRoomTests.Den) -> Set<String> {
        Set(den.home.automations.filter { $0.isEnabled }.flatMap(\.draft.steps).filter { $0.turnsOn == false }.map(\.channelID))
    }
    private static func edit(_ den: SharedRoomTests.Den, _ kind: StandardKind, _ change: (inout HomeAutomations.Automation) -> Void) throws {
        let id = try #require(den.one(kind)?.id)
        var all = den.home.automations
        for index in all.indices where all[index].id == id { change(&all[index]) }
        den.home.set(all)
    }

    // MARK: The row (L1, L2, L4)

    @Test func aRowOfItsOwn() async throws {
        let den = try await Self.living(), before = den.readings, hours = den.one(.vacant).flatMap { SuggestionHours($0.draft.conditions) }
        let plan = try den.plan(.oneVacant)
        #expect(plan.title == "Add Table Lamp to Vacant")
        #expect(plan.leftOn == "Left on 4 times, 2 h 10 min")
        #expect(plan.closed == nil)
        #expect(plan.say.first == "The Table Lamp was left on 4 times in the last week, 2 h 10 min in all.")
        #expect(plan.lights.filter(\.isIncluded).map(\.id) == [Living.table] && plan.isAboutLights && plan.hours == hours)
        await den.make(plan)
        #expect(Self.off(den).contains(Living.table) && !den.has(.oneVacant))
        await den.undo()
        #expect(den.readings == before && den.has(.oneVacant))
    }

    @Test func itsHoursStay() async throws {
        let den = try await Self.living()
        try Self.edit(den, .vacant) { $0.draft.conditions = [.between(Self.time(8), Self.time(17))] }
        let plan = try den.plan(.oneVacant)
        #expect(plan.hours == SuggestionHours(from: Self.time(8), to: Self.time(17)) && plan.leftOn == "Left on 4 times, 2 h 10 min")
        #expect(plan.changes.first?.draft.conditions == [.between(Self.time(8), Self.time(17))] && plan.notes.isEmpty)
        // Only the ones it would have caught: 2 PM and 4 PM.
        try Self.edit(den, .vacant) { $0.draft.conditions = [.between(Self.time(13), Self.time(17))] }
        #expect(try den.plan(.oneVacant).leftOn == "Left on 2 times, 45 min")
        try Self.edit(den, .vacant) { $0.draft.conditions = [.between(Self.time(15), Self.time(17))] }
        #expect(!den.has(.oneVacant))
    }

    @Test func theBar() async throws {
        for (trips, isThere) in [(Self.trips((9, 20), (10, 10)), true), (Self.trips((9, 45)), false), (Self.trips((9, 15), (10, 14)), false), (Self.trips((9, 40), (10, 9)), false)] {
            #expect(try await Self.living(trips).has(.oneVacant) == isThere)
        }
    }

    @Test func itJoinsTheRowThereIs() async throws {
        let den = try await Self.living(setUp: false), plan = try den.plan(.oneVacant)
        #expect(plan.title == "Use One Vacant" && plan.leftOn == nil && plan.closed?.contains("Left on") != true && den.rows.count { $0 == .oneVacant } == 1)
        #expect(plan.lights.first { $0.id == Living.table }?.isIncluded == true && !plan.isAboutLights)
        #expect(plan.lights.count { $0.id == Living.table } == 1)
        // Without the trips it's offered, not included.
        den.use()
        #expect(try den.plan(.oneVacant).lights.first { $0.id == Living.table }?.isIncluded == false)
    }

    @Test func addVacantIncludesIt() async throws {
        let den = try await Self.living(setUp: false) { $0.removeAll { $0.triggerID != Living.occupied } }, plan = try den.plan(.oneVacant)
        #expect(plan.title == "Add Vacant" && plan.new?.steps.contains { $0.channelID == Living.table && $0.on == false } == true)
        #expect(plan.lights.count { $0.id == Living.table } == 1 && plan.say.contains { $0.contains("Table Lamp was left on 4 times") })
        den.use()
        #expect(try den.plan(.oneVacant).new?.steps.contains { $0.channelID == Living.table } == false)
    }

    @Test func dismissedByLight() async throws {
        let den = try await Self.living(), plan = try den.plan(.oneVacant)
        den.standard.dismiss(plan)
        #expect(!den.has(.oneVacant) && !den.standard.choices(in: den.roomID).dismissed.contains(.vacant))
        let back = try #require(den.read()?.dismissedRows().first { $0.row == .oneVacant })
        #expect(back.title == "Add Table Lamp to Vacant")
        // Another light is still asked about, by itself.
        try Self.edit(den, .vacant) { $0.draft.steps.removeAll { $0.channelID == Living.strip } }
        try Self.edit(den, .darkLights) { $0.draft.steps.removeAll { $0.channelID == Living.strip } }
        den.use { $0.leftOn = [Living.table: Self.usual, Living.strip: Self.usual] }
        #expect(try den.plan(.oneVacant).title == "Add Light Strip to Vacant")
        den.standard.bringBack(back)
        let both = try den.plan(.oneVacant)
        #expect(both.title == "Add 2 Lights to Vacant")
        // Both were on for the same trips, which are counted once.
        #expect(both.leftOn == "Left on 4 times, 2 h 10 min")
        // One left out isn't asked about again, and Undo asks about it again.
        var tweak = StandardTweak()
        tweak.lights[Living.strip] = false
        await den.make(try den.plan(.oneVacant, tweak))
        #expect(!den.has(.oneVacant) && den.standard.choices(in: den.roomID).leftAlone == [StandardAsk.vacant.key(Living.strip)])
        #expect(den.standard.choices(in: den.roomID).dismissedDevices.isEmpty)
        await den.undo()
        #expect(try den.plan(.oneVacant).title == "Add 2 Lights to Vacant")
    }

    /// The whole row was dismissed before: a light that's left on is still asked about, and nothing else.
    @Test func aDismissedVacantStillAsks() async throws {
        let den = try await Self.living(setUp: false)
        den.standard.change(den.roomID) { $0.dismissed.insert(.vacant) }
        let plan = try den.plan(.oneVacant)
        #expect(plan.title == "Add Table Lamp to Vacant" && plan.lights.map(\.id) == [Living.table] && plan.changes.count == 1)
        await den.make(plan)
        #expect(!den.has(.oneVacant) && den.standard.choices(in: den.roomID).dismissed.contains(.vacant))
    }

    // MARK: When it isn't asked (L1, L3, L4)

    @Test func notWhereSomethingTurnsItOff() async throws {
        let den = try await Self.living(), extra = den.home.automations
        // Any hour, so every trip could count.
        func has(_ draft: AutomationDraft, _ change: (inout HomeAutomations.Automation) -> Void = { _ in }) -> Bool {
            var automation = SuggestionDen.automation(draft)
            change(&automation)
            den.home.set(extra + [automation])
            guard let read = den.read() else { return false }
            return read.lightsLeftOn([], read.items).map(\.id) == [Living.table]
        }
        let empty = AutomationDraft.Start.presence(sensorID: Living.sensor, detected: false), off = AutomationDraft.Step(channelID: Living.table, on: false)
        #expect(!has(AutomationDraft(triggerID: "x", name: "X", start: empty, steps: [off])))
        // One that's paused comes back; one that's off doesn't.
        #expect(!has(AutomationDraft(triggerID: "x", name: "X", start: empty, steps: [off])) { ($0.isEnabled, $0.pausedUntil) = (false, .distantFuture) })
        #expect(has(AutomationDraft(triggerID: "x", name: "X", start: empty, steps: [off])) { $0.isEnabled = false })
        // What can't be read could.
        #expect(!has(AutomationDraft(triggerID: "x", name: "X", start: empty, steps: [.init(channelID: "other", on: false)])) { $0.hasUnread = true })
        #expect(!has(AutomationDraft(triggerID: "x", name: "X", start: .unknown("?"), steps: [off])) { $0.hasStart = false })
        #expect(!has(AutomationDraft(triggerID: "x", name: "X", start: .button(buttonID: "b", press: .single), steps: [.init(channelID: Living.table, on: true)], turnOffAfterMinutes: 10)))
        // At night, by a set time, isn't as the room empties.
        #expect(has(AutomationDraft(triggerID: "x", name: "X", start: .time(Self.time(23)), steps: [off])))
        // By a hand's button, or along with a switch, it's still left on by hand.
        let on = [AutomationDraft.Step(channelID: Living.table, on: true)]
        #expect(has(AutomationDraft(triggerID: "x", name: "X", start: .button(buttonID: "b", press: .single), steps: on)))
        #expect(has(AutomationDraft(triggerID: "x", name: "X", start: .power(channelID: "other", on: true), steps: on)))
        // As someone comes home, which this app can't show but knows.
        #expect(has(AutomationDraft(triggerID: "x", name: "X", start: .unknown("?"), steps: on)) { $0.otherStarts = [HomeAutomations.people] })
        #expect(!has(AutomationDraft(triggerID: "x", name: "X", start: .unknown("?"), steps: on)) { $0.otherStarts = ["a location"] })
        // At dusk for someone who's there already.
        #expect(has(AutomationDraft(triggerID: "x", name: "X", start: .sun(.sunset, offsetMinutes: 0), conditions: [.someoneHere(sensorID: Living.sensor)], steps: on)))
    }

    /// Vacant would turn it off again the first time the room empties.
    @Test func notWhereAnAutomationMeansItToBeOn() async throws {
        let den = try await Self.living(), extra = den.home.automations
        func has(_ start: AutomationDraft.Start, vacant: SuggestionHours? = nil, orAt hours: SuggestionHours?? = nil) -> Bool {
            den.home.set(extra + [SuggestionDen.automation(AutomationDraft(triggerID: "x", name: "X", start: start, steps: [.init(channelID: Living.table, on: true)]))])
            guard let read = den.read() else { return false }
            return !read.lightsLeftOn(vacant.map { [.between($0.from, $0.to)] } ?? [], orAt: hours, read.items).isEmpty
        }
        // Vacant runs at any hour.
        for start in [AutomationDraft.Start.time(Self.time(9)), .time(Self.time(20)), .time(Self.time(23)), .time(Self.time(5, 30)), .sun(.sunset, offsetMinutes: 0), .sun(.sunrise, offsetMinutes: 0),
                      .reading(sensorID: Living.lux, above: false, value: 20), .presence(sensorID: "hall", detected: true), .presence(sensorID: Living.sensor, detected: false), .unknown("?")] {
            #expect(!has(start), "\(start)")
        }
        // Once it's done for the day it doesn't matter, unless adding would lengthen its hours.
        let day = SuggestionHours(from: Self.time(8), to: Self.time(15))
        for start in [AutomationDraft.Start.time(Self.time(20)), .sun(.sunset, offsetMinutes: 0)] {
            #expect(has(start, vacant: day) && !has(start, vacant: day, orAt: .some(nil)))
        }
        #expect(!has(.time(Self.time(7)), vacant: day) && !has(.time(Self.time(5, 30)), vacant: day) && !has(.sun(.sunset, offsetMinutes: -120), vacant: day))
        #expect(!den.has(.oneVacant))
    }

    /// One that's new to the room too: dismissed as left on, it doesn't come back as a new light.
    @Test func aNewLightIsDismissedOnce() async throws {
        let den = try SharedRoomTests.Den()
        for row in [StandardRow.darkLights, .quietPurifier, .oneVacant] { await den.make(try den.plan(row)) }
        let known = try #require(den.read()).room
        den.standard.change(den.roomID) { $0.known = StandardRoom.deviceIDs(known) }
        den.home.room = den.home.room.map(Living.withTableLamp)
        func adds() -> Bool { den.read()?.rows().contains { $0.group == .empty && $0.lights.contains { $0.id == Living.table } } == true }
        #expect(adds())
        den.use { $0.leftOn = [Living.table: Self.usual] }
        let plan = try den.plan(.oneVacant)
        #expect(plan.title == "Add Table Lamp to Vacant" && den.read()?.rows().count { $0.group == .empty } == 1)
        den.standard.dismiss(plan)
        #expect(!adds())
    }

    @Test func notWhereVacantCantBeChanged() async throws {
        let den = try await Self.living(), id = try #require(den.one(.vacant)?.id), before = den.home.automations
        den.standard.setLocked(true, id, in: den.roomID)
        #expect(!den.has(.oneVacant))
        den.standard.setLocked(false, id, in: den.roomID)
        #expect(den.has(.oneVacant))
        try Self.edit(den, .vacant) { ($0.isEnabled, $0.pausedUntil) = (false, .distantFuture) }
        #expect(!den.has(.oneVacant))
        den.home.set(before)
        // Whether a door was open isn't known.
        try Self.edit(den, .vacant) { $0.draft.conditions.append(.contact(sensorID: "door", open: true)) }
        #expect(!den.has(.oneVacant))
    }

    @Test func aBreakDoesntCount() async throws {
        let den = try await Self.living(Self.trips((12, 60), (13, 60), (9, 20)))
        #expect(try den.plan(.oneVacant).leftOn == "Left on 3 times, 2 h 20 min")
        try Self.edit(den, .vacant) { $0.draft.conditions.append(.outside(Self.time(12, 30), Self.time(15))) }
        let plan = try den.plan(.oneVacant)
        #expect(plan.leftOn == "Left on 2 times, 50 min")
        #expect(plan.changes.first?.draft.conditions.contains(.outside(Self.time(12, 30), Self.time(15))) == true)
    }

    @Test func neverAtNight() async throws {
        // 10 PM to 6 AM, in a room without a bedtime, and only until 10.
        #expect(try await !Self.living(Self.trips((22, 60), (23, 90), (2, 120), (5, 50))).has(.oneVacant))
        #expect(try await Self.living(Self.trips((21, 300), (20, 300))).plan(.oneVacant).leftOn == "Left on 2 times, 3 h")
        // Until the bedtime scenes are read there's no telling.
        let den = try await Self.living()
        den.bedtimes = nil
        #expect(den.read()?.lightsLeftOn([], den.read()?.items ?? []).isEmpty == true)
    }

    @Test func aBedroomsOwnHours() throws {
        let den = BedroomTemplateTests.Den()
        func left(_ trips: LightTrips) throws -> [LightLeftOn] {
            var read = try #require(den.read()), use = RoomDayUse()
            use.leftOn = [Bed.glow: trips]
            read.use = use
            // Nothing else turns it on or off here.
            read.home.automations = read.home.automations.map { var one = $0; one.draft.steps.removeAll { $0.channelID == Bed.glow }; return one }
            return read.lightsLeftOn([], read.items)
        }
        // Bedtime is 8 PM, and wake-up 6:30 AM.
        #expect(try left(Self.trips((9, 20), (10, 20))).map(\.id) == [Bed.glow])
        #expect(try left(Self.trips((20, 60), (21, 60), (6, 60), (3, 60))).isEmpty)
        #expect(try left(Self.trips((19, 300), (18, 20))).first?.trips.map(\.count).sorted() == [1200, 3600])
    }

    // MARK: Beside Suggest Changes, and the recording (L5, L6)

    @Test func whatTheRecordingSays() throws {
        let calendar = SuggestionDen.calendar(), at = { SuggestionDen.at($0, $1) }
        func trips(on: [Range<Int>], occupied: [Range<Int>], recorded: [Range<Int>], now: Int) -> LightTrips? {
            SuggestionDen.use("spot", SuggestionDen.history(on: ["spot": on], occupied: occupied, recorded: recorded), now: now, calendar).flatMap(LightTrips.init)
        }
        let whole = [at(4, 0)..<at(6, 0)], stays = [at(4, 8)..<at(4, 9), at(5, 8)..<at(5, 9), at(5, 17)..<at(5, 20)]
        // On as it emptied twice, and once switched on in the empty room.
        let found = trips(on: [at(4, 8)..<at(4, 10), at(4, 14)..<at(4, 16), at(5, 8)..<at(5, 11)], occupied: stays, recorded: whole, now: at(6, 0))
        #expect(found?.trips.map(\.start) == [at(4, 9), at(5, 9)] && found?.trips.map(\.time.seconds) == [3600, 7200] && found?.trips.map(\.time.minute) == [540, 540])
        // Off before it emptied, someone still using it.
        #expect(trips(on: [at(4, 8)..<at(4, 9), at(5, 17)..<at(5, 20)], occupied: stays, recorded: whole, now: at(6, 0)) == nil)
        // One that's still going on isn't one yet.
        #expect(trips(on: [at(4, 8)..<at(4, 10), at(5, 8)..<at(6, 0)], occupied: [at(4, 8)..<at(4, 9), at(5, 8)..<at(5, 9)], recorded: whole, now: at(6, 0)) == nil)
        // Less than a day recorded.
        #expect(trips(on: [at(4, 8)..<at(4, 10), at(4, 11)..<at(4, 13)], occupied: [at(4, 8)..<at(4, 9), at(4, 11)..<at(4, 12)], recorded: [at(4, 0)..<at(4, 20)], now: at(4, 20)) == nil)
    }

    @Test func onlyARoomWithADayAsks() throws {
        let den = try SharedRoomTests.Den(), room = try #require(den.home.room)
        let read = try #require(den.read())
        #expect(RoomUseRequest(room, read).leftOn.map(\.id) == read.lights.map(\.id) && !read.lights.isEmpty)
        #expect(RoomUseRequest(room, nil).leftOn.isEmpty)
        den.bedtimes = nil
        #expect(RoomUseRequest(room, den.read()).leftOn.isEmpty)
    }

    @Test func aSuggestionAboutItDoesntShow() async throws {
        for isDismissed in [false, true] {
            let den = try await Self.living()
            if isDismissed { den.standard.change(den.roomID) { $0.dismissed.insert(.vacant) } }
            let read = try #require(den.read()), light = try #require(read.lights.first { $0.id == Living.table })
            let history = SuggestionDen.history(on: [light.id: SuggestionDen.recorded], occupied: [], recorded: SuggestionDen.recorded)
            let facts = SuggestionFacts.make(light, use: try #require(SuggestionDen.use(light.id, history, now: SuggestionDen.at(6, 0))), in: read.room, home: read.home)
            let change = SuggestionChange.new(start: .presence(sensorID: Living.sensor, detected: false), hours: SuggestionHours(from: Self.time(9), to: Self.time(17)), [.init(light: light.id, on: false)])
            let made = Suggestion.make([SuggestionPlan(changes: [change], facts: [facts])], records: [:], roomID: den.roomID, room: Living.roomName, date: .now)
            #expect(made.count == 1 && den.read()?.covered(made).count == 1)
            den.use()
            #expect(den.read()?.covered(made).isEmpty == true)
        }
    }
}
