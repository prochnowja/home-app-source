import Foundation
import SwiftUI
import Testing
@testable import HomeApp

/// F3a - Bedroom Template (T1 to T14), against a made-up home only.
@MainActor
struct BedroomTemplateTests {
    typealias Sample = SampleBedroom

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static func hours(_ from: TimeOfDay, _ to: TimeOfDay) -> SuggestionHours { SuggestionHours(from: from, to: to) }
    private static let winter = BedroomDay.Sun(rise: time(7, 12), set: time(17, 4)), summer = BedroomDay.Sun(rise: time(5, 52), set: time(20, 41))
    private static let wholeDay = hours(time(6, 30), time(20))
    /// The sample's own, from where they start to where they end: Room Vacant and Room Occupied, and the lamp's off.
    private static let occupied = BedroomDay.Part.stretch(DayStretch(isOccupied: true, from: time(6, 30), to: time(20))), vacant = BedroomDay.Part.stretch(DayStretch(isOccupied: false, from: time(6, 30), to: time(20)))
    private static let early = BedroomDay.Part.stretch(DayStretch(isOccupied: false, from: time(6), to: time(20, 38)))

    /// The sample Bedroom, in a home that takes writes.
    @MainActor final class Den {
        let home: WritableHomeStore
        let standard = StandardSetStore(file: nil)
        let suggestions = SuggestionStore(file: nil)
        var bedtimes: UsageBedtimes? = UsageBedtimes()
        var firstLights: [Int] = []
        var usualMorning: BedroomMorning?
        var pauses: [AutomationPauses] = []
        var doors: [AutomationVocabulary.Contact] = []
        /// Nil until the recording is read, and then there's no row for dusk (F3m).
        var use: RoomDayUse?
        /// What's shown as what, and the room's lights, as someone set them (F62).
        var shown = RoomChoices(), saved = SavedState()
        var roomID: String { home.room?.id ?? "" }

        init(lightSensor: Bool = true, tagged: Bool = true, _ change: (inout [AutomationDraft]) -> Void = { _ in }) {
            var drafts = Sample.drafts
            change(&drafts)
            home = WritableHomeStore(drafts.map { SuggestionDen.automation($0) }, room: Sample.room(lightSensor: lightSensor))
            home.scenes = [.init(id: Sample.scene, name: "Bedtime", steps: Sample.bedtimeSteps, runBy: [Sample.night])]
            if tagged { bedtimes?.set(UsageID.scene("Bedtime"), in: UsageID.room("Bedroom"), at: .now) }
        }

        func read() -> StandardRoom? {
            guard let room = home.room, let now = home.homeAutomations()?.marking(pauses) else { return nil }
            return StandardRoom(room: room, home: now, lights: SuggestionLight.all(in: room, choices: shown, saved: saved),
                                vocabulary: AutomationVocabulary(room: room, hidden: shown.hiddenChannelIDs, shownAs: RoomArrangement.plugs(in: room, choices: shown, saved: saved)),
                                alwaysMoves: StandardRoom.alwaysMoves(room, home), choices: standard.choices(in: roomID),
                                fans: SuggestionFan.all(in: room, choices: shown), night: RoomNight.of(room, in: now, bedtimes), firstLights: firstLights, usualMorning: usualMorning,
                                bedtimeKey: bedtimes?.scene(in: UsageID.room(room.name)), morningKey: bedtimes?.morning(in: UsageID.room(room.name)), use: use, doors: doors)
        }

        func addScene(_ id: String, _ name: String, _ steps: [AutomationDraft.Step], kind: RoomScene.Kind = .other) {
            home.room?.scenes.append(RoomScene(id: id, name: name, kind: kind))
            home.scenes.append(.init(id: id, name: name, steps: steps))
        }
        func day(_ sun: BedroomDay.Sun? = nil) -> BedroomDay? { read()?.day(sun: sun) }
        func parts(_ sun: BedroomDay.Sun? = nil) -> [BedroomDay.Part] { day(sun)?.stops.map(\.part) ?? [] }
        var rows: [StandardPlan] { read()?.rows() ?? [] }
        func has(_ row: StandardRow) -> Bool { rows.contains { $0.row == row } }
        func plan(_ row: StandardRow, _ tweak: StandardTweak = StandardTweak()) throws -> StandardPlan { try #require(read()?.plan(row, tweak)) }
        func make(_ plan: StandardPlan) async {
            await standard.make(plan, in: home, role: .setup, suggestions: suggestions, read: read, record: { _, _ in })
        }
        func add(_ plan: StandardPlan) async {
            await standard.add(plan, in: home, role: .setup, suggestions: suggestions, read: read, record: { _, _ in })
        }
        func undo() async {
            guard let id = standard.results[roomID]?.last(where: { $0.undo != nil })?.id else { Issue.record("nothing to undo"); return }
            await standard.undo(id, of: roomID, in: home, role: .setup, suggestions: suggestions, read: read) { _, _ in }
        }
        var result: StandardResult? { standard.results[roomID]?.last }
        var readings: [String: SuggestionReading] { Dictionary(uniqueKeysWithValues: home.automations.map { ($0.id, SuggestionReading($0)) }) }
        var made: HomeAutomations.Automation? { home.automations.first { $0.id.hasPrefix("made-") } }
        /// Every one the room lists, once in a stop, and more than once only where it has more than one stretch (F3.29, T1).
        func isWhole(_ sun: BedroomDay.Sun? = nil) -> Bool {
            guard let day = day(sun), let room = home.room else { return false }
            return Set(day.stops.flatMap(\.automations).map(\.id)) == Set(room.automations.map(\.id)) && day.stops.allSatisfy { stop in
                Set(stop.automations.map(\.id)).count == stop.automations.count && stop.automations.allSatisfy { if case .stretch = stop.part { true } else { day.count(of: $0.id) == 1 } }
            }
        }
    }

    nonisolated private static func timed(_ id: String, _ start: AutomationDraft.Start, name: String? = nil) -> AutomationDraft {
        AutomationDraft(triggerID: id, name: name ?? "Extra \(id)", start: start, steps: [.init(channelID: "bedroom-glow", on: true, level: 10)])
    }

    // MARK: Where, and the order (T1, T3, T4)

    @Test func onlyWithABedtimeAndASensor() {
        #expect(Den().day() != nil)
        #expect(Den(tagged: false).day() == nil)
        let den = Den()
        den.home.room?.sensors.removeAll { $0.kind == .occupancy }
        #expect(den.day() == nil)
    }

    @Test func theDayInWinterAndSummer() {
        let den = Den()
        // All have hours, so they're on the line from where they start (F3.29, T4).
        #expect(den.parts() == [Self.early, .goodMorning, Self.occupied, Self.vacant, .bedtime, .someoneHere, .empty])
        #expect(den.parts(Self.winter) == [Self.early, .goodMorning, Self.occupied, Self.vacant, .sun(.sunrise), .sun(.sunset), .bedtime, .someoneHere, .empty])
        #expect(den.parts(Self.summer) == [.sun(.sunrise), Self.early, .goodMorning, Self.occupied, Self.vacant, .bedtime, .sun(.sunset), .someoneHere, .empty])
        #expect(den.day()?.stops.compactMap(\.time) == [Self.time(6), Self.time(6, 30), Self.time(6, 30), Self.time(6, 30), Self.time(20)])
        for sun in [nil, Self.winter, Self.summer] { #expect(den.isWhole(sun)) }
    }

    @Test func othersGoAtTheirTimes() {
        let den = Den {
            $0 += [Self.timed("early", .time(Self.time(9))), Self.timed("same", .time(Self.time(9))), Self.timed("late", .time(Self.time(22))), Self.timed("dusk", .time(Self.time(17))),
                   Self.timed("tonight", .time(Self.time(20))), Self.timed("button", .unknown("A button")), Self.timed("sunset", .sun(.sunset, offsetMinutes: -30))]
        }
        #expect(den.parts(Self.winter) == [Self.early, .goodMorning, Self.occupied, Self.vacant, .sun(.sunrise), .at(540), .at(994), .at(1020), .sun(.sunset), .at(1200), .bedtime, .at(1320), .someoneHere, .empty, .devices])
        #expect(den.day(Self.winter)?.stops.first { $0.part == .at(540) }?.automations.map(\.id) == ["early", "same"])
        #expect(den.isWhole(Self.winter))
        // Without a place, sunset has no time.
        #expect(den.day()?.stops.suffix(2).map(\.part) == [.other, .devices] && den.day()?.stops.suffix(2).map { $0.automations.map(\.id) } == [["sunset"], ["button"]])
        #expect(den.isWhole())
    }

    @Test func aBedtimePastMidnightIsStillLast() throws {
        let den = Den {
            $0[3].start = .time(Self.time(0, 30))
            $0.append(Self.timed("late", .time(Self.time(23))))
        }
        #expect(den.parts(Self.winter) == [Self.early, .goodMorning, Self.occupied, Self.vacant, .sun(.sunrise), .sun(.sunset), .at(1380), .bedtime, .someoneHere, .empty])
        #expect(den.isWhole(Self.winter))
    }

    @Test func todaysSun() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12)))
        let sun = try #require(BedroomDay.Sun(HomeUsagePlace(latitude: 40, longitude: 0), on: date, calendar: calendar))
        #expect(sun.rise.hour == 7)
        #expect(sun.set.hour == 16)
        #expect(BedroomDay.Sun(HomeUsagePlace(latitude: 80, longitude: 0), on: date, calendar: calendar) == nil)
    }

    // MARK: Wake-up (T5, T7)

    @Test func wakeUpTime() {
        #expect(Den().day()?.wakeUp == .init(time: Self.time(6, 30), source: .shared))
        #expect(Den { $0 = [$0[3]] }.day()?.wakeUp == .init(time: Self.time(6), source: .usual))
        let den = Den { $0.append(Self.timed("up", .time(Self.time(7, 15)), name: "Good Morning")) }
        #expect(den.day()?.wakeUp == .init(time: Self.time(7, 15), source: .goodMorning))
        #expect(den.day()?.stops.first { $0.part == .goodMorning }?.automations.map(\.id) == ["up"])
        #expect(!den.has(.goodMorning))
    }

    @Test func theMiddleOfTheFirstLights() {
        #expect(StandardRoom.middle(of: [400, 410]) == nil)
        #expect(StandardRoom.middle(of: [400, 412, 500]) == Self.time(6, 50))
        #expect(StandardRoom.middle(of: [500, 390, 400, 410]) == Self.time(6, 45))
    }

    @Test func theFirstLightOfEachMorning() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12)))
        let days = UsageDate.last(3, endingWith: now, calendar: calendar)
        func run(_ day: Int, _ minutes: Int, changed: Bool = true) -> UsageRun {
            let start = days[day].range.lowerBound + minutes * 60
            return UsageRun(start: start, end: start + 600, changed: changed)
        }
        let runs = [run(0, 200), run(0, 420), run(0, 400), run(1, 700), run(2, 380, changed: false), run(2, 450)]
        #expect(BedroomWakeUp.firstLights(runs, days: days, calendar: calendar) == [400, 450])
    }

    // MARK: Good Morning (T7)

    @Test func goodMorningWithANewScene() async throws {
        let den = Den(), before = den.readings
        den.firstLights = [421, 424, 440]
        let plan = try den.plan(.goodMorning)
        #expect(plan.time == Self.time(7, 5))
        #expect(plan.scene == nil)
        #expect(plan.new?.name == "Bedroom - At Wake-Up")
        #expect(plan.new?.sceneName == "Bedroom Good Morning")
        #expect(plan.new?.steps == [.init(channelID: Sample.purifier, on: true, mode: .auto), .init(channelID: Sample.humidifier, on: false)])
        // The time is a guess, so + only opens it.
        #expect(!plan.addsAsShown)
        await den.add(plan)
        #expect(den.home.saves.isEmpty)
        await den.make(plan)
        #expect(den.made?.draft.start == .time(Self.time(7, 5)))
        #expect(den.made?.isEnabled == true)
        #expect(!den.has(.goodMorning))
        #expect(den.day()?.stops.first { $0.part == .goodMorning }?.automations.map(\.id) == den.made.map { [$0.id] })
        await den.undo()
        #expect(den.readings == before)
        #expect(den.home.sets.isEmpty)
        #expect(den.has(.goodMorning))
    }

    @Test func goodMorningRunsASceneThatsThere() async throws {
        let den = Den()
        den.addScene("up", "Rise and Wake", [.init(channelID: Sample.lamp, on: true, level: 30)])
        den.addScene("startup", "Startup", [.init(channelID: Sample.lamp, on: true, level: 30)])
        let before = den.readings, scenes = den.home.scenes.map(\.steps)
        // With the scene there it's only a row when it's asked for (F3b, R1, R2).
        #expect(!den.has(.goodMorning))
        let plan = try den.plan(.goodMorning, StandardTweak(isAsked: true))
        #expect(plan.scene?.id == "up")
        #expect(plan.scenes.map(\.id) == ["up", "startup"])
        await den.make(plan)
        #expect(den.home.ranScenes == ["up"])
        #expect(den.made?.draft.lockedScene == "Rise and Wake")
        #expect(den.result?.state == .done)
        // Nothing of the app's own was made, and the scene is as it was.
        #expect(den.home.sets.isEmpty)
        await den.undo()
        #expect(den.readings == before)
        #expect(den.home.scenes.map(\.steps) == scenes)
        #expect(den.home.scenes.map(\.name) == ["Bedtime", "Rise and Wake", "Startup"])
        #expect(try den.plan(.goodMorning, StandardTweak(scene: .new, isAsked: true)).scene == nil)
    }

    @Test func goodMorningRefused() async throws {
        let den = Den()
        den.addScene("up", "Wake", [])
        let before = den.readings
        den.home.refuses = "anything"
        await den.make(try den.plan(.goodMorning, StandardTweak(isAsked: true)))
        #expect(den.readings == before)
        #expect(den.result?.state == .unchanged)
        #expect(try den.plan(.goodMorning, StandardTweak(time: Self.time(13), isAsked: true)).isReady == false)
    }

    @Test func noGoodMorningWithNothingToDo() {
        let den = Den()
        den.home.room?.air.removeAll { $0.kind != .fan }
        #expect(!den.has(.goodMorning))
        #expect(StandardRoom.saysMorning("Wake Up!"))
        #expect(!StandardRoom.saysMorning("Awake Cupboard"))
    }

    // MARK: Turn On Lights When Dark (T8)

    @Test func lightsWhenDark() async throws {
        let den = Den(), before = den.readings
        let plan = try den.plan(.darkLights)
        #expect(plan.lux == 20)
        #expect(plan.hours == Self.wholeDay)
        await den.add(plan)
        let made = try #require(den.made?.draft)
        #expect(made.name == "Bedroom - When Occupied and Dark")
        #expect(made.conditions == [.between(Self.time(6, 30), Self.time(20)), .reading(sensorID: Sample.lux, above: false, value: 20)])
        #expect(made.steps == [.init(channelID: Sample.lamp, on: true, level: 50), .init(channelID: Sample.strip, on: true, level: 50)])
        // What's left is only the air, so it takes that name; its scene and hours stay.
        let left = try #require(den.home[Sample.occupied]?.draft)
        #expect(left.name == "Bedroom - When Occupied")
        #expect(left.steps.map(\.channelID) == [Sample.purifier])
        #expect(!den.has(.darkLights))
        await den.undo()
        #expect(den.readings == before)
        #expect(den.has(.darkLights))
        #expect(den.standard.choices(in: den.roomID).standard.isEmpty)
    }

    @Test func theLevelSomethingHereHas() throws {
        let den = Den { $0[1].conditions.append(.reading(sensorID: Sample.lux, above: false, value: 45)) }
        #expect(try den.plan(.darkLights).lux == 45)
        #expect(try den.plan(.darkLights, StandardTweak(lux: 10)).lux == 10)
    }

    @Test func noRowWhereTheyGoByTheDark() {
        #expect(!Den { $0[0].conditions.append(.reading(sensorID: Sample.lux, above: false, value: 45)) }.has(.darkLights))
        #expect(!Den { $0[0].conditions.append(.dark(true)) }.has(.darkLights))
    }

    @Test func withoutALightSensor() throws {
        let den = Den(lightSensor: false)
        let plan = try den.plan(.darkLights)
        #expect(plan.lux == nil)
        #expect(!plan.isReady)
        #expect(!plan.addsAsShown)
        let picked = try den.plan(.darkLights, StandardTweak(isAfterSunset: true))
        #expect(picked.isReady)
        #expect(picked.new?.conditions.contains(.dark(true)) == true)
    }

    // MARK: Quiet the Purifier (T9)

    @Test func quietThePurifier() async throws {
        #expect(!Den().has(.quietPurifier))
        let den = Den { $0[0].steps.removeAll { $0.channelID == Sample.purifier } }, before = den.readings
        let plan = try den.plan(.quietPurifier)
        #expect(plan.changes.map(\.id) == [Sample.occupied])
        await den.add(plan)
        #expect(den.home[Sample.occupied]?.draft.steps.last == .init(channelID: Sample.purifier, on: true, level: 20, mode: .manual))
        // Still mixed, so it keeps its name.
        #expect(den.home[Sample.occupied]?.name == "Room Occupied")
        #expect(!den.has(.quietPurifier))
        await den.undo()
        #expect(den.readings == before)
        #expect(try den.plan(.quietPurifier, StandardTweak(speed: 35)).changes.first?.draft.steps.last?.level == 35)
    }

    @Test func quietThePurifierOnItsOwn() async throws {
        let den = Den { $0.remove(at: 0) }, before = den.readings
        let plan = try den.plan(.quietPurifier)
        #expect(plan.new?.name == "Bedroom - When Occupied")
        #expect(plan.new?.sceneName == "Bedroom Occupied Air")
        await den.make(plan)
        #expect(den.made?.draft.steps.map(\.level) == [20])
        await den.undo()
        #expect(den.readings == before)
    }

    // MARK: One Vacant (T10)

    @Test func oneVacant() async throws {
        let den = Den(), before = den.readings
        let plan = try den.plan(.oneVacant)
        #expect(plan.title == "Use One Vacant")
        #expect(plan.hours == Self.wholeDay)
        #expect(plan.changes.map(\.id) == [Sample.vacant, Sample.lampOff])
        await den.add(plan)
        let vacant = try #require(den.home[Sample.vacant])
        #expect(vacant.name == "Bedroom - When Vacant")
        #expect(Set(vacant.draft.steps.map(\.channelID)) == [Sample.strip, Sample.ceiling, Sample.fan, Sample.purifier, Sample.lamp, Sample.glow, Sample.humidifier])
        #expect(vacant.draft.conditions == [.between(Self.time(6, 30), Self.time(20))])
        // Turned off, not deleted, and otherwise as it was.
        #expect(den.home[Sample.lampOff]?.isEnabled == false)
        #expect(den.home[Sample.lampOff]?.draft == Sample.drafts[2])
        #expect(den.home.saves.map(\.draft.triggerID) == [Sample.vacant, Sample.lampOff])
        #expect(!den.has(.oneVacant))
        await den.undo()
        #expect(den.readings == before)
        #expect(den.standard.choices(in: den.roomID).standard.isEmpty)
        #expect(den.has(.oneVacant))
    }

    /// One set up by W2a is still known as that after it's joined, and after Undo.
    @Test func undoKeepsWhatEachWasKnownAs() async throws {
        let den = Den { $0[2].name = "Bedroom - Turn Off Lights When Empty" }
        den.standard.change(den.roomID) { $0.standard[Sample.lampOff] = .lightsOff }
        await den.make(try den.plan(.oneVacant))
        #expect(den.standard.choices(in: den.roomID).standard == [Sample.lampOff: .lightsOff, Sample.vacant: .vacant])
        await den.undo()
        #expect(den.standard.choices(in: den.roomID).standard == [Sample.lampOff: .lightsOff])
    }

    @Test func aDeviceLeftOutKeepsItsOwn() throws {
        let plan = try Den().plan(.oneVacant, StandardTweak(lights: [Sample.glow: false]))
        #expect(plan.changes.map(\.id) == [Sample.vacant])
        #expect(plan.kept.map(\.id) == [Sample.lampOff])
        #expect(plan.changes.first?.draft.steps.contains { $0.channelID == Sample.lamp } == true)
    }

    /// Alone, one that can't be joined leaves nothing to do. Beside one that can, it's kept, with why.
    @Test(arguments: 0..<4) func whatCantBeJoined(_ reason: Int) throws {
        let den = Den { $0[1].steps.append(.init(channelID: Sample.humidifier, on: false)) }
        den.home.edit(Sample.lampOff) { automation in
            switch reason {
            case 0: automation.draft.steps.append(.init(channelID: Sample.purifier, on: false))
            case 1: automation.draft.conditions.append(.days([2]))
            case 2: automation.draft.turnOffAfterMinutes = 10
            default: break
            }
        }
        if reason == 3 { den.standard.setLocked(true, Sample.lampOff, in: den.roomID) }
        #expect(!den.has(.oneVacant))
        let third = AutomationDraft(triggerID: "third", name: "Light Off", start: .presence(sensorID: Sample.sensor, detected: false), steps: [.init(channelID: Sample.humidifier, on: false)])
        den.home.set(den.home.automations + [SuggestionDen.automation(third)])
        let plan = try den.plan(.oneVacant)
        #expect(plan.changes.map(\.id) == [Sample.vacant, "third"])
        #expect(plan.kept.map(\.id) == [Sample.lampOff])
    }

    @Test func differentHoursAloneAreNoRow() {
        let den = Den {
            $0.remove(at: 2)
            $0[1].steps += [Sample.lamp, Sample.humidifier, Sample.glow].map { .init(channelID: $0, on: false) }
            $0[1].conditions = [.between(Self.time(9), Self.time(17))]
        }
        #expect(!den.has(.oneVacant))
    }

    @Test func addVacant() async throws {
        let den = Den { $0 = [$0[0], $0[3]] }, before = den.readings
        let plan = try den.plan(.oneVacant)
        #expect(plan.title == "Add Vacant")
        #expect(plan.new?.name == "Bedroom - When Vacant")
        #expect(plan.new?.sceneName == "Bedroom Vacant")
        // What the occupied one turned on goes off, the purifier it turned down goes back, and the
        // humidifier that bedtime turns on goes off too (F3d, P5), as does the light that only it does (F3k, L5).
        #expect(plan.new?.steps == [.init(channelID: Sample.lamp, on: false), .init(channelID: Sample.strip, on: false), .init(channelID: Sample.purifier, on: true, mode: .auto),
                                    .init(channelID: Sample.ceiling, on: false), .init(channelID: Sample.humidifier, on: false),
                                    // With every other light and the fan (F3.28, B14).
                                    .init(channelID: Sample.glow, on: false), .init(channelID: Sample.fan, on: false)])
        await den.add(plan)
        #expect(!den.has(.oneVacant))
        await den.undo()
        #expect(den.readings == before)
    }

    @Test func aRefusedJoinPutsEverythingBack() async throws {
        let den = Den(), before = den.readings
        den.home.refuses = "turn it on"
        den.home.refusesOn = 2
        await den.make(try den.plan(.oneVacant))
        #expect(den.readings == before)
        #expect(den.result?.state == .unchanged)
        #expect(den.standard.choices(in: den.roomID).standard.isEmpty)
    }

    // MARK: Move to a Scene (T11)

    @Test func aHomeMadeOneMovesFirst() async throws {
        let den = Den()
        den.home.homeMade = [Sample.vacant, Sample.occupied]
        #expect(den.rows.map(\.row) == [.goodMorning, .convert(Sample.occupied), .convert(Sample.vacant)])
        let plan = try den.plan(.convert(Sample.vacant))
        #expect(plan.changes.first?.draft.name == "Bedroom - When Vacant")
        #expect(plan.changes.first?.draft.sceneName == "Bedroom Vacant")
        #expect(!plan.addsAsShown)
        await den.add(plan)
        #expect(den.home.saves.isEmpty)
        let steps = den.home[Sample.vacant]?.draft.steps
        await den.make(plan)
        #expect(den.home[Sample.vacant]?.draft.steps == steps)
        #expect(den.result?.undo == nil)
        #expect(den.has(.oneVacant))
        #expect(den.home.homeMade == [Sample.occupied])
    }

    @Test func noMoveForWhatNoPartNeeds() {
        let den = Den()
        // Only turned off, or none of a part's.
        den.home.homeMade = [Sample.lampOff, Sample.night]
        #expect(!den.rows.contains { if case .convert = $0.row { true } else { false } })
    }

    // MARK: Dismiss, and the whole room (T2, T12, T13)

    @Test func dismissedRowsStayAway() throws {
        let den = Den()
        // The Vacant it has still sets the purifier to a speed (F3c, N15).
        for row in [StandardRow.goodMorning, .darkLights, .oneVacant, .purifierAuto] { den.standard.dismiss(try den.plan(row)) }
        #expect(den.rows.isEmpty)
        #expect(den.read()?.dismissedRows().map(\.row) == [.goodMorning, .darkLights, .oneVacant, .purifierAuto])
        den.standard.bringBack(try #require(den.read()?.dismissedRows().first { $0.row == .oneVacant }))
        #expect(den.rows.map(\.row) == [.oneVacant])
    }

    @Test func everythingAddedLeavesNoRows() async throws {
        let den = Den()
        #expect(den.rows.map(\.row) == [.goodMorning, .darkLights, .oneVacant])
        for row in [StandardRow.goodMorning, .darkLights, .oneVacant, .purifierAuto, .matchTemplate] { await den.make(try den.plan(row)) }
        #expect(den.rows.isEmpty)
        let known = den.standard.choices(in: den.roomID).standard
        func names(_ part: BedroomDay.Part) -> [String] {
            den.day()?.stops.first { $0.part == part }?.automations.filter(\.isEnabled).map { StandardKind.shownName($0, in: "Bedroom", known: known, isTimeline: true) } ?? []
        }
        #expect(names(.goodMorning) == ["Good Morning"])
        // Both have the room's whole day as their hours, so they're on the line (F3.29, T4).
        #expect(names(Self.occupied) == ["Lights", "Air"])
        #expect(names(Self.vacant) == ["Everything"])
        #expect(names(.bedtime) == ["Bedtime"])
        #expect(den.isWhole(Self.winter))
        // Everything that comes on has something that turns it off.
        let on = Set(den.home.automations.filter { $0.isEnabled && $0.id != Sample.night }.flatMap(\.draft.steps).filter { $0.on == true && $0.channelID != Sample.purifier }.map(\.channelID))
        let off = Set(den.home.automations.filter(\.isEnabled).flatMap(\.draft.steps).filter { $0.on == false }.map(\.channelID))
        #expect(on.isSubset(of: off))
    }

    @Test func aTakenNameGetsTheNextOne() throws {
        let den = Den { $0.append(Self.timed("taken", .time(Self.time(15)), name: "Bedroom - When Vacant")) }
        let name = try #require(try den.plan(.oneVacant).changes.first?.draft.name)
        #expect(name != "Bedroom - When Vacant")
        #expect(name.hasPrefix("Bedroom - When Vacant"))
    }

    @Test func otherRoomsKeepTheirRows() {
        // The same room without a known bedtime has W2a's rows and no others.
        let den = Den(tagged: false)
        #expect(den.rows.map(\.row) == [.lightsOn, .lightsOff])
        #expect(den.rows.filter(\.isBedrooms).isEmpty)
    }

    @Test func nothingIsWrittenBeforeATap() {
        let den = Den()
        _ = (den.rows, den.day(Self.winter), den.read()?.dismissedRows())
        #expect(den.home.saves.isEmpty)
        #expect(den.home.removals == 0)
    }

    // MARK: On a phone (T6)

    private func width(_ view: some View, in width: CGFloat, _ text: DynamicTypeSize) -> CGFloat {
        UIHostingController(rootView: view.environment(\.dynamicTypeSize, text)).sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)).width
    }

    /// The narrowest iPhone's 375 points, less the page's sides, the rail and the cards' own; at the
    /// accessibility sizes there's no rail.  Up to a pixel is rounding.
    @Test(arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge, .accessibility1, .accessibility5]) func openRowsFitAPhone(_ text: DynamicTypeSize) throws {
        let room: CGFloat = text.isAccessibilitySize ? 303 : 210
        let den = Den { $0[0].steps.removeAll { $0.channelID == Sample.purifier } }, dark = Den(lightSensor: false), moving = Den()
        den.addScene("up", "Rise and Wake", [])
        moving.home.homeMade = [Sample.vacant]
        let plans = den.rows + [try den.plan(.goodMorning, StandardTweak(isAsked: true))] + dark.rows + moving.rows
        #expect(plans.count == 10)
        for plan in plans { #expect(width(BedroomRowChanges(plan: plan) { _ in }, in: room, text) < room + 0.5, "\(plan.title)") }
    }

    @Test(arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge, .accessibility5]) func theTimelineFitsAPhone(_ text: DynamicTypeSize) throws {
        let day = try #require(Den().day(Self.winter))
        let timeline = BedroomTimeline(day: day, canHold: true, hold: .constant(nil)) { _ in
            BedroomBlank(systemImage: "sun.max", title: "No Good Morning", text: "The day starts at 6:30 AM.")
        } editor: { _ in EmptyView() }
        #expect(width(timeline, in: 343, text) < 343.5)
    }
}
