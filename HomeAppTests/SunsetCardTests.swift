import Foundation
import Testing
@testable import HomeApp

/// F3n - Sunset as One Event (O1 to O5), in a bedroom and a shared room, against a made-up home only.
@MainActor
struct SunsetCardTests {
    typealias Bedroom = BedroomTemplateTests.Den
    typealias Shared = SharedRoomTests.Den
    typealias Sample = SampleBedroom
    typealias Living = SampleLivingRoom
    typealias Part = BedroomDay.Part

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    private static let sun = Living.sun, shade = "Window Shade"
    private static let atSunset = AutomationDraft.Start.sun(.sunset, offsetMinutes: 0)

    /// Where those with hours are on the line, Occupied first (F3.29, T4).
    private static func own(until last: TimeOfDay) -> [Part] { [true, false].map { .stretch(DayStretch(isOccupied: $0, from: time(6, 30), to: last)) } }
    private static let early = Part.stretch(DayStretch(isOccupied: false, from: time(6), to: time(20, 38)))

    private static func draft(_ id: String, _ start: AutomationDraft.Start, _ light: String, name: String? = nil) -> AutomationDraft {
        AutomationDraft(triggerID: id, name: name ?? "Extra \(id)", start: start, steps: [.init(channelID: light, on: true, level: 10)])
    }
    /// Listed the other way round from how the card has them.
    private static func three(_ room: String, _ light: String) -> [AutomationDraft] {
        [draft("other", atSunset, light), draft("dusk", atSunset, light, name: StandardKind.dusk.name(in: room)),
         AutomationDraft(triggerID: "shade", name: StandardKind.closeShade.name(in: room), start: atSunset, steps: [.init(channelID: shade, position: 0)])]
    }
    private static func ids(_ day: BedroomDay?, _ part: Part) -> [String]? { day?.stops.first { $0.part == part }?.automations.map(\.id) }

    // MARK: O1 One card

    @Test func aBedroomsAreInOneCard() {
        let den = Bedroom { $0 += Self.three("Bedroom", "bedroom-glow") }, day = den.day(Self.sun)
        #expect(Self.ids(day, .sun(.sunset)) == ["shade", "dusk", "other"] && den.isWhole(Self.sun))
        #expect(day?.stops.map(\.part) == [Self.early, .goodMorning] + Self.own(until: Self.time(20)) + [.sun(.sunrise), .sun(.sunset), .bedtime, .someoneHere, .empty])
        #expect(day?.stops.first { $0.part == .sun(.sunset) }?.time == Self.sun.set)
    }

    @Test func aSharedRoomsAreInOneCard() throws {
        let den = try Shared(shades: [Self.shade]) { $0 += Self.three(Living.roomName, Living.lamp) }, day = den.read()?.day(sun: Self.sun)
        #expect(Self.ids(day, .sun(.sunset)) == ["shade", "dusk", "other"])
        #expect(den.parts() == [.firstOccupied] + Self.own(until: Self.time(22)) + [.sun(.sunrise), .sun(.sunset), .at(1230), .lastOccupied, .someoneHere, .empty])
        #expect(day?.stops.flatMap(\.automations).map(\.id).sorted() == den.home.room?.automations.map(\.id).sorted())
    }

    /// After a break too, once, though what it stops is there twice.
    @Test func withABreak() {
        let nap = StandardBreak(label: "Nap", from: Self.time(12, 30), to: Self.time(15), stops: [Sample.occupied])
        let den = Bedroom { drafts in
            for index in drafts.indices where drafts[index].triggerID == Sample.occupied { drafts[index].conditions.append(nap.condition) }
            drafts += Self.three("Bedroom", "bedroom-glow")
        }
        den.standard.change(den.roomID) { $0.breaks = [nap] }
        let day = den.day(Self.sun)
        #expect(day?.stops.map(\.part) == [Self.early, .goodMorning, .stretch(DayStretch(isOccupied: true, from: Self.time(6, 30), to: Self.time(12, 30))), Self.own(until: Self.time(20))[1], .sun(.sunrise), .pause(nap.id),
                                             .stretch(DayStretch(isOccupied: true, from: Self.time(15), to: Self.time(20))), .sun(.sunset), .bedtime, .someoneHere, .empty])
        #expect(Self.ids(day, .sun(.sunset)) == ["shade", "dusk", "other"])
        #expect(day.map { Set($0.stops.map(\.id)).count == $0.stops.count } == true)
    }

    /// Without a place nobody knows when that is, so they're under Other as before.
    @Test func withoutAPlace() throws {
        let den = Bedroom { $0 += Self.three("Bedroom", "bedroom-glow") }
        #expect(Self.ids(den.day(), .other)?.sorted() == ["dusk", "other", "shade"] && den.day()?.hasSunset == false && den.isWhole())
        let shared = try Shared(shades: [Self.shade]) { $0 += Self.three(Living.roomName, Living.lamp) }
        #expect(Self.ids(shared.read()?.day(sun: nil), .other)?.sorted() == ["dusk", "other", "shade"])
        // Nor has a row that waits a place, unless it's for a set time.
        let placed = try #require(den.day()).placing([.dusk, .closeShade], [])
        #expect(placed.parts.isEmpty && placed.day == den.day())
    }

    // MARK: O3 Rows that wait

    private func check(_ day: BedroomDay, _ dusk: (StandardTweak) throws -> StandardPlan, _ shade: ((StandardTweak) throws -> StandardPlan)?) throws {
        let rows: Set<StandardRow> = shade == nil ? [.dusk] : [.dusk, .closeShade]
        func place(_ later: Int? = nil, _ time: TimeOfDay? = nil) throws -> (day: BedroomDay, parts: [StandardRow: Part]) {
            var first = StandardTweak(), second = StandardTweak()
            (first.sunsetOffset, second.time) = (later, time)
            return day.placing(rows, [try dusk(first)] + (try shade.map { [try $0(second)] } ?? []))
        }
        func sunset(_ day: BedroomDay) throws -> BedroomDay.Stop { try #require(day.stops.first { $0.part == .sun(.sunset) }) }
        #expect(try sunset(day).isMarker)

        let now = try place(0)
        #expect(now.parts[.dusk] == .sun(.sunset) && now.parts[.closeShade] == (shade == nil ? nil : .sun(.sunset)))
        #expect(try !sunset(now.day).isMarker && now.day.stops.map(\.part) == day.stops.map(\.part))

        // One moved to later has its own place, and the other stays.
        let later = try place(30)
        #expect(later.parts[.dusk] == .dusk && later.day.stops.first { $0.part == .dusk }?.time == Self.time(17, 34))
        #expect(try sunset(later.day).isMarker == (shade == nil))
        guard shade != nil else { return }
        // The same minute as today's sunset, by the clock, is still its own (O4).
        let timed = try place(0, Self.sun.set)
        #expect(timed.parts == [.dusk: .sun(.sunset), .closeShade: .shade] && timed.day.stops.first { $0.part == .shade }?.time == Self.sun.set)
        let both = try place(30, Self.time(18))
        #expect(try sunset(both.day).isMarker && both.parts == [.dusk: .dusk, .closeShade: .shade])
        // What one came to, once there's no row for it, is at sunset.
        #expect(day.placing([.closeShade], []).parts == [.closeShade: .sun(.sunset)])
    }

    @Test func rowsWaitInABedroomsCard() throws {
        var room = Sample.room()
        Sample.split(&room)
        let den = Bedroom { $0 = room.automations.compactMap(\.draft) }
        den.use = RoomDayUse()
        den.home.room?.fixtures = [RoomFixture(id: Self.shade, name: Self.shade, kind: .shade, reachable: true, state: 100, target: 100, writable: true)]
        try check(try #require(den.day(Self.sun)), { try den.plan(.dusk, $0) }, { try den.plan(.closeShade, $0) })
    }

    @Test func rowsWaitInASharedRoomsCard() async throws {
        let den = try Shared(shades: [Self.shade])
        den.sun = Self.sun
        for row in [StandardRow.darkLights, .quietPurifier, .oneVacant] { await den.make(try den.plan(row)) }
        den.use()
        let day = try #require(den.read()?.day(sun: Self.sun))
        try check(day, { try den.plan(.dusk, $0) }, { try den.plan(.closeShade, $0) })
        try check(day, { try den.plan(.dusk, $0) }, nil)

        for row in [StandardRow.dusk, .closeShade] { await den.make(try den.plan(row)) }
        let stop = try #require(den.read()?.day(sun: Self.sun)?.stops.first { $0.part == .sun(.sunset) })
        #expect(stop.automations.map(\.name) == ["Living Room - Close Shade", "Living Room - At Dusk"] && !stop.isMarker)
    }

    // MARK: O4 Not at sunset

    @Test func whatIsntAtSunsetKeepsItsOwn() throws {
        let set = Self.sun.set, drafts = [Self.draft("before", .sun(.sunset, offsetMinutes: -10), Living.lamp), Self.draft("after", .sun(.sunset, offsetMinutes: 15), Living.lamp),
                                         Self.draft("clock", .time(set), Living.lamp)]
        let den = try Shared { $0 += drafts }, day = den.read()?.day(sun: Self.sun)
        #expect(den.parts() == [.firstOccupied] + Self.own(until: Self.time(22)) + [.sun(.sunrise), .at(set.minutes - 10), .sun(.sunset), .at(set.minutes), .at(set.minutes + 15), .at(1230), .lastOccupied, .someoneHere, .empty])
        #expect(day?.stops.first { $0.part == .sun(.sunset) }?.isMarker == true && Self.ids(day, .at(set.minutes)) == ["clock"])

        let later = Bedroom { $0.append(Self.draft("dusk", .sun(.sunset, offsetMinutes: 30), "bedroom-glow", name: "Bedroom - At Dusk")) }
        #expect(Self.ids(later.day(Self.sun), .dusk) == ["dusk"] && later.day(Self.sun)?.stops.first { $0.part == .sun(.sunset) }?.isMarker == true)
    }

    // MARK: O5 Nothing there, and sunrise

    @Test func sunriseIsTheSame() throws {
        let den = Bedroom { $0.append(Self.draft("up", .sun(.sunrise, offsetMinutes: 0), "bedroom-glow")) }, day = try #require(den.day(Self.sun))
        #expect(Self.ids(day, .sun(.sunrise)) == ["up"] && day.stops.filter(\.isMarker).map(\.part) == [.sun(.sunset)])
        #expect(Bedroom().day(Self.sun)?.stops.filter(\.isMarker).map(\.part) == [.sun(.sunrise), .sun(.sunset)])
        // A row for sunset leaves the sunrise as it is.
        #expect(day.awaitingSunset().stops.allSatisfy { !$0.isMarker })
        #expect(Bedroom().day(Self.sun)?.awaitingSunset().stops.filter(\.isMarker).map(\.part) == [.sun(.sunrise)])
    }

    // MARK: O2 What a closed line says

    @Test func theLineDoesntRepeatWhen() throws {
        let vocabulary = AutomationVocabulary(room: Living.room(try #require(SampleHomeStore.otherRooms().first { $0.name == Living.roomName })))
        let closing = AutomationDraft(triggerID: "shade", name: "Den - Close Shade", start: Self.atSunset, steps: [.init(channelID: Self.shade, position: 0)])
        let listed = RoomAutomation(id: "shade", name: closing.name, isEnabled: true, group: .time, actions: [], draft: closing)
        #expect(StandardKind.shownHours(listed, in: "Den", known: [:], vocabulary) == "At sunset")
        func bullets(_ draft: AutomationDraft) -> [String] { AutomationBullets.all(draft, said: .start, vocabulary) }
        #expect(bullets(closing).count == 1 && bullets(closing)[0].hasSuffix(" closed"), "\(bullets(closing))")

        var draft = Self.draft("x", Self.atSunset, Living.lamp)
        let does = bullets(draft)
        #expect(does.count == 1 && does[0].hasSuffix(" at 10%"))
        draft.conditions = [.someoneHere(sensorID: Living.sensor)]
        #expect(bullets(draft) == ["Only if the room is occupied"] + does)
        draft.conditions.insert(.between(Self.time(6), Self.time(20)), at: 0)
        #expect(bullets(draft) == [SuggestionText.hours(SuggestionHours(from: Self.time(6), to: Self.time(20))), "Only if the room is occupied"] + does)
        // Always so at sunset, not at sunrise.
        draft.conditions = [.dark(true)]
        #expect(bullets(draft) == does)
        draft.start = .sun(.sunrise, offsetMinutes: 0)
        #expect(bullets(draft) == ["Only after sunset"] + does)
        draft.start = Self.atSunset
        draft.conditions = [.setInHome(index: 0, fingerprint: "x")]
        #expect(bullets(draft).count == 2 && bullets(draft)[0].hasPrefix("Only if"))
    }

    @Test("The app's own description is cut to its first sentence")
    func ownDescription() {
        let description = "When it's sunset. Only if someone is here. Turns on the Floor Lamp."
        #expect(SummaryRule.shown(text: description, storedFingerprint: description, description: description) == "When it's sunset.")
    }
}
