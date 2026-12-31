import Foundation
import Testing
@testable import HomeApp

/// F3.21 - Main Lights Go by the TV, in a bedroom (B1 to B7), against a made-up home only.
@MainActor
struct BedroomGoByTheTVTests {
    typealias Den = BedroomTemplateTests.Den
    typealias Sample = SampleBedroom
    typealias Condition = AutomationDraft.Condition

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static let day = Condition.between(time(6, 30), time(20)), below = Condition.reading(sensorID: "bedroom-lux", above: false, value: 20)
    nonisolated private static let off = Condition.television(id: "bedroom-tv", on: false), open = Condition.contact(sensorID: "bedroom-door", open: true)
    nonisolated private static let comesIn = AutomationDraft.Start.presence(sensorID: "bedroom-occupancy", detected: true)
    private static let pair = BreakForm(labels: [Sample.nap.id: "Nap"])
    private static let checked = "The TV is checked only when someone comes in. Turning it on later leaves the lights as they are."

    /// Which lights its one automation for them turns on: the lamp and the strip have color, so they're accents.
    enum Lights: CaseIterable { case accents, mixed, split }

    /// Its lights, air and vacant one each by itself, with a TV.
    static func den(_ lights: Lights = .accents, tv: Bool = true, nap: Bool = false, air: Bool = true, change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
        var room = Sample.room()
        Sample.split(&room, nap: nap)
        Sample.withMainLight(&room)
        let den = Den { drafts in
            drafts = room.automations.compactMap(\.draft)
            let index = drafts.firstIndex { $0.triggerID == Sample.lights }!
            if lights == .accents { drafts[index].steps.removeAll { $0.channelID == Sample.ceiling } }
            if lights == .split {
                var accent = drafts[index]
                (accent.triggerID, accent.name, accent.conditions) = ("bedroom-accents", StandardKind.secondaryLights.name(in: room.name), [Self.day])
                accent.steps.removeAll { $0.channelID == Sample.ceiling }
                drafts[index].steps.removeAll { $0.channelID != Sample.ceiling }
                drafts.append(accent)
            }
            if !air { drafts.removeAll { $0.triggerID == Sample.occupied } }
            change(&drafts)
        }
        den.home.room?.lights = room.lights
        if tv { den.home.room?.televisions = [Sample.television] }
        if nap { edit(den) { $0.form = Self.pair } }
        return den
    }

    /// Without what a change in the Home app does to a pair.
    private static func edit(_ den: Den, _ id: String = Sample.lights, _ change: (inout HomeAutomations.Automation) -> Void) {
        den.home.set(den.home.automations.map { var one = $0; if one.id == id { change(&one) }; return one })
    }
    private func edits(_ change: @escaping (inout AutomationDraft) -> Void) -> (inout [AutomationDraft]) -> Void {
        { drafts in for index in drafts.indices where drafts[index].triggerID == Sample.lights { change(&drafts[index]) } }
    }
    private func conditions(_ den: Den, _ id: String = Sample.lights) -> [Condition]? { den.home[id]?.draft.conditions }

    // MARK: The row (B1, B5)

    @Test func onlyAccentsGetIt() throws {
        let den = Self.den(air: false), before = den.readings, plan = try den.plan(.goByTV)
        #expect(plan.title == "Go by the TV" && plan.closed == "Only if the TV is off: Floor Lamp and Light Strip" && plan.makeTitle == "Add")
        #expect(plan.group == .someoneHere && plan.under == Sample.lights && plan.isReady && plan.addsNow(in: den.home))
        #expect(plan.say == ["The Floor Lamp and Light Strip won’t come on when someone comes in while the TV is on, even when it’s dark.", "Nothing else comes on then either."])
        #expect(plan.notes == [Self.checked] && plan.lines == [.init(mark: .adds, text: "Lights: only if the TV is off")] && plan.kept.isEmpty)
        // There's nothing to split, and nothing is written without a tap.
        #expect(!den.has(.splitLights) && den.readings == before && den.home.saves.isEmpty)
    }

    @Test func everyLightInItOrOnlyTheMainOne() throws {
        #expect(try Self.den(.mixed).plan(.goByTV).closed == "Only if the TV is off: Floor Lamp, Light Strip, and Ceiling Light")
        let den = Self.den(.split), plan = try den.plan(.goByTV)
        #expect(plan.under == Sample.lights && plan.closed == "Only if the TV is off: Ceiling Light")
        #expect(plan.say == ["The Ceiling Light won’t come on when someone comes in while the TV is on, even when it’s dark.", "Only the Floor Lamp, Light Strip, and Purifier can still come on then."], "\(plan.say)")
        #expect(plan.notes.first?.hasSuffix("leaves the light as it is.") == true)
        // The accents' own one is never the one, whatever it waits for.
        #expect(!Self.den(.split, change: { drafts in
            drafts.removeAll { $0.triggerID == Sample.lights }
            drafts[drafts.count - 1].conditions.append(Self.below)
        }).has(.goByTV))
    }

    @Test func whereItIsnt() throws {
        #expect(!Self.den(tv: false).has(.goByTV))
        // By a TV already, whichever way, also one that has left Apple Home (B6).
        for condition in [Self.off, .television(id: "bedroom-tv", on: true), .television(id: "gone", on: false)] { #expect(!Self.den(change: edits { $0.conditions.append(condition) }).has(.goByTV)) }
        // It comes on by day too, or by something else as well.
        #expect(!Self.den(change: edits { $0.conditions = [Self.day] }).has(.goByTV))
        #expect(!Self.den(change: edits { $0.start = .time(Self.time(17)) }).has(.goByTV))
        let two = Self.den()
        Self.edit(two) { $0.starts = [$0.draft.start, .sun(.sunset, offsetMinutes: 0)] }
        #expect(!two.has(.goByTV))
        // Turned off, paused or locked (B6).
        let off = Self.den(), paused = Self.den(), locked = Self.den()
        for den in [off, paused] { Self.edit(den) { $0.isEnabled = false } }
        paused.pauses = [AutomationPauses(triggers: [Sample.lights: .now.addingTimeInterval(3600)])]
        locked.standard.setLocked(true, Sample.lights, in: locked.roomID)
        #expect(!off.has(.goByTV) && !paused.has(.goByTV) && !locked.has(.goByTV))
        // By sunset is dark too.
        #expect(Self.den(change: edits { $0.conditions = [Self.day, .dark(true)] }).has(.goByTV))
    }

    // MARK: Add and Undo (B2, B3)

    @Test(arguments: Lights.allCases) func itAddsOneConditionAndTakesItOut(_ lights: Lights) async throws {
        let den = Self.den(lights, change: edits { $0.turnOffAfterMinutes = 30; $0.conditions.append(.days([2, 3])) }), before = den.readings, was = try #require(den.home[Sample.lights])
        await den.make(try den.plan(.goByTV))
        let now = try #require(den.home[Sample.lights])
        #expect(den.home.saves.count == 1 && now.draft.conditions == [Self.day, Self.below, .days([2, 3]), Self.off])
        #expect(now.draft.steps == was.draft.steps && now.draft.start == was.draft.start && now.name == was.name && now.isEnabled && now.draft.turnOffAfterMinutes == 30)
        #expect(den.readings.filter { $0.key != Sample.lights } == before.filter { $0.key != Sample.lights })
        #expect(!den.has(.goByTV) && den.result?.done == "Added" && den.result?.under == Sample.lights && den.result?.isPlain == true)
        await den.undo()
        #expect(den.readings == before && den.has(.goByTV) && den.result?.state == .undone)
    }

    /// Two automations in HomeKit stay two, and each part has the condition.
    @Test func aBreakGetsItInBoth() async throws {
        let den = Self.den(nap: true), before = den.readings
        await den.make(try den.plan(.goByTV))
        let now = try #require(den.home[Sample.lights])
        #expect(now.form == Self.pair && now.draft.conditions == [Self.day, Self.below, Sample.nap.condition, Self.off])
        let parts = BreakSplit(now.draft.conditions).parts(of: now.draft)
        #expect(parts.count == 2 && parts.allSatisfy { $0.conditions.contains(Self.off) && $0.conditions.contains(Self.below) })
        #expect(den.read()?.breaks().count == 1)
        await den.undo()
        #expect(den.readings == before && den.home[Sample.lights]?.form == Self.pair)
        // One that's one automation stays that too.
        let one = Self.den(nap: true)
        Self.edit(one) { $0.form = .one }
        await one.make(try one.plan(.goByTV))
        #expect(one.home[Sample.lights]?.form == .one && conditions(one)?.last == Self.off)
        // Neither, while another has the second one's name.
        let taken = Self.den(nap: true)
        taken.home.inTheWay = [Sample.lights: "Lights, After Nap"]
        #expect(try !taken.plan(.goByTV).isReady && taken.plan(.goByTV).problem != nil)
    }

    @Test(arguments: [false, true], [false, true]) func aRefusedSaveLeavesItAsItWas(_ applies: Bool, _ nap: Bool) async throws {
        let den = Self.den(nap: nap), before = den.readings
        (den.home.refuses, den.home.appliesRefused) = ("change its conditions", applies)
        await den.make(try den.plan(.goByTV))
        #expect(den.readings == before && den.home[Sample.lights]?.form == (nap ? Self.pair : .one) && den.has(.goByTV) && den.result?.state == .unchanged && den.result?.undo == nil)
    }

    @Test func aChangeMeanwhileStopsIt() async throws {
        let den = Self.den(), plan = try den.plan(.goByTV)
        den.home.edit(Sample.lights) { $0.draft.conditions = [.between(Self.time(7), Self.time(21)), Self.below] }
        let now = den.readings
        await den.make(plan)
        #expect(den.readings == now && den.home.saves.isEmpty)
        // And Undo, once someone changed it.
        await den.make(try den.plan(.goByTV))
        den.home.edit(Sample.lights) { $0.draft.steps.removeLast() }
        let changed = den.readings
        await den.undo()
        #expect(den.readings == changed && den.result?.isStuck == true)
    }

    /// Only when it runs changes, so whose scene its lights are in doesn't matter, nor whether they answer.
    @Test func itsActionsAreLeftAlone() async throws {
        let den = Self.den(change: edits { $0.lockedScene = "Reading Corner" })
        for index in den.home.room?.lights.indices ?? 0..<0 { den.home.room?.lights[index].reachable = false }
        await den.make(try den.plan(.goByTV))
        #expect(conditions(den)?.last == Self.off && den.home[Sample.lights]?.draft.lockedScene == "Reading Corner")
        let made = Self.den()
        made.home.homeMade = [Sample.lights]
        #expect(try made.plan(.goByTV).addsNow(in: made.home))
        await made.make(try made.plan(.goByTV))
        #expect(conditions(made)?.last == Self.off && made.home.sets.isEmpty)
    }

    // MARK: Beside the split row (B4)

    @Test func eitherOneTakesTheOtherAway() async throws {
        let den = Self.den(.mixed), before = den.readings
        #expect(den.has(.splitLights) && den.has(.goByTV))
        await den.make(try den.plan(.goByTV))
        // The TV doesn't stand in the way of splitting them in a bedroom (F3.28, B3).
        #expect(den.has(.splitLights) && !den.has(.goByTV) && den.home[Sample.lights]?.draft.steps.count == 3)
        await den.undo()
        #expect(den.readings == before && den.has(.splitLights) && den.has(.goByTV))
        await den.make(try den.plan(.splitLights))
        #expect(!den.has(.splitLights) && !den.has(.goByTV) && conditions(den) == [Self.day, Self.below, Self.off])
        #expect(den.home[Sample.lights]?.draft.steps.map(\.channelID) == [Sample.ceiling])
        await den.undo()
        #expect(den.readings == before && den.has(.splitLights) && den.has(.goByTV))
        // One that was worked out before the other was added isn't made any more.
        for rows in [[StandardRow.goByTV, .splitLights], [.splitLights, .goByTV]] {
            let den = Self.den(.mixed), late = try den.plan(rows[1])
            await den.make(try den.plan(rows[0]))
            let after = den.readings
            await den.make(late)
            #expect(den.readings == after && den.result?.state == .unchanged)
        }
        // The split can be dismissed on its own.
        let other = Self.den(.mixed)
        other.standard.dismiss(try other.plan(.splitLights))
        #expect(!other.has(.splitLights) && other.has(.goByTV))
    }

    /// The door's row writes the same automation: each keeps what the other put in, and so does its Undo.
    @Test(arguments: [[StandardRow.goByTV, .doorShut], [.doorShut, .goByTV]]) func besideTheDoor(_ rows: [StandardRow]) async throws {
        let den = Self.den()
        BedroomBreaksTests.addDoor(den)
        await den.make(try den.plan(rows[0]))
        let between = den.readings
        await den.make(try den.plan(rows[1]))
        let now = conditions(den) ?? []
        #expect(now.count == 4 && [Self.day, Self.below, Self.off, Self.open].allSatisfy(now.contains))
        await den.undo()
        #expect(den.readings == between && !den.has(rows[0]) && den.has(rows[1]))
    }

    @Test func oneThatDoesMoreIsLeftWithWhy() async throws {
        for (step, why) in [(AutomationDraft.Step(channelID: Sample.purifier, on: true, level: 20), "more than turn on lights"), (.init(channelID: Sample.glow, on: false), "also turns a light off")] {
            let den = Self.den(change: edits { $0.steps.append(step) }), before = den.readings, plan = try den.plan(.goByTV)
            #expect(plan.kept.map(\.id) == [Sample.lights] && plan.kept.first?.why.contains(why) == true && plan.closed == "Left as it is", "\(plan.kept)")
            #expect(plan.changes.isEmpty && !plan.isReady && !plan.addsNow(in: den.home))
            await den.make(plan)
            #expect(den.readings == before && den.home.saves.isEmpty)
            den.standard.dismiss(plan)
            #expect(!den.has(.goByTV))
        }
    }

    // MARK: What else comes on (B5)

    private static func other(_ start: AutomationDraft.Start, _ channel: String, on: Bool = true, _ conditions: [Condition] = []) -> AutomationDraft {
        AutomationDraft(triggerID: "other", name: "Other", start: start, conditions: conditions, steps: [.init(channelID: channel, on: on)])
    }

    /// What else runs as someone comes in, and what the row says about it.
    @Test func nothingElseOnlyWhereItsSo() throws {
        func rest(_ others: AutomationDraft...) throws -> [String] { try Array(Self.den(air: false, change: { $0 += others }).plan(.goByTV).say.dropFirst()) }
        let nothing = ["Nothing else comes on then either."], onlyFan = ["Only the Ceiling Fan can still come on then."]
        #expect(try rest(Self.other(Self.comesIn, Sample.fan)) == onlyFan)
        // By another room's sensor too, and at other hours.
        #expect(try rest(Self.other(.presence(sensorID: "hall", detected: true), Sample.fan, [.between(Self.time(1), Self.time(2))])) == onlyFan)
        // Not what turns something off, waits for the same TV, or starts in another way.
        #expect(try rest(Self.other(Self.comesIn, Sample.fan, on: false)) == nothing)
        #expect(try rest(Self.other(Self.comesIn, Sample.fan, [Self.off])) == nothing)
        #expect(try rest(Self.other(.presence(sensorID: Sample.sensor, detected: false), Sample.fan)) == nothing)
        #expect(try rest(Self.other(.power(channelID: Sample.humidifier, on: true), Sample.fan)) == nothing)
        // One that comes on can start another.
        let next = AutomationDraft(triggerID: "next", name: "Next", start: .power(channelID: Sample.humidifier, on: true), steps: [.init(channelID: Sample.fan, on: true)])
        #expect(try rest(Self.other(Self.comesIn, Sample.humidifier), next).first?.contains("Ceiling Fan and Humidifier can still") == true)
        // It could be someone coming in, so only the lights are certain; with a light of the room in it, nothing is.
        #expect(try rest(Self.other(.unknown(AutomationMapping.unseenStart), Sample.fan)) == ["No other light comes on then either."])
        #expect(try rest(Self.other(.unknown(AutomationMapping.unseenStart), Sample.ceiling)) == [])
        // Nor where part of one can't be read.
        let blind = Self.den(air: false, change: { $0.append(Self.other(Self.comesIn, Sample.fan, on: false)) })
        Self.edit(blind, "other") { $0.hasUnread = true }
        #expect(try blind.plan(.goByTV).say.count == 1)
    }

    /// Something else turns the same light on, so it isn't said to stay off.
    @Test func aLightThatStillComesOnIsSaid() throws {
        let known = try Self.den(air: false, change: { $0.append(Self.other(.presence(sensorID: "hall", detected: true), Sample.lamp)) }).plan(.goByTV)
        #expect(known.closed == "Lights only if the TV is off: Floor Lamp and Light Strip")
        #expect(known.say == ["Lights won’t turn on the Floor Lamp and Light Strip when someone comes in while the TV is on, even when it’s dark.", "Only the Floor Lamp can still come on then."])
        let unseen = try Self.den(air: false, change: { $0.append(Self.other(.unknown(AutomationMapping.unseenStart), Sample.lamp)) }).plan(.goByTV)
        #expect(unseen.say.first?.hasPrefix("Lights won’t turn on") == true && unseen.say.last == "No other light comes on then either.")
        #expect(unseen.kept.map(\.why) == ["It turns on the Floor Lamp too, and this app can’t see what starts it."] && unseen.isReady)
    }

    // MARK: Dismiss and TVs (B6)

    @Test func dismissIsKeptAndComesBack() throws {
        let den = Self.den(.mixed), plan = try den.plan(.goByTV)
        den.standard.dismiss(plan)
        #expect(!den.has(.goByTV) && den.has(.splitLights))
        den.home.edit(Sample.lights) { $0.draft.conditions = [.between(Self.time(8), Self.time(21)), Self.below] }
        #expect(!den.has(.goByTV))
        den.standard.bringBack(try #require(den.read()?.dismissedRows().first { $0.row == .goByTV }))
        #expect(den.has(.goByTV))
    }

    @Test func everyTVHasToBeOff() async throws {
        let second = RoomTelevision(id: "second", name: "Example TV 2", reachable: true), den = Self.den(air: false)
        den.home.room?.televisions.append(second)
        let plan = try den.plan(.goByTV)
        #expect(plan.closed == "Only if the TVs are off: Floor Lamp and Light Strip" && plan.say.first?.contains("while a TV is on") == true && plan.notes.first?.hasPrefix("The TVs are checked only") == true)
        await den.make(plan)
        #expect(conditions(den) == [Self.day, Self.below, Self.off, .television(id: "second", on: false)])
        // One that waits for only one of them still runs with the other on.
        let other = Self.den(air: false, change: { $0.append(Self.other(Self.comesIn, Sample.fan, [Self.off])) })
        other.home.room?.televisions.append(second)
        #expect(try other.plan(.goByTV).say.last == "Only the Ceiling Fan can still come on then.")
    }

    @Test func aTVThatLeavesOrDoesntRespond() async throws {
        let silent = Self.den(), before = silent.readings
        silent.home.room?.televisions = [RoomTelevision(id: "bedroom-tv", name: "Example TV", reachable: false)]
        await silent.make(try silent.plan(.goByTV))
        #expect(silent.readings == before && silent.result?.lines.first?.contains("Example TV") == true)
        let gone = Self.den()
        await gone.make(try gone.plan(.goByTV))
        let after = gone.readings
        gone.home.room?.televisions = []
        #expect(gone.readings == after && !gone.has(.goByTV))
        let room = try #require(gone.home.room), draft = try #require(gone.home[Sample.lights]?.draft)
        #expect(AutomationChecks.problems(draft, AutomationVocabulary(room: room)).contains("Its TV isn't in this room."))
    }

    // MARK: The other rows

    /// A new light still asks beside it, as it did before there was a TV.
    @Test(arguments: [true, false]) func aNewLightStillAsks(_ tv: Bool) throws {
        let den = Self.den(tv: tv)
        den.standard.change(den.roomID) { choices in
            choices.known = den.home.room.map(StandardRoom.deviceIDs)?.filter { !$0.hasPrefix(Sample.glow) }
            choices.knownSince = .distantPast
        }
        #expect(den.has(.goByTV) == tv && den.has(.add(Sample.lights)), "\(den.rows.map(\.row))")
    }

    /// Nothing else about the room's rows depends on it.
    @Test(arguments: Lights.allCases) func theOtherRowsAreAsTheyWere(_ lights: Lights) {
        let with = Self.den(lights), without = Self.den(lights, tv: false)
        #expect(with.has(.goByTV) && with.rows.map(\.row).filter { $0 != .goByTV } == without.rows.map(\.row))
    }

    /// `-sampleBedroom tv` and `tvDone` (debug).
    @Test func theSampleHasTheRow() {
        #expect(Sample.State(rawValue: "tv") != nil && Sample.State(rawValue: "tvDone") != nil)
    }
}
