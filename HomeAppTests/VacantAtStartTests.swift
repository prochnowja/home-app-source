import Foundation
import HomeKit
import Testing
@testable import HomeApp

/// F3.36 - Vacant at Day Start (V1 to V12), against made-up homes only.
@MainActor
struct VacantAtStartTests {
    typealias Bed = BedroomTemplateTests.Den
    typealias Den = SharedRoomTests.Den
    typealias Sample = SampleBedroom
    typealias Living = SampleLivingRoom
    typealias Condition = AutomationDraft.Condition

    private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    private static let start = time(6, 30), day = Condition.between(start, time(20)), door = AutomationVocabulary.Contact(id: Sample.door, name: "Bedroom Door", reachable: true)
    private static let isVacant = Condition.vacant(sensorID: Sample.sensor), isOpen = Condition.contact(sensorID: Sample.door, open: true)

    /// The Bedroom with its rows added, whose Vacant does everything in a scene this app made.
    private static func bed(hours: Condition? = day, hasDoor: Bool = false, _ change: (inout AutomationDraft) -> Void = { _ in }) -> Bed {
        var room = Sample.room()
        Sample.split(&room)
        let den = Bed { drafts in
            drafts = room.automations.compactMap(\.draft)
            for index in drafts.indices where drafts[index].triggerID == Sample.vacant {
                drafts[index].sceneName = "Bedroom Vacant"
                drafts[index].conditions = [hours].compactMap(\.self)
                drafts[index].steps.append(.init(channelID: Sample.humidifier, on: false))
                change(&drafts[index])
            }
        }
        if hasDoor { addDoor(den) }
        return den
    }

    private static func addDoor(_ den: Bed) {
        if var room = den.home.room { Sample.addDoor(&room); den.home.room = room }
        den.doors = [door]
    }

    /// The Living Room, where Vacant has hours.
    private static func living(_ hours: Condition? = .between(time(8), time(21)), interior: Bool = false) async throws -> Den {
        let den = try await Den.setUp()
        // Without a TV it's an interior room (F3.30).
        if !interior { den.home.room?.televisions = [RoomTelevision(id: Living.tv, name: "Example TV", reachable: true)] }
        let id = try #require(den.home.homeAutomations()?.automations.first { StandardKind.of($0.id, $0.draft, in: Living.roomName, known: den.standard.choices(in: den.roomID).standard) == .vacant }?.id)
        den.home.edit(id) { ($0.draft.conditions, $0.draft.sceneName) = ([hours].compactMap(\.self), "Living Room Vacant") }
        return den
    }

    private func added(_ den: Bed) async throws -> HomeAutomations.Automation {
        await den.make(try den.plan(.vacantAtStart))
        #expect(den.result?.state == .done, "\(den.result?.lines ?? [])")
        return try #require(den.made)
    }

    // MARK: The row (V1, V2, V5, V7, V8)

    @Test func oneTapAddsItOnVacantsScene() async throws {
        let den = Self.bed(), before = den.home.automations, plan = try den.plan(.vacantAtStart)
        #expect(plan.title == "Run Vacant at 6:30\u{202F}AM", "\(plan.title)")
        #expect(plan.under == Sample.vacant && plan.isReady && plan.addsNow(in: den.home) && plan.changes.isEmpty && plan.door == nil)
        #expect(plan.new?.name == "Bedroom - Vacant at Day Start" && plan.new?.start == .time(Self.start) && plan.new?.conditions == [Self.isVacant])
        #expect(plan.notes == ["The sensor can read vacant while someone lies still."])
        let made = try await added(den)
        #expect(den.home.partner(of: made.id) == Sample.vacant && made.draft.sceneName == "Bedroom Vacant" && made.draft.steps == den.home[Sample.vacant]?.draft.steps)
        #expect(den.home.automations.filter { $0.id != made.id } == before && den.home.sets.isEmpty)
        #expect(!den.has(.vacantAtStart) && !den.has(.oneVacant))
        // What it came to is said once, under it, and after Undo under Vacant.
        #expect(den.result?.under == made.id && den.result?.isUnderOne(of: den.home.room?.automations ?? []) == true)
        await den.undo()
        #expect(den.result?.under == Sample.vacant && den.result?.isUnderOne(of: den.home.room?.automations ?? []) == true)
        #expect(den.home.automations == before && den.home[Sample.vacant]?.draft.sceneName == "Bedroom Vacant" && den.has(.vacantAtStart))
    }

    @Test func onlyWhereItsHoursStartInTheMorning() {
        #expect(Self.bed().has(.vacantAtStart) && Self.bed(hours: .between(Self.time(11, 59), Self.time(20))).has(.vacantAtStart))
        #expect(!Self.bed(hours: nil).has(.vacantAtStart) && !Self.bed(hours: .between(Self.time(12), Self.time(20))).has(.vacantAtStart))
    }

    @Test(arguments: [false, true]) func aSharedRoomHasItToo(_ interior: Bool) async throws {
        let den = try await Self.living(interior: interior)
        let plan = try den.plan(.vacantAtStart)
        #expect(plan.new?.start == .time(Self.time(8)) && plan.new?.conditions == [.vacant(sensorID: Living.sensor)] && plan.share != nil)
        #expect(den.read()?.isShared == true && den.read()?.isInterior == interior)
        // At any hour there's nothing to catch.
        #expect(try await !Self.living(nil).has(.vacantAtStart))
    }

    @Test func aRoomWithOnlyMotionHasNone() {
        let den = Self.bed()
        for index in den.home.room?.sensors.indices ?? 0..<0 where den.home.room?.sensors[index].kind == .occupancy { den.home.room?.sensors[index].kind = .motion }
        #expect(!den.has(.vacantAtStart))
    }

    @Test func notWhereTheSensorIsSilent() {
        let den = Self.bed()
        den.use = RoomDayUse()
        #expect(den.has(.vacantAtStart))
        den.use?.silentDays = 5
        #expect(!den.has(.vacantAtStart))
    }

    @Test func aBreakCountsAsOne() async throws {
        let den = Self.bed { $0.conditions.append(Sample.nap.condition) }
        den.standard.change(den.roomID) { $0.breaks = [Sample.nap] }
        let made = try await added(den)
        #expect(made.draft.conditions == [Self.isVacant] && den.home.partner(of: made.id) == Sample.vacant)
        // It's in the first of Vacant's two cards only.
        let stops = den.day()?.stops.filter { $0.automations.contains { $0.id == made.id } } ?? []
        #expect(stops.count == 1 && stops.first?.time == Self.start)
    }

    @Test func anotherTimeIsBeforeNoon() throws {
        let den = Self.bed()
        var tweak = StandardTweak()
        tweak.time = Self.time(9)
        let later = try den.plan(.vacantAtStart, tweak)
        #expect(later.isReady && later.new?.start == .time(Self.time(9)) && later.title.contains("9"))
        tweak.time = Self.time(12)
        #expect(try !den.plan(.vacantAtStart, tweak).isReady && den.plan(.vacantAtStart, tweak).problem == "Choose a time before noon.")
    }

    @Test func dismissedItComesBack() throws {
        let den = Self.bed()
        den.standard.dismiss(try den.plan(.vacantAtStart))
        #expect(!den.has(.vacantAtStart) && den.standard.choices(in: den.roomID).hasAnswers)
        let plan = try #require(den.read()?.dismissedRows().first { $0.row == .vacantAtStart })
        den.standard.bringBack(plan)
        #expect(den.has(.vacantAtStart))
    }

    // MARK: The door (V4)

    @Test func theDoorIsFilledInAndCanGo() async throws {
        let den = Self.bed(hasDoor: true), plan = try den.plan(.vacantAtStart)
        #expect(plan.new?.conditions == [Self.isVacant, Self.isOpen] && plan.door?.text == "Bedroom Door Open" && plan.notes.isEmpty)
        var tweak = StandardTweak()
        tweak.lights = [Sample.door: false]
        let without = try den.plan(.vacantAtStart, tweak)
        #expect(without.new?.conditions == [Self.isVacant] && without.door?.isIncluded == false && without.isReady)
        let made = try await added(den)
        #expect(made.draft.conditions.contains(Self.isOpen) && den.home[Sample.vacant]?.draft.conditions == [Self.day])
        // With two, nothing says which is the way in.
        let two = Self.bed(hasDoor: true)
        two.doors.append(.init(id: "other-door", name: "Closet Door", reachable: true))
        #expect(try two.plan(.vacantAtStart).door == nil)
    }

    // MARK: It waits (V6)

    @Test func itWaits() throws {
        func has(_ change: (Bed) -> Void) -> Bool { let den = Self.bed(); change(den); return den.has(.vacantAtStart) }
        #expect(has { _ in })
        #expect(!has { $0.standard.change($0.roomID) { $0.locks[Sample.vacant] = true } }, "locked by hand")
        #expect(!has { den in den.home.set(den.home.automations.map { var one = $0; if one.id == Sample.vacant { one.isEnabled = false }; return one }) }, "paused")
        #expect(!has { $0.home.edit(Sample.vacant) { $0.draft.conditions.append(.setInHome(index: 0, fingerprint: "sample")) } }, "a condition this app can't read")
        #expect(!has { $0.home.edit(Sample.vacant) { ($0.draft.lockedScene, $0.draft.sceneName) = ("Theirs", nil) } }, "someone's own scene")
        // Another row would change its scene.
        let more = Self.bed { $0.steps.removeAll { $0.channelID == Sample.lamp } }
        #expect(more.has(.oneVacant) && !more.has(.vacantAtStart))
        more.standard.dismiss(try more.plan(.oneVacant))
        #expect(more.has(.vacantAtStart))
    }

    /// Whatever may change Vacant or its hours, each by itself.
    @Test func itWaitsForEachKindOfRow() throws {
        let draft = AutomationDraft(triggerID: "v", name: "V", start: .time(Self.start))
        func plan(_ row: StandardRow, _ change: (inout StandardPlan) -> Void = { _ in }) -> Bool {
            var plan = StandardPlan(row: row, group: .empty, roomID: "r", roomName: "Room")
            change(&plan)
            return plan.mayChange("v")
        }
        #expect(plan(.convert("v")) && plan(.add("v")) && plan(.oneVacant) && !plan(.convert("x")) && !plan(.add("x")) && !plan(.startDay))
        #expect(plan(.startDay) { $0.changes = [.init(id: "v", name: "V", kind: .hours, draft: draft)] } && plan(.matchHours) { $0.lights = [.init(id: "v", name: "V", isIncluded: false, text: "V")] })
        // Start the Day would change its hours.
        let den = Self.bed()
        den.addScene(Sample.morning, "Good Morning", [.init(channelID: Sample.lamp, on: true, level: 40)], kind: .wakeUp)
        #expect(den.has(.vacantAtStart))
        den.usualMorning = BedroomMorning(sceneID: Sample.morning, time: Self.time(7, 40), days: 10)
        #expect(den.has(.startDay) && !den.has(.vacantAtStart))
    }

    /// One made in the Home app, under a name of its own.
    @Test func anUnnamedOneMovesFirstToo() throws {
        let den = Self.bed { ($0.name, $0.sceneName) = ("All Off", nil) }
        den.home.homeMade = [Sample.vacant]
        #expect(!den.has(.vacantAtStart) && den.rows.count { $0.row == .convert(Sample.vacant) } == 1)
    }

    @Test func homesOwnActionsMoveFirst() async throws {
        let den = Self.bed()
        den.home.homeMade = [Sample.vacant]
        #expect(!den.has(.vacantAtStart) && den.rows.count { $0.row == .convert(Sample.vacant) } == 1)
        await den.make(try den.plan(.convert(Sample.vacant)))
        den.home.homeMade = []
        #expect(den.has(.vacantAtStart))
        // Nobody needs the move for a row that was dismissed.
        let dismissed = Self.bed()
        dismissed.standard.dismiss(try dismissed.plan(.vacantAtStart))
        dismissed.home.homeMade = [Sample.vacant]
        #expect(!dismissed.has(.convert(Sample.vacant)))
    }

    @Test(arguments: ["make it", "change its actions", "turn it on"]) func aRefusedOneLeavesVacant(_ label: String) async throws {
        let den = Self.bed(), before = den.home.automations
        den.home.refuses = label
        await den.make(try den.plan(.vacantAtStart))
        #expect(den.home.automations == before && den.result?.state == .unchanged && den.has(.vacantAtStart))
    }

    // MARK: On the line (V9)

    @Test func underEverythingUntilItsTimeMoves() async throws {
        let den = Self.bed(hasDoor: true), wakeUp = den.day()?.wakeUp, made = try await added(den)
        func stop() -> BedroomDay.Stop? { den.day()?.stops.first { $0.automations.contains { $0.id == made.id } } }
        #expect(stop()?.automations.map(\.id) == [Sample.vacant, made.id] && den.isWhole())
        #expect(den.day()?.wakeUp == wakeUp)
        den.home.edit(made.id) { $0.draft.start = .time(Self.time(9)) }
        #expect(stop()?.part == .at(9 * 60) && stop()?.automations.count == 1 && den.isWhole() && den.day()?.wakeUp == wakeUp)
        // Vacant's hours don't move it.
        den.home.edit(Sample.vacant) { $0.draft.conditions = [.between(Self.time(9), Self.time(20))] }
        #expect(den.home[made.id]?.draft.start == .time(Self.time(9)) && stop()?.automations.count == 2)
    }

    @Test func itsBullets() async throws {
        let den = Self.bed(hasDoor: true), made = try await added(den), room = try #require(den.home.room), vocabulary = AutomationVocabulary(room: room)
        let all = AutomationBullets.all(made.draft, said: [.start, .hours], vocabulary)
        #expect(Array(all.prefix(2)) == ["At 6:30\u{202F}AM, if the room is vacant", "Only if the Bedroom Door is open"], "\(all)")
        #expect(all.count > 2 && !all.contains("Only if the room is vacant"))
        let listed = try #require(room.automations.first { $0.id == made.id })
        #expect(StandardKind.shownName(listed, in: "Bedroom", known: [:], isTimeline: true) == "Vacant at Day Start")
        #expect(RoomParts(room, known: [:], bedtimes: nil).part(of: listed) == .vacantAtStart && RoomPart.vacantAtStart.automationSymbol == "clock")
    }

    /// Beside another that starts then, it's in the card with Vacant.
    @Test func itStaysWithVacant() async throws {
        let den = Self.bed(), made = try await added(den)
        var other = try #require(den.home[Sample.vacant])
        (other.id, other.name, other.draft.triggerID, other.draft.name, other.draft.sceneName) = ("other", "Other", "other", "Other", nil)
        other.draft.conditions = [.between(Self.start, Self.time(21))]
        den.home.set(den.home.automations + [other])
        for _ in 0..<10 { #expect(den.day()?.stops.first { $0.automations.contains { $0.id == made.id } }?.automations.contains { $0.id == Sample.vacant } == true) }
    }

    @Test func withTwoSensorsTheTimeIsStillSaid() async throws {
        let den = Self.bed(), made = try await added(den)
        var room = try #require(den.home.room)
        room.sensors.append(SensorReading(id: "second", kind: .occupancy, value: 0, sensorName: "Second Sensor", updated: .now))
        let all = AutomationBullets.all(made.draft, said: [.start, .hours], AutomationVocabulary(room: room))
        #expect(all.first == "At 6:30\u{202F}AM" && all.dropFirst().first?.hasPrefix("Only if") == true, "\(all)")
    }

    @Test func theSharedSceneIsVacants() async throws {
        let den = Self.bed()
        _ = try await added(den)
        var room = try #require(den.home.room)
        let scene = RoomScene(id: "scene-\(Sample.vacant)", name: "Bedroom Vacant", kind: .other)
        room.scenes = [scene]
        for automations in [room.automations, room.automations.reversed()] {
            room.automations = automations
            #expect(RoomParts(room, known: [:], bedtimes: nil).part(of: scene) == .vacant)
        }
    }

    // MARK: What it isn't (V10 to V12)

    @Test func itIsNeitherGoodMorningNorVacant() async throws {
        let den = Self.bed(), hadMorning = den.has(.goodMorning), made = try await added(den), read = try #require(den.read()), item = try #require(read.items.first { $0.id == made.id })
        #expect(item.kind == .vacantAtStart && read.mornings(read.items).isEmpty && den.has(.goodMorning) == hadMorning)
        #expect(!read.begins(item, false) && !StandardKind.vacantAtStart.isOccupied)
        // By its name alone on another device, and at any time.
        for start in [Self.time(6, 30), Self.time(13), Self.time(23)] {
            var draft = made.draft
            draft.start = .time(start)
            #expect(StandardKind.of("elsewhere", draft, in: "Bedroom", known: [:]) == .vacantAtStart && StandardKind.of("x", draft, in: "Bedroom", known: ["x": .goodMorning]) == .vacantAtStart)
        }
    }

    @Test func addToVacantChangesBoth() async throws {
        let den = Self.bed(), made = try await added(den)
        den.home.room?.lights.append(Device(id: "new-device", name: "Desk Lamp", kind: .light, reachable: true, unreachableSince: nil, channels: [Channel(id: "new", name: "Desk Lamp", isOn: true, level: 40)]))
        let before = den.home.automations, plan = try den.plan(.oneVacant)
        #expect(plan.changes.map(\.id) == [Sample.vacant] && plan.say.contains("Vacant at Day Start runs the same scene, so it changes too."), "\(plan.say)")
        #expect(!plan.kept.contains { $0.id == made.id })
        await den.make(plan)
        #expect(den.result?.state == .done && den.home[made.id]?.draft.steps.contains { $0.channelID == "new" } == true && den.home.partner(of: made.id) == Sample.vacant)
        await den.undo()
        #expect(den.home.automations == before)
    }

    /// Use One Vacant keeps the one with the shared scene, though another does more.
    @Test func useOneVacantKeepsThePair() async throws {
        let den = Self.bed(), made = try await added(den)
        var other = try #require(den.home[Sample.vacant])
        (other.id, other.name, other.draft.triggerID, other.draft.name, other.draft.sceneName) = ("other", "Other Vacant", "other", "Other Vacant", nil)
        other.draft.steps.append(.init(channelID: "more", on: false))
        den.home.set(den.home.automations + [other])
        let plan = try den.plan(.oneVacant)
        #expect(plan.changes.first?.id == Sample.vacant && !plan.changes.contains { $0.id == made.id } && !plan.kept.contains { $0.id == made.id })
    }

    /// A name that says morning, and a chosen Good Morning scene that does just what Vacant does.
    @Test func noNameOrSceneMakesItTheMorning() async throws {
        let den = Self.bed(), made = try await added(den), wakeUp = den.day()?.wakeUp
        den.home.edit(made.id) { ($0.draft.name, $0.draft.start) = ("Good Morning Check", .time(Self.time(9))) }
        var read = try #require(den.read())
        #expect(read.items.first { $0.id == made.id }?.kind == .vacantAtStart && read.mornings(read.items).isEmpty && read.day(sun: nil)?.wakeUp == wakeUp)
        den.standard.change(den.roomID) { $0.standard[made.id] = nil }
        read = try #require(den.read())
        #expect(read.mornings(read.items).map(\.id) == [made.id], "without what's kept, its name counts")
    }

    /// It turns fans and lights off, but not as the room empties.
    @Test func itTurnsNothingOffAsTheRoomEmpties() async throws {
        let den = Self.bed(), made = try await added(den), read = try #require(den.read()), item = try #require(read.items.first { $0.id == made.id })
        #expect(item.draft.steps.contains { $0.channelID == Sample.fan } && item.now.allStarts.allSatisfy { read.isOccupied($0) == nil })
        den.home.edit(Sample.vacant) { $0.isEnabled = false }
        let off = try #require(den.read())
        #expect(off.replacement(for: try #require(off.items.first { $0.id == Sample.vacant }), off.items) == nil)
    }

    @Test func theOpenRowsNameEachOther() {
        #expect(SharedScene.partnerName(of: .vacantAtStart, .vacant) == "Vacant" && SharedScene.partnerName(of: .vacant, .vacantAtStart) == "Vacant at Day Start" && SharedScene.partnerName(of: .vacant, nil) == "Vacant at Day Start")
        #expect(SharedScene.partnerName(of: .dusk, nil) == "Accent Lights" && SharedScene.partnerName(of: .dusk, .darkLights) == "Lights" && SharedScene.partnerName(of: .secondaryLights, nil) == "Lights at Dusk")
    }

    /// Another start would end the pair, and lock both.
    @Test func eachKeepsItsKindOfStart() {
        let gone = AutomationDraft.Start.presence(sensorID: "s", detected: false), here = AutomationDraft.Start.presence(sensorID: "s", detected: true)
        let eight = AutomationDraft.Start.time(Self.time(8)), sunrise = AutomationDraft.Start.sun(.sunrise, offsetMinutes: 0), sunset = AutomationDraft.Start.sun(.sunset, offsetMinutes: 0)
        #expect(SharedScene.whyNoStart(.time(Self.time(14)), was: [eight], other: [gone]) == nil && SharedScene.whyNoStart(gone, was: [gone], other: [eight]) == nil)
        #expect(SharedScene.whyNoStart(sunrise, was: [eight], other: [gone]) != nil && SharedScene.whyNoStart(here, was: [gone], other: [eight]) != nil)
        #expect(SharedScene.whyNoStart(sunrise, was: [sunset], other: [here]) == nil, "the accents' two are as they were")
    }

    @Test func undoNeverTakesTheScene() async throws {
        let den = Self.bed(), made = try await added(den)
        den.home.set(den.home.automations.filter { $0.id != Sample.vacant })
        await den.undo()
        #expect(den.home[made.id] != nil && den.result?.isStuck == true)
    }

    @Test func deletingEitherLeavesTheScene() async throws {
        let den = Self.bed(), made = try await added(den), room = try #require(den.home.room), home = den.home.homeAutomations()
        for id in [Sample.vacant, made.id] {
            let deletion = AutomationDeletion(try #require(room.automations.first { $0.id == id }), in: room, home: home)
            #expect(!deletion.takesScene && deletion.lines == ["The scene Bedroom Vacant stays, because another automation runs it too."], "\(deletion.lines)")
        }
        #expect(room.automations.first { $0.id == Sample.vacant }?.sharedWith == made.id && room.automations.first { $0.id == made.id }?.sharedWith == Sample.vacant)
    }

    // MARK: Whose scene it is (V2)

    @Test func vacantAndItsStartArePairedOnly() {
        let gone = [AutomationDraft.Start.presence(sensorID: "s", detected: false)], here = [AutomationDraft.Start.presence(sensorID: "s", detected: true)]
        for at in [Self.time(8), Self.time(15)] { #expect(SharedScene.isPair(gone, [.time(at)]) && SharedScene.isPair([.time(at)], gone)) }
        #expect(!SharedScene.isPair(gone, gone) && !SharedScene.isPair(gone, here) && !SharedScene.isPair(gone, [.sun(.sunrise, offsetMinutes: 0)]) && !SharedScene.isPair(here, [.time(Self.time(8))]))
        #expect(!SharedScene.isPair(gone + gone, [.time(Self.time(8))]) && !SharedScene.isPair([.time(Self.time(8))], [.time(Self.time(9))]))
    }

    private typealias Keeper = MadeKeeper
    private static func trigger(_ id: String, _ name: String) -> Keeper.HomeTrigger { .init(id: id, name: name, scenes: [.init(id: "s", name: "Bedroom Vacant")]) }

    @Test func thePairOnEveryDevice() throws {
        let vacant = Self.trigger("v", "Bedroom - When Vacant"), start = Self.trigger("d", "Bedroom - Vacant at Day Start"), both = Keeper.sets(of: [vacant, start])
        var keeper = Keeper(shared: .init())
        _ = keeper.made(Keeper.sets(of: [vacant]), at: Date(timeIntervalSince1970: 10))
        #expect(keeper.pairs(both, recorded: [:]).isEmpty, "the second isn't noted yet")
        _ = keeper.share(both[1], with: both[0], at: Date(timeIntervalSince1970: 20))
        #expect(Set(keeper.pairs(both, recorded: [:])["s"] ?? []) == ["v", "d"])
        // Another device knows it by the names, and follows a rename.
        var other = Keeper(shared: keeper.shared)
        _ = other.follow(both, recorded: [:], at: Date(timeIntervalSince1970: 30))
        #expect(other.pairs(both, recorded: [:])["s"]?.count == 2)
        let renamed = Keeper.sets(of: [vacant, Self.trigger("d", "Morning Check")])
        _ = other.follow(renamed, recorded: [:], at: Date(timeIntervalSince1970: 40))
        #expect(other.pairs(renamed, recorded: [:])["s"]?.count == 2)
        // A third locks it.
        let three = Keeper.sets(of: [vacant, start, Self.trigger("x", "Someone’s Own")])
        #expect(keeper.pairs(three, recorded: [:]).isEmpty && !keeper.owned(three).contains("s"))
        // Either can go first.
        for gone in ["v", "d"] {
            var one = keeper
            _ = one.removed(gone, both.filter { $0.trigger == gone }, at: Date(timeIntervalSince1970: 50))
            #expect(one.owned(Keeper.sets(of: [gone == "v" ? start : vacant])) == ["s"], "\(gone)")
        }
    }

    // MARK: The condition (V3)

    @Test func vacantIsReadWrittenAndChecked() throws {
        let vocabulary = AutomationVocabulary(room: Sample.room())
        var draft = AutomationDraft(triggerID: "t", name: "Test", start: .presence(sensorID: Sample.sensor, detected: true), conditions: [Self.isVacant], steps: [.init(channelID: Sample.lamp, on: false)])
        let plan = AutomationMapping.plan(for: draft)
        #expect(plan.predicates == [.vacant(id: Sample.sensor)] && AutomationMapping.draft(from: plan, triggerID: "t").conditions == [Self.isVacant])
        #expect(try JSONDecoder().decode([Condition].self, from: JSONEncoder().encode(draft.conditions)) == draft.conditions)
        #expect(AutomationLabels.condition(Self.isVacant, vocabulary).0 == "Vacant" && AutomationBullets.all(draft, said: .start, vocabulary).first == "Only if the room is vacant")
        draft.start = .time(Self.time(8))
        #expect(AutomationChecks.problems(draft, vocabulary, otherNames: []).isEmpty)
        // Not both for one sensor, nor on a sensor of another kind.
        draft.conditions = [Self.isVacant, .someoneHere(sensorID: Sample.sensor)]
        #expect(!AutomationChecks.problems(draft, vocabulary, otherNames: []).isEmpty && draft.conditions[0].isOpposite(of: draft.conditions[1]))
        #expect(AutomationChecks.excludeEachOther([Self.isVacant], [.someoneHere(sensorID: Sample.sensor)]) && !AutomationChecks.excludeEachOther([Self.isVacant], [.someoneHere(sensorID: "other")]))
        draft.conditions = [.vacant(sensorID: Sample.lux)]
        #expect(!AutomationChecks.problems(draft, vocabulary, otherNames: []).isEmpty)
    }

    /// HomeKit makes these itself.
    private nonisolated final class Occupancy: HMCharacteristic, @unchecked Sendable {
        nonisolated(unsafe) static var id = UUID()
        override var uniqueIdentifier: UUID { Self.id }
        override var characteristicType: String { HMCharacteristicTypeOccupancyDetected }
    }

    @Test func readFromHomeKitAndWrittenBack() throws {
        let sensor = try #require((Occupancy.self as NSObject.Type).init() as? HMCharacteristic), id = sensor.uniqueIdentifier.uuidString
        for (value, condition) in [(0, TriggerPlan.Predicate.vacant(id: id)), (1, .occupied(id: id))] {
            let original = HMEventTrigger.predicateForEvaluatingTrigger(sensor, relatedBy: .equalTo, toValue: NSNumber(value: value))
            #expect(HomeKitStore.conditions(of: original, characteristics: [sensor]) == [condition])
            let (written, ok) = HomeKitStore.predicate([condition], characteristics: [id: sensor])
            #expect(ok)
            #expect(try HomeKitStore.canonical(#require(written)) == HomeKitStore.canonical(original))
        }
    }
}
