import Foundation
import SwiftUI
import Testing
@testable import HomeApp

/// F3.19 - Close Shades in a Room's Day (D1 to D7), against a made-up home only.
@MainActor
struct CloseShadeTests {
    typealias Sample = SampleLivingRoom
    typealias Den = SharedRoomTests.Den
    typealias Step = AutomationDraft.Step

    private static let shade = "Window Shade", porch = "porch"
    /// What it sets elsewhere: a light this app has a step for, and one thing it has no name for.
    private static let elsewhere: [Step] = [.init(channelID: "patio-light", on: true, level: 80), .init(channelID: "yard-plug", on: true)]
    private static let closed = Step(channelID: shade, position: 0)

    private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    private static let before = AutomationDraft.Start.sun(.sunset, offsetMinutes: -60)

    private static func outdoors(_ start: AutomationDraft.Start = before, _ steps: [Step] = elsewhere + [closed], _ conditions: [AutomationDraft.Condition] = []) -> AutomationDraft {
        AutomationDraft(triggerID: porch, name: "Porch Lights", start: start, conditions: conditions, steps: steps)
    }

    /// The patio, whose light an automation can set too.
    private static let patio = RoomSnapshot(id: "patio", name: "Patio", sensors: [], scenes: [],
                                            lights: [SampleStandardSet.device("patio-light", "String Lights", .light, level: 10), SampleStandardSet.device("yard-plug", "Yard Light", .light, level: 10)],
                                            air: [], media: [])

    private func den(shades: [String] = [shade], homeMade: Bool = true, _ drafts: AutomationDraft...) throws -> Den {
        let den = try Den(shades: shades)
        den.sun = Sample.sun
        den.home.otherRooms = [Self.patio]
        den.home.set(den.home.automations + drafts.map { SuggestionDen.automation($0) })
        if homeMade { den.home.homeMade = Set(drafts.compactMap(\.triggerID)) }
        return den
    }

    // MARK: D1 Shade steps

    private var vocabulary: AutomationVocabulary {
        var room = Self.patio
        room.fixtures = [RoomFixture(id: Self.shade, name: Self.shade, kind: .shade, reachable: true, state: 100, target: 100, writable: true)]
        return AutomationVocabulary(room: room)
    }

    @Test(arguments: [(0, "Window Shade closed"), (100, "Window Shade open"), (40, "Window Shade 40% open")])
    func aStepIsSavedAndReadBack(_ position: Int, _ text: String) {
        let step = Step(channelID: Self.shade, position: position)
        let draft = Self.outdoors(Self.before, [step]), plan = AutomationMapping.plan(for: draft)
        #expect(plan.writes == [.init(channelID: Self.shade, field: .position, value: position)])
        #expect(AutomationMapping.draft(from: plan, triggerID: Self.porch).steps == [step])
        #expect(AutomationText.step(step, vocabulary) == text)
        #expect(AutomationChecks.problems(draft, vocabulary).isEmpty)
    }

    /// The description the summary is written from names it, and no longer says that it does nothing.
    @Test func theSummaryNamesTheShade() {
        let text = AutomationText.describe(Self.outdoors(Self.before, [Self.closed]), in: vocabulary)
        #expect(text == "When it's 60 minutes before sunset. Do: Window Shade closed.")
    }

    @Test func onlyAShadesPositionIsAStep() {
        #expect(AutomationMapping.shadeField(onShade: true, value: 0) == .position)
        #expect(AutomationMapping.shadeField(onShade: false, value: 0) == nil, "a motorized door's stays with the locks")
        #expect(AutomationMapping.shadeField(onShade: true, value: 140) == nil)
        #expect(!AutomationChecks.problems(Self.outdoors(Self.before, [.init(channelID: "patio-light", position: 0)]), vocabulary).isEmpty)
        #expect(!AutomationChecks.problems(Self.outdoors(Self.before, [.init(channelID: Self.shade, position: 101)]), vocabulary).isEmpty)
        #expect(!AutomationChecks.problems(Self.outdoors(Self.before, [.init(channelID: Self.shade, on: false)]), vocabulary).isEmpty)
        #expect(!AutomationChecks.problems(Self.outdoors(Self.before, [.init(channelID: Self.shade)]), vocabulary).isEmpty)
    }

    // MARK: D2 The row

    @Test func noShadeNoRow() throws {
        #expect(try !den(shades: []).has(.closeShade))
        let fixed = try den()
        fixed.home.room?.fixtures[0].writable = false
        #expect(!fixed.has(.closeShade))
    }

    @Test func nothingClosesIt() throws {
        let plan = try den().plan(.closeShade)
        #expect(plan.title == "Close Shade" && plan.closed == "Every day" && plan.isAtSunset == true)
        #expect(plan.say == ["The Window Shade closes at sunset every day."])
        #expect(plan.lines.first?.text == "Adds Living Room - Close Shade, at sunset")
        #expect(plan.new?.start == .sun(.sunset, offsetMinutes: 0) && plan.new?.conditions == [] && plan.new?.steps == [Self.closed])
        #expect(plan.changes.isEmpty && plan.kept.isEmpty && plan.isReady)
    }

    @Test func atATime() throws {
        let den = try den(Self.outdoors())
        let plan = try den.plan(.closeShade, StandardTweak(time: StandardRoom.usualShut))
        let six = SuggestionText.time(Self.time(18))
        #expect(plan.isAtSunset == false && plan.time == Self.time(18) && plan.new?.start == .time(Self.time(18)))
        #expect(plan.say.first == "The Window Shade closes at \(six) every day.")
        #expect(plan.lines.first?.text == "Adds Living Room - Close Shade, at \(six)")
        #expect(try !den.plan(.closeShade, StandardTweak(time: Self.time(9))).isReady)
    }

    /// At sunset, after it, or late that evening, every day: there's nothing to add.
    @Test func alreadyClosedThen() throws {
        for start in [AutomationDraft.Start.sun(.sunset, offsetMinutes: 0), .sun(.sunset, offsetMinutes: 30), .time(Self.time(17, 4)), .time(Self.time(21)), .time(Self.time(0, 30))] {
            #expect(try !den(Self.outdoors(start)).has(.closeShade), "\(start)")
        }
        // One that's off, opens it, only runs at times or turns itself back doesn't close it.
        let off = try den(Self.outdoors(.sun(.sunset, offsetMinutes: 0)))
        off.home.edit(Self.porch) { $0.isEnabled = false }
        #expect(try off.plan(.closeShade).changes.isEmpty)
        #expect(try den(Self.outdoors(.sun(.sunset, offsetMinutes: 0), [.init(channelID: Self.shade, position: 100)])).has(.closeShade))
        #expect(try den(Self.outdoors(.sun(.sunset, offsetMinutes: 0), [Self.closed], [.anyoneHome(true)])).has(.closeShade))
        var timed = Self.outdoors(.sun(.sunset, offsetMinutes: 0))
        timed.turnOffAfterMinutes = 60
        #expect(try den(timed).has(.closeShade))
    }

    /// By a button, a temperature or a start this app can't read, or only on some days: not a daily one, so it
    /// neither hides the row nor is changed.
    @Test func notADailyOne() throws {
        let starts: [AutomationDraft.Start] = [.button(buttonID: "b", press: .single), .reading(sensorID: "warm", above: true, value: 26), .unknown(AutomationMapping.unreadableStart),
                                               .presence(sensorID: Sample.sensor, detected: false)]
        for start in starts {
            let plan = try den(Self.outdoors(start)).plan(.closeShade)
            #expect(plan.changes.isEmpty && plan.kept.isEmpty && plan.closed == "Every day", "\(start)")
        }
        #expect(try den(Self.outdoors(Self.before, [Self.closed], [.days([2, 3])])).plan(.closeShade).changes.isEmpty)
        // Nor is one in the morning too early.
        #expect(try den(Self.outdoors(.time(Self.time(9)))).plan(.closeShade).changes.isEmpty)
        // Whatever else starts it, by the home's own reading.
        let two = try den(Self.outdoors())
        two.home.edit(Self.porch) { $0.draft.start = .unknown("something") }
        #expect(try two.plan(.closeShade).changes.isEmpty)
    }

    @Test func severalAreOneRow() throws {
        let den = try den(shades: ["Left Shade", "Right Shade"], AutomationDraft(triggerID: "left", name: "Left", start: .sun(.sunset, offsetMinutes: 0), steps: [.init(channelID: "Left Shade", position: 0)]))
        // Only the one that nothing closes.
        #expect(try den.plan(.closeShade).new?.steps.map(\.channelID) == ["Right Shade"])
        den.home.set(den.home.automations.filter { $0.id != "left" })
        let plan = try den.plan(.closeShade)
        #expect(plan.title == "Close Shades" && plan.new?.name == "Living Room - Close Shades")
        #expect(plan.say == ["The Left Shade and Right Shade close at sunset every day."])
        #expect(plan.new?.steps.map(\.position) == [0, 0])
    }

    /// In a bedroom too.
    @Test func whereElse() throws {
        let bedroom = BedroomTemplateTests.Den()
        #expect(!bedroom.has(.closeShade))
        bedroom.home.room?.fixtures = [RoomFixture(id: Self.shade, name: Self.shade, kind: .shade, reachable: true, state: 100, target: 100, writable: true)]
        #expect(try bedroom.plan(.closeShade).new?.name == "\(bedroom.home.room?.name ?? "") - Close Shade")
    }

    @Test func itStandsAtItsTimeOnTheLine() throws {
        let day = try #require(try den(Self.outdoors()).read()?.day(sun: Sample.sun))
        // A set time that's the same minute as today's sunset is still its own (F3n, O4).
        let sunset = day.addingShade(at: Sample.sun.set).stops.map(\.part)
        let own = [true, false].map { BedroomDay.Part.stretch(DayStretch(isOccupied: $0, from: Self.time(6, 30), to: Self.time(22))) }
        #expect(sunset == [.firstOccupied] + own + [.sun(.sunrise), .at(964), .sun(.sunset), .shade, .at(1230), .lastOccupied, .someoneHere, .empty])
        #expect(day.addingShade(at: Self.time(21)).stops(in: .line).map(\.part).suffix(3) == [.at(1230), .shade, .lastOccupied])
        #expect(day.addingShade(at: Self.time(23)).stops(in: .line).last?.part == .shade)
        // Before anything of the evening.
        #expect(Array(day.addingShade(at: Self.time(12)).stops.map(\.part).prefix(5)) == [.firstOccupied] + own + [.sun(.sunrise), .shade])
    }

    @Test func dismissedAndBack() async throws {
        let den = try den(), plan = try den.plan(.closeShade)
        den.standard.dismiss(plan)
        #expect(!den.has(.closeShade) && den.read()?.dismissedRows().contains { $0.row == .closeShade } == true)
        den.standard.bringBack(plan)
        #expect(den.has(.closeShade))
    }

    // MARK: D3 Closed too early

    @Test func whatItSaysOfTheOther() throws {
        let plan = try den(Self.outdoors()).plan(.closeShade)
        #expect(plan.closed == "Every day, not an hour before")
        #expect(plan.say.contains("Porch Lights closes it an hour before sunset now."))
        #expect(plan.lines.last?.text == "Takes the shade out of Porch Lights. Its lights stay as they are")
        #expect(plan.lines.contains { $0.text == "Adds the scene Porch Lights Actions" })
        #expect(plan.changes.map(\.kind) == [.takeShade([Self.closed])])
        // By the clock, before today's sunset; and one that has the app's own scene already.
        let clock = try den(homeMade: false, Self.outdoors(.time(Self.time(16, 30)))).plan(.closeShade)
        #expect(clock.closed == "Every day, not at \(SuggestionText.time(Self.time(16, 30)))")
        #expect(!clock.lines.contains { $0.text.contains("scene Porch") })
    }

    @Test func plusOpensWhatMovesActions() throws {
        let homes = try den(Self.outdoors()), own = try den(homeMade: false, Self.outdoors()), none = try den()
        #expect(try !homes.plan(.closeShade).addsNow(in: homes.home))
        #expect(try own.plan(.closeShade).addsNow(in: own.home))
        #expect(try none.plan(.closeShade).addsNow(in: none.home))
    }

    /// The real case: the sunset one first, then the shade out of the other, whose other rooms stay.
    @Test(arguments: [true, false]) func addAndUndo(_ homeMade: Bool) async throws {
        var draft = Self.outdoors(Self.before, Self.elsewhere + [Self.closed], [.anyoneHome(true)])
        draft.sceneName = homeMade ? nil : "Porch Scene"
        let den = try den(homeMade: homeMade, draft), before = den.readings, plan = try den.plan(.closeShade)
        await den.make(plan)
        #expect(den.result?.state == .done && den.result?.done == "Added")
        #expect(den.home.saves.first?.draft.name == "Living Room - Close Shade" && den.home.saves.count == 2)
        #expect(den.home.taken.map(\.id) == [Self.porch] && den.home.taken.first?.steps == [Self.closed])
        let made = try #require(den.one(.closeShade)), other = try #require(den.home[Self.porch])
        #expect(made.isEnabled && made.draft.start == .sun(.sunset, offsetMinutes: 0) && made.draft.steps == [Self.closed] && made.draft.conditions.isEmpty)
        #expect(other.draft.steps == Self.elsewhere && other.draft.start == Self.before && other.draft.conditions == [.anyoneHome(true)] && other.isEnabled && other.name == "Porch Lights")
        #expect(!den.has(.closeShade))

        await den.undo()
        #expect(den.result?.state == .undone)
        #expect(den.one(.closeShade) == nil && den.readings == before)
        #expect(den.home.taken.map(\.isOut) == [true, false])
        #expect(den.has(.closeShade))
        // HomeKit can't give the Home app its actions back, so they stay in the scene, which is said.
        #expect(den.result?.lines == (homeMade ? ["The actions of Porch Lights stay in the scene Porch Lights Actions."] : []))
    }

    @Test func refusedAtTheFirst() async throws {
        let den = try den(Self.outdoors()), before = den.readings
        den.home.refuses = "change its actions"
        await den.make(try den.plan(.closeShade))
        #expect(den.result?.state == .unchanged && den.readings == before && den.home.taken.isEmpty)
        #expect(den.home.homeMade == [Self.porch])
    }

    /// The second is refused: the sunset one goes again, and the other never changed.
    @Test func refusedAtTheSecond() async throws {
        let den = try den(Self.outdoors()), before = den.readings
        den.home.refuses = "take it out"
        await den.make(try den.plan(.closeShade))
        #expect(den.result?.state == .unchanged && den.readings == before)
        #expect(den.one(.closeShade) == nil && den.home.homeMade == [Self.porch] && den.has(.closeShade))
    }

    /// It went through though HomeKit said no, so the shade goes back in.
    @Test func putBackThoughRefused() async throws {
        let den = try den(homeMade: false, Self.outdoors()), before = den.readings
        (den.home.refuses, den.home.appliesRefused) = ("take it out", true)
        await den.make(try den.plan(.closeShade))
        #expect(den.home.taken.map(\.isOut) == [true, false])
        #expect(den.readings == before && den.one(.closeShade) == nil)
    }

    /// What's read back isn't what was asked: it isn't called done, and what's gone is said.
    @Test func notWhatWasAsked() async throws {
        let den = try den(homeMade: false, Self.outdoors())
        den.home.losesOther = true
        await den.make(try den.plan(.closeShade))
        #expect(den.result?.state == .left && den.result?.undo == nil)
        #expect(den.home[Self.porch]?.draft.steps.contains(Self.closed) == true)
        // The new one stays, so the shade has one that's sure to close it.
        #expect(den.one(.closeShade) != nil && den.result?.lines.contains { $0.contains("Porch Lights") } == true)
    }

    @Test func changedWhileSaving() async throws {
        let den = try den(Self.outdoors()), plan = try den.plan(.closeShade)
        den.home.atTheEnd = { home in
            home.atTheEnd = nil
            home.edit(Self.porch) { $0.draft.steps[0].level = 5 }
        }
        await den.make(plan)
        #expect(den.home.taken.isEmpty && den.one(.closeShade) == nil)
        #expect(den.home[Self.porch]?.draft.steps.first?.level == 5)
    }

    @Test func undoAfterSomeoneChangedIt() async throws {
        let den = try den(Self.outdoors())
        await den.make(try den.plan(.closeShade))
        den.home.edit(Self.porch) { $0.draft.steps[0].level = 5 }
        await den.undo()
        #expect(den.home.taken.count == 1 && den.one(.closeShade) != nil && den.result?.isStuck == true)
    }

    /// With only the shade in it there's nothing to keep: it's turned off, and Undo turns it on again.
    @Test func onlyTheShade() async throws {
        let den = try den(Self.outdoors(Self.before, [Self.closed])), before = den.readings, plan = try den.plan(.closeShade)
        #expect(plan.changes.map(\.kind) == [.turnOff] && plan.lines.last?.text == "Turns off Porch Lights, which has nothing left to do")
        await den.make(plan)
        #expect(den.result?.state == .done && den.home[Self.porch]?.isEnabled == false && den.home[Self.porch]?.draft.steps == [Self.closed])
        #expect(den.home.homeMade == [Self.porch])
        await den.undo()
        #expect(den.readings == before)
    }

    // MARK: D4 What can't be copied

    /// The row is still offered and names it, and Add leaves it exactly as it is.
    @Test func whatCantBeCopied() async throws {
        let ways: [(String, (inout HomeAutomations.Automation) -> Void)] = [
            ("unread", { $0.hasUnread = true }), ("unlocks", { $0.securing = [.init(name: "Side Door", kind: .lock, isSecured: false)] }),
            ("unknown lock", { $0.securing = [.init(name: "Side Door", kind: .lock, isSecured: nil)] }),
            ("two scenes", { $0.hasOneScene = false }), ("its scene", { $0.draft.lockedScene = "Evening" }),
        ]
        for (name, change) in ways {
            let den = try den(Self.outdoors())
            den.home.edit(Self.porch, change)
            let before = den.readings, plan = try den.plan(.closeShade)
            #expect(plan.changes.isEmpty && plan.kept.map(\.name) == ["Porch Lights"], "\(name)")
            #expect(plan.kept.first?.why.hasSuffix("Take the shade out of it in the Home app.") == true, "\(name)")
            #expect(plan.closed == "Every day. Porch Lights still closes it earlier", "\(name)")
            #expect(!plan.addsNow(in: den.home), "\(name)")
            await den.make(plan)
            #expect(den.result?.state == .done && den.result?.lines.first?.hasPrefix("Porch Lights: ") == true, "\(name)")
            #expect(den.home.taken.isEmpty && den.readings[Self.porch] == before[Self.porch] && den.home.homeMade == [Self.porch], "\(name)")
            #expect(den.one(.closeShade) != nil, "\(name)")
        }
    }

    /// Locking and what this app has no step for go along: HomeKit's own actions are copied.
    @Test func whatHasNoStepIsCopied() async throws {
        let den = try den(Self.outdoors())
        den.home.edit(Self.porch) {
            $0.alsoSets = [.init(serviceID: "heat", text: "Heater: Target Temperature 20")]
            $0.securing = [.init(name: "Side Door", kind: .lock, isSecured: true)]
        }
        let plan = try den.plan(.closeShade)
        #expect(plan.changes.map(\.kind) == [.takeShade([Self.closed])] && plan.lines.last?.text.hasSuffix("Everything else it does stays as it is") == true)
        await den.make(plan)
        #expect(den.home[Self.porch]?.alsoSets.count == 1 && den.home[Self.porch]?.securing.count == 1 && den.result?.state == .done)
    }

    @Test func aLockedOneStays() throws {
        let den = try den(homeMade: false, Self.outdoors())
        den.standard.change(den.roomID) { $0.locks[Self.porch] = true }
        #expect(try den.plan(.closeShade).kept.first?.why == "Locked, so it’s left as it is. It still closes the shade.")
    }

    // MARK: The actions HomeKit has (D3, D4)

    private typealias Take = ActionsTakeOut
    private static func action(_ id: String, _ value: String = "1", service: String? = nil, position: Int? = nil, isGuarded: Bool = false) -> ActionsTakeOut.Action {
        .init(characteristicID: id, value: value, serviceID: service ?? id, position: position, isGuarded: isGuarded)
    }
    private static let down = action("position", "0", service: shade, position: 0)

    @Test func whatStaysIsAllOfIt() throws {
        // A color, a thermostat and two values of one light, none of them a step here.
        let rest = [Self.action("power", service: "light"), Self.action("hue", "200", service: "light"), Self.action("heat", "20.5"), Self.action("data", "AQID")]
        for isHomes in [true, false] {
            let take = try Take([Self.closed], from: [rest[0], Self.down] + rest.dropFirst(), isHomes: isHomes, isOurs: !isHomes)
            #expect(take.rest == rest && take.out == [Self.down] && take.copies == isHomes)
            #expect(take.isRest(rest.reversed()))
            #expect(!take.isRest(Array(rest.dropLast())) && !take.isRest(rest + [Self.down]))
            var changed = rest
            changed[2].value = "20"
            #expect(!take.isRest(changed))
        }
    }

    @Test func whenNothingIsTouched() {
        let light = Self.action("power")
        func problem(_ actions: [Take.Action], isHomes: Bool = true, isOurs: Bool = false, _ steps: [Step] = [Self.closed]) -> Take.Problem? {
            do throws(Take.Problem) { _ = try Take(steps, from: actions, isHomes: isHomes, isOurs: isOurs); return nil } catch { return error }
        }
        #expect(problem([light, Self.down]) == nil)
        #expect(problem([light]) == .notThere)
        #expect(problem([light, Self.down], [Step(channelID: Self.shade, position: 40)]) == .notThere)
        #expect(problem([light, Self.down, Self.action("tilt", service: Self.shade)]) == .notThere)
        #expect(problem([Self.down]) == .nothingLeft)
        #expect(problem([light, Self.down], isHomes: false) == .notOurs)
        #expect(problem([light, .init(), Self.down]) == .unread)
        #expect(problem([light, light, Self.down]) == .unread)
        #expect(problem([light, Self.action("lock", isGuarded: true), Self.down]) == .guarded)
        // In the app's own scene the rest isn't copied, so what it is doesn't matter.
        #expect(problem([light, .init(), Self.action("lock", isGuarded: true), Self.down], isHomes: false, isOurs: true) == nil)
    }

    // MARK: D6 Names

    @Test func itsNames() {
        #expect(StandardKind.closeShade.name(in: "Den") == "Den - Close Shade")
        #expect(StandardKind.closeShade.sceneName(in: "Den") == "Den Shade Closed")
        let draft = AutomationDraft(triggerID: "x", name: "Den - Close Shades", start: .time(Self.time(18)), steps: [Self.closed])
        #expect(StandardKind.of("x", draft, in: "Den", known: [:]) == .closeShade)
        let listed = SampleHomeStore.automation(draft, enabled: true, in: vocabulary)
        #expect(StandardKind.shownName(listed, in: "Den", known: [:], isTimeline: true) == "Close Shades")
        #expect(StandardKind.shownHours(listed, in: "Den", known: [:], vocabulary) == "At \(SuggestionText.time(Self.time(18)))")
        #expect(RoomPart(.closeShade, onlyFans: false) == .shade)
    }

    /// The closed and the open row, beside the line's times on the narrowest phone, at every text size.
    @Test(arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge, .accessibility1, .accessibility5]) func theRowFitsAPhone(_ text: DynamicTypeSize) throws {
        let width: CGFloat = text.isAccessibilitySize ? 288 : 220
        func fits(_ view: some View) -> Bool {
            UIHostingController(rootView: view.environment(\.dynamicTypeSize, text)).sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).width <= width + 0.5
        }
        let early = try den(Self.outdoors()), locked = try den(Self.outdoors())
        locked.home.edit(Self.porch) { $0.hasUnread = true }
        for plan in [try early.plan(.closeShade), try early.plan(.closeShade, StandardTweak(time: Self.time(18))), try locked.plan(.closeShade), try den(shades: ["Left Shade", "Right Shade"]).plan(.closeShade)] {
            #expect(fits(PurpleRow(title: plan.title, detail: plan.closed, addsNow: true, open: {}, add: {}, dismiss: {})))
            #expect(fits(StandardRowCard(plan: plan, vocabulary: vocabulary, isWriting: false, canWrite: true, tweak: { _ in }, make: {}, fold: {}, dismiss: {}, editScene: { _ in }, showsChanges: true)))
        }
    }

    // MARK: The sample home

    @Test func theSampleHomeDoesTheSame() async throws {
        var room = Sample.room(try #require(SampleHomeStore.otherRooms().first { $0.name == Sample.roomName })), shade = try #require(StandardRoom.shades(room).first)
        room.automations.append(SampleHomeStore.automation(Sample.closingEarly(shade.id), enabled: true, in: AutomationVocabulary(room: room)))
        let store = SampleHomeStore(room: room)
        store.homeMade = [Sample.porch]
        func steps() -> [Step] { store.room?.automations.first { $0.id == Sample.porch }?.draft?.steps ?? [] }
        let closed = [Step(channelID: shade.id, position: 0)]
        store.refusesAfter = 0
        #expect(await store.takeOut(closed, triggerID: Sample.porch).savedTrigger == nil && steps().count == 3 && store.homeMade == [Sample.porch])
        #expect(await store.takeOut(closed, triggerID: Sample.porch).madeActionSet != nil && steps().count == 2 && store.homeMade.isEmpty)
        #expect(await store.putBack(closed, triggerID: Sample.porch).savedTrigger == Sample.porch && steps().count == 3)
    }
}
