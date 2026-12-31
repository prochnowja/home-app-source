import Foundation
import Testing
@testable import HomeApp

/// F3.28 - Bring Bedrooms to the Template (B1 to B16), against made-up homes only.
@MainActor
struct BedroomTemplateMatchTests {
    typealias Den = BedroomTemplateTests.Den
    typealias Sample = SampleBedroom
    typealias Step = AutomationDraft.Step
    typealias Condition = AutomationDraft.Condition
    typealias Difference = BedroomTemplate.Difference

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static func below(_ lux: Double) -> Condition { .reading(sensorID: "bedroom-lux", above: false, value: lux) }
    nonisolated private static func between(_ from: Int, _ to: Int) -> Condition { .between(time(from), time(to)) }
    nonisolated private static let open = Condition.contact(sensorID: "bedroom-door", open: true), tvOff = Condition.television(id: "bedroom-tv", on: false)
    private static let evening = Sample.evening, closet = Sample.closet

    /// A bedroom whose lights are in these automations, beside its one for the air and its vacant one.
    private func den(tv: Bool = false, door: Bool = false, use: RoomDayUse? = nil, _ make: (inout RoomSnapshot) -> Void, _ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
        var room = Sample.room()
        Sample.split(&room)
        Sample.withMainLight(&room)
        make(&room)
        let den = Den { drafts in
            drafts = room.automations.compactMap(\.draft)
            change(&drafts)
        }
        den.home.room?.lights = room.lights
        if door { BedroomBreaksTests.addDoor(den) }
        if tv { den.home.room?.televisions = [Sample.television] }
        den.use = use
        den.home.set(den.home.automations)
        return den
    }

    /// Split, with everything as the template has it.
    private func matched(tv: Bool = false, door: Bool = false, use: RoomDayUse? = nil, _ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
        den(tv: tv, door: door, use: use, { Sample.splitAccents(&$0) }) { drafts in
            Self.edit(&drafts, Sample.lights) { $0.steps = [Step(channelID: Sample.ceiling, on: true, level: 70)] }
            change(&drafts)
        }
    }

    /// Two automations: a dark one with the lamp and the fan, and an older one with the main light and the strip.
    private func two(tv: Bool = false, door: Bool = false, _ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den { den(tv: tv, door: door, { Sample.inTwo(&$0) }, change) }
    private func differing(_ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den { den({ Sample.splitAccents(&$0); Sample.differ(&$0) }, change) }

    nonisolated private static func edit(_ drafts: inout [AutomationDraft], _ id: String, _ change: (inout AutomationDraft) -> Void) {
        for index in drafts.indices where drafts[index].triggerID == id { change(&drafts[index]) }
    }

    private func pause(_ den: Den, _ id: String) {
        den.pauses = [AutomationPauses(triggers: [id: .now.addingTimeInterval(3600)])]
        var all = den.home.automations
        for index in all.indices where all[index].id == id { all[index].isEnabled = false }
        den.home.set(all)
    }

    private func accents(_ den: Den) -> HomeAutomations.Automation? { den.read()?.items.first { $0.kind == .secondaryLights }.flatMap { den.home[$0.id] } }
    private func levels(_ automation: HomeAutomations.Automation?) -> [String: Int?] { Dictionary(uniqueKeysWithValues: (automation?.draft.steps ?? []).map { ($0.channelID, $0.level) }) }
    private func texts(_ plan: StandardPlan) -> [String] { plan.lights.map(\.text) }

    // MARK: Split Main and Accent Lights (B2 to B6)

    @Test func twoAutomationsBecomeTheTwo() async throws {
        let den = two(), before = den.home.automations, plan = try den.plan(.splitLights)
        #expect(plan.isReady && !plan.addsAsShown && !den.has(.matchTemplate) && !den.has(.darkLights))
        #expect(texts(plan) == ["Floor Lamp at 50%, now 40%", "Light Strip at 50%, now 70%", "Ceiling Light at 70%, now 80%"])
        #expect(plan.lux == 20)
        #expect(plan.lines.contains { $0.text == "Takes the Ceiling Fan out, so it no longer comes on by itself" })
        #expect(plan.lines.last?.text == "Turns off Evening Lights, whose lights are in these two")
        #expect(plan.warnings == ["The Floor Lamp and Light Strip will now come on by day too, not only when it’s dark."])
        await den.make(plan)
        #expect(den.result?.state == .done, "\(den.result?.lines ?? [])")
        #expect(levels(den.home[Sample.lights]) == [Sample.ceiling: 70] && levels(accents(den)) == [Sample.lamp: 50, Sample.strip: 50])
        #expect(den.home[Sample.lights]?.draft.conditions.contains(Self.below(20)) == true)
        #expect(accents(den)?.draft.conditions.contains(where: StandardRoom.isLight) == false)
        // Turned off, not deleted, with what it did.
        #expect(den.home[Self.evening]?.isEnabled == false && den.home[Self.evening]?.draft.steps.count == 2)
        #expect(!den.has(.splitLights) && !den.has(.matchTemplate))
        await den.undo()
        #expect(den.home.automations == before)
    }

    @Test func theNamedOneIsTheMainOnes() throws {
        // Without a name for it, the one that does the most.
        let den = two { Self.edit(&$0, Sample.lights) { $0.name = "Night Dim"; $0.steps.removeLast() } }
        let plan = try den.plan(.splitLights)
        #expect(plan.changes.map(\.id) == [Self.evening, Sample.lights] && plan.changes.last?.kind == .turnOff)
        #expect(try two().plan(.splitLights).changes.map(\.id) == [Sample.lights, Self.evening])
    }

    @Test func oneThatStaysKeepsItsLights() throws {
        func plan(_ change: (Den) -> Void, _ edit: (inout [AutomationDraft]) -> Void = { _ in }) throws -> StandardPlan {
            // The main light and the lamp in the dark one, the strip in the other.
            let den = two { drafts in
                Self.edit(&drafts, Sample.lights) { $0.steps.append(Step(channelID: Sample.ceiling, on: true, level: 40)) }
                Self.edit(&drafts, Self.evening) { $0.steps.removeAll { $0.channelID == Sample.ceiling } }
                edit(&drafts)
            }
            change(den)
            return try den.plan(.splitLights)
        }
        let locked = try plan { den in den.standard.setLocked(true, Self.evening, in: den.roomID) }
        #expect(locked.kept.contains { $0.id == Self.evening && $0.why == "Locked, so it’s left as it is." })
        // Its lights are in neither new one.
        #expect(!locked.lights.contains { $0.id == Sample.strip } && !locked.changes.contains { $0.id == Self.evening })
        let paused = try plan { den in pause(den, Self.evening) }
        #expect(paused.kept.contains { $0.id == Self.evening })
        let other = try plan({ _ in }) { Self.edit(&$0, Self.evening) { $0.steps.append(Step(channelID: Sample.purifier, on: true, level: 20, mode: .manual)) } }
        #expect(other.kept.first { $0.id == Self.evening }?.why == "Left as it is, because it also does something else.")
        let unread = try plan({ _ in }) { Self.edit(&$0, Self.evening) { $0.unsupported = ["something"] } }
        #expect(unread.kept.contains { $0.id == Self.evening })
    }

    @Test func aLightInBothStaysWithTheOneThatStays() throws {
        let den = two { Self.edit(&$0, Self.evening) { $0.steps.append(Step(channelID: Sample.lamp, on: true, level: 20)); $0.steps.append(Step(channelID: Sample.purifier, on: true, level: 20, mode: .manual)) } }
        den.home.room?.lights.append(Device(id: "desk-device", name: "Desk Lamp", kind: .light, reachable: true, unreachableSince: nil,
                                            channels: [Channel(id: "desk", name: "Desk Lamp", isOn: false, level: 40, color: LightColor(supportsColor: true, whiteRange: 2200...6500, mode: .white))]))
        var all = den.home.automations
        for index in all.indices where all[index].id == Sample.lights { all[index].draft.steps += [Step(channelID: "desk", on: true, level: 40), Step(channelID: Sample.ceiling, on: true, level: 40)] }
        for index in all.indices where all[index].id == Self.evening { all[index].draft.steps.removeAll { $0.channelID == Sample.ceiling } }
        den.home.set(all)
        let plan = try den.plan(.splitLights)
        #expect(!plan.lights.contains { $0.id == Sample.lamp } && plan.kept.contains { $0.name == "Floor Lamp" })
        #expect(plan.lights.map(\.id).sorted() == ["desk", Sample.ceiling].sorted())
    }

    @Test func alreadySplitWhateverTheyreCalled() throws {
        let den = two { drafts in
            Self.edit(&drafts, Self.evening) { $0.steps = [Step(channelID: Sample.ceiling, on: true, level: 80)] }
            Self.edit(&drafts, Sample.lights) { $0.name = "Lamps"; $0.steps = [Step(channelID: Sample.lamp, on: true, level: 40), Step(channelID: Sample.strip, on: true, level: 50)] }
        }
        #expect(!den.has(.splitLights))
        let plan = try den.plan(.matchTemplate)
        #expect(texts(plan) == ["Ceiling Light at 70%, now 80%", "Floor Lamp at 50%, now 40%", "Dark below 20 lux, now 30"])
        // They keep their names.
        #expect(plan.changes.allSatisfy { change in change.draft.name == den.home[change.id]?.name })
    }

    @Test func theTVAndTheDoor() async throws {
        let den = two(tv: true, door: true) { drafts in
            Self.edit(&drafts, Sample.lights) { $0.conditions += [Self.tvOff, Self.open] }
        }
        let plan = try den.plan(.splitLights)
        let main = try #require(plan.changes.first?.draft.conditions), accent = try #require(plan.new?.conditions)
        #expect(main.contains(Self.tvOff) && main.contains(Self.open) && accent.contains(Self.open) && !accent.contains(where: StandardRoom.isTelevision))
        #expect(plan.notes.first?.hasPrefix("The automations wait for different things now. The main lights will come on only if") == true, "\(plan.notes)")
        await den.make(plan)
        #expect(den.result?.state == .done)
        // The same for both isn't said, and one automation that goes by both already can be split too (B3).
        let one = den.has(.splitLights)
        #expect(!one)
        let single = self.den(tv: true, door: true, { _ in }) { drafts in Self.edit(&drafts, Sample.lights) { $0.conditions += [Self.tvOff, Self.open] } }
        #expect(try !single.plan(.splitLights).notes.contains { $0.hasPrefix("The automations wait") })
        // Neither TV nor door: nothing to say.
        #expect(try two().plan(.splitLights).new?.conditions.contains(Self.open) == false)
    }

    @Test func anotherConditionHasToBeEveryones() throws {
        #expect(!two { Self.edit(&$0, Self.evening) { $0.conditions.append(.days([2, 3])) } }.has(.splitLights))
        #expect(!two { Self.edit(&$0, Self.evening) { $0.conditions.append(.anyoneHome(true)) } }.has(.splitLights))
        let both = two { drafts in for id in [Self.evening, Sample.lights] { Self.edit(&drafts, id) { $0.conditions.append(.days([2, 3])) } } }
        let plan = try both.plan(.splitLights)
        #expect(plan.new?.conditions.contains(.days([2, 3])) == true && plan.changes[0].draft.conditions.contains(.days([2, 3])))
    }

    @Test func aFanGoesByWhatItsShownAsOrCalled() async throws {
        #expect(["Ceiling Fan", "fan", "Bath Fan Relay", "Fan relay"].allSatisfy(BedroomTemplate.saysFan))
        #expect(!["Fan Light", "Ceiling Fan Light", "Fanny", "Relay", "Infant"].contains(where: BedroomTemplate.saysFan))
        // Apple Home has it as a light.
        func addFan(_ den: Den) {
            den.home.room?.lights.append(Device(id: "wall-device", name: "Wall Fan", kind: .light, reachable: true, unreachableSince: nil, channels: [Channel(id: "wall", name: "Wall Fan", isOn: false, level: nil)]))
            var all = den.home.automations
            all.append(SuggestionDen.automation(AutomationDraft(triggerID: "fan-only", name: "Fan On", start: .presence(sensorID: Sample.sensor, detected: true), steps: [Step(channelID: "wall", on: true)])))
            den.home.set(all)
        }
        let den = two()
        addFan(den)
        let plan = try den.plan(.splitLights)
        #expect(!plan.lights.contains { $0.id == "wall" })
        #expect(plan.lines.contains { $0.text == "Takes the Ceiling Fan and Wall Fan out, so they no longer come on by themselves" })
        #expect(plan.lines.last?.text == "Turns off Fan On, which has nothing left to do" && plan.changes.last?.id == "fan-only")
        await den.make(plan)
        #expect(den.home["fan-only"]?.isEnabled == false && den.home["fan-only"]?.draft.steps.count == 1)
        // Someone said it's a light.
        den.standard.setLightRole(.main, of: "wall", in: den.roomID)
        #expect(den.read()?.fanChannels.contains("wall") == false)
        // Split, the row takes it out.
        let split = matched()
        addFan(split)
        #expect(texts(try split.plan(.matchTemplate)) == ["Wall Fan no longer comes on by itself"])
        await split.make(try split.plan(.matchTemplate))
        #expect(split.home["fan-only"]?.isEnabled == false && !split.has(.matchTemplate))
    }

    @Test func theHoursAreWithinTheDay() throws {
        func hours(_ from: (Int, Int), _ to: (Int, Int), morning: Bool) throws -> SuggestionHours? {
            let den = two { drafts in
                Self.edit(&drafts, Sample.lights) { $0.conditions = [Self.between(from.0, from.1), Self.below(20)] }
                Self.edit(&drafts, Self.evening) { $0.conditions = [Self.between(to.0, to.1), Self.below(30)] }
                if morning { drafts.append(AutomationDraft(triggerID: "up", name: "Good Morning", start: .time(Self.time(7)), steps: [Step(channelID: Sample.humidifier, on: false)])) }
            }
            return try den.plan(.splitLights).hours
        }
        // They end at bedtime, 8 PM, also where they ended before it (B18).
        #expect(try hours((8, 12), (15, 19), morning: true) == .init(from: Self.time(8), to: Self.time(20)))
        #expect(try hours((5, 12), (15, 22), morning: true) == .init(from: Self.time(7), to: Self.time(20)))
        // Nothing says when it wakes up, so the start stays.
        #expect(try hours((5, 12), (15, 22), morning: false) == .init(from: Self.time(5), to: Self.time(20)))
    }

    @Test func aMainLightNothingTurnsOnIsIn() throws {
        // One automation, for the accents alone, and a light that nothing turns on.
        let den = den({ Sample.addCloset(&$0) }) { drafts in Self.edit(&drafts, Sample.lights) { $0.steps.removeAll { $0.channelID == Sample.ceiling } } }
        let plan = try den.plan(.splitLights), closet = try #require(plan.lights.first { $0.id == Self.closet })
        #expect(closet.role == .main && closet.isIncluded && closet.level == nil && closet.now == nil && closet.canLeaveOut)
        #expect(plan.changes.first?.draft.steps == [Step(channelID: Self.closet, on: true)])
        // It can be left out or made an accent, and then there's no main one.
        den.standard.tweak(.splitLights, in: den.roomID) { $0.roles[Self.closet] = .leftOut }
        let out = try den.plan(.splitLights, den.standard.tweaks[den.roomID]?[.splitLights] ?? StandardTweak())
        #expect(out.lights.first { $0.id == Self.closet }?.isIncluded == false && !out.isReady)
    }

    @Test func refusedAtEachStepOfASplit() async throws {
        // The accents' new one is the first save, and the main lights' the second. The last is turned off after both.
        for (refusal, on) in [("make a scene", 1), ("make it", 1), ("change its actions", 1), ("change its conditions", 2), ("change its actions", 2), ("turn it on", 1), ("turn it on", 3)] {
            let den = two { Self.edit(&$0, Sample.lights) { $0.conditions = [Self.between(7, 19), Self.below(10)] } }, before = den.readings
            (den.home.refuses, den.home.refusesOn) = (refusal, on)
            await den.make(try den.plan(.splitLights))
            #expect(den.result?.state != .done, "\(refusal)")
            #expect(den.readings == before, "\(refusal): \(den.result?.lines ?? [])")
            #expect(den.standard.choices(in: den.roomID).standard.isEmpty, "\(refusal)")
        }
    }

    // MARK: Match the Template (B7 to B13)

    @Test func aRoomThatMatchesHasNoRow() {
        #expect(!matched().has(.matchTemplate) && !matched().has(.splitLights))
        // Within 2% is the same, and one that's on or off only is never asked about.
        #expect(!matched { Self.edit(&$0, Sample.lights) { $0.steps[0].level = 72 } }.has(.matchTemplate))
        #expect(matched { Self.edit(&$0, Sample.lights) { $0.steps[0].level = 73 } }.has(.matchTemplate))
        let den = matched()
        den.home.room?.lights[2].channels[0].level = nil
        var all = den.home.automations
        for index in all.indices where all[index].id == Sample.lights { all[index].draft.steps[0].level = nil }
        den.home.set(all)
        #expect(!den.has(.matchTemplate))
    }

    @Test func everythingThatDiffers() async throws {
        let den = differing(), before = den.home.automations, plan = try den.plan(.matchTemplate)
        #expect(texts(plan) == ["Ceiling Light at 70%, now on", "Light Strip at 50%, now 30%", "Closet Light comes on too", "Dark below 20 lux, now 12", "Ceiling Fan no longer comes on by itself"])
        #expect(plan.lights.allSatisfy(\.isIncluded) && plan.closed == "5 things are different" && plan.isReady && !plan.addsAsShown)
        // Its + opens it (B11).
        await den.add(plan)
        #expect(den.home.automations == before && den.standard.opened[den.roomID] == .matchTemplate)
        await den.make(plan)
        #expect(den.result?.state == .done && den.result?.title == "Matches the template", "\(den.result?.lines ?? [])")
        #expect(levels(den.home[Sample.lights]) == [Sample.ceiling: 70, Self.closet: nil] && levels(den.home[Sample.accents]) == [Sample.lamp: 50, Sample.strip: 50])
        #expect(den.home[Sample.lights]?.draft.conditions.contains(Self.below(20)) == true && !den.has(.matchTemplate))
        await den.undo()
        #expect(den.home.automations == before && den.has(.matchTemplate))
    }

    @Test func eachIsLeftOutByItselfAndNotAskedAgain() async throws {
        let ids = try differing().plan(.matchTemplate).lights.map(\.id)
        #expect(ids == [Difference.level.id(Sample.ceiling), Difference.level.id(Sample.strip), Difference.addMain.id(Self.closet), Difference.lux.id(Sample.lux), Difference.fan.id(Sample.fan)])
        for id in ids {
            let den = differing(), before = den.home.automations
            await den.make(try den.plan(.matchTemplate, StandardTweak(lights: [id: false])))
            #expect(den.result?.state == .done && !den.has(.matchTemplate), "\(id)")
            #expect(den.standard.choices(in: den.roomID).leftAlone == [StandardAsk.template.key(id)], "\(id)")
            // It can be brought back, and Undo asks about all of them again.
            let back = try #require(den.read()?.dismissedRows().first { $0.row == .matchTemplate })
            #expect(back.lights.map(\.id) == [id])
            await den.undo()
            #expect(den.home.automations == before && den.standard.choices(in: den.roomID).leftAlone.isEmpty)
        }
        let none = try differing().plan(.matchTemplate, StandardTweak(lights: Dictionary(uniqueKeysWithValues: ids.map { ($0, false) })))
        #expect(!none.isReady)
    }

    @Test func dismissedAndBroughtBack() throws {
        let den = differing(), plan = try den.plan(.matchTemplate)
        den.standard.dismiss(plan)
        #expect(!den.has(.matchTemplate))
        let back = try #require(den.read()?.dismissedRows().first { $0.row == .matchTemplate })
        #expect(back.lights.count == 5)
        den.standard.bringBack(back)
        #expect(try den.plan(.matchTemplate).lights.count == 5)
        // Another difference is still asked about.
        den.standard.dismiss(plan)
        var all = den.home.automations
        for index in all.indices where all[index].id == Sample.accents { all[index].draft.steps[0].level = 90 }
        den.home.set(all)
        #expect(texts(try den.plan(.matchTemplate)) == ["Floor Lamp at 50%, now 90%"])
    }

    @Test func anotherLevelOrLimitIsWhatsSaved() async throws {
        let den = differing()
        await den.make(try den.plan(.matchTemplate, StandardTweak(levels: [Difference.level.id(Sample.ceiling): 60], lux: 35)))
        #expect(levels(den.home[Sample.lights])[Sample.ceiling] == 60 && den.home[Sample.lights]?.draft.conditions.contains(Self.below(35)) == true)
        // On purpose, so it isn't asked about.
        #expect(den.result?.state == .done && !den.has(.matchTemplate))
        // Nor is one that was picked as the lights were split.
        let split = two()
        await split.make(try split.plan(.splitLights, StandardTweak(levels: [Sample.lamp: 20], lux: 10)))
        #expect(levels(accents(split))[Sample.lamp] == 20 && split.result?.state == .done && !split.has(.matchTemplate))
    }

    @Test func itWaitsForTheRowsThatChangeTheSame() throws {
        // An accent light among the main ones.
        let den = matched { drafts in
            Self.edit(&drafts, Sample.lights) { $0.steps = [Step(channelID: Sample.ceiling, on: true, level: 80), Step(channelID: Sample.lamp, on: true, level: 80)] }
            Self.edit(&drafts, Sample.accents) { $0.steps.removeAll { $0.channelID == Sample.lamp } }
        }
        #expect(den.has(.moveAccents) && !den.has(.matchTemplate))
        den.standard.dismiss(try den.plan(.moveAccents))
        // Left there on purpose, it isn't added to the accents, but its level is still an accent's.
        #expect(texts(try den.plan(.matchTemplate)) == ["Ceiling Light at 70%, now 80%", "Floor Lamp at 50%, now 80%"])
    }

    @Test func breaksDoorsTVAndHoursStay() async throws {
        let den = matched(tv: true, door: true) { drafts in
            for id in [Sample.lights, Sample.accents] { Self.edit(&drafts, id) { $0.conditions += [Self.open, Sample.nap.condition, .anyoneHome(true)] } }
            Self.edit(&drafts, Sample.lights) { $0.conditions.append(Self.tvOff); $0.steps[0].level = 100 }
            Self.edit(&drafts, Sample.accents) { $0.steps[0].level = 100 }
        }
        let before = [Sample.lights, Sample.accents].map { den.home[$0]?.draft.conditions }
        await den.make(try den.plan(.matchTemplate))
        #expect(den.result?.state == .done && [Sample.lights, Sample.accents].map { den.home[$0]?.draft.conditions } == before)
    }

    // MARK: Ending at bedtime (B18)

    /// The room as the template has it, its main lights' hours apart. Bedtime is 8 PM.
    private func ending(_ hours: [Condition], _ ids: [String] = [Sample.lights], and others: [Condition] = []) -> Den {
        matched { drafts in
            for id in ids { Self.edit(&drafts, id) { $0.conditions = hours + $0.conditions.filter { !$0.isHours } + others } }
        }
    }

    @Test func theMainLightsEndAtBedtime() async throws {
        for end in [22, 18] {
            let den = ending([Self.between(7, end)]), before = den.home.automations, plan = try den.plan(.matchTemplate)
            #expect(plan.lights.map(\.id) == [Difference.hours.id(Sample.lights)] && plan.isReady, "\(texts(plan))")
            #expect(texts(plan)[0].hasSuffix("ends at bedtime, \(SuggestionText.time(Self.time(20))), now \(SuggestionText.time(Self.time(end)))"), "\(texts(plan))")
            await den.make(plan)
            // The start and the light limit stay.
            #expect(den.result?.state == .done && den.home[Sample.lights]?.draft.conditions == [Self.between(7, 20), Self.below(20)], "\(den.result?.lines ?? [])")
            #expect(!den.has(.matchTemplate))
            await den.undo()
            #expect(den.home.automations == before)
        }
    }

    @Test func theAccentsDoTooAndAnyHourBecomesTheDay() async throws {
        let both = try ending([Self.between(7, 22)], [Sample.lights, Sample.accents]).plan(.matchTemplate)
        #expect(both.lights.map(\.id) == [Sample.lights, Sample.accents].map(Difference.hours.id))
        let den = ending([]), plan = try den.plan(.matchTemplate)
        #expect(texts(plan).count == 1 && texts(plan)[0].hasSuffix("now at any hour"), "\(texts(plan))")
        await den.make(plan)
        #expect(den.home[Sample.lights]?.draft.conditions.first == .between(Self.time(6, 30), Self.time(20)))
    }

    @Test func aBreakStaysAsTheEndMoves() async throws {
        let den = ending([Self.between(7, 22)], and: [Sample.nap.condition])
        await den.make(try den.plan(.matchTemplate))
        let new = try #require(den.home[Sample.lights]?.draft.conditions)
        #expect(den.result?.state == .done && new.contains(Self.between(7, 20)) && new.contains(Sample.nap.condition) && new.contains(Self.below(20)))
    }

    @Test func itGoesByTheBedtimeThereIs() throws {
        func hours(_ bedtime: TimeOfDay, _ from: Int, _ to: Int) throws -> SuggestionHours? {
            let den = matched { Self.edit(&$0, Sample.night) { $0.start = .time(bedtime) } }
            return try #require(den.read()).untilBedtime(.init(from: Self.time(from), to: Self.time(to)))
        }
        #expect(try hours(Self.time(21), 7, 22) == .init(from: Self.time(7), to: Self.time(21)))
        #expect(try hours(Self.time(0, 30), 7, 22) == .init(from: Self.time(7), to: Self.time(0, 30)))
        #expect(try hours(Self.time(21), 5, 22) == .init(from: Self.time(5), to: Self.time(21)))
        // One that starts only after it is for the night, so it stays.
        #expect(try hours(Self.time(21), 22, 2) == .init(from: Self.time(22), to: Self.time(2)))
        #expect(try hours(Self.time(21), 1, 5) == .init(from: Self.time(1), to: Self.time(5)))
        // One that runs through bedtime is cut there, also when it starts after midnight.
        #expect(try hours(Self.time(21), 0, 22) == .init(from: Self.time(0), to: Self.time(21)))
    }

    @Test func aLaterEndCanBeKept() throws {
        let den = ending([Self.between(7, 22)])
        den.standard.dismiss(try den.plan(.matchTemplate))
        #expect(!den.has(.matchTemplate))
        den.standard.setLocked(true, Sample.lights, in: den.roomID)
        #expect(!den.has(.matchTemplate))
    }

    /// A new one for the dark, taken out of one that runs past bedtime.
    @Test func aNewDarkOneEndsAtBedtimeToo() throws {
        let den = Den { drafts in Self.edit(&drafts, Sample.occupied) { $0.conditions = [Self.between(7, 22)] } }
        let plan = try den.plan(.darkLights)
        #expect(plan.hours == .init(from: Self.time(7), to: Self.time(20)) && plan.notes.contains("Ends at bedtime, \(SuggestionText.time(Self.time(20)))."), "\(plan.notes)")
        // Hours picked by hand are what's saved.
        let picked = SuggestionHours(from: Self.time(7), to: Self.time(21))
        #expect(try den.plan(.darkLights, StandardTweak(hours: picked)).hours == picked)
    }

    /// Hours picked by hand in the split aren't asked about right after, until Undo.
    @Test func pickedHoursAreOnPurpose() async throws {
        let den = two(), picked = SuggestionHours(from: Self.time(7), to: Self.time(21))
        await den.make(try den.plan(.splitLights, StandardTweak(hours: picked)))
        #expect(den.result?.state == .done && !den.has(.matchTemplate), "\(den.result?.lines ?? [])")
        let new = try #require(accents(den)?.id)
        #expect(den.standard.choices(in: den.roomID).leftAlone == Set([Sample.lights, new].map(Difference.hours.key)))
        await den.undo()
        #expect(den.standard.choices(in: den.roomID).leftAlone.isEmpty)
    }

    /// These end later in the home as it is, with whatever scene or second automation each has.
    private func endLater(_ den: Den, _ ids: [String]) {
        var all = den.home.automations
        for index in all.indices where ids.contains(all[index].id) {
            all[index].draft.conditions = all[index].draft.conditions.map { if case .between(let from, _) = $0 { .between(from, Self.time(22)) } else { $0 } }
        }
        den.home.set(all)
    }

    /// Dusk runs the accents' scene too, and keeps its own hours.
    @Test func aSharedSceneStaysAsTheAccentsEnd() async throws {
        let den = atDusk()
        await den.make(try den.plan(.oneScene))
        await den.make(try den.plan(.matchTemplate))
        endLater(den, [Sample.accents])
        let before = den.home.automations, dusk = den.home["dusk"], plan = try den.plan(.matchTemplate)
        #expect(plan.lights.map(\.id) == [Difference.hours.id(Sample.accents)] && !plan.say.contains { $0.contains("so it changes too") }, "\(texts(plan))")
        await den.make(plan)
        #expect(den.result?.state == .done && den.home["dusk"] == dusk && den.home.partner(of: "dusk") == Sample.accents, "\(den.result?.lines ?? [])")
        #expect(den.home[Sample.accents]?.draft.conditions.contains { if case .between(_, Self.time(20)) = $0 { true } else { false } } == true)
        await den.undo()
        #expect(den.home.automations == before && den.home.partner(of: "dusk") == Sample.accents)
    }

    /// A break kept as two automations in HomeKit stays the same two.
    @Test func aBreakInTwoStaysInTwo() async throws {
        let den = two { drafts in for id in [Sample.lights, Self.evening] { Self.edit(&drafts, id) { $0.conditions.append(Sample.nap.condition) } } }
        await den.make(try den.plan(.splitLights))
        let accent = try #require(accents(den)?.id), ids = [Sample.lights, accent]
        #expect(ids.allSatisfy { den.home[$0]?.form.ids.isEmpty == false })
        endLater(den, ids)
        let before = den.home.automations, plan = try den.plan(.matchTemplate)
        #expect(Set(plan.lights.map(\.id)) == Set(ids.map(Difference.hours.id)) && plan.isReady, "\(texts(plan))")
        await den.make(plan)
        #expect(den.result?.state == .done && den.home.automations.count == before.count && !den.has(.matchTemplate), "\(den.result?.lines ?? [])")
        for id in ids {
            #expect(den.home[id]?.form == before.first { $0.id == id }?.form && den.home[id]?.draft.conditions.contains(Sample.nap.condition) == true)
        }
        await den.undo()
        #expect(den.home.automations == before)
    }

    @Test func oneThatCantChangeSaysWhy() throws {
        let den = differing()
        den.standard.setLocked(true, Sample.lights, in: den.roomID)
        let plan = try den.plan(.matchTemplate)
        #expect(texts(plan) == ["Light Strip at 50%, now 30%"] && plan.kept.map(\.id) == [Sample.lights] && plan.kept[0].why == "Locked, so it’s left as it is.")
        // With nothing else to change there's no row.
        den.standard.setLocked(true, Sample.accents, in: den.roomID)
        #expect(!den.has(.matchTemplate))
        let paused = differing()
        pause(paused, Sample.lights)
        #expect(try paused.plan(.matchTemplate).kept.map(\.id) == [Sample.lights])
        let unread = differing { Self.edit(&$0, Sample.lights) { $0.unsupported = ["something"] } }
        #expect(try unread.plan(.matchTemplate).kept.map(\.id) == [Sample.lights])
        // Home-made actions move to a scene first.
        let home = differing()
        home.home.homeMade = [Sample.lights]
        #expect(!home.has(.matchTemplate) && home.has(.convert(Sample.lights)))
    }

    @Test func anotherThatDoesTheSameIsTurnedOff() async throws {
        let extra = AutomationDraft(triggerID: "extra", name: "Old Lights", start: .presence(sensorID: Sample.sensor, detected: true), conditions: [Self.between(8, 19), Self.below(20)],
                                    steps: [Step(channelID: Sample.ceiling, on: true, level: 40), Step(channelID: Sample.lamp, on: true, level: 40)])
        let den = matched { $0.append(extra) }, plan = try den.plan(.matchTemplate)
        #expect(texts(plan) == ["Old Lights turns off, since the others do the same"] && plan.warnings.isEmpty)
        await den.make(plan)
        #expect(den.home["extra"]?.isEnabled == false && den.home["extra"]?.draft == extra)
        // One that also runs at night says what's lost.
        let night = matched { drafts in
            var late = extra
            late.conditions = [Self.between(8, 23)]
            drafts.append(late)
        }
        let warnings = try night.plan(.matchTemplate).warnings
        #expect(warnings.count == 2 && warnings[0].hasPrefix("Old Lights also runs from 8") && warnings[1].hasSuffix("when it isn’t as dark. The others don’t."), "\(warnings)")
        // One with other days, or only while someone's home, or by a door, isn't the same: it stays, with why.
        for (mine, its) in [([Condition.days([2, 3, 4, 5, 6])], [Condition.days([1, 7])]), ([.anyoneHome(true)], [.anyoneHome(false)]), ([Self.open], []), ([.days([2])], [])] {
            let den = matched(door: true) { drafts in
                for id in [Sample.lights, Sample.accents] { Self.edit(&drafts, id) { $0.conditions += mine } }
                Self.edit(&drafts, Sample.accents) { $0.steps[0].level = 20 }
                var one = extra
                one.conditions += its
                drafts.append(one)
            }
            let plan = try den.plan(.matchTemplate)
            #expect(plan.lights.count == 1 && plan.kept.contains { $0.id == "extra" } && !plan.changes.contains { $0.id == "extra" }, "\(its)")
        }
        // Any light level, a brighter limit and the TV are the template's to leave out, and each is said.
        func warned(tv: Bool = false, _ conditions: [Condition]) throws -> [String] {
            let den = matched(tv: tv) { drafts in
                if tv { Self.edit(&drafts, Sample.lights) { $0.conditions.append(Self.tvOff) } }
                var one = extra
                (one.conditions, one.steps) = (conditions, [Step(channelID: Sample.ceiling, on: true, level: 40)])
                drafts.append(one)
            }
            return try den.plan(.matchTemplate).warnings
        }
        #expect(try warned([Self.between(8, 19)]) == ["Old Lights also comes on when it isn’t as dark. The others don’t."])
        #expect(try warned([Self.between(8, 19), Self.below(30)]) == ["Old Lights also comes on when it isn’t as dark. The others don’t."])
        #expect(try warned([Self.between(8, 19), Self.below(10)]).isEmpty)
        #expect(try warned(tv: true, [Self.between(8, 19), Self.below(20)]) == ["Old Lights also comes on when the TV is on. The others don’t."])
        // By the hours of the one that has the light, not of both.
        let early = matched { drafts in
            Self.edit(&drafts, Sample.lights) { $0.conditions = [Self.between(9, 17), Self.below(20)] }
            var one = extra
            one.steps = [Step(channelID: Sample.ceiling, on: true, level: 40)]
            drafts.append(one)
        }
        #expect(try early.plan(.matchTemplate).warnings.count == 1)
        // One that does more stays.
        #expect(!matched { drafts in
            var more = extra
            more.steps.append(Step(channelID: Sample.humidifier, on: true))
            drafts.append(more)
        }.has(.matchTemplate))
    }

    @Test func neverANightLightOrOneLeftOut() throws {
        for role in [LightRole.nightLight, .leftOut] {
            let den = differing()
            den.standard.setLightRole(role, of: Self.closet, in: den.roomID)
            #expect(try !den.plan(.matchTemplate).lights.contains { $0.name == "Closet Light" }, "\(role)")
        }
        // Nor a humidifier's own.
        #expect(try !differing().plan(.matchTemplate).lights.contains { $0.name == "Humidifier Light" })
    }

    // MARK: At dusk (B9, B16)

    private func atDusk(level: Int = 30) -> Den {
        let den = matched { drafts in
            Self.edit(&drafts, Sample.accents) { accent in
                accent.sceneName = "Bedroom Accent Lights"
                for index in accent.steps.indices { accent.steps[index].level = level }
            }
            guard var dusk = drafts.first(where: { $0.triggerID == Sample.accents }) else { return }
            (dusk.triggerID, dusk.name, dusk.sceneName, dusk.start) = ("dusk", StandardKind.dusk.name(in: "Bedroom"), "Bedroom Dusk Lights", .sun(.sunset, offsetMinutes: 0))
            dusk.conditions = [Self.between(6, 20), .someoneHere(sensorID: Sample.sensor)]
            drafts.append(dusk)
        }
        return den
    }

    @Test func aDuskSceneOfItsOwnIsListedToo() async throws {
        let den = atDusk()
        #expect(den.has(.oneScene) && !den.has(.matchTemplate))
        // Its levels can still be reached once that's dismissed.
        den.standard.dismiss(try den.plan(.oneScene))
        let plan = try den.plan(.matchTemplate)
        #expect(texts(plan) == ["Floor Lamp at 50%, now 30%", "Light Strip at 50%, now 30%", "Floor Lamp at dusk at 50%, now 30%", "Light Strip at dusk at 50%, now 30%"])
        await den.make(plan)
        #expect(den.result?.state == .done && levels(den.home["dusk"]) == [Sample.lamp: 50, Sample.strip: 50] && !den.has(.matchTemplate))
    }

    /// The row for dusk doesn't wait for this one: what it makes is in its list.
    @Test func duskDoesntWait() async throws {
        let den = matched(use: RoomDayUse()) { drafts in Self.edit(&drafts, Sample.accents) { for index in $0.steps.indices { $0.steps[index].level = 30 } } }
        #expect(den.has(.dusk) && den.has(.matchTemplate))
        await den.make(try den.plan(.dusk))
        #expect(den.result?.state == .done)
        if den.has(.oneScene) { den.standard.dismiss(try den.plan(.oneScene)) }
        await den.make(try den.plan(.matchTemplate))
        let made = try #require(den.made)
        #expect(Set(levels(made).values) == [50] && !den.has(.matchTemplate))
    }

    @Test func aSharedSceneSaysThatDuskChangesToo() async throws {
        let den = atDusk()
        await den.make(try den.plan(.oneScene))
        #expect(den.home.partner(of: "dusk") == Sample.accents)
        let before = den.home.automations, plan = try den.plan(.matchTemplate)
        #expect(plan.lights.count == 2 && plan.say.contains("Lights at Dusk runs the same scene, so it changes too."), "\(plan.say)")
        await den.make(plan)
        #expect(levels(den.home["dusk"]) == [Sample.lamp: 50, Sample.strip: 50] && den.home.partner(of: "dusk") == Sample.accents)
        await den.undo()
        #expect(den.home.automations == before && den.home.partner(of: "dusk") == Sample.accents)
        // Refused, only what this save made goes: nothing.
        den.home.refuses = "change its actions"
        await den.make(try den.plan(.matchTemplate))
        den.home.refuses = nil
        #expect(den.home.automations == before && den.home.partner(of: "dusk") == Sample.accents && den.result?.state != .done)
    }

    @Test func refusedAtEachStepOfAMatch() async throws {
        for (refusal, on) in [("change its actions", 1), ("change its actions", 2), ("change its conditions", 1)] {
            let den = differing(), before = den.readings
            (den.home.refuses, den.home.refusesOn) = (refusal, on)
            await den.make(try den.plan(.matchTemplate))
            #expect(den.result?.state != .done, "\(refusal) \(on)")
            #expect(den.readings == before, "\(refusal) \(on): \(den.result?.lines ?? [])")
            #expect(den.standard.choices(in: den.roomID).leftAlone.isEmpty)
        }
    }

    // MARK: The other rows (B14, B15)

    @Test func vacantTurnsEveryLightAndFanOff() async throws {
        let den = matched { Self.edit(&$0, Sample.vacant) { $0.steps.removeAll { [Sample.ceiling, Sample.glow, Sample.fan].contains($0.channelID) }; $0.steps.append(Step(channelID: Sample.humidifier, on: false)) } }
        let plan = try den.plan(.oneVacant)
        #expect(plan.lights.filter(\.isIncluded).map(\.id) == [Sample.ceiling, Sample.glow, Sample.fan], "\(plan.lights.map(\.text))")
        await den.make(try den.plan(.oneVacant, StandardTweak(lights: [Sample.glow: false])))
        #expect(den.home[Sample.vacant]?.draft.steps.contains { $0.channelID == Sample.fan && $0.on == false } == true && !den.has(.oneVacant))
        // Left out, it isn't asked about again.
        #expect(den.standard.choices(in: den.roomID).leftAlone == [StandardAsk.vacant.key(Sample.glow)])
        // Dismissed before, it stays dismissed.
        let old = matched { Self.edit(&$0, Sample.vacant) { $0.steps.removeAll { $0.channelID == Sample.glow } } }
        old.standard.change(old.roomID) { $0.dismissed.insert(.vacant) }
        #expect(!old.has(.oneVacant))
    }

    /// One that runs past bedtime, or at any hour, keeps its hours, and leaves the night lights out.
    @Test func aLateVacantKeepsItsHours() async throws {
        for hours in [[], [Self.between(6, 23)]] {
            let den = matched { drafts in
                Self.edit(&drafts, Sample.vacant) { vacant in
                    vacant.conditions = hours
                    vacant.steps.removeAll { [Sample.fan, Sample.lamp].contains($0.channelID) }
                    vacant.steps.append(Step(channelID: Sample.humidifier, on: false))
                }
            }
            den.standard.setLightRole(.nightLight, of: Sample.lamp, in: den.roomID)
            den.home.scenes = []
            var all = den.home.automations
            for index in all.indices where all[index].id == Sample.night { all[index].draft.steps.removeAll() }
            for index in all.indices where all[index].id == Sample.accents { all[index].draft.steps.removeAll { $0.channelID == Sample.lamp } }
            den.home.set(all)
            let plan = try den.plan(.oneVacant)
            #expect(plan.lights.map(\.id) == [Sample.fan] && plan.isReady, "\(plan.lights.map(\.text)) \(plan.problem ?? "")")
            await den.make(plan)
            #expect(den.home[Sample.vacant]?.draft.conditions == hours && !den.has(.oneVacant))
        }
    }

    /// Not where the lights are for daylight, or for while the TV is on.
    @Test func oneForDaylightOrTheTVIsntSplit() {
        for condition in [Condition.television(id: "bedroom-tv", on: true), .dark(false), .reading(sensorID: "bedroom-lux", above: true, value: 50)] {
            #expect(!den(tv: true, { _ in }) { drafts in Self.edit(&drafts, Sample.lights) { $0.conditions = [Self.between(6, 20), condition] } }.has(.splitLights), "\(condition)")
        }
    }

    @Test func newLightsStartAtTheTemplate() throws {
        let den = matched(use: RoomDayUse()) { Self.edit(&$0, Sample.lights) { $0.steps.removeAll() ; $0.steps = [Step(channelID: Sample.ceiling, on: true, level: 70)] } }
        let room = try #require(den.read())
        func level(_ id: String) throws -> Int? { room.usual(try #require(room.lights.first { $0.id == id }), on: true, StandardTweak()).level }
        // Whatever it's at now, or set to elsewhere.
        #expect(try level(Sample.ceiling) == 70 && level(Sample.lamp) == 50)
        #expect(den.has(.dusk))
    }
}
