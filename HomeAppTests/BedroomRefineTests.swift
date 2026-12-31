import Foundation
import SwiftUI
import Testing
@testable import HomeApp

/// F3b - Refine the Bedroom Template (R1 to R19), against a made-up home only.
@MainActor
struct BedroomRefineTests {
    private typealias Den = BedroomTemplateTests.Den
    private typealias Sample = SampleBedroom

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static func hours(_ from: TimeOfDay, _ to: TimeOfDay) -> SuggestionHours { SuggestionHours(from: from, to: to) }

    /// With a Good Morning scene nothing runs, usually run at 7:40.
    private static func byHand(usual: TimeOfDay? = time(7, 40), _ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
        let den = Den(change)
        den.addScene("up", "Good Morning", [.init(channelID: Sample.lamp, on: true, level: 40)], kind: .wakeUp)
        den.usualMorning = usual.map { BedroomMorning(sceneID: "up", time: $0, days: 12) }
        return den
    }

    private static func starts(_ den: Den) -> [String: TimeOfDay] {
        Dictionary(uniqueKeysWithValues: den.home.automations.compactMap { item in SuggestionHours(item.draft.conditions).map { (item.id, $0.from) } })
    }

    // MARK: Good Morning by hand (R1 to R4)

    /// Its page offers a set time only while nothing runs it (F3.34).
    @Test func whatTheMorningPageOffers() throws {
        let day = try #require(Self.byHand().read()), scene = try #require(day.room.scenes.first { $0.id == "up" })
        func facts(_ day: StandardRoom) -> ScenePageFacts { .of(scene, in: day.room, home: day.home, day: day, vocabulary: day.vocabulary) }
        #expect(facts(day).isMorning && facts(day).hand == nil)
        #expect(!ScenePageFacts.of(scene, in: day.room, home: day.home, day: nil, vocabulary: day.vocabulary).isMorning)
    }

    @Test func theUsualTime() throws {
        let calendar = SuggestionDen.calendar(), now = Date(timeIntervalSince1970: TimeInterval(SuggestionDen.at(20, 12)))
        let days = UsageDate.last(BedroomMorning.lookBack, endingWith: now, calendar: calendar)
        func run(_ day: Int, _ hour: Int, _ minute: Int) -> UsageSceneRun { UsageSceneRun(at: SuggestionDen.at(day, hour, minute)) }
        func usual(_ runs: [UsageSceneRun]) -> BedroomMorning? { .usual("up", runs, days: days, calendar: calendar) }
        let four = [run(10, 7, 30), run(11, 7, 50), run(12, 7, 41), run(13, 7, 38)]
        #expect(usual(four) == nil)
        // The first each day, and none after noon or before 4.
        #expect(usual(four + [run(13, 7, 45), run(10, 9, 0), run(14, 12, 30), run(15, 3, 50)]) == nil)
        #expect(usual(four + [run(14, 7, 44)]) == BedroomMorning(sceneID: "up", time: Self.time(7, 40), days: 5))
        // Older than 28 days.
        #expect(usual(four + [UsageSceneRun(at: SuggestionDen.at(20, 7, month: 4))]) == nil)
    }

    @Test func aMorningSceneIsRunByHand() throws {
        let den = Self.byHand(), room = try #require(den.read())
        #expect(room.handScene(room.items)?.id == "up")
        #expect(!den.has(.goodMorning))
        #expect(den.day()?.wakeUp == .init(time: Self.time(7, 40), source: .runs))
        #expect(room.wakingHours == Self.hours(Self.time(7, 40), Self.time(20)))
        // Without a scene, the row to make one stays.
        #expect(Den().has(.goodMorning))
        // An automation that runs it comes first.
        den.home.scenes[1].runBy = ["up-at-7"]
        den.home.set(den.home.automations + [SuggestionDen.automation(AutomationDraft(triggerID: "up-at-7", name: "Up", start: .time(Self.time(7)), steps: []))])
        let after = try #require(den.read())
        #expect(after.handScene(after.items) == nil)
        #expect(den.day()?.wakeUp == .init(time: Self.time(7), source: .goodMorning))
        #expect(!den.has(.startDay))
    }

    @Test func runAtASetTime() async throws {
        let den = Self.byHand(), room = den.roomID
        den.standard.askGoodMorning("up", in: room)
        let tweak = try #require(den.standard.tweaks[room]?[.goodMorning]), plan = try den.plan(.goodMorning, tweak)
        #expect(plan.scene?.id == "up")
        #expect(plan.time == Self.time(7, 40))
        #expect(den.home.saves.isEmpty)
        // Closed again, it's gone, and it was never dismissed.
        den.standard.dismiss(plan)
        #expect(den.standard.tweaks[room]?[.goodMorning] == nil)
        #expect(den.standard.choices(in: room).dismissed.isEmpty)
        await den.make(plan)
        #expect(den.home.ranScenes == ["up"])
        #expect(den.day()?.wakeUp.source == .goodMorning)
    }

    // MARK: Start the Day (R5, R6)

    @Test func startTheDay() async throws {
        let den = Self.byHand(), before = den.readings, was = Self.starts(den)
        let plan = try den.plan(.startDay)
        #expect(plan.title == "Start the Day at \(SuggestionText.time(Self.time(7, 40)))")
        #expect(plan.changes.map(\.id) == [Sample.lampOff, Sample.occupied, Sample.vacant])
        #expect(plan.lines.count == 3)
        #expect(plan.lines[1].text == "Room Occupied starts at \(SuggestionText.time(Self.time(7, 40))), not \(SuggestionText.time(Self.time(6, 30)))")
        await den.add(plan)
        #expect(Self.starts(den) == was.mapValues { _ in Self.time(7, 40) })
        // The ends stay.
        #expect(den.home[Sample.lampOff].flatMap { SuggestionHours($0.draft.conditions) }?.to == Self.time(20, 38))
        #expect(!den.has(.startDay))
        await den.undo()
        #expect(den.readings == before)
        #expect(den.has(.startDay))
    }

    @Test func onlyWhatIsFarEnoughOff() throws {
        #expect(!Self.byHand(usual: nil).has(.startDay))
        #expect(!Den().has(.startDay))
        // 6:30 and 6:30 are 14 minutes off, 6:00 is 44.
        #expect(try Self.byHand(usual: Self.time(6, 44)).plan(.startDay).changes.map(\.id) == [Sample.lampOff])
        #expect(try Self.byHand(usual: Self.time(6, 45)).plan(.startDay).changes.count == 3)
        // One that starts after noon, or runs all day, isn't about the morning.
        let den = Self.byHand {
            $0[0].conditions = [.between(Self.time(13), Self.time(20))]
            $0[1].conditions = []
        }
        #expect(try den.plan(.startDay).changes.map(\.id) == [Sample.lampOff])
    }

    @Test func anotherTimeAndOneLeftOut() async throws {
        let den = Self.byHand(), room = den.roomID
        let tweak = StandardTweak(lights: [Sample.vacant: false], time: Self.time(8))
        den.standard.setUsualMorning(den.usualMorning, in: room)
        await den.make(try den.plan(.startDay, tweak))
        #expect(Self.starts(den) == [Sample.occupied: Self.time(8), Sample.vacant: Self.time(6, 30), Sample.lampOff: Self.time(8)])
        // The one left out was a choice, so it isn't asked about again; Undo asks again.
        #expect(!den.has(.startDay))
        await den.undo()
        #expect(den.has(.startDay))
        #expect(try !den.plan(.startDay, StandardTweak(time: Self.time(12))).isReady)
        #expect(try !den.plan(.startDay, StandardTweak(lights: [Sample.occupied: false, Sample.vacant: false, Sample.lampOff: false])).isReady)
    }

    @Test func anotherTimeAloneIsKeptToo() async throws {
        let den = Self.byHand()
        await den.make(try den.plan(.startDay, StandardTweak(time: Self.time(8))))
        #expect(Self.starts(den).values.allSatisfy { $0 == Self.time(8) })
        // 20 minutes from the usual time, by choice.
        #expect(!den.has(.startDay))
        await den.undo()
        #expect(den.has(.startDay))
    }

    @Test func hoursThroughTheNightStay() throws {
        let den = Self.byHand(usual: Self.time(6)) { $0[0].conditions = [.between(Self.time(6, 30), Self.time(6, 29))] }
        let plan = try den.plan(.startDay)
        #expect(plan.kept.map(\.id) == [Sample.occupied])
        #expect(plan.changes.map(\.id) == [Sample.vacant])
    }

    @Test func whatStartTheDayLeaves() throws {
        let den = Self.byHand {
            $0[1].conditions = [.between(Self.time(6), Self.time(7)), .between(Self.time(9), Self.time(20))]
            $0[2].changesOtherRooms = true
        }
        den.standard.setLocked(true, Sample.occupied, in: den.roomID)
        #expect(!den.has(.startDay))
        den.standard.setLocked(false, Sample.occupied, in: den.roomID)
        let plan = try den.plan(.startDay)
        #expect(plan.changes.map(\.id) == [Sample.occupied])
        #expect(plan.kept.map(\.id).contains(Sample.lampOff))
        #expect(plan.kept.allSatisfy { !$0.why.isEmpty })
        // One a save would move into a scene, and one that ends before the new start.
        var moving = try #require(den.read())
        moving.alwaysMoves = [Sample.occupied]
        #expect(moving.plan(.startDay) == nil)
        let short = Self.byHand { $0[0].conditions = [.between(Self.time(6), Self.time(7))] }
        #expect(try short.plan(.startDay).kept.map(\.id) == [Sample.occupied])
    }

    @Test func aRefusedStartPutsThemBack() async throws {
        let den = Self.byHand(), before = den.readings
        den.home.refuses = "change its conditions"
        den.home.refusesOn = 2
        await den.make(try den.plan(.startDay))
        #expect(den.readings == before)
        #expect(den.result?.state == .unchanged)
    }

    @Test func dismissedUntilItMoves() throws {
        let den = Self.byHand(), room = den.roomID
        den.standard.setUsualMorning(den.usualMorning, in: room)
        den.standard.dismiss(try den.plan(.startDay))
        #expect(!den.has(.startDay))
        #expect(den.read()?.dismissedRows().map(\.row).contains(.startDay) == true)
        den.usualMorning?.time = Self.time(7, 50)
        #expect(!den.has(.startDay))
        den.usualMorning?.time = Self.time(7, 55)
        #expect(den.has(.startDay))
        // The file keeps it.
        let data = try JSONEncoder().encode(den.standard.choices(in: room))
        #expect(try JSONDecoder().decode(StandardRoomChoices.self, from: data).dismissedDay == 7 * 60 + 40)
    }

    // MARK: Names, and what + does (R7 to R9)

    @Test func getReadyForBedOnlyInTheTimeline() throws {
        let den = Den { $0[3].name = "Night Routine" }, day = try #require(den.day())
        let night = try #require(den.home.room?.automations.first { $0.id == Sample.night })
        #expect(day.shownName(night, in: "Bedroom", known: [:]) == "Get Ready for Bed")
        #expect(StandardKind.shownName(night, in: "Bedroom", known: [:]) == "Night Routine")
        #expect(den.home[Sample.night]?.name == "Night Routine")
        let other = try #require(den.home.room?.automations.first { $0.id == Sample.vacant })
        #expect(day.shownName(other, in: "Bedroom", known: [:]) == "Room Vacant")
    }

    @Test func aClosedRowSaysWhatElseItChanges() throws {
        #expect(try Den().plan(.darkLights).closed == "Moves Floor Lamp and Light Strip out of Room Occupied")
        let one = Den { $0[0].steps.removeAll { $0.channelID == Sample.lamp } }
        #expect(try one.plan(.darkLights).closed == "Moves Light Strip out of Room Occupied")
        let three = Den { $0[0].steps.append(.init(channelID: Sample.ceiling, on: true, level: 40)) }
        #expect(try three.plan(.darkLights).closed == "Moves 3 lights out of Room Occupied")
        #expect(try Den().plan(.oneVacant).closed?.isEmpty == false)
        #expect(try Den { $0[0].steps.removeAll { $0.channelID == Sample.purifier } }.plan(.quietPurifier).closed?.isEmpty == false)
    }

    /// The humidifier's own light, which isn't one of the room's.
    private static func withNightLight(on: Bool) -> Den {
        let den = Den { if on { $0[0].steps.append(.init(channelID: Sample.glow, on: true, level: 15)) } }
        if let index = den.home.room?.lights.firstIndex(where: { $0.channels[0].id == Sample.glow }) { den.home.room?.lights[index].roomLightByDefault = false }
        return den
    }

    @Test func theNightLightMovesToo() async throws {
        let den = Self.withNightLight(on: true), before = den.readings
        let plan = try den.plan(.darkLights)
        #expect(plan.new?.steps.contains(.init(channelID: Sample.glow, on: true, level: 15)) == true)
        await den.make(plan)
        // Only the air is left, so it takes the air's name, and the device itself stays.
        #expect(den.home[Sample.occupied]?.draft.steps.map(\.channelID) == [Sample.purifier])
        #expect(den.home[Sample.occupied]?.name == "Bedroom - When Occupied")
        await den.undo()
        #expect(den.readings == before)
        // Left out, it stays where it is.
        let without = try den.plan(.darkLights, StandardTweak(lights: [Sample.glow: false]))
        #expect(without.changes.first?.draft.steps.contains { $0.channelID == Sample.glow } == true)
        // The same with it hidden from the room's lights.
        var hidden = try #require(den.read())
        hidden.lights.removeAll { $0.id == Sample.glow }
        #expect(hidden.plan(.darkLights)?.new?.steps.contains(.init(channelID: Sample.glow, on: true, level: 15)) == true)
        // Nothing turns it on, so it isn't offered.
        #expect(try Self.withNightLight(on: false).plan(.darkLights).lights.contains { $0.id == Sample.glow } == false)
    }

    // MARK: What a suggestion needs (R10 to R13)

    @Test func bothSidesOfEachNumber() {
        func trips(_ minutes: Int...) -> LeftOnTrips {
            LeftOnTrips(minutes.enumerated().map { index, length in index * 86_400..<index * 86_400 + length * 60 })
        }
        #expect(trips(15, 15).isEnough)
        #expect(!trips(15, 14).isEnough)
        #expect(!trips(60).isEnough)
        #expect(trips(10, 20).isEnough)
        // Under 10 minutes doesn't count.
        #expect(!trips(9, 21).isEnough)
        #expect(!trips(9, 9, 9, 9).isEnough)
        #expect(!LeftOnTrips([]).isEnough)
        #expect(LeftOnBar.isMet(times: 2, seconds: 1800))
        #expect(!LeftOnBar.isMet(times: 2, seconds: 1799))
        #expect(!LeftOnBar.isMet(times: 1, seconds: 7200))
    }

    @Test func aTripCountsOnce() {
        // Two lights over one trip, one longer: the time either was on.
        let trips = LeftOnTrips([0..<900, 300..<1500, 90_000..<90_900])
        #expect(trips.count == 2)
        #expect(trips.seconds == 1500 + 900)
        // A short one is said, and doesn't count toward the bar.
        #expect(LeftOnTrips([0..<900, 5000..<5300]).all.count == 2)
        #expect(LeftOnTrips([0..<900, 5000..<5300]).count == 1)
        // Each alone would be too short.
        #expect(LeftOnTrips([0..<400, 350..<700]).count == 1)
    }

    private static func day(_ day: Int, _ hour: Int, _ minute: Int, for minutes: Int) -> Range<Int> {
        let at = SuggestionDen.at(day, hour, minute)
        return at..<at + minutes * 60
    }

    /// Two lights that were left on for these times after the room emptied.
    private static func facts(_ left: [Range<Int>], home: HomeAutomations = SuggestionDen.home()) throws -> [SuggestionFacts] {
        let on = left.map { $0.lowerBound - 600..<$0.upperBound }
        let history = SuggestionDen.history(on: [SuggestionDen.shelf: on, "spot": on], occupied: left.map { $0.lowerBound - 1200..<$0.lowerBound }, recorded: SuggestionDen.recorded)
        let room = SuggestionDen.room()
        return try SuggestionLight.all(in: room, choices: RoomChoices()).filter { [SuggestionDen.shelf, "spot"].contains($0.id) }.map {
            .make($0, use: try #require(SuggestionDen.use($0.id, history, now: SuggestionDen.at(6, 0))), in: room, home: home)
        }
    }

    private static func off(_ hours: SuggestionHours?, _ facts: SuggestionFacts) -> SuggestionPlan {
        SuggestionPlan(changes: [.new(start: .presence(sensorID: SuggestionDen.sensor, detected: false), hours: hours, [.init(light: facts.light.id, on: false)])], facts: [facts])
    }

    @Test func onlyWhatTheChangeItselfWouldFix() throws {
        let enough = try Self.facts([Self.day(4, 9, 0, for: 15), Self.day(5, 14, 0, for: 15)])
        let both = enough.map { Self.off(nil, $0) }
        #expect(both.allSatisfy { $0.fixes.count == 2 && $0.fixes.seconds == 1800 })
        #expect(SuggestionPlan.worthMaking(both).dropped.isEmpty)
        // One of the two is outside its hours.
        let morning = enough.map { Self.off(SuggestionDen.hours(8, 12), $0) }
        #expect(morning[0].fixes.count == 1)
        #expect(SuggestionPlan.worthMaking(morning).kept.isEmpty)
        // Two lights over one trip don't make two.
        let once = try Self.facts([Self.day(4, 9, 0, for: 40)]).map { Self.off(nil, $0) }
        #expect(SuggestionPlan.worthMaking(once).kept.isEmpty)
        // As short as the one in the design.
        let short = try Self.facts([Self.day(4, 9, 0, for: 2), Self.day(5, 9, 0, for: 2)]).map { Self.off(nil, $0) }
        #expect(SuggestionPlan.worthMaking(short).kept.isEmpty)
        // Turning a light on isn't about lights left on.
        let on = SuggestionPlan(changes: [.new(start: .presence(sensorID: SuggestionDen.sensor, detected: true), hours: nil, [.init(light: SuggestionDen.shelf, on: true)])], facts: [enough[0]])
        #expect(SuggestionPlan.worthMaking([on]).kept.count == 1)
    }

    /// Nothing that runs as the room empties catches a light that comes on after, but a set time does.
    @Test func aSetTimeCountsWhatCameOnInTheEmptyRoom() throws {
        let on = [Self.day(4, 14, 0, for: 120), Self.day(5, 14, 0, for: 120)]
        let history = SuggestionDen.history(on: [SuggestionDen.shelf: on], occupied: [Self.day(4, 8, 0, for: 60), Self.day(5, 8, 0, for: 60)], recorded: SuggestionDen.recorded)
        let room = SuggestionDen.room(), light = try #require(SuggestionLight.all(in: room, choices: RoomChoices()).first { $0.id == SuggestionDen.shelf })
        let facts = SuggestionFacts.make(light, use: try #require(SuggestionDen.use(light.id, history, now: SuggestionDen.at(6, 0))), in: room, home: SuggestionDen.home())
        func at(_ start: AutomationDraft.Start) -> LeftOnTrips { SuggestionPlan(changes: [.new(start: start, hours: nil, [.init(light: light.id, on: false)])], facts: [facts]).fixes }
        #expect(at(.time(Self.time(15))).seconds == 2 * 3600)
        #expect(at(.time(Self.time(15))).isEnough)
        #expect(!at(.time(Self.time(17))).isEnough)
        #expect(at(.presence(sensorID: SuggestionDen.sensor, detected: false)).count == 0)
    }

    /// Those kept from before go away as the file is read, when they miss the bar.
    @Test func waitingOnesThatMissTheBarGo() throws {
        func kept(_ left: [Range<Int>]) throws -> Int {
            let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            let cards = Suggestion.make([Self.off(nil, try Self.facts(left)[0])], records: [:], roomID: SuggestionDen.roomID, room: "Den", date: .now)
            #expect(cards.count == 1)
            try JSONEncoder().encode(cards).write(to: file)
            return SuggestionStore(file: file).suggestions.count
        }
        #expect(try kept([Self.day(4, 9, 0, for: 15), Self.day(5, 14, 0, for: 15)]) == 1)
        #expect(try kept([Self.day(4, 9, 0, for: 15), Self.day(5, 14, 0, for: 14)]) == 0)
    }

    @Test func hoursKeepToTheDay() throws {
        let facts = try Self.facts([Self.day(4, 9, 0, for: 15), Self.day(5, 23, 0, for: 30)])[0], day = SuggestionDen.hours(7, 20)
        func hours(_ plan: SuggestionPlan?) -> SuggestionHours? {
            guard case .new(_, let hours, _)? = plan?.changes.first else { return nil }
            return hours
        }
        #expect(hours(Self.off(nil, facts).kept(to: day)) == day)
        #expect(hours(Self.off(SuggestionDen.hours(5, 12), facts).kept(to: day)) == SuggestionDen.hours(7, 12))
        #expect(hours(Self.off(SuggestionDen.hours(9, 12), facts).kept(to: day)) == SuggestionDen.hours(9, 12))
        #expect(Self.off(SuggestionDen.hours(21, 23), facts).kept(to: day) == nil)
        // The bar is checked on what's left.
        #expect(Self.off(nil, facts).fixes.isEnough)
        #expect(Self.off(nil, facts).kept(to: day)?.fixes.isEnough == false)
        // An automation's own hours past the day stay, and longer ones stop at it.
        let longer = SuggestionPlan(changes: [.hours(automation: "empty", nil)], facts: [facts]).kept(to: SuggestionDen.hours(7, 20))
        #expect(longer?.changes == [.hours(automation: "empty", SuggestionDen.hours(7, 21))])
        #expect(SuggestionPlan(changes: [.hours(automation: "empty", SuggestionDen.hours(8, 23))], facts: [facts]).kept(to: day) == nil)
    }

    // MARK: Delete Automation (R14 to R16)

    private static func question(_ den: Den, _ id: String, bedtimes: Bool = true) throws -> AutomationDeletion {
        let room = try #require(den.home.room)
        return AutomationDeletion(try #require(room.automations.first { $0.id == id }), in: room, home: den.home.homeAutomations(), bedtimes: bedtimes ? den.bedtimes : nil)
    }

    @Test func whatTheQuestionSays() throws {
        let den = Den {
            $0[0].sceneName = "Bedroom Occupied"
            $0[1].changesOtherRooms = true
            $0[3].name = "Night Routine"
        }
        den.home.homeMade = [Sample.lampOff]
        let own = try Self.question(den, Sample.occupied)
        #expect(own.title == "Delete Room Occupied?")
        #expect(own.lines == ["Its actions are in the scene Bedroom Occupied, which goes with it."])
        #expect(own.message.hasSuffix("This can’t be undone."))
        #expect(try Self.question(den, Sample.vacant).lines == ["It also acts in other rooms, which stops too."])
        #expect(try Self.question(den, Sample.lampOff).lines == ["Its actions are kept inside it, so they go too."])
        // The bedtime's own scene stays, and the timeline goes.
        #expect(try Self.question(den, Sample.night).lines == ["The scene Bedtime stays.", "It gives Bedroom its bedtime, so the timeline goes back to the plain list."])
        #expect(try Self.question(den, Sample.night, bedtimes: false).lines == ["The scene Bedtime stays."])
        den.home.scenes[0].runBy = [Sample.night, "other"]
        #expect(try Self.question(den, Sample.night, bedtimes: false).lines == ["The scene Bedtime stays, because another automation runs it too."])
        // With a time set by hand the room keeps its bedtime.
        den.bedtimes?.setTime(Self.time(20), in: UsageID.room("Bedroom"), at: .now)
        #expect(try Self.question(den, Sample.night).lines.count == 1)
    }

    private func delete(_ den: Den, _ id: String, set: String? = nil, forget: @escaping (String) -> Void = { _ in }) async throws -> String? {
        let icons = AutomationIcons(defaults: nil)
        icons.set("star", for: id)
        let why = await den.standard.delete(try Self.question(den, id), of: try #require(den.home.room), in: den.home, actionSetID: set, role: .setup,
                                            suggestions: den.suggestions, icons: icons, forgetPaused: forget)
        #expect((icons.chosen(for: id) == nil) == (why == nil))
        return why
    }

    @Test func deletingForgetsItsChoices() async throws {
        let den = Den(), room = den.roomID
        await den.make(try den.plan(.oneVacant))
        den.standard.setLocked(true, Sample.vacant, in: room)
        var forgotten: [String] = []
        #expect(try await delete(den, Sample.vacant) { forgotten.append($0) } == nil)
        #expect(den.home[Sample.vacant] == nil)
        #expect(den.home.automations.count == 3)
        #expect(forgotten == [Sample.vacant])
        #expect(den.standard.choices(in: room).locks[Sample.vacant] == nil)
        #expect(den.standard.choices(in: room).standard[Sample.vacant] == nil)
        // The Undo that would look for it is gone.
        #expect(den.standard.results[room]?.contains { $0.undo != nil } != true)
        #expect(!den.suggestions.isBusy)
    }

    @Test func itsOwnSceneGoesWithIt() async throws {
        let den = Den()
        den.home.homeMade = [Sample.vacant]
        await den.make(try den.plan(.convert(Sample.vacant)))
        let set = try #require(den.home.sets.keys.first)
        #expect(try await delete(den, Sample.vacant, set: set) == nil)
        #expect(den.home.sets.isEmpty)
        let left = Den()
        left.home.leavesScene = true
        left.home.homeMade = [Sample.vacant]
        await left.make(try left.plan(.convert(Sample.vacant)))
        #expect(try await delete(left, Sample.vacant) == nil)
        #expect(left.result?.state == .left)
        #expect(left.result?.lines.first?.contains("stayed") == true)
    }

    /// The question said the scene stays, and iCloud said this app made it before the tap (F3.14).
    @Test func aSceneItSaidStaysDoes() async throws {
        let den = Den { $0[1].lockedScene = "Example" }
        let id = try #require(den.home.automations[1].id as String?), asked = try Self.question(den, id)
        #expect(asked.lines.first == "The scene Example stays.")
        den.home.sets["example"] = .some(id)
        den.home.edit(id) { ($0.draft.lockedScene, $0.draft.sceneName) = (nil, "Example") }
        #expect(try Self.question(den, id).lines.first?.contains("goes with it") == true)
        let why = await den.standard.delete(asked, of: try #require(den.home.room), in: den.home, actionSetID: "example", role: .setup,
                                            suggestions: den.suggestions, icons: AutomationIcons(defaults: nil)) { _ in }
        #expect(why == nil && den.home[id] == nil)
        #expect(den.home.sets.keys.contains("example"))
    }

    @Test func aRefusedDeleteKeepsIt() async throws {
        let den = Den(), before = den.readings
        den.home.refusesRemoval = true
        den.standard.setLocked(true, Sample.vacant, in: den.roomID)
        #expect(try await delete(den, Sample.vacant) == "Not allowed")
        #expect(den.readings == before)
        #expect(den.standard.choices(in: den.roomID).locks[Sample.vacant] == true)
        // It says no, and it's gone.
        den.home.appliesRefused = true
        #expect(try await delete(den, Sample.vacant) == nil)
        // Not while something else is written, nor in another role.
        #expect(den.suggestions.beginStep(["x"]))
        #expect(try await delete(den, Sample.occupied) != nil)
        den.suggestions.endStep()
        let why = await den.standard.delete(try Self.question(den, Sample.occupied), of: try #require(den.home.room), in: den.home, actionSetID: nil, role: .everyday,
                                            suggestions: den.suggestions, icons: AutomationIcons(defaults: nil)) { _ in }
        #expect(why != nil)
        #expect(den.home[Sample.occupied] != nil)
    }

    // MARK: Started by a light (R17, R18)

    @Test(arguments: [true, false]) func aLightStartsIt(_ on: Bool) throws {
        var plan = TriggerPlan(name: "Lamp")
        plan.events = [.power(serviceID: Sample.lamp, on: on)]
        plan.writes = [.init(channelID: Sample.strip, field: .power, value: 1)]
        var draft = AutomationMapping.draft(from: plan, triggerID: "lamp")
        #expect(draft.start == .power(channelID: Sample.lamp, on: on))
        #expect(draft.unsupported.isEmpty)
        // Kept as it is when something else in it changes.
        draft.steps[0].level = 40
        #expect(AutomationMapping.plan(for: draft).events == plan.events)
        #expect(AutomationText.describe(draft, in: AutomationVocabulary(room: Sample.room())).contains("Floor Lamp turns \(on ? "on" : "off")"))
    }

    @Test func neverASourceForARow() throws {
        let start = AutomationDraft(triggerID: "lamp", name: "Morning Lamp", start: .power(channelID: Sample.lamp, on: false), conditions: [.between(Self.time(5), Self.time(9))],
                                    steps: [.init(channelID: Sample.strip, on: true, level: 40)])
        let den = Self.byHand { $0.append(start) }
        #expect(den.day()?.stops.last?.part == .devices)
        #expect(den.day()?.stops.last?.automations.map(\.id) == ["lamp"])
        #expect(!den.rows.contains { $0.changes.contains { $0.id == "lamp" } || $0.kept.contains { $0.id == "lamp" } })
        #expect(den.read()?.items.first { $0.id == "lamp" }?.lock == .locked)
    }

    @Test func whatCantBeReadIsSaidPlainly() {
        var plan = TriggerPlan(name: "Lost")
        #expect(AutomationMapping.draft(from: plan, triggerID: "t").start == .unknown("This app can’t see what starts this"))
        plan.hasUnreadStart = true
        #expect(AutomationMapping.draft(from: plan, triggerID: "t").start == .unknown("This app can’t read what starts this"))
        let den = Den { $0.append(AutomationDraft(triggerID: "lost", name: "Lost", start: .unknown(AutomationMapping.unseenStart), steps: [.init(channelID: Sample.strip, on: false)])) }
        #expect(den.read()?.items.first { $0.id == "lost" }?.lock == .fixed("This app can’t see what starts this."))
    }

    // MARK: On a phone

    private func width(_ view: some View, in width: CGFloat, _ text: DynamicTypeSize) -> CGFloat {
        UIHostingController(rootView: view.environment(\.dynamicTypeSize, text)).sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)).width
    }

    /// The narrowest iPhone's 375 points, less the page's sides and the rail; at the accessibility
    /// sizes there's no rail.
    @Test(arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge, .accessibility1, .accessibility5]) func theNewRowsFitAPhone(_ text: DynamicTypeSize) throws {
        let card: CGFloat = text.isAccessibilitySize ? 343 : 263
        let scene = RoomScene(id: "up", name: "Good Morning", kind: .wakeUp)
        let row = MorningSceneRow(scene: scene, isVacuum: false, usual: .init(sceneID: "up", time: Self.time(10, 40), days: 9), run: { true }, showDetails: {})
        #expect(width(row, in: card, text) < card + 0.5)
        let den = Self.byHand()
        for plan in [try den.plan(.startDay), try den.plan(.darkLights)] {
            let closed = PurpleRow(title: plan.title, detail: plan.closed, addsNow: true, open: {}, add: {}, dismiss: {})
            #expect(width(closed, in: card - 20, text) < card - 19.5, "\(plan.title)")
        }
        let open = try den.plan(.startDay)
        #expect(width(BedroomRowChanges(plan: open) { _ in }, in: card - 44, text) < card - 43.5)
        let delete = DeleteAutomationRow(deletion: { AutomationDeletion(.init(id: "", name: "", isEnabled: true, group: .other, actions: []), in: Sample.room(), home: nil) },
                                         isEnabled: true, isDeleting: false, failure: "Not allowed") { _ in }
        #expect(width(delete, in: card, text) < card + 0.5)
    }
}
