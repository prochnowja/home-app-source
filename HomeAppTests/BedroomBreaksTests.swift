import Foundation
import Testing
@testable import HomeApp

/// F3f - Breaks and Doors in the Timeline (X4 to X13), against a made-up home only.
@MainActor
struct BedroomBreaksTests {
    typealias Den = BedroomTemplateTests.Den
    typealias Sample = SampleBedroom

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static let day = AutomationDraft.Condition.between(time(6, 30), time(20)), gap = AutomationDraft.Condition.outside(time(12, 30), time(15))
    nonisolated private static let open = AutomationDraft.Condition.contact(sensorID: Sample.door, open: true)
    private static let nap = Sample.nap

    /// The rows are in place: Lights, Air and Everything.
    static func split(door: Bool = false, _ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
        var room = Sample.room()
        Sample.split(&room)
        let den = Den { drafts in
            drafts = room.automations.compactMap(\.draft)
            change(&drafts)
        }
        if door { addDoor(den) }
        return den
    }

    static func addDoor(_ den: Den, _ id: String = Sample.door) {
        den.home.room?.fixtures.append(RoomFixture(id: id, name: "Bedroom Door", kind: .contact, reachable: true, state: 1))
        den.doors.append(.init(id: id, name: "Bedroom Door", reachable: true))
    }

    private func conditions(_ den: Den, _ id: String) -> [AutomationDraft.Condition] { den.home[id]?.draft.conditions ?? [] }
    private func edit(_ den: Den, _ edit: BreakEdit) async throws { await den.make(try den.plan(.dayBreak(edit))) }

    // MARK: Reading and writing (X1, X4)

    @Test(arguments: [
        [day, gap], [gap], [day, gap, .outside(time(9), time(9, 45))], [gap, .outside(time(9), time(10))], [day, open], [open, .contact(sensorID: "other", open: false)],
        [day, .reading(sensorID: "lux", above: false, value: 20), gap, open], [.between(time(6, 30), time(0, 30)), gap], [.between(time(20), time(6))], [gap, .between(time(21), time(6))], [.between(time(15), time(12, 30))],
    ])
    func readsBackWhatItWrote(_ conditions: [AutomationDraft.Condition]) {
        let draft = AutomationDraft(triggerID: "t", name: "Test", start: .presence(sensorID: "s", detected: true), conditions: conditions, steps: [.init(channelID: "l", on: true)])
        let read = AutomationMapping.draft(from: AutomationMapping.plan(for: draft), triggerID: "t")
        #expect(read.conditions.count == conditions.count && conditions.allSatisfy(read.conditions.contains), "\(read.conditions)")
    }

    @Test func aBreakIsASecondWindow() {
        let draft = AutomationDraft(name: "Test", start: .presence(sensorID: "s", detected: true), conditions: [Self.day, Self.gap, Self.open])
        #expect(AutomationMapping.plan(for: draft).predicates == [.between(Self.time(6, 30), Self.time(20)), .between(Self.time(15), Self.time(12, 30)), .contact(serviceID: Sample.door, open: true)])
    }

    @Test func storedConditionsComeBack() throws {
        let conditions = [Self.day, Self.gap, Self.open]
        #expect(try JSONDecoder().decode([AutomationDraft.Condition].self, from: JSONEncoder().encode(conditions)) == conditions)
        // One kept before there were contact sensors.
        let vocabulary = AutomationVocabulary(room: Sample.room())
        var old = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(vocabulary)) as? [String: Any])
        old["contactSensors"] = nil
        #expect(try JSONDecoder().decode(AutomationVocabulary.self, from: JSONSerialization.data(withJSONObject: old)).contacts.isEmpty)
        // And a room's choices from before there were breaks.
        #expect(try JSONDecoder().decode(StandardRoomChoices.self, from: Data("{}".utf8)).breaks.isEmpty)
        var choices = StandardRoomChoices()
        choices.breaks = [Self.nap]
        #expect(try JSONDecoder().decode(StandardRoomChoices.self, from: JSONEncoder().encode(choices)) == choices)
    }

    @Test func checksADoorAndABreak() {
        let den = Self.split(door: true)
        let vocabulary = AutomationVocabulary(room: den.home.room ?? Sample.room())
        func problems(_ conditions: [AutomationDraft.Condition]) -> [String] {
            AutomationChecks.problems(AutomationDraft(name: "Test", start: .presence(sensorID: Sample.sensor, detected: true), conditions: conditions, steps: [.init(channelID: Sample.lamp, on: true)]), vocabulary, otherNames: [])
        }
        #expect(problems([Self.day, Self.gap, Self.open]).isEmpty)
        #expect(!problems([.contact(sensorID: "gone", open: true)]).isEmpty)
        #expect(!problems([.outside(Self.time(15), Self.time(12))]).isEmpty)
        #expect(!problems([Self.open, .contact(sensorID: Sample.door, open: false)]).isEmpty)
        #expect(AutomationText.condition(Self.open, vocabulary) == "Bedroom Door is open")
    }

    // MARK: Adding a break (X7, X8, X11)

    @Test func startsWithTheLightsStopped() throws {
        let choices = try #require(Self.split().read()?.breakChoices())
        #expect(choices.map(\.name) == ["Air", "Lights", "Everything"])
        #expect(choices.filter(\.turnsLightsOn).map(\.id) == [Sample.lights])
        #expect(choices.allSatisfy { $0.why == nil })
    }

    @Test func timesAreRoundedAndInTheDay() {
        let day = SuggestionHours(from: Self.time(6, 30), to: Self.time(20))
        func new(_ minute: Int, _ others: [StandardBreak] = []) -> [TimeOfDay] { let new = StandardBreak.new(at: minute, day: day, besides: others); return [new.from, new.to] }
        #expect(new(12 * 60 + 34) == [Self.time(12, 30), Self.time(15)])
        #expect(new(12 * 60 + 38) == [Self.time(12, 45), Self.time(15, 15)])
        #expect(new(60) == [Self.time(6, 30), Self.time(9)])
        #expect(new(19 * 60) == [Self.time(19), Self.time(20)])
        #expect(new(11 * 60, [Self.nap]) == [Self.time(11), Self.time(12, 30)])
        // The rail isn't to scale.
        let marks: [BedroomRail.Mark] = [.init(y: 0, minutes: 390), .init(y: 100, minutes: 432), .init(y: 500, minutes: 1024), .init(y: 600, minutes: 30)]
        #expect(BedroomRail.minute(at: -5, marks) == 390)
        #expect(BedroomRail.minute(at: 300, marks) == 728)
        #expect(BedroomRail.minute(at: 700, marks) == 1439)
        #expect(BedroomRail.minute(at: 5, []) == nil)
    }

    @Test func aBreakFitsTheDay() throws {
        let den = Self.split()
        den.standard.change(den.roomID) { ($0.breaks, $0.stoppedBreaks) = ([Self.nap], [Self.nap.id]) }
        func problem(_ from: TimeOfDay, _ to: TimeOfDay, _ stops: Set<String> = [Sample.lights]) throws -> String? {
            try den.plan(.dayBreak(BreakEdit(new: StandardBreak(label: "Rest", from: from, to: to, stops: stops)))).problem
        }
        #expect(try problem(Self.time(9), Self.time(10)) == nil)
        #expect(try problem(Self.time(15), Self.time(16)) == nil)
        #expect(try problem(Self.time(10), Self.time(9))?.contains("end after it starts") == true)
        #expect(try problem(Self.time(5), Self.time(7))?.contains("within the room’s day") == true)
        #expect(try problem(Self.time(19), Self.time(21))?.contains("within the room’s day") == true)
        #expect(try problem(Self.time(12), Self.time(13))?.contains("overlaps Nap") == true)
        #expect(try problem(Self.time(9), Self.time(10), [])?.contains("at least one") == true)
    }

    @Test func playStopChangeAndDelete() async throws {
        let den = Self.split(), before = den.readings
        try await edit(den, BreakEdit(new: Self.nap))
        #expect(conditions(den, Sample.lights).contains(Self.gap))
        #expect(!conditions(den, Sample.occupied).contains(Self.gap))
        #expect(den.standard.choices(in: den.roomID).breaks == [Self.nap])
        #expect(den.read()?.breaks() == [.init(value: Self.nap, isOn: true, text: "Lights don’t come on")])

        // Stopped, the automations are as they were and it's still there.
        try await edit(den, BreakEdit(old: Self.nap, new: Self.nap, isOn: false))
        #expect(den.readings == before)
        #expect(den.read()?.breaks() == [.init(value: Self.nap, isOn: false, text: "Stopped")])
        #expect(den.day()?.count(of: Sample.lights) == 1)

        try await edit(den, BreakEdit(old: Self.nap, new: Self.nap))
        #expect(conditions(den, Sample.lights).contains(Self.gap))

        // Later, and the air stops too.
        let later = StandardBreak(label: "Rest", from: Self.time(13), to: Self.time(14), stops: [Sample.lights, Sample.occupied])
        try await edit(den, BreakEdit(old: Self.nap, new: later))
        for id in later.stops { #expect(conditions(den, id).filter(\.isBreak) == [later.condition]) }
        #expect(den.read()?.breaks() == [.init(value: later, isOn: true, text: "Stops Air and Lights")])

        try await edit(den, BreakEdit(old: later, new: nil, isOn: false))
        #expect(den.readings == before)
        #expect(den.read()?.breaks().isEmpty == true)
        #expect(den.standard.results[den.roomID]?.isEmpty != false)
    }

    @Test func anotherDeviceShowsItAsBreak() {
        let den = Self.split { $0[$0.count - 1].conditions.append(Self.gap) }
        #expect(den.read()?.breaks().map(\.value) == [StandardBreak(label: "Break", from: Self.time(12, 30), to: Self.time(15), stops: [Sample.lights])])
    }

    @Test func oneChangedOnAnotherDeviceLeavesNothingBehind() async throws {
        let den = Self.split()
        try await edit(den, BreakEdit(new: Self.nap))
        // Moved half an hour on another device.
        let moved = AutomationDraft.Condition.outside(Self.time(13), Self.time(15, 30))
        den.home.edit(Sample.lights) { $0.draft.conditions = $0.draft.conditions.map { $0.isBreak ? moved : $0 } }
        let now = try #require(den.read()?.breaks())
        #expect(now.map(\.value.label) == ["Break"] && now.map(\.isOn) == [true])
        var named = now[0].value
        named.label = "Nap"
        try await edit(den, BreakEdit(old: now[0].value, new: named))
        #expect(den.read()?.breaks().map(\.value) == [named])
        // And deleted there.
        den.home.edit(Sample.lights) { $0.draft.conditions.removeAll(where: \.isBreak) }
        #expect(den.read()?.breaks().isEmpty == true)
    }

    @Test func canBeRenamedThoughTheDayMoved() throws {
        let den = Self.split { $0[$0.count - 1].conditions.append(.outside(Self.time(7), Self.time(9))) }
        for id in [Sample.lights, Sample.occupied, Sample.vacant] {
            den.home.edit(id) { $0.draft.conditions = $0.draft.conditions.map { $0.isHours ? .between(Self.time(8), Self.time(20)) : $0 } }
        }
        #expect(den.read()?.wakingHours?.from == Self.time(8))
        let old = try #require(den.read()?.breaks().first?.value)
        var new = old
        new.label = "Rest"
        #expect(try den.plan(.dayBreak(BreakEdit(old: old, new: new))).problem == nil)
        new.to = Self.time(10)
        #expect(try den.plan(.dayBreak(BreakEdit(old: old, new: new))).problem != nil)
    }

    @Test func aStoppedBreakFollowsItsLights() async throws {
        let den = Den()
        let mixed = StandardBreak(label: "Nap", from: Self.time(12, 30), to: Self.time(15), stops: [Sample.occupied])
        den.standard.change(den.roomID) { ($0.breaks, $0.stoppedBreaks) = ([mixed], [mixed.id]) }
        await den.add(try den.plan(.darkLights))
        let made = try #require(den.made?.id), now = try #require(den.read()?.breaks().first?.value)
        #expect(now.stops == [Sample.occupied, made])
        try await edit(den, BreakEdit(old: now, new: now))
        #expect(conditions(den, made).contains(Self.gap))
    }

    // MARK: All or none (X12)

    @Test func aRefusalPutsThemAllBack() async throws {
        let den = Self.split(), before = den.readings
        let both = StandardBreak(label: "Nap", from: Self.time(12, 30), to: Self.time(15), stops: [Sample.lights, Sample.occupied])
        den.home.refuses = "change its conditions"
        den.home.refusesOn = 2
        try await edit(den, BreakEdit(new: both))
        #expect(den.home.saves.count > 2)
        #expect(den.readings == before)
        #expect(den.standard.choices(in: den.roomID).breaks.isEmpty)
        #expect(den.result?.state == .unchanged)
        #expect(den.result?.lines.first?.contains("Not allowed") == true)
    }

    @Test func leavesOutWhatItCannotChange() async throws {
        let den = Self.split { drafts in
            for index in drafts.indices where drafts[index].triggerID == Sample.occupied { drafts[index].changesOtherRooms = true }
        }
        #expect(den.read()?.breakChoices().first { $0.id == Sample.occupied }?.why == "It also acts in other rooms.")
        let both = StandardBreak(label: "Nap", from: Self.time(12, 30), to: Self.time(15), stops: [Sample.lights, Sample.occupied])
        let plan = try den.plan(.dayBreak(BreakEdit(new: both)))
        #expect(plan.changes.map(\.id) == [Sample.lights] && plan.kept.map(\.id) == [Sample.occupied])
        // One that has it and is locked holds up the rest.
        try await edit(den, BreakEdit(new: Self.nap))
        den.standard.setLocked(true, Sample.lights, in: den.roomID)
        #expect(try den.plan(.dayBreak(BreakEdit(old: Self.nap, new: Self.nap, isOn: false))).problem?.contains("locked") == true)
    }

    @Test func aPausedOneStaysPaused() async throws {
        let den = Self.split()
        den.home.edit(Sample.lights) { $0.isEnabled = false }
        den.pauses = [AutomationPauses(triggers: [Sample.lights: .distantFuture])]
        try await edit(den, BreakEdit(new: Self.nap))
        #expect(den.home[Sample.lights]?.isEnabled == false)
        #expect(conditions(den, Sample.lights).contains(Self.gap))
    }

    // MARK: On the timeline (X9)

    @Test func blocksOnBothSides() throws {
        let sun = BedroomDay.Sun(rise: Self.time(7, 12), set: Self.time(17, 4))
        let den = Self.split { $0[$0.count - 1].conditions.append(Self.gap) }
        let day = try #require(den.day(sun)), id = Self.nap.id
        let before = BedroomDay.Part.stretch(DayStretch(isOccupied: true, from: Self.time(6, 30), to: Self.time(12, 30))), after = BedroomDay.Part.stretch(DayStretch(isOccupied: true, from: Self.time(15), to: Self.time(20)))
        let whole = [true, false].map { BedroomDay.Part.stretch(DayStretch(isOccupied: $0, from: Self.time(6, 30), to: Self.time(20))) }
        #expect(day.stops.map(\.part) == [.goodMorning, before] + whole + [.sun(.sunrise), .pause(id), after, .sun(.sunset), .bedtime, .someoneHere, .empty])
        // The lights on both sides, the same rows, and what the break doesn't stop once (F3.29, T4).
        #expect(day.stops[1].automations == day.stops[6].automations && day.stops[1].automations.map(\.id) == [Sample.lights] && day.count(of: Sample.lights) == 2)
        #expect(day.stops[1].sides == [Sample.lights: 0] && day.stops[6].sides == [Sample.lights: 1])
        #expect(day.stops[2].automations.map(\.id) == [Sample.occupied] && day.stops[3].automations.map(\.id) == [Sample.vacant])
        #expect(Set(day.stops.map(\.id)).count == day.stops.count)
        // One in the morning, and one that's stopped.
        den.standard.change(den.roomID) { ($0.breaks, $0.stoppedBreaks) = ([StandardBreak(label: "Early", from: Self.time(7), to: Self.time(7, 30), stops: [Sample.lights])], ["420-450"]) }
        #expect(den.day(sun)?.stops.map(\.part) == [.goodMorning, before] + whole + [.pause("420-450"), .sun(.sunrise), .pause(id), after, .sun(.sunset), .bedtime, .someoneHere, .empty])
    }

    // MARK: The door (X5, X6)

    @Test func lightsWaitForTheDoor() async throws {
        #expect(!Self.split().has(.doorShut))
        let den = Self.split(door: true), before = den.readings, plan = try den.plan(.doorShut)
        #expect(plan.changes.map(\.id) == [Sample.lights])
        #expect(plan.closed == "Only if Bedroom Door is open, in Lights")
        await den.add(plan)
        #expect(conditions(den, Sample.lights).contains(Self.open))
        #expect(!conditions(den, Sample.occupied).contains(Self.open) && !conditions(den, Sample.vacant).contains(Self.open))
        #expect(!den.has(.doorShut))
        await den.undo()
        #expect(den.readings == before)
        #expect(den.has(.doorShut))

        den.standard.dismiss(plan)
        #expect(!den.has(.doorShut))
        let dismissed = try #require(den.read()?.dismissedRows().first { $0.row == .doorShut })
        den.standard.bringBack(dismissed)
        #expect(den.has(.doorShut))
        den.standard.setLocked(true, Sample.lights, in: den.roomID)
        #expect(!den.has(.doorShut))
        // Two doors, and nothing says which.
        den.standard.setLocked(false, Sample.lights, in: den.roomID)
        Self.addDoor(den, "closet")
        #expect(!den.has(.doorShut))
    }

    @Test func mixedOnesWait() throws {
        let den = Den()
        Self.addDoor(den)
        let plan = try den.plan(.doorShut)
        #expect(plan.changes.isEmpty && !plan.isReady && plan.waits == [Sample.occupied])
        #expect(plan.kept.first?.why.contains("Turn On Lights When Dark") == true)
        den.standard.dismiss(plan)
        #expect(!den.has(.doorShut))
    }

    // MARK: Beside the other rows (X13)

    @Test func everyRowKeepsABreakAndADoor() async throws {
        let kept = [Self.gap, Self.open]
        /// The room as it's found, each with the break, and those without air with the door too.
        func found(_ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
            let den = Den { drafts in
                for index in drafts.indices where drafts[index].triggerID != Sample.night { drafts[index].conditions += kept }
                change(&drafts)
            }
            Self.addDoor(den)
            return den
        }
        // Turn On Lights When Dark, out of one that has them.
        var plan = try found().plan(.darkLights)
        #expect(plan.new.map { new in kept.allSatisfy(new.conditions.contains) } == true)
        #expect(plan.changes.allSatisfy { change in kept.allSatisfy(change.draft.conditions.contains) } && !plan.changes.isEmpty)
        // Use One Vacant.
        plan = try found().plan(.oneVacant)
        #expect(plan.changes.count == 2 && plan.changes.allSatisfy { change in kept.allSatisfy(change.draft.conditions.contains) })
        #expect(plan.hours == SuggestionHours(from: Self.time(6, 30), to: Self.time(20)))
        // With different ones they aren't joined.
        plan = try found { drafts in drafts[2].conditions.removeAll(where: \.isKept) }.plan(.oneVacant)
        #expect(plan.kept.contains { $0.id == Sample.lampOff && $0.why.contains("break or door") })
        // Set the Purifier to Auto.
        plan = try found { drafts in
            drafts[1].steps += [Sample.lamp, Sample.humidifier, Sample.glow].map { .init(channelID: $0, on: false) }
            drafts.remove(at: 2)
        }.plan(.purifierAuto)
        #expect(plan.changes.count == 1 && kept.allSatisfy(plan.changes[0].draft.conditions.contains))
        // Run the Humidifier Only at Night.
        plan = try found { $0[0].steps.append(.init(channelID: Sample.humidifier, on: true)) }.plan(.nightHumidifier)
        #expect(plan.changes.count == 1 && kept.allSatisfy(plan.changes[0].draft.conditions.contains))
        // Start the Day.
        let den = found()
        den.addScene("morning", "Good Morning", [.init(channelID: Sample.lamp, on: true)], kind: .wakeUp)
        den.usualMorning = BedroomMorning(sceneID: "morning", time: Self.time(7, 40), days: 12)
        plan = try den.plan(.startDay)
        #expect(!plan.changes.isEmpty && plan.changes.allSatisfy { change in kept.allSatisfy(change.draft.conditions.contains) && change.draft.conditions.count { $0.isHours } == 1 })
    }

    @Test func aBreakIsStillTheRoomsOwn() {
        // With a break and a door they're still its lights, air and vacant ones, so nothing is offered twice.
        let plain = Self.split(), den = Self.split { drafts in
            for index in drafts.indices where drafts[index].triggerID != Sample.night { drafts[index].conditions.append(Self.gap) }
        }
        #expect(den.rows.map(\.row) == plain.rows.map(\.row))
        #expect(den.read()?.wakingHours == plain.read()?.wakingHours)
        #expect(SuggestionHours([Self.day, Self.gap]) == SuggestionHours(from: Self.time(6, 30), to: Self.time(20)))
        #expect(SuggestionHours.minutes([Self.day, Self.gap]).count == 810)
    }

    @Test func theAirNeverWaitsForADoor() throws {
        // The Purifier isn't set yet, and the only one there is waits for the door.
        let den = Den { drafts in
            drafts[0].steps.removeAll { $0.channelID == Sample.purifier }
            drafts[0].conditions.append(Self.open)
        }
        Self.addDoor(den)
        let plan = try den.plan(.quietPurifier)
        #expect(plan.changes.isEmpty && plan.new?.conditions.contains(Self.open) == false)
    }

    @Test func movesALightOnlyWhereItCannotComeOnInABreak() throws {
        func den(_ from: [AutomationDraft.Condition], _ to: [AutomationDraft.Condition]) -> Den {
            Self.split { drafts in
                for index in drafts.indices {
                    if drafts[index].triggerID == Sample.occupied {
                        drafts[index].steps.append(.init(channelID: Sample.ceiling, on: true, level: 80))
                        drafts[index].conditions += from
                    }
                    if drafts[index].triggerID == Sample.lights { drafts[index].conditions += to }
                }
            }
        }
        #expect(den([Self.gap], []).has(.moveLights(Sample.lights)) == false)
        let plan = try den([], [Self.gap]).plan(.moveLights(Sample.lights))
        #expect(plan.changes.first?.draft.conditions.contains(Self.gap) == true)
        #expect(plan.notes.contains { $0.contains("12:30") })
    }

    @Test func otherRoomsAreUnchanged() {
        let den = Den(tagged: false)
        Self.addDoor(den)
        #expect(den.day() == nil && den.read()?.breaks().isEmpty == true)
        #expect(!den.has(.doorShut))
        #expect(den.read()?.breakPlan(BreakEdit(new: Self.nap)) == nil)
    }
}
