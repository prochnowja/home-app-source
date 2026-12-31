import Foundation
import Testing
@testable import HomeApp

/// F3.21 - Main Lights Go by the TV (G1 to G8), against made-up homes only.
@MainActor
struct GoByTheTVTests {
    typealias Sample = SampleLivingRoom
    typealias Den = SharedRoomTests.Den
    typealias Condition = AutomationDraft.Condition

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static let day = Condition.between(time(6, 30), time(22)), early = Condition.between(time(6, 30), time(18, 30))
    nonisolated private static let below = Condition.reading(sensorID: Sample.lux, above: false, value: 20)
    nonisolated private static let tvOff = Condition.television(id: Sample.tv, on: false)
    private static let checked = "The TV is checked only when someone comes in. Turning it on later leaves the light as it is."

    /// The sample room split without a TV, which it has since.
    private func den(tv: Bool = true, main: [Condition] = [early, below], accents: [Condition] = [day], _ change: (inout [AutomationDraft]) -> Void = { _ in }) throws -> Den {
        let den = try Den { drafts in
            drafts = Sample.splitDrafts
            (drafts[0].conditions, drafts[1].conditions) = (main, accents)
            change(&drafts)
        }
        den.home.room = try Sample.withMainLight(#require(den.home.room), hasTV: tv)
        den.home.isBedroom = false
        return den
    }

    private func conditions(_ den: Den) -> [Condition]? { den.home[Sample.occupied]?.draft.conditions }

    /// The row's words, with a plain space in the times.
    private func words(_ plan: StandardPlan) -> StandardPlan {
        func plain(_ text: String) -> String { text.replacing("\u{202F}", with: " ") }
        var plan = plan
        (plan.closed, plan.say, plan.notes) = (plan.closed.map(plain), plan.say.map(plain), plan.notes.map(plain))
        for index in plan.lines.indices { plan.lines[index].text = plain(plan.lines[index].text) }
        return plan
    }

    // MARK: The row (G1, G3)

    @Test func itSaysWhatItDoes() throws {
        let den = try den(), before = den.readings, plan = try den.plan(.goByTV)
        #expect(plan.title == "Go by the TV" && words(plan).closed == "Main Light only if the TV is off, until 10 PM" && plan.makeTitle == "Add")
        #expect(plan.group == .someoneHere && plan.under == Sample.occupied && plan.isReady && plan.addsNow(in: den.home))
        #expect(words(plan).say == ["The Fan Light comes on when it’s dark and the TV is off, until 10 PM.", "Now it stops at 6:30 PM, so it will also come on from 6:30 PM to 10 PM while the TV is off."])
        #expect(plan.notes == [Self.checked])
        #expect(words(plan).lines == [.init(mark: .adds, text: "Main Light: only if the TV is off"), .init(mark: .removes, text: "Takes out the 6:30 PM end")])
        // Nothing is written without a tap.
        #expect(den.readings == before && den.home.saves.isEmpty)
    }

    @Test func whereItIsnt() throws {
        #expect(try !den(tv: false).has(.goByTV))
        // By the TV already, whichever way, also with a TV that has left Apple Home (G6).
        for condition in [Self.tvOff, .television(id: Sample.tv, on: true), .television(id: "gone", on: false)] { #expect(try !den(main: [Self.early, Self.below, condition]).has(.goByTV)) }
        // An end that's later, or none. The same one keeps its hours (F3l, O6).
        for hours in [[.between(Self.time(6, 30), Self.time(23))], []] as [[Condition]] { #expect(try !den(main: hours + [Self.below]).has(.goByTV)) }
        // One that stops before the accents start, or as they do, isn't the same day cut short.
        #expect(try !den(main: [.between(Self.time(5), Self.time(9)), Self.below], accents: [.between(Self.time(9), Self.time(22))]).has(.goByTV))
        // Not split, turned off, or two of a kind.
        #expect(try !den { $0.remove(at: 1) }.has(.goByTV))
        for id in [Sample.occupied, Sample.accents] {
            let off = try den()
            off.home.set(off.home.automations.map { var one = $0; if one.id == id { one.isEnabled = false }; return one })
            #expect(!off.has(.goByTV))
        }
        // Locked, as with the other rows.
        let locked = try den()
        locked.standard.setLocked(true, Sample.occupied, in: locked.roomID)
        #expect(!locked.has(.goByTV))
        // Another sensor, or a second one, starts the accents.
        let other = try den { $0[1].start = .presence(sensorID: "hall", detected: true) }
        #expect(!other.has(.goByTV))
        // Two sets of hours.
        #expect(try !den(main: [Self.early, .between(Self.time(8), Self.time(12)), Self.below]).has(.goByTV) && !den(accents: [Self.day, .between(Self.time(8), Self.time(12))]).has(.goByTV))
    }

    // MARK: Add and Undo (G2)

    @Test func itWritesOnlyTheMainOneAndBack() async throws {
        let den = try den(), before = den.readings, steps = den.home[Sample.occupied]?.draft.steps
        await den.make(try den.plan(.goByTV))
        #expect(den.home.saves.count == 1 && conditions(den) == [Self.day, Self.below, Self.tvOff])
        let main = try #require(den.home[Sample.occupied])
        #expect(main.draft.steps == steps && main.draft.start == .presence(sensorID: Sample.sensor, detected: true) && main.isEnabled && main.name == StandardKind.darkLights.name(in: Sample.roomName))
        #expect(den.readings.filter { $0.key != Sample.occupied } == before.filter { $0.key != Sample.occupied })
        #expect(!den.has(.goByTV) && den.result?.done == "Added" && den.result?.under == Sample.occupied && den.result?.isPlain == true)
        await den.undo()
        #expect(den.readings == before && den.has(.goByTV) && den.result?.state == .undone)
    }

    /// The same as a split that knew the TV.
    @Test func itEndsAsASplitWithATV() async throws {
        let den = try den()
        await den.make(try den.plan(.goByTV))
        let split = try Den { drafts in
            drafts[0].name = StandardKind.darkLights.name(in: Sample.roomName)
            (drafts[0].conditions, drafts[0].steps) = ([Self.day, Self.below], drafts[0].steps + [.init(channelID: Sample.fanLight, on: true, level: 100)])
        }
        split.home.room = try Sample.withMainLight(#require(split.home.room))
        split.use { $0.lights = Sample.splitUse }
        await split.make(try split.plan(.splitLights))
        for kind in [StandardKind.darkLights, .secondaryLights] {
            let mine = den.one(kind)?.draft, theirs = split.one(kind)?.draft
            #expect(mine != nil && mine?.conditions == theirs?.conditions && mine?.steps == theirs?.steps && mine?.start == theirs?.start && mine?.name == theirs?.name)
        }
    }

    @Test(arguments: [false, true]) func aRefusedSaveLeavesItAsItWas(_ applies: Bool) async throws {
        let den = try den(), before = den.readings
        (den.home.refuses, den.home.appliesRefused) = ("change its conditions", applies)
        await den.make(try den.plan(.goByTV))
        #expect(den.readings == before && den.has(.goByTV) && den.result?.state == .unchanged && den.result?.undo == nil)
    }

    @Test func aChangeMeanwhileStopsIt() async throws {
        for id in [Sample.occupied, Sample.accents] {
            let den = try den(), plan = try den.plan(.goByTV)
            den.home.edit(id) { $0.draft.conditions = [.between(Self.time(6, 30), Self.time(id == Sample.occupied ? 19 : 23)), Self.below] }
            let now = den.readings
            await den.make(plan)
            #expect(den.readings == now && den.home.saves.isEmpty)
        }
        // And Undo, once someone changed it.
        let den = try den()
        await den.make(try den.plan(.goByTV))
        den.home.edit(Sample.occupied) { $0.draft.conditions.removeLast() }
        let now = den.readings
        await den.undo()
        #expect(den.readings == now && den.result?.isStuck == true)
    }

    // MARK: Changed by hand, and Dismiss (G4)

    @Test func anEndByHandIsNamed() async throws {
        let den = try den(main: [.between(Self.time(6, 30), Self.time(19, 15)), Self.below]), plan = try den.plan(.goByTV)
        #expect(words(plan).lines.last?.text == "Takes out the 7:15 PM end" && words(plan).say.last == "Now it stops at 7:15 PM, so it will also come on from 7:15 PM to 10 PM while the TV is off.")
        den.standard.dismiss(plan)
        #expect(!den.has(.goByTV))
        // Nor with another end later.
        den.home.edit(Sample.occupied) { $0.draft.conditions = [Self.early, Self.below] }
        #expect(!den.has(.goByTV))
        let gone = try #require(den.read()?.dismissedRows().first { $0.row == .goByTV })
        den.standard.bringBack(gone)
        #expect(den.has(.goByTV))
    }

    // MARK: The hours

    @Test func anotherStartIsSaid() async throws {
        let den = try den(main: [.between(Self.time(5, 45), Self.time(18, 30)), Self.below]), plan = try den.plan(.goByTV)
        #expect(words(plan).closed == "Main Light only if the TV is off, 6:30 AM to 10 PM" && words(plan).say.last == "It no longer comes on from 5:45 AM to 6:30 AM.")
        #expect(words(plan).lines.map(\.text) == ["Main Light: only if the TV is off", "Starts at 6:30 AM, not 5:45 AM", "Takes out the 6:30 PM end"])
        await den.make(plan)
        #expect(conditions(den) == [Self.day, Self.below, Self.tvOff])
        // An earlier one is time it gains.
        #expect(try words(self.den(main: [.between(Self.time(8), Self.time(18, 30)), Self.below]).plan(.goByTV)).say.last == "Now it stops at 6:30 PM, so it will also come on from 6:30 AM to 8 AM and 6:30 PM to 10 PM while the TV is off.")
    }

    @Test func pastMidnightAndAnyHour() async throws {
        let late = Condition.between(Self.time(6, 30), Self.time(1)), den = try den(accents: [late]), plan = try den.plan(.goByTV)
        #expect(words(plan).closed == "Main Light only if the TV is off, until 1 AM" && words(plan).say.last?.contains("from 6:30 PM to 1 AM") == true)
        await den.make(plan)
        #expect(conditions(den) == [late, Self.below, Self.tvOff])
        // Past midnight itself, and still earlier.
        #expect(try words(self.den(main: [.between(Self.time(6, 30), Self.time(0, 30)), Self.below], accents: [late]).plan(.goByTV)).say.last?.contains("from 12:30 AM to 1 AM") == true)
        #expect(try !self.den(main: [.between(Self.time(6, 30), Self.time(2)), Self.below], accents: [late]).has(.goByTV))

        let always = try self.den(accents: []), before = always.readings, any = try always.plan(.goByTV)
        #expect(words(any).closed == "Main Light only if the TV is off, at any hour" && words(any).say.last == "Now it stops at 6:30 PM, so it will also come on from 6:30 PM to 6:30 AM while the TV is off.")
        #expect(words(any).lines.last?.text == "Takes out the 6:30 AM start and the 6:30 PM end")
        await always.make(any)
        #expect(conditions(always) == [Self.below, Self.tvOff])
        await always.undo()
        #expect(always.readings == before)
    }

    // MARK: Breaks, doors and the rest

    /// Its own stay, and are said.
    @Test func whatHoldsItStays() async throws {
        let nap = Condition.outside(Self.time(13), Self.time(15)), dinner = Condition.outside(Self.time(19), Self.time(20)), den = try den(main: [Self.early, Self.below, nap, dinner]) { $0[0].turnOffAfterMinutes = 30 }
        let before = den.readings, plan = try den.plan(.goByTV)
        #expect(plan.isReady && words(plan).say.last?.contains("from 6:30 PM to 7 PM and 8 PM to 10 PM") == true)
        #expect(words(plan).notes == [Self.checked, "Main Light still runs only if it isn’t 1 PM to 3 PM and it isn’t 7 PM to 8 PM.", "Main Light still turns off after 30 minutes."])
        await den.make(plan)
        #expect(conditions(den) == [Self.day, Self.below, nap, dinner, Self.tvOff] && den.home[Sample.occupied]?.draft.turnOffAfterMinutes == 30)
        await den.undo()
        #expect(den.readings == before)
        // Weekdays of its own, by day.
        let days = try self.den(main: [Self.early, Self.below, .days([7, 1])]).plan(.goByTV)
        #expect(days.isReady && words(days).notes.last?.hasPrefix("Main Light still runs only if it's Sun or Sat") == true, "\(days.notes) \(days.kept)")
        // Its break covers all there is to gain.
        #expect(try !self.den(main: [Self.early, Self.below, .outside(Self.time(18), Self.time(22))]).has(.goByTV))
    }

    /// One that's two automations in HomeKit stays two.
    @Test func aBreakAsTwoStaysTwo() async throws {
        let nap = Condition.outside(Self.time(13), Self.time(15)), id = BreakSplit([Self.early, nap]).gaps[0].id
        func paired(_ accents: [Condition] = [Self.day]) throws -> Den {
            let den = try self.den(main: [Self.early, Self.below, nap], accents: accents)
            den.home.set(den.home.automations.map { var one = $0; if one.id == Sample.occupied { one.form = BreakForm(labels: [id: "Nap"]) }; return one })
            return den
        }
        let den = try paired()
        await den.make(try den.plan(.goByTV))
        #expect(den.home[Sample.occupied]?.form.labels == [id: "Nap"] && conditions(den) == [Self.day, Self.below, nap, Self.tvOff])
        await den.undo()
        #expect(den.home[Sample.occupied]?.form.labels == [id: "Nap"] && conditions(den) == [Self.early, Self.below, nap])
        // Hours that start within it can't be divided by it.
        let plan = try paired([.between(Self.time(14), Self.time(22))]).plan(.goByTV)
        #expect(!plan.isReady && plan.kept.first?.why.contains("doesn’t fit") == true)
    }

    /// What keeps the accents off, or turns them off, in the hours it would take.
    @Test(arguments: [
        (Condition.outside(time(19), time(20)), "have a break then"), (.contact(sensorID: "door", open: true), "other conditions"), (.anyoneHome(true), "other conditions"),
        (.television(id: Sample.tv, on: true), "other conditions"), (.days([2, 3, 4, 5, 6]), "other days"), (nil, "Turn Off After"),
    ] as [(Condition?, String)]) func whatOnlyTheAccentsHave(_ condition: Condition?, _ why: String) async throws {
        let den = try den(accents: [Self.day] + [condition].compactMap(\.self)) { if condition == nil { $0[1].turnOffAfterMinutes = 10 } }
        try await expectHeld(den, why)
    }

    private func expectHeld(_ den: Den, _ why: String) async throws {
        let before = den.readings, plan = try den.plan(.goByTV)
        #expect(plan.kept.map(\.id) == [Sample.occupied] && plan.kept.first?.why.contains(why) == true, "\(plan.kept)")
        #expect(plan.changes.isEmpty && !plan.isReady && !plan.addsNow(in: den.home) && plan.closed == "Left as it is" && plan.problem != nil)
        await den.make(plan)
        #expect(den.readings == before && den.home.saves.isEmpty)
        den.standard.dismiss(plan)
        #expect(!den.has(.goByTV))
    }

    @Test func whatTheMainOneHasThatHoldsItUp() async throws {
        // The air doesn't wait for a TV.
        try await expectHeld(den { $0[0].steps.append(.init(channelID: Sample.purifier, on: true)) }, "more than turn on lights")
        // It would be turned off in the added hours too.
        try await expectHeld(den { $0[0].steps.append(.init(channelID: Sample.reading, on: false)) }, "also turns a light off")
        try await expectHeld(den(main: [Self.early, Self.below, .setInHome(index: 0, fingerprint: "x")]), "can’t read")
        // Friday's night would be Saturday.
        for accents in [[Condition.between(Self.time(6, 30), Self.time(1))], []] { try await expectHeld(den(main: [Self.early, Self.below, .days([7, 1])], accents: accents), "past midnight") }
    }

    /// It changes only when the automation runs, so a new device still asks beside it, held or not.
    @Test(arguments: [true, false]) func aNewLightStillAsks(_ isHeld: Bool) throws {
        let den = try den(accents: isHeld ? [Self.day, .outside(Self.time(19), Self.time(20))] : [Self.day])
        den.standard.change(den.roomID) { choices in
            choices.known = den.home.room.map(StandardRoom.deviceIDs)?.filter { !$0.hasPrefix(Sample.reading) }
            choices.knownSince = .distantPast
        }
        // Any other row for someone coming in still goes first.
        den.standard.dismiss(try den.plan(.quietPurifier))
        #expect(try den.plan(.goByTV).kept.isEmpty != isHeld)
        #expect(den.rows.contains { [.add(Sample.occupied), .add(Sample.accents)].contains($0) }, "\(den.rows)")
    }

    /// The same on both, or a break that's before those hours, is no difference.
    @Test func whatBothHaveIsFine() throws {
        let nap = Condition.outside(Self.time(13), Self.time(15)), days = Condition.days([2, 3])
        #expect(try den(accents: [Self.day, nap]).plan(.goByTV).isReady)
        #expect(try den(main: [Self.early, Self.below, days, .anyoneHome(true)], accents: [Self.day, days, .anyoneHome(true)]).plan(.goByTV).isReady)
        #expect(try den(accents: [Self.day, Self.below]).plan(.goByTV).isReady && den(accents: [Self.day, .dark(true), Self.tvOff]).plan(.goByTV).isReady)
    }

    /// Only when it runs changes, so it doesn't matter whose scene its light is in, or whether the light answers.
    @Test func itsActionsAreLeftAlone() async throws {
        let den = try den { $0[0].lockedScene = "Reading Corner" }
        var room = try #require(den.home.room)
        for index in room.lights.indices where room.lights[index].channels.contains(where: { $0.id == Sample.fanLight }) { room.lights[index].reachable = false }
        den.home.room = room
        await den.make(try den.plan(.goByTV))
        #expect(conditions(den)?.contains(Self.tvOff) == true && den.home[Sample.occupied]?.draft.lockedScene == "Reading Corner")
        // One made in the Home app: a save of its hours leaves its actions there.
        let made = try self.den()
        made.home.homeMade = [Sample.occupied]
        await made.make(try made.plan(.goByTV))
        #expect(conditions(made)?.contains(Self.tvOff) == true && made.home.sets.isEmpty)
    }

    // MARK: TVs (G5, G6)

    @Test func everyTVHasToBeOff() async throws {
        let den = try den()
        den.home.room?.televisions.append(RoomTelevision(id: "second", name: "Example TV 2", reachable: true))
        // An Apple TV or a receiver is among the media, never among these.
        den.home.room?.media.append(Device(id: "box", name: "Apple TV", kind: .television, reachable: true, unreachableSince: nil, channels: []))
        let plan = try den.plan(.goByTV)
        #expect(words(plan).closed == "Main Light only if the TVs are off, until 10 PM" && words(plan).notes.first?.hasPrefix("The TVs are checked only when someone comes in.") == true)
        await den.make(plan)
        #expect(conditions(den) == [Self.day, Self.below, Self.tvOff, .television(id: "second", on: false)])
        // Only the box.
        let box = try self.den(tv: false)
        box.home.room?.media.append(Device(id: "box", name: "Apple TV", kind: .television, reachable: true, unreachableSince: nil, channels: []))
        #expect(!box.has(.goByTV))
    }

    @Test func aTVThatLeavesChangesNothing() async throws {
        let den = try den()
        await den.make(try den.plan(.goByTV))
        let after = den.readings
        den.home.room?.televisions = []
        #expect(den.readings == after && !den.has(.goByTV))
        let room = try #require(den.home.room), draft = try #require(den.home[Sample.occupied]?.draft)
        #expect(AutomationChecks.problems(draft, AutomationVocabulary(room: room)).contains("Its TV isn't in this room."))
    }

    @Test func oneThatDoesntRespondIsSaid() async throws {
        let den = try den(), before = den.readings
        den.home.room?.televisions = [RoomTelevision(id: Sample.tv, name: "Example TV", reachable: false)]
        await den.make(try den.plan(.goByTV))
        #expect(den.readings == before && den.result?.lines.first?.contains("Example TV") == true)
    }

    // MARK: Words

    @Test func severalLightsAndNoLightLevel() throws {
        let den = try den(main: [Self.early]) { $0[0].steps.append(.init(channelID: Sample.reading, on: true, level: 60)) }, plan = try den.plan(.goByTV)
        #expect(words(plan).say == ["The Fan Light and Reading Lamp come on when someone comes in and the TV is off, until 10 PM.", "Now they stop at 6:30 PM, so they will also come on from 6:30 PM to 10 PM while the TV is off."])
        #expect(words(plan).closed == "Main Lights only if the TV is off, until 10 PM")
    }

    /// `-sampleLivingRoom tv` and `tvDone` (debug).
    @Test func theSampleHasTheRow() {
        #expect(Sample.State(rawValue: "tv")?.isSplit == true && Sample.State(rawValue: "tvDone")?.isSplit == true)
    }
}
